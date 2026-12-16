import Foundation

/// 多信号重复账单检测器（图片 Hash、交易单号、金额+类型+时间窗口+商户相似度）
enum DuplicateBillDetector {
    private static let strongWindowSeconds: TimeInterval = 2 * 3600
    private static let nearbyWindowSeconds: TimeInterval = 24 * 3600

    static func detectDuplicates(
        draft: RecognizedTransactionDraft,
        imageHash: String,
        existingTransactions: [TransactionSnapshot]
    ) -> [DuplicateMatchInfo] {
        guard draft.amountCents > 0 || !imageHash.isEmpty || !(draft.transactionId ?? "").isEmpty else {
            return []
        }

        let imgTag = imageHash.isEmpty ? nil : "img:\(imageHash)"
        let txIdTag: String? = {
            guard let id = draft.transactionId?.trimmingCharacters(in: .whitespacesAndNewlines), id.count >= 6 else { return nil }
            return "txid:\(id)"
        }()

        var matches: [DuplicateMatchInfo] = []

        for existing in existingTransactions {
            var reasons: [String] = []
            var score = 0

            if let imgTag, existing.externalDedupKey?.contains(imgTag) == true,
               draft.amountCents <= 0 || existing.amountCents == draft.amountCents {
                reasons.append("同一张账单截图已导入")
                score += 100
            }

            if let txIdTag, existing.externalDedupKey?.contains(txIdTag) == true {
                reasons.append("交易单号完全一致")
                score += 100
            }

            let sameAmount = draft.amountCents > 0 && existing.amountCents == draft.amountCents
            let sameType = existing.type == draft.type
            let deltaSec = draft.transactionDate.map { abs(existing.timestamp.timeIntervalSince($0)) } ?? Double.greatestFiniteMagnitude

            if sameAmount && sameType && deltaSec <= nearbyWindowSeconds {
                let existingTitle = existing.merchant.isEmpty ? existing.merchantNote : existing.merchant
                let similar = isMerchantSimilar(draft.merchant, existingTitle)
                if deltaSec <= strongWindowSeconds && similar {
                    reasons.append("金额、商户、类型一致且时间相近（2小时内）")
                    score += 85
                } else if deltaSec <= strongWindowSeconds {
                    reasons.append("同类型同金额账单在 2 小时内已记录")
                    score += 60
                } else if similar {
                    reasons.append("金额、商户、类型一致且在 24 小时内")
                    score += 70
                } else if deltaSec <= 600 {
                    reasons.append("10 分钟内存在同金额同类型账单")
                    score += 55
                }
            }

            if score >= 55 && !reasons.isEmpty {
                matches.append(
                    DuplicateMatchInfo(
                        existingTransaction: existing,
                        matchReasons: reasons,
                        isHighConfidenceDuplicate: score >= 80
                    )
                )
            }
        }

        return Array(matches.sorted { ($0.isHighConfidenceDuplicate ? 1 : 0) > ($1.isHighConfidenceDuplicate ? 1 : 0) }.prefix(3))
    }

    static func buildDedupKey(imageHash: String, transactionId: String?) -> String? {
        var parts: [String] = []
        if !imageHash.isEmpty { parts.append("img:\(imageHash)") }
        if let id = transactionId?.trimmingCharacters(in: .whitespacesAndNewlines), id.count >= 6 {
            parts.append("txid:\(id)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "|")
    }

    static func isMerchantSimilar(_ a: String, _ b: String) -> Bool {
        let na = normalizeMerchant(a)
        let nb = normalizeMerchant(b)
        guard na.count >= 2 && nb.count >= 2 else { return false }
        if na == nb || na.contains(nb) || nb.contains(na) { return true }
        let setA = Set(na)
        let setB = Set(nb)
        let inter = setA.intersection(setB).count
        let minSize = min(setA.count, setB.count)
        return minSize >= 2 && Double(inter) / Double(minSize) >= 0.7
    }

    private static func normalizeMerchant(_ raw: String) -> String {
        let stripped = raw.lowercased()
            .replacingOccurrences(of: #"[\s()（）\-_·•,，.。:：]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "旗舰店", with: "")
            .replacingOccurrences(of: "专营店", with: "")
            .replacingOccurrences(of: "有限公司", with: "")
        return stripped
    }
}
