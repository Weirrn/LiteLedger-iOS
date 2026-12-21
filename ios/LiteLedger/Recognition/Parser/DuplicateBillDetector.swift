import Foundation

/// 多信号重复账单检测器（平台+单号指纹、截图/文本/请求指纹、金额+商户+支付方式+时间窗口）
enum DuplicateBillDetector {
    private static let strongWindowSeconds: TimeInterval = 2 * 3600
    private static let nearbyWindowSeconds: TimeInterval = 24 * 3600

    static func detectDuplicates(
        draft: RecognizedTransactionDraft,
        imageHash: String,
        textFingerprint: String = "",
        requestId: String? = nil,
        existingTransactions: [TransactionSnapshot]
    ) -> [DuplicateMatchInfo] {
        guard draft.amountCents > 0
                || !imageHash.isEmpty
                || !textFingerprint.isEmpty
                || !(draft.transactionId ?? "").isEmpty
                || !(requestId ?? "").isEmpty else {
            return []
        }

        let imgTag = imageHash.isEmpty ? nil : "img:\(imageHash)"
        let txtTag = textFingerprint.isEmpty ? nil : "txt:\(textFingerprint)"
        let reqTag: String? = {
            guard let id = requestId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
            return "req:\(id)"
        }()
        let rawTxIdTag: String? = {
            guard let id = draft.transactionId?.trimmingCharacters(in: .whitespacesAndNewlines), id.count >= 6 else { return nil }
            return "txid:\(id)"
        }()
        let hashedTxIdTag: String? = {
            guard let id = draft.transactionId,
                  let hashed = TextNormalizer.computeTransactionIdHash(platform: draft.paymentPlatform, transactionId: id) else {
                return nil
            }
            return "txh:\(hashed)"
        }()
        let genericHashedTxIdTag: String? = {
            guard draft.paymentPlatform != .unknown,
                  let id = draft.transactionId,
                  let hashed = TextNormalizer.computeTransactionIdHash(platform: .unknown, transactionId: id) else {
                return nil
            }
            return "txh:\(hashed)"
        }()

        var matches: [DuplicateMatchInfo] = []

        for existing in existingTransactions {
            var reasons: [String] = []
            var score = 0
            let dedupTokens = parseDedupTokens(existing.externalDedupKey)

            // 1. 确定重复信号：交易单号（支持脱敏哈希与旧版明文单号兼容）
            if let hashedTxIdTag, dedupTokens.contains(hashedTxIdTag) {
                reasons.append("同一支付平台的交易单号已记录")
                score += 120
            } else if let genericHashedTxIdTag, dedupTokens.contains(genericHashedTxIdTag) {
                reasons.append("相同交易单号已记录")
                score += 110
            } else if let rawTxIdTag, dedupTokens.contains(rawTxIdTag) {
                reasons.append("交易单号完全一致")
                score += 120
            }

            // 2. 确定重复信号：同一截图指纹 / 同一 OCR 文本指纹 / 同一请求 ID
            if let imgTag, dedupTokens.contains(imgTag),
               draft.amountCents <= 0 || existing.amountCents == draft.amountCents {
                reasons.append("同一张账单截图已记录")
                score += 105
            }
            if let txtTag, dedupTokens.contains(txtTag),
               draft.amountCents <= 0 || existing.amountCents == draft.amountCents {
                reasons.append("同一份支付页面内容已识别并记录")
                score += 105
            }
            if let reqTag, dedupTokens.contains(reqTag) {
                reasons.append("该次快捷记账请求已提交")
                score += 120
            }

            // 3. 综合启发式匹配（严禁仅因金额相同就认定为重复）
            let sameAmount = draft.amountCents > 0 && existing.amountCents == draft.amountCents
            let sameType = existing.type == draft.type
            let deltaSec = draft.transactionDate.map { abs(existing.timestamp.timeIntervalSince($0)) } ?? Double.greatestFiniteMagnitude

            if sameAmount && sameType && deltaSec <= nearbyWindowSeconds {
                let existingTitle = existing.merchant.isEmpty ? existing.merchantNote : existing.merchant
                let draftNorm = MerchantCategoryMatcher.normalizeMerchant(draft.merchant)
                let existingNorm = MerchantCategoryMatcher.normalizeMerchant(existingTitle)
                let bothHaveMerchant = draftNorm.count >= 2 && existingNorm.count >= 2
                let similar = bothHaveMerchant && (isMerchantSimilar(draft.merchant, existingTitle)
                    || (!existing.merchantName.isEmpty && isMerchantSimilar(draft.merchant, existing.merchantName)))
                let samePaymentMethod = !draft.paymentMethod.isEmpty
                    && !existing.paymentMethod.isEmpty
                    && draft.paymentMethod == existing.paymentMethod

                if similar {
                    if deltaSec <= strongWindowSeconds {
                        let extra = samePaymentMethod ? "且支付方式一致" : ""
                        reasons.append("金额、商户、类型一致\(extra)（2 小时内）")
                        score += samePaymentMethod ? 90 : 85
                    } else {
                        reasons.append("金额、商户、类型一致（24 小时内）")
                        score += samePaymentMethod ? 75 : 70
                    }
                } else if !bothHaveMerchant && deltaSec <= 600 && (samePaymentMethod || existing.paymentMethod.isEmpty) {
                    // 仅当至少一方缺失商户名且 10 分钟内同金额同类型时给出低权重疑似提示
                    reasons.append("10 分钟内存在同金额同类型账单（待核对商户）")
                    score += 60
                }
                // 注意：若双方均有有效商户名且商户不相似，不计分，避免不同商户同金额误报
            }

            if score >= 60 && !reasons.isEmpty {
                matches.append(
                    DuplicateMatchInfo(
                        existingTransaction: existing,
                        matchReasons: reasons,
                        isHighConfidenceDuplicate: score >= 100 || (score >= 85 && reasons.contains(where: { $0.contains("商户") }))
                    )
                )
            }
        }

        return Array(
            matches.sorted { lhs, rhs in
                if lhs.isHighConfidenceDuplicate != rhs.isHighConfidenceDuplicate {
                    return lhs.isHighConfidenceDuplicate
                }
                return lhs.existingTransaction.timestamp > rhs.existingTransaction.timestamp
            }.prefix(3)
        )
    }

    /// 构造去重指纹（不落库明文完整交易单号，改为平台+SHA256截断指纹）
    static func buildDedupKey(
        imageHash: String = "",
        textFingerprint: String = "",
        platform: PaymentPlatform = .unknown,
        transactionId: String? = nil,
        requestId: String? = nil
    ) -> String? {
        var parts: [String] = []
        if !imageHash.isEmpty { parts.append("img:\(imageHash)") }
        if !textFingerprint.isEmpty { parts.append("txt:\(textFingerprint)") }
        if let id = transactionId,
           let hashed = TextNormalizer.computeTransactionIdHash(platform: platform, transactionId: id) {
            parts.append("txh:\(hashed)")
        }
        if let req = requestId?.trimmingCharacters(in: .whitespacesAndNewlines), !req.isEmpty {
            parts.append("req:\(req)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "|")
    }

    static func isMerchantSimilar(_ a: String, _ b: String) -> Bool {
        let na = MerchantCategoryMatcher.normalizeMerchant(a)
        let nb = MerchantCategoryMatcher.normalizeMerchant(b)
        guard na.count >= 2 && nb.count >= 2 else { return false }
        if na == nb || na.contains(nb) || nb.contains(na) { return true }
        let setA = Set(na)
        let setB = Set(nb)
        let inter = setA.intersection(setB).count
        let minSize = min(setA.count, setB.count)
        return minSize >= 2 && Double(inter) / Double(minSize) >= 0.72
    }

    private static func parseDedupTokens(_ raw: String?) -> Set<String> {
        guard let raw, !raw.isEmpty else { return [] }
        return Set(raw.split(separator: "|").map(String.init))
    }
}
