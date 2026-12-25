import Foundation

/// 第二层交易级多来源去重检测器
/// - 综合判断：交易单号哈希、图片/文本指纹、金额、收支类型、交易时间、商家名称/别名、支付渠道与资金来源
/// - 同时检查：
///   1. 正式账本（含手记、识图及历史导入的微信/支付宝账单）
///   2. 当前识别批次中的其他交易（防止同一笔交易多次截屏）
///   3. 之前尚未处理的待确认队列
/// - 严禁仅因金额相同就误判不同商户或真实连续多笔消费为重复
enum BatchDuplicateDetector {
    private static let strongWindowSeconds: TimeInterval = 2 * 3600
    private static let nearbyWindowSeconds: TimeInterval = 24 * 3600
    private static let sameBatchTightWindowSeconds: TimeInterval = 15 * 60

    static func detectAllDuplicates(
        for targetTask: AutoAccountingTask,
        batchPeers: [AutoAccountingTask],
        existingPendingTasks: [AutoAccountingTask],
        existingTransactions: [TransactionSnapshot],
        merchantAliases: [String: String] = [:]
    ) -> [AutoDuplicateAlert] {
        guard let draft = targetTask.draft, draft.amountCents > 0 else {
            return []
        }

        var alerts: [AutoDuplicateAlert] = []

        // 1. 检查正式账本（复用 DuplicateBillDetector + 兼容历史导入账单的 txid 与脱敏 txh 交叉比对）
        alerts.append(
            contentsOf: matchAgainstExistingLedger(
                task: targetTask,
                draft: draft,
                existingTransactions: existingTransactions,
                merchantAliases: merchantAliases
            )
        )

        // 2. 检查同批次内的其他截图任务（仅与排在自己之前的任务配对，或两者互标；对重复截屏保留最早一张默认选中、后续标重复）
        let orderedPeers = batchPeers.filter { $0.id != targetTask.id && $0.draft != nil }
        for peer in orderedPeers {
            guard let peerDraft = peer.draft else { continue }
            // 仅将时间/发现顺序更早的任务视为“原记录”，避免两张截图全部取消选中导致用户误漏记
            if isEarlier(peer, than: targetTask),
               let alert = compareDraftPair(
                   candidateTask: targetTask,
                   candidate: draft,
                   referenceTask: peer,
                   reference: peerDraft,
                   sourceKind: .currentBatch,
                   merchantAliases: merchantAliases
               ) {
                alerts.append(alert)
            }
        }

        // 3. 检查之前已在队列中待确认的任务
        let peerIds = Set(batchPeers.map(\.id))
        for pending in existingPendingTasks where pending.id != targetTask.id && !peerIds.contains(pending.id) {
            guard pending.status.isActionablePending,
                  let pendingDraft = pending.draft else { continue }
            if let alert = compareDraftPair(
                candidateTask: targetTask,
                candidate: draft,
                referenceTask: pending,
                reference: pendingDraft,
                sourceKind: .pendingQueue,
                merchantAliases: merchantAliases
            ) {
                alerts.append(alert)
            }
        }

        return Array(
            alerts.sorted { lhs, rhs in
                if lhs.isHighConfidence != rhs.isHighConfidence {
                    return lhs.isHighConfidence
                }
                return lhs.sourceKind == .existingLedger && rhs.sourceKind != .existingLedger
            }.prefix(3)
        )
    }

    // MARK: - 1. 正式账本匹配

    private static func matchAgainstExistingLedger(
        task: AutoAccountingTask,
        draft: PersistedRecognizedDraft,
        existingTransactions: [TransactionSnapshot],
        merchantAliases: [String: String]
    ) -> [AutoDuplicateAlert] {
        guard !existingTransactions.isEmpty else { return [] }

        let recognizedDraft = draft.toRecognizedDraft(id: task.id)
        let baseMatches = DuplicateBillDetector.detectDuplicates(
            draft: recognizedDraft,
            imageHash: task.fileContentSha256,
            textFingerprint: draft.textFingerprint,
            requestId: nil,
            existingTransactions: existingTransactions
        )

        var alertsByUid: [String: AutoDuplicateAlert] = [:]
        for m in baseMatches {
            let tx = m.existingTransaction
            alertsByUid[tx.uid] = AutoDuplicateAlert(
                sourceKind: .existingLedger,
                relatedTransactionUid: tx.uid,
                title: tx.displayTitle(categoryName: tx.type.displayLabel),
                amountCents: tx.amountCents,
                timestamp: tx.timestamp,
                reasons: m.matchReasons,
                isHighConfidence: m.isHighConfidenceDuplicate
            )
        }

        // 补充：基于脱敏交易单号哈希与历史导入账单（txid:...）交叉比对 + 商家别名归一化比对
        let targetHash = draft.transactionIdHash
        let resolvedDraftMerchant = resolveAlias(draft.merchant, aliases: merchantAliases)

        for tx in existingTransactions {
            var extraReasons: [String] = []
            var isHigh = false

            if let targetHash, !targetHash.isEmpty,
               matchesHashedTransactionId(targetHash: targetHash, platform: draft.paymentPlatform, existingDedupKey: tx.externalDedupKey) {
                extraReasons.append("交易单号与已有账单完全一致")
                isHigh = true
            }

            if extraReasons.isEmpty && alertsByUid[tx.uid] == nil {
                let sameAmount = tx.amountCents == draft.amountCents
                let sameType = tx.type == draft.type
                let delta = abs(tx.timestamp.timeIntervalSince(draft.transactionDate))
                if sameAmount && sameType && delta <= nearbyWindowSeconds {
                    let txMerchant = resolveAlias(tx.merchant.isEmpty ? tx.merchantNote : tx.merchant, aliases: merchantAliases)
                    let aliasSimilar = !resolvedDraftMerchant.isEmpty
                        && !txMerchant.isEmpty
                        && DuplicateBillDetector.isMerchantSimilar(resolvedDraftMerchant, txMerchant)
                    let sameChannel = !draft.paymentMethod.isEmpty && draft.paymentMethod == tx.paymentMethod
                    let sameFunding = !draft.fundingSource.isEmpty && draft.fundingSource == tx.fundingSource

                    if aliasSimilar {
                        if delta <= strongWindowSeconds {
                            var detail = "金额、商家及类型一致（2 小时内）"
                            if sameChannel && sameFunding {
                                detail = "金额、商家、支付渠道与资金来源均一致（2 小时内）"
                            } else if sameChannel {
                                detail = "金额、商家与支付渠道一致（2 小时内）"
                            }
                            extraReasons.append(detail)
                            isHigh = true
                        } else {
                            extraReasons.append("金额、商家及类型一致（24 小时内）")
                            isHigh = sameChannel
                        }
                    }
                }
            }

            if !extraReasons.isEmpty {
                if var existingAlert = alertsByUid[tx.uid] {
                    let mergedReasons = Array(NSOrderedSet(array: existingAlert.reasons + extraReasons)) as? [String] ?? existingAlert.reasons
                    existingAlert = AutoDuplicateAlert(
                        id: existingAlert.id,
                        sourceKind: .existingLedger,
                        relatedTransactionUid: tx.uid,
                        title: existingAlert.title,
                        amountCents: existingAlert.amountCents,
                        timestamp: existingAlert.timestamp,
                        reasons: mergedReasons,
                        isHighConfidence: existingAlert.isHighConfidence || isHigh
                    )
                    alertsByUid[tx.uid] = existingAlert
                } else {
                    alertsByUid[tx.uid] = AutoDuplicateAlert(
                        sourceKind: .existingLedger,
                        relatedTransactionUid: tx.uid,
                        title: tx.displayTitle(categoryName: tx.type.displayLabel),
                        amountCents: tx.amountCents,
                        timestamp: tx.timestamp,
                        reasons: extraReasons,
                        isHighConfidence: isHigh
                    )
                }
            }
        }

        return Array(alertsByUid.values)
    }

    // MARK: - 2. 同批次 / 待确认队列交易比对

    private static func compareDraftPair(
        candidateTask: AutoAccountingTask,
        candidate: PersistedRecognizedDraft,
        referenceTask: AutoAccountingTask,
        reference: PersistedRecognizedDraft,
        sourceKind: AutoDuplicateSourceKind,
        merchantAliases: [String: String]
    ) -> AutoDuplicateAlert? {
        var reasons: [String] = []
        var score = 0

        // A. 相同交易单号指纹（确定同一笔交易）
        if let h1 = candidate.transactionIdHash, !h1.isEmpty,
           let h2 = reference.transactionIdHash, !h2.isEmpty,
           h1 == h2 {
            reasons.append("与\(sourceKind == .currentBatch ? "本批次另一张截图" : "待确认账单")交易单号一致")
            score += 120
        }

        // B. 相同 OCR 文本指纹（同一支付页二次截屏）
        if !candidate.textFingerprint.isEmpty && candidate.textFingerprint == reference.textFingerprint && candidate.amountCents == reference.amountCents {
            reasons.append("与\(sourceKind == .currentBatch ? "本批次另一张截图" : "待确认账单")页面内容几乎完全一致")
            score += 110
        }

        // C. 金额 + 类型 + 时间窗口 + 商家/渠道综合判断（绝不仅凭金额相同判定）
        let sameAmount = candidate.amountCents == reference.amountCents
        let sameType = candidate.type == reference.type
        let deltaSec = abs(candidate.transactionDate.timeIntervalSince(reference.transactionDate))

        // 如果双方都有不同交易单号，明确属于连续两笔真实消费（例如连买两杯咖啡），直接排除重复！
        if let h1 = candidate.transactionIdHash, !h1.isEmpty,
           let h2 = reference.transactionIdHash, !h2.isEmpty,
           h1 != h2 {
            return nil
        }

        if sameAmount && sameType && deltaSec <= strongWindowSeconds {
            let m1 = resolveAlias(candidate.merchant, aliases: merchantAliases)
            let m2 = resolveAlias(reference.merchant, aliases: merchantAliases)
            let n1 = MerchantCategoryMatcher.normalizeMerchant(m1)
            let n2 = MerchantCategoryMatcher.normalizeMerchant(m2)
            let bothHaveMerchant = n1.count >= 2 && n2.count >= 2
            let similarMerchant = bothHaveMerchant && DuplicateBillDetector.isMerchantSimilar(m1, m2)
            let sameChannel = !candidate.paymentMethod.isEmpty && candidate.paymentMethod == reference.paymentMethod
            let sameFunding = !candidate.fundingSource.isEmpty && candidate.fundingSource == reference.fundingSource

            if similarMerchant {
                if deltaSec <= sameBatchTightWindowSeconds {
                    let extra = sameChannel ? "且支付渠道一致" : ""
                    reasons.append("15 分钟内同商家同金额\(extra)，疑似对同一笔交易重复截屏")
                    score += sameChannel ? 95 : 88
                } else {
                    reasons.append("2 小时内同商家同金额，请确认是否为两笔独立消费")
                    score += (sameChannel && sameFunding) ? 80 : 70
                }
            } else if !bothHaveMerchant && deltaSec <= 180 && (sameChannel || candidate.paymentMethod.isEmpty) {
                reasons.append("3 分钟内同金额同类型且缺少商家名，请核对")
                score += 65
            }
        }

        guard score >= 65, !reasons.isEmpty else { return nil }
        let title = reference.merchant.isEmpty ? referenceTask.sourceFileName : reference.merchant
        return AutoDuplicateAlert(
            sourceKind: sourceKind,
            relatedTransactionUid: nil,
            relatedTaskId: referenceTask.id,
            title: title,
            amountCents: reference.amountCents,
            timestamp: reference.transactionDate,
            reasons: reasons,
            isHighConfidence: score >= 95
        )
    }

    // MARK: - 辅助工具

    private static func isEarlier(_ lhs: AutoAccountingTask, than rhs: AutoAccountingTask) -> Bool {
        let lt = lhs.capturedAt ?? lhs.discoveredAt
        let rt = rhs.capturedAt ?? rhs.discoveredAt
        if lt != rt { return lt < rt }
        if lhs.discoveredAt != rhs.discoveredAt { return lhs.discoveredAt < rhs.discoveredAt }
        return lhs.id < rhs.id
    }

    private static func resolveAlias(_ raw: String, aliases: [String: String]) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return aliases[trimmed.lowercased()] ?? trimmed
    }

    private static func matchesHashedTransactionId(
        targetHash: String,
        platform: PaymentPlatform,
        existingDedupKey: String?
    ) -> Bool {
        guard let existingDedupKey, !existingDedupKey.isEmpty else { return false }
        let tokens = existingDedupKey.split(separator: "|").map(String.init)
        let targetToken = "txh:\(targetHash)"
        if tokens.contains(targetToken) {
            return true
        }
        // 兼容微信/支付宝历史导入账单使用的明文 `txid:<orderNo>` 键
        for token in tokens where token.hasPrefix("txid:") {
            let rawId = String(token.dropFirst(5))
            if let hashedWithPlatform = TextNormalizer.computeTransactionIdHash(platform: platform, transactionId: rawId),
               hashedWithPlatform == targetHash {
                return true
            }
            if let hashedGeneric = TextNormalizer.computeTransactionIdHash(platform: .unknown, transactionId: rawId),
               hashedGeneric == targetHash {
                return true
            }
        }
        return false
    }

    /// 构造自动记账正式入账时写入 `TransactionRecord.externalDedupKey` 的脱敏去重键
    static func buildTransactionDedupKey(for task: AutoAccountingTask) -> String? {
        var parts: [String] = []
        if !task.fileContentSha256.isEmpty {
            parts.append("img:\(task.fileContentSha256)")
        }
        if let txt = task.draft?.textFingerprint, !txt.isEmpty {
            parts.append("txt:\(txt)")
        }
        if let txh = task.draft?.transactionIdHash, !txh.isEmpty {
            parts.append("txh:\(txh)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "|")
    }
}
