import Foundation

/// 单条记录合并决策输出（纯值类型，100% Sendable，跨平台规则对齐 docs/specs/cloud-sync-protocol-v1.md）
struct ConflictResolutionOutput: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case ignoreRemote                      // 远端更旧或完全相同，幂等忽略
        case applyRecord(SyncEntityRecord)     // 直接写入最终确定的记录状态
    }

    let action: Action
    let conflictDraft: SyncConflictDraft?
    /// 若自动合并产生了新组合版本（例如双端不同字段无损合并），标记是否需要回推给其他设备
    let needsRebroadcast: Bool
}

struct SyncConflictDraft: Equatable, Sendable {
    let entityType: SyncEntityType
    let entityId: String
    let kind: SyncConflictKind
    let localRecord: SyncEntityRecord
    let remoteRecord: SyncEntityRecord
    let autoChosenSide: String // "local" | "remote"
    let summaryText: String
}

/// 确定性跨平台冲突解决引擎（拒绝粗暴全局 LWW；覆盖 9 类冲突与 Golden Vector V3/V4）
enum ConflictResolver {

    /// 合并单条本地记录与远端记录
    /// - Parameters:
    ///   - local: 本地当前记录（含 Tombstone）；`nil` 表示本地尚无此实体
    ///   - remote: 远端收到的记录
    ///   - hasLocalPendingOutbox: 本地是否存在尚未上传的并发修改
    static func resolve(
        local: SyncEntityRecord?,
        remote: SyncEntityRecord,
        hasLocalPendingOutbox: Bool
    ) -> ConflictResolutionOutput {
        // 1. 未知实体类型直接跳过，保证旧版向前兼容
        guard let entityType = remote.entityType else {
            return ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }

        // 2. 本地尚无记录：直接采纳远端（即使是远端 Tombstone 也要落库防复活）
        guard let local else {
            return ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
        }

        // 3. 幂等短路：相同 HLC 或完全一致且无冲突解决标记
        if local.hlc == remote.hlc {
            return ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }

        let hlcOrder = HybridLogicalClock.compareRaw(local.hlc, remote.hlc)
        let remoteIsNewer = (hlcOrder == .orderedAscending)

        // 4. 若远端显式携带冲突解决标记且 HLC 更新，直接收敛采纳，不再重复产生冲突
        if !remote.resolvedConflictIds.isEmpty && remoteIsNewer {
            return ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
        }

        // 5. 判断是否存在真正的并发分叉：
        //    - 本地有未上传修改，或
        //    - 不同设备基于同一（或更旧）baseRevision 产生了竞争修改
        let isConcurrentFork = hasLocalPendingOutbox
            || (local.updatedByDeviceId != remote.updatedByDeviceId
                && !local.updatedByDeviceId.isEmpty
                && !remote.updatedByDeviceId.isEmpty
                && remote.baseRevision < local.revision
                && local.baseRevision < remote.revision)

        if !isConcurrentFork {
            // 线性演进，无并发分叉：严格按 HLC 新者胜出
            if remoteIsNewer {
                return ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
            }
            return ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }

        // 6. 并发分叉处理：首先检查「删除 vs 修改」高风险冲突（防误删保护）
        if local.isDeleted != remote.isDeleted {
            return resolveDeleteVsEdit(entityType: entityType, local: local, remote: remote, remoteIsNewer: remoteIsNewer)
        }

        // 双方均已删除：保留较新的 Tombstone
        if local.isDeleted && remote.isDeleted {
            return remoteIsNewer
                ? ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
                : ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }

        // 7. 双方均处于活跃态的并发修改：按实体类型精细合并
        switch entityType {
        case .transaction:
            return resolveTransactionConflict(local: local, remote: remote, remoteIsNewer: remoteIsNewer)
        case .paymentCatalog:
            return resolvePaymentCatalogMerge(local: local, remote: remote, remoteIsNewer: remoteIsNewer)
        default:
            // 其他轻量配置/预算/借还基础信息按 HLC 确定性胜出
            return remoteIsNewer
                ? ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
                : ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }
    }

    // MARK: - 删除 vs 修改冲突（始终暂保留活跃版本并提示用户确认）

    private static func resolveDeleteVsEdit(
        entityType: SyncEntityType,
        local: SyncEntityRecord,
        remote: SyncEntityRecord,
        remoteIsNewer: Bool
    ) -> ConflictResolutionOutput {
        // 仅对账单与借还等核心财务记录生成人工确认冲突；预算/配置按 HLC 确定性收敛
        let needsUserConfirmation = (entityType == .transaction || entityType == .loan)
        guard needsUserConfirmation else {
            return remoteIsNewer
                ? ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
                : ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }

        // 暂保留未删除的一方，绝不静默丢弃用户的修改
        let keepLocal = !local.isDeleted
        let autoChosenSide = keepLocal ? "local" : "remote"
        let summary = keepLocal
            ? "本机修改了该记录，但另一台设备已将其删除，请确认保留还是删除"
            : "本机删除了该记录，但另一台设备离线进行了修改，已暂保留修改版本待你确认"
        let draft = SyncConflictDraft(
            entityType: entityType,
            entityId: local.entityId,
            kind: .deleteVsEdit,
            localRecord: local,
            remoteRecord: remote,
            autoChosenSide: autoChosenSide,
            summaryText: summary
        )
        if keepLocal {
            return ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: draft, needsRebroadcast: false)
        } else {
            return ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: draft, needsRebroadcast: false)
        }
    }

    // MARK: - 交易并发修改：标签取并集，非财务字段按 HLC，金额/分类/类型同改生成待确认冲突

    private static func resolveTransactionConflict(
        local: SyncEntityRecord,
        remote: SyncEntityRecord,
        remoteIsNewer: Bool
    ) -> ConflictResolutionOutput {
        guard case .transaction(let lp) = local.payload,
              case .transaction(let rp) = remote.payload else {
            return remoteIsNewer
                ? ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
                : ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }

        // 标签始终做无损并集（OR-Set 语义）
        let mergedTags = Array(NSOrderedSet(array: lp.tags + rp.tags)) as? [String] ?? (lp.tags + rp.tags)
        let winner = remoteIsNewer ? rp : lp
        let mergedPayload = SyncTransactionPayload(
            type: winner.type,
            cashFlowDirection: winner.cashFlowDirection,
            amountCents: winner.amountCents,
            currency: winner.currency ?? (remoteIsNewer ? lp.currency : rp.currency),
            categoryId: winner.categoryId,
            paymentMethod: winner.paymentMethod.isEmpty ? (remoteIsNewer ? lp.paymentMethod : rp.paymentMethod) : winner.paymentMethod,
            fundingSource: (winner.fundingSource?.isEmpty == false) ? winner.fundingSource : (remoteIsNewer ? lp.fundingSource : rp.fundingSource),
            transactionContent: winner.transactionContent.isEmpty ? (remoteIsNewer ? lp.transactionContent : rp.transactionContent) : winner.transactionContent,
            merchant: winner.merchant.isEmpty ? (remoteIsNewer ? lp.merchant : rp.merchant) : winner.merchant,
            merchantNote: winner.merchantNote.isEmpty ? (remoteIsNewer ? lp.merchantNote : rp.merchantNote) : winner.merchantNote,
            counterparty: winner.counterparty.isEmpty ? (remoteIsNewer ? lp.counterparty : rp.counterparty) : winner.counterparty,
            loanUid: winner.loanUid ?? (remoteIsNewer ? lp.loanUid : rp.loanUid),
            parentTransactionUid: winner.parentTransactionUid ?? (remoteIsNewer ? lp.parentTransactionUid : rp.parentTransactionUid),
            timestampMs: winner.timestampMs,
            source: winner.source,
            externalDedupKey: winner.externalDedupKey ?? (remoteIsNewer ? lp.externalDedupKey : rp.externalDedupKey),
            tags: mergedTags,
            attachmentSha256: winner.attachmentSha256 ?? (remoteIsNewer ? lp.attachmentSha256 : rp.attachmentSha256)
        )

        let winnerRecord = remoteIsNewer ? remote : local
        let mergedRecord = SyncEntityRecord(
            entityType: .transaction,
            entityId: local.entityId,
            hlc: winnerRecord.hlc,
            revision: max(local.revision, remote.revision),
            baseRevision: winnerRecord.baseRevision,
            isDeleted: false,
            createdAtMs: min(local.createdAtMs == 0 ? remote.createdAtMs : local.createdAtMs,
                             remote.createdAtMs == 0 ? local.createdAtMs : remote.createdAtMs),
            updatedAtMs: max(local.updatedAtMs, remote.updatedAtMs),
            deletedAtMs: nil,
            updatedByDeviceId: winnerRecord.updatedByDeviceId,
            resolvedConflictIds: winnerRecord.resolvedConflictIds,
            payload: .transaction(mergedPayload)
        )

        let financialDiff = (lp.amountCents != rp.amountCents)
            || (lp.categoryId != rp.categoryId)
            || (lp.type != rp.type)

        let conflictDraft: SyncConflictDraft?
        if financialDiff {
            var diffs: [String] = []
            if lp.amountCents != rp.amountCents {
                diffs.append("金额（\(Formatters.formatCompactYuan(cents: lp.amountCents)) vs \(Formatters.formatCompactYuan(cents: rp.amountCents))）")
            }
            if lp.categoryId != rp.categoryId {
                diffs.append("分类不同")
            }
            if lp.type != rp.type {
                diffs.append("收支类型不同")
            }
            conflictDraft = SyncConflictDraft(
                entityType: .transaction,
                entityId: local.entityId,
                kind: .financialFieldConflict,
                localRecord: local,
                remoteRecord: remote,
                autoChosenSide: remoteIsNewer ? "remote" : "local",
                summaryText: "两台设备同时修改了\(diffs.joined(separator: "、"))，请确认最终版本"
            )
        } else {
            conflictDraft = nil
        }

        let tagsOrFillChanged = (mergedPayload != (remoteIsNewer ? rp : lp))
        return ConflictResolutionOutput(
            action: .applyRecord(mergedRecord),
            conflictDraft: conflictDraft,
            needsRebroadcast: tagsOrFillChanged
        )
    }

    // MARK: - 支付渠道与资金来源目录：无损保序并集

    private static func resolvePaymentCatalogMerge(
        local: SyncEntityRecord,
        remote: SyncEntityRecord,
        remoteIsNewer: Bool
    ) -> ConflictResolutionOutput {
        guard case .paymentCatalog(let lp) = local.payload,
              case .paymentCatalog(let rp) = remote.payload else {
            return remoteIsNewer
                ? ConflictResolutionOutput(action: .applyRecord(remote), conflictDraft: nil, needsRebroadcast: false)
                : ConflictResolutionOutput(action: .ignoreRemote, conflictDraft: nil, needsRebroadcast: false)
        }
        let primaryMethods = remoteIsNewer ? (rp.paymentMethods + lp.paymentMethods) : (lp.paymentMethods + rp.paymentMethods)
        let primarySources = remoteIsNewer ? (rp.fundingSources + lp.fundingSources) : (lp.fundingSources + rp.fundingSources)
        let merged = SyncPaymentCatalogPayload(
            paymentMethods: primaryMethods.filter { !$0.isEmpty }.uniquedNames,
            fundingSources: primarySources.filter { !$0.isEmpty }.uniquedNames
        )
        let winner = remoteIsNewer ? remote : local
        let mergedRecord = SyncEntityRecord(
            entityType: .paymentCatalog,
            entityId: "default",
            hlc: winner.hlc,
            revision: max(local.revision, remote.revision),
            baseRevision: winner.baseRevision,
            isDeleted: false,
            createdAtMs: winner.createdAtMs,
            updatedAtMs: max(local.updatedAtMs, remote.updatedAtMs),
            updatedByDeviceId: winner.updatedByDeviceId,
            payload: .paymentCatalog(merged)
        )
        return ConflictResolutionOutput(action: .applyRecord(mergedRecord), conflictDraft: nil, needsRebroadcast: merged != rp)
    }

    // MARK: - 借还余额与状态确定性重算（Golden Vector V3）

    struct LoanRecomputeResult: Equatable, Sendable {
        let remainingCents: Int64
        let status: LoanStatus
        let isOverRepaid: Bool
        let totalRepaidCents: Int64
    }

    static func recomputeLoanBalance(principalCents: Int64, activeRepaymentAmounts: [Int64]) -> LoanRecomputeResult {
        let repaid = activeRepaymentAmounts.reduce(Int64(0)) { $0 + max(0, $1) }
        let remaining = max(Int64(0), principalCents - repaid)
        let status: LoanStatus = remaining == 0 ? .settled : .open
        return LoanRecomputeResult(
            remainingCents: remaining,
            status: status,
            isOverRepaid: repaid > principalCents,
            totalRepaidCents: repaid
        )
    }

    // MARK: - 跨设备重复导入与周期账单去重判断

    enum DedupDecision: Equatable, Sendable {
        case none
        case autoSoftDeleteUid(String)      // 周期账单按 uid 字典序确定性去重
        case reportDuplicateConflict        // 微信/支付宝重复导入，交由用户一键去重
    }

    static func evaluateExternalDedupCollision(
        dedupKey: String,
        existingUid: String,
        incomingUid: String
    ) -> DedupDecision {
        guard existingUid != incomingUid, !dedupKey.isEmpty else { return .none }
        if dedupKey.hasPrefix("recurring:") {
            // 周期账单确定性规则：保留 uid 较小者，软删较大者（双端 100% 得出同一结果）
            return existingUid < incomingUid
                ? .autoSoftDeleteUid(incomingUid)
                : .autoSoftDeleteUid(existingUid)
        }
        if dedupKey.hasPrefix("txid:") || dedupKey.hasPrefix("txh:") {
            return .reportDuplicateConflict
        }
        return .none
    }
}
