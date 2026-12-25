import Foundation
import SwiftData

// MARK: - 跨隔离域 Sendable DTO

struct SyncStateDTO: Equatable, Sendable {
    let spaceId: String
    let currentEpoch: Int
    let localDeviceId: String
    let localDeviceSeq: Int64
    let lastHlc: String
    let lastSyncAtMs: Int64
    let lastSnapshotAtMs: Int64
    let lastHeartbeatAtMs: Int64
    let isSyncEnabled: Bool
    let serverBaseUrl: String
    let remoteRootPath: String
    let username: String
    let pendingChangeCount: Int
    let unresolvedConflictCount: Int
    let localTransactionCount: Int
    let localBudgetCount: Int
    let localLoanCount: Int
}

struct SyncOutgoingBatchPlan: Sendable {
    struct EntryToken: Sendable {
        let changeKey: String
        let expectedRevision: Int64
    }

    let tokens: [EntryToken]
    let document: SyncBatchDocument
    let fileName: String
    let nextDeviceSeq: Int64
}

struct SyncApplyResult: Equatable, Sendable {
    let appliedCount: Int
    let ignoredCount: Int
    let newConflictsCount: Int
    let resolvedConflictsCount: Int
    let recomputedLoansCount: Int
}

struct SyncConflictItemDTO: Identifiable, Equatable, Sendable {
    let conflictId: String
    let entityType: SyncEntityType
    let entityId: String
    let kind: SyncConflictKind
    let localRecord: SyncEntityRecord?
    let remoteRecord: SyncEntityRecord?
    let localHlc: String
    let remoteHlc: String
    let remoteDeviceId: String
    let autoChosenSide: String
    let summaryText: String
    let createdAtMs: Int64

    var id: String { conflictId }
}

enum SyncConflictResolutionChoice: Sendable {
    case keepLocal
    case useRemote
    case deleteBoth
}

/// 同步元数据与本地数据库唯一事务桥（@MainActor）
/// - 屏蔽 `ModelContext` 与 `@Model` 对象的非 `Sendable` 特性，向外提供纯 `Sendable` DTO 供 `actor SyncEngine` 安全调用。
@MainActor
final class SyncRepository {
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    var onLocalSyncableChange: (() -> Void)?

    /// 可选同步开关（存本机 UserDefaults）
    private let defaults: UserDefaults

    private enum PrefKeys {
        static let autoSyncEnabled = "sync_pref_auto_sync_enabled"
        static let syncOptionalTemplatesAndRules = "sync_pref_optional_templates_rules"
        static let syncReceiptPhotosWifiOnly = "sync_pref_receipt_photos_wifi_only"
        static let allowInsecureLocalHTTP = "sync_pref_allow_insecure_local_http"
        static let autoWeeklyBackupEnabled = "sync_pref_auto_weekly_backup"
        static let lastAutoBackupAtMs = "sync_pref_last_auto_backup_ms"
        static let prefEntityHlcs = "sync_pref_entity_hlcs_json"
    }

    init(
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        defaults: UserDefaults = .standard
    ) {
        self.ledgerStore = ledgerStore
        self.preferences = preferences
        self.defaults = defaults
        attachPreferenceObserver()
    }

    var autoSyncEnabled: Bool {
        get { defaults.object(forKey: PrefKeys.autoSyncEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: PrefKeys.autoSyncEnabled) }
    }

    var syncOptionalTemplatesAndRules: Bool {
        get { defaults.object(forKey: PrefKeys.syncOptionalTemplatesAndRules) as? Bool ?? true }
        set { defaults.set(newValue, forKey: PrefKeys.syncOptionalTemplatesAndRules) }
    }

    var syncReceiptPhotosEnabled: Bool {
        get { defaults.bool(forKey: PrefKeys.syncReceiptPhotosWifiOnly) }
        set { defaults.set(newValue, forKey: PrefKeys.syncReceiptPhotosWifiOnly) }
    }

    var allowInsecureLocalHTTP: Bool {
        get { defaults.bool(forKey: PrefKeys.allowInsecureLocalHTTP) }
        set { defaults.set(newValue, forKey: PrefKeys.allowInsecureLocalHTTP) }
    }

    var autoWeeklyBackupEnabled: Bool {
        get { defaults.object(forKey: PrefKeys.autoWeeklyBackupEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: PrefKeys.autoWeeklyBackupEnabled) }
    }

    var lastAutoBackupAtMs: Int64 {
        get { (defaults.object(forKey: PrefKeys.lastAutoBackupAtMs) as? NSNumber)?.int64Value ?? 0 }
        set { defaults.set(NSNumber(value: newValue), forKey: PrefKeys.lastAutoBackupAtMs) }
    }

    private func loadPrefEntityHlcs() -> [String: String] {
        guard let data = defaults.data(forKey: PrefKeys.prefEntityHlcs),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func prefEntityHlc(type: SyncEntityType, entityId: String) -> String {
        let key = SyncPendingChangeRecord.makeKey(entityTypeRaw: type.rawValue, entityId: entityId)
        return loadPrefEntityHlcs()[key] ?? ""
    }

    private func savePrefEntityHlc(type: SyncEntityType, entityId: String, hlc: String) {
        guard !hlc.isEmpty else { return }
        var dict = loadPrefEntityHlcs()
        let key = SyncPendingChangeRecord.makeKey(entityTypeRaw: type.rawValue, entityId: entityId)
        dict[key] = hlc
        if let data = try? JSONEncoder().encode(dict) {
            defaults.set(data, forKey: PrefKeys.prefEntityHlcs)
        }
    }

    private func attachPreferenceObserver() {
        preferences.onSyncableChange = { [weak self] type, entityId, isDeleted in
            guard let self else { return }
            self.enqueuePreferenceChange(type: type, entityId: entityId, isDeleted: isDeleted)
        }
    }

    // MARK: - 状态读写

    func readState() -> SyncStateDTO {
        let state = ledgerStore.ensureSyncState()
        let pendingCount = ledgerStore.fetchPendingChanges().count
        let unresolvedCount = fetchUnresolvedConflictRecords().count
        return SyncStateDTO(
            spaceId: state?.spaceId ?? "",
            currentEpoch: state?.currentEpoch ?? 1,
            localDeviceId: state?.localDeviceId ?? SyncDeviceIdentity.generate(platform: "ios"),
            localDeviceSeq: state?.localDeviceSeq ?? 0,
            lastHlc: state?.lastHlc ?? "",
            lastSyncAtMs: state?.lastSyncAtMs ?? 0,
            lastSnapshotAtMs: state?.lastSnapshotAtMs ?? 0,
            lastHeartbeatAtMs: state?.lastHeartbeatAtMs ?? 0,
            isSyncEnabled: state?.isSyncEnabled ?? false,
            serverBaseUrl: state?.serverBaseUrl ?? WebDAVServerPreset.nutstore.defaultBaseUrl,
            remoteRootPath: state?.remoteRootPath ?? "LiteLedger",
            username: state?.username ?? "",
            pendingChangeCount: pendingCount,
            unresolvedConflictCount: unresolvedCount,
            localTransactionCount: ledgerStore.transactions.count,
            localBudgetCount: ledgerStore.budgets.count,
            localLoanCount: ledgerStore.loans.count
        )
    }

    func saveConnection(
        config: CloudStorageConfig,
        spaceId: String,
        epoch: Int,
        enableSync: Bool
    ) throws {
        guard let state = ledgerStore.ensureSyncState() else { return }
        let spaceChanged = !state.spaceId.isEmpty && state.spaceId != spaceId
        state.serverBaseUrl = config.baseUrl
        state.remoteRootPath = config.remoteRootPath
        state.username = config.username
        state.spaceId = spaceId
        state.currentEpoch = max(1, epoch)
        state.isSyncEnabled = enableSync
        allowInsecureLocalHTTP = config.allowInsecureLocalHTTP

        if spaceChanged {
            try clearRemoteCursorsAndOutbox()
            state.localDeviceSeq = 0
        }
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    func disconnectCloudSync() throws {
        guard let state = ledgerStore.ensureSyncState() else { return }
        state.isSyncEnabled = false
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    func markSyncSuccess(atMs: Int64) throws {
        guard let state = ledgerStore.ensureSyncState() else { return }
        state.lastSyncAtMs = atMs
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    func markSnapshotCreated(atMs: Int64) throws {
        guard let state = ledgerStore.ensureSyncState() else { return }
        state.lastSnapshotAtMs = atMs
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    func markHeartbeatSent(atMs: Int64) throws {
        guard let state = ledgerStore.ensureSyncState() else { return }
        state.lastHeartbeatAtMs = atMs
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    /// 首次连接前为历史无 HLC 记录回填基准时间与 HLC（不改写既有 uid 与关联键）
    func backfillMissingHlcIfNeeded() throws {
        guard let state = ledgerStore.ensureSyncState() else { return }
        let devId = state.localDeviceId
        var lastClock = HybridLogicalClock.parse(state.lastHlc)
        var modified = false

        let txs = (try? ledgerStore.modelContext.fetch(FetchDescriptor<TransactionRecord>())) ?? []
        for tx in txs where tx.syncHlc.isEmpty {
            let ms = SyncFileNaming.currentUtcMillis(tx.timestamp)
            let next = HybridLogicalClock.tick(nowMs: ms, last: lastClock, deviceId: devId)
            lastClock = next
            tx.syncCreatedAtMs = tx.syncCreatedAtMs == 0 ? ms : tx.syncCreatedAtMs
            tx.syncUpdatedAtMs = ms
            tx.syncHlc = next.formatted
            tx.syncRevision = max(1, tx.syncRevision)
            tx.syncUpdatedByDeviceId = devId
            modified = true
        }

        let budgets = (try? ledgerStore.modelContext.fetch(FetchDescriptor<BudgetRecord>())) ?? []
        for b in budgets where b.syncHlc.isEmpty {
            let nowMs = SyncFileNaming.currentUtcMillis()
            let next = HybridLogicalClock.tick(nowMs: nowMs, last: lastClock, deviceId: devId)
            lastClock = next
            b.syncCreatedAtMs = nowMs
            b.syncUpdatedAtMs = nowMs
            b.syncHlc = next.formatted
            b.syncRevision = max(1, b.syncRevision)
            b.syncUpdatedByDeviceId = devId
            modified = true
        }

        let loans = (try? ledgerStore.modelContext.fetch(FetchDescriptor<LoanRecord>())) ?? []
        for loan in loans where loan.syncHlc.isEmpty {
            let ms = SyncFileNaming.currentUtcMillis(loan.createdAt)
            let next = HybridLogicalClock.tick(nowMs: ms, last: lastClock, deviceId: devId)
            lastClock = next
            loan.syncCreatedAtMs = ms
            loan.syncUpdatedAtMs = ms
            loan.syncHlc = next.formatted
            loan.syncRevision = max(1, loan.syncRevision)
            loan.syncUpdatedByDeviceId = devId
            modified = true
        }

        let rules = (try? ledgerStore.modelContext.fetch(FetchDescriptor<RecurringRuleRecord>())) ?? []
        for rule in rules where rule.syncHlc.isEmpty {
            let nowMs = SyncFileNaming.currentUtcMillis()
            let next = HybridLogicalClock.tick(nowMs: nowMs, last: lastClock, deviceId: devId)
            lastClock = next
            rule.syncCreatedAtMs = nowMs
            rule.syncUpdatedAtMs = nowMs
            rule.syncHlc = next.formatted
            rule.syncRevision = max(1, rule.syncRevision)
            rule.syncUpdatedByDeviceId = devId
            modified = true
        }

        if modified, let lastClock {
            state.lastHlc = lastClock.formatted
            try ledgerStore.commitChanges(notifyLocalMutation: false)
        }
    }

    /// 将当前全部本地活跃记录入队 Outbox（用于首次连接“智能合并”场景）
    func enqueueAllLocalRecordsForUpload() throws {
        guard ledgerStore.supportsSyncMetadata else { return }
        try backfillMissingHlcIfNeeded()
        let nowMs = SyncFileNaming.currentUtcMillis()
        let records = buildAllLocalRecordsSnapshot(tombstoneRetentionDays: 90)
        for rec in records {
            guard let type = rec.entityType else { continue }
            let key = SyncPendingChangeRecord.makeKey(entityTypeRaw: type.rawValue, entityId: rec.entityId)
            let pred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
            if (try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first) == nil {
                let entry = SyncPendingChangeRecord(
                    entityTypeRaw: type.rawValue,
                    entityId: rec.entityId,
                    hlc: rec.hlc,
                    revision: rec.revision,
                    baseRevision: rec.baseRevision,
                    isTombstone: rec.isDeleted,
                    enqueuedAtMs: nowMs
                )
                ledgerStore.modelContext.insert(entry)
            }
        }
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    /// 清空本地全部业务数据与游标（用于首次连接“以云端覆盖本地”或整本恢复前；调用前务必先建本地安全备份）
    func wipeLocalDataForCloudOverwrite(newEpoch: Int) throws {
        try ledgerStore.performRemoteSyncMutation {
            try ledgerStore.modelContext.delete(model: TransactionRecord.self)
            try ledgerStore.modelContext.delete(model: BudgetRecord.self)
            try ledgerStore.modelContext.delete(model: LoanRecord.self)
            try ledgerStore.modelContext.delete(model: RecurringRuleRecord.self)
            if ledgerStore.supportsPendingRecurringTable {
                try ledgerStore.modelContext.delete(model: PendingRecurringRecord.self)
            }
            try clearRemoteCursorsAndOutbox()
            try ledgerStore.modelContext.delete(model: SyncConflictRecord.self)
            if let state = ledgerStore.ensureSyncState() {
                state.currentEpoch = max(1, newEpoch)
                state.localDeviceSeq = 0
            }
        }
    }

    /// 导出本机尚未上传到云端的活跃账单与预算（供他端切换 Epoch 时可选保留未同步新账）
    func exportUnsyncedLocalActiveRecords() -> [SyncEntityRecord] {
        let pending = ledgerStore.fetchPendingChanges()
        let devId = readState().localDeviceId
        var out: [SyncEntityRecord] = []
        for entry in pending where !entry.isTombstone {
            guard let type = SyncEntityType(rawValue: entry.entityTypeRaw),
                  let rec = loadLocalEntityRecord(type: type, entityId: entry.entityId, fallbackDev: devId),
                  !rec.isDeleted else { continue }
            out.append(rec)
        }
        return out
    }

    /// 将暂存的本机未同步记录重新合入新代际并入队 Outbox
    func reimportPreservedLocalRecords(_ records: [SyncEntityRecord]) throws {
        guard !records.isEmpty else { return }
        let state = ledgerStore.ensureSyncState()
        let devId = state?.localDeviceId ?? "ios_local"
        var lastClock = HybridLogicalClock.parse(state?.lastHlc ?? "")
        let nowMs = SyncFileNaming.currentUtcMillis()

        for rec in records {
            guard let type = rec.entityType else { continue }
            let nextClock = HybridLogicalClock.tick(nowMs: nowMs, last: lastClock, deviceId: devId)
            lastClock = nextClock
            let refreshed = SyncEntityRecord(
                entityType: type,
                entityId: rec.entityId,
                hlc: nextClock.formatted,
                revision: rec.revision + 1,
                baseRevision: 0,
                isDeleted: false,
                createdAtMs: rec.createdAtMs == 0 ? nowMs : rec.createdAtMs,
                updatedAtMs: nowMs,
                deletedAtMs: nil,
                updatedByDeviceId: devId,
                payload: rec.payload
            )
            applyWinningRecordWithoutCommit(refreshed)
            let key = SyncPendingChangeRecord.makeKey(entityTypeRaw: type.rawValue, entityId: rec.entityId)
            let pred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
            if (try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first) == nil {
                ledgerStore.modelContext.insert(
                    SyncPendingChangeRecord(
                        entityTypeRaw: type.rawValue,
                        entityId: rec.entityId,
                        hlc: refreshed.hlc,
                        revision: refreshed.revision,
                        baseRevision: 0,
                        isTombstone: false,
                        enqueuedAtMs: nowMs
                    )
                )
            }
        }
        if let state, let lastClock {
            state.lastHlc = lastClock.formatted
        }
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    // MARK: - 票据附件同步支撑

    struct LocalReceiptCandidate: Sendable {
        let transactionUid: String
        let localPath: String
        let existingSha256: String?
    }

    func fetchLocalReceiptCandidates(limit: Int = 10) -> [LocalReceiptCandidate] {
        let activeTxs = (try? ledgerStore.modelContext.fetch(
            FetchDescriptor<TransactionRecord>(
                predicate: #Predicate { !$0.isSoftDeleted },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
            )
        )) ?? []
        var result: [LocalReceiptCandidate] = []
        for tx in activeTxs {
            guard let path = tx.receiptLocalPath, !path.isEmpty else { continue }
            result.append(LocalReceiptCandidate(transactionUid: tx.uid, localPath: path, existingSha256: tx.receiptSha256))
            if result.count >= limit { break }
        }
        return result
    }

    func updateTransactionReceiptMetadata(uid: String, localPath: String?, sha256: String?) throws {
        try ledgerStore.performRemoteSyncMutation {
            guard let tx = ledgerStore.fetchTransaction(uid: uid) else { return }
            if let localPath { tx.receiptLocalPath = localPath }
            if let sha256 { tx.receiptSha256 = sha256 }
        }
    }

    // MARK: - 打包全量快照与增量 Outbox 批次

    func buildAllLocalRecordsSnapshot(tombstoneRetentionDays: Int = 90) -> [SyncEntityRecord] {
        let cutoffMs = SyncFileNaming.currentUtcMillis() - Int64(tombstoneRetentionDays) * 86_400_000
        let state = readState()
        let fallbackHlc = state.lastHlc.isEmpty
            ? HybridLogicalClock.tick(nowMs: SyncFileNaming.currentUtcMillis(), last: nil, deviceId: state.localDeviceId).formatted
            : state.lastHlc

        var all: [SyncEntityRecord] = []

        let txs = (try? ledgerStore.modelContext.fetch(FetchDescriptor<TransactionRecord>())) ?? []
        for tx in txs {
            if tx.isSoftDeleted, let del = tx.deletedAtMs, del < cutoffMs { continue }
            all.append(encodeTransactionRecord(tx, fallbackHlc: fallbackHlc, fallbackDev: state.localDeviceId))
        }

        let budgets = (try? ledgerStore.modelContext.fetch(FetchDescriptor<BudgetRecord>())) ?? []
        for b in budgets {
            if b.isSoftDeleted, let del = b.deletedAtMs, del < cutoffMs { continue }
            all.append(encodeBudgetRecord(b, fallbackHlc: fallbackHlc, fallbackDev: state.localDeviceId))
        }

        let loans = (try? ledgerStore.modelContext.fetch(FetchDescriptor<LoanRecord>())) ?? []
        for loan in loans {
            if loan.isSoftDeleted, let del = loan.deletedAtMs, del < cutoffMs { continue }
            all.append(encodeLoanRecord(loan, fallbackHlc: fallbackHlc, fallbackDev: state.localDeviceId))
        }

        let rules = (try? ledgerStore.modelContext.fetch(FetchDescriptor<RecurringRuleRecord>())) ?? []
        for rule in rules {
            if rule.isSoftDeleted, let del = rule.deletedAtMs, del < cutoffMs { continue }
            all.append(encodeRecurringRecord(rule, fallbackHlc: fallbackHlc, fallbackDev: state.localDeviceId))
        }

        // 同步 PreferencesStore 中的核心业务配置
        let nowMs = SyncFileNaming.currentUtcMillis()
        for cat in preferences.customCategories {
            all.append(
                SyncEntityRecord(
                    entityType: .customCategory,
                    entityId: cat.id,
                    hlc: fallbackHlc,
                    revision: 1,
                    baseRevision: 0,
                    isDeleted: false,
                    createdAtMs: nowMs,
                    updatedAtMs: nowMs,
                    updatedByDeviceId: state.localDeviceId,
                    payload: .customCategory(
                        SyncCustomCategoryPayload(
                            name: cat.name,
                            type: cat.type,
                            iconKey: cat.iconKey,
                            colorHex: cat.colorHex
                        )
                    )
                )
            )
        }

        for tag in preferences.billTags {
            all.append(
                SyncEntityRecord(
                    entityType: .billTag,
                    entityId: tag.id,
                    hlc: fallbackHlc,
                    revision: 1,
                    baseRevision: 0,
                    isDeleted: false,
                    createdAtMs: nowMs,
                    updatedAtMs: nowMs,
                    updatedByDeviceId: state.localDeviceId,
                    payload: .billTag(SyncBillTagPayload(name: tag.name, colorHex: tag.colorHex))
                )
            )
        }

        for (rawKey, unified) in preferences.merchantAliases {
            all.append(
                SyncEntityRecord(
                    entityType: .merchantAlias,
                    entityId: rawKey,
                    hlc: fallbackHlc,
                    revision: 1,
                    baseRevision: 0,
                    isDeleted: false,
                    createdAtMs: nowMs,
                    updatedAtMs: nowMs,
                    updatedByDeviceId: state.localDeviceId,
                    payload: .merchantAlias(SyncMerchantAliasPayload(rawKey: rawKey, unifiedName: unified))
                )
            )
        }

        all.append(
            SyncEntityRecord(
                entityType: .paymentCatalog,
                entityId: "default",
                hlc: fallbackHlc,
                revision: 1,
                baseRevision: 0,
                isDeleted: false,
                createdAtMs: nowMs,
                updatedAtMs: nowMs,
                updatedByDeviceId: state.localDeviceId,
                payload: .paymentCatalog(
                    SyncPaymentCatalogPayload(
                        paymentMethods: preferences.paymentMethods,
                        fundingSources: preferences.fundingSources
                    )
                )
            )
        )

        if syncOptionalTemplatesAndRules {
            for tpl in preferences.quickTemplates {
                all.append(
                    SyncEntityRecord(
                        entityType: .quickTemplate,
                        entityId: tpl.id,
                        hlc: fallbackHlc,
                        revision: 1,
                        baseRevision: 0,
                        isDeleted: false,
                        createdAtMs: nowMs,
                        updatedAtMs: nowMs,
                        updatedByDeviceId: state.localDeviceId,
                        payload: .quickTemplate(
                            SyncQuickTemplatePayload(
                                title: tpl.title,
                                defaultAmountCents: tpl.defaultAmountCents,
                                categoryId: tpl.categoryId,
                                defaultPaymentMethod: tpl.defaultPaymentMethod,
                                iconKey: tpl.iconKey,
                                colorHex: tpl.colorHex
                            )
                        )
                    )
                )
            }

            for rule in preferences.merchantCategoryRules {
                let entityId = "\(rule.transactionType.rawValue)::\(rule.normalizedMerchant)"
                all.append(
                    SyncEntityRecord(
                        entityType: .merchantCategoryRule,
                        entityId: entityId,
                        hlc: fallbackHlc,
                        revision: 1,
                        baseRevision: 0,
                        isDeleted: false,
                        createdAtMs: SyncFileNaming.currentUtcMillis(rule.updatedAt),
                        updatedAtMs: SyncFileNaming.currentUtcMillis(rule.updatedAt),
                        updatedByDeviceId: state.localDeviceId,
                        payload: .merchantCategoryRule(
                            SyncMerchantCategoryRulePayload(
                                id: rule.id,
                                normalizedMerchant: rule.normalizedMerchant,
                                displayMerchant: rule.displayMerchant,
                                transactionType: rule.transactionType.rawValue,
                                categoryId: rule.categoryId,
                                updatedAtMs: SyncFileNaming.currentUtcMillis(rule.updatedAt)
                            )
                        )
                    )
                )
            }

            if !preferences.expenseCategoryOrder.isEmpty {
                all.append(
                    SyncEntityRecord(
                        entityType: .categoryOrder,
                        entityId: TransactionType.expense.rawValue,
                        hlc: fallbackHlc,
                        revision: 1,
                        baseRevision: 0,
                        isDeleted: false,
                        createdAtMs: nowMs,
                        updatedAtMs: nowMs,
                        updatedByDeviceId: state.localDeviceId,
                        payload: .categoryOrder(SyncCategoryOrderPayload(categoryIds: preferences.expenseCategoryOrder))
                    )
                )
            }

            if !preferences.incomeCategoryOrder.isEmpty {
                all.append(
                    SyncEntityRecord(
                        entityType: .categoryOrder,
                        entityId: TransactionType.income.rawValue,
                        hlc: fallbackHlc,
                        revision: 1,
                        baseRevision: 0,
                        isDeleted: false,
                        createdAtMs: nowMs,
                        updatedAtMs: nowMs,
                        updatedByDeviceId: state.localDeviceId,
                        payload: .categoryOrder(SyncCategoryOrderPayload(categoryIds: preferences.incomeCategoryOrder))
                    )
                )
            }
        }

        return all
    }

    func prepareOutgoingBatch(maxRecords: Int = 200) -> SyncOutgoingBatchPlan? {
        guard ledgerStore.supportsSyncMetadata else { return nil }
        let pending = ledgerStore.fetchPendingChanges()
        guard !pending.isEmpty else { return nil }
        let state = readState()
        guard !state.spaceId.isEmpty else { return nil }

        let slice = Array(pending.prefix(maxRecords))
        var records: [SyncEntityRecord] = []
        var tokens: [SyncOutgoingBatchPlan.EntryToken] = []

        for entry in slice {
            tokens.append(.init(changeKey: entry.changeKey, expectedRevision: entry.revision))
            guard let entityType = SyncEntityType(rawValue: entry.entityTypeRaw) else { continue }
            if let built = materializePendingRecord(entry: entry, entityType: entityType, deviceId: state.localDeviceId) {
                records.append(built)
            }
        }

        guard !records.isEmpty else {
            // 清理已失效的空条目
            for entry in slice { ledgerStore.modelContext.delete(entry) }
            try? ledgerStore.commitChanges(notifyLocalMutation: false)
            return nil
        }

        let nowMs = SyncFileNaming.currentUtcMillis()
        let nextSeq = state.localDeviceSeq + 1
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let doc = SyncBatchDocument(
            protocolVersion: SyncProtocolVersion.current,
            minReaderProtocolVersion: 1,
            batchId: UUID().uuidString,
            spaceId: state.spaceId,
            epoch: state.currentEpoch,
            deviceId: state.localDeviceId,
            deviceSeq: nextSeq,
            createdAtMs: nowMs,
            appPlatform: "ios",
            appVersion: appVersion,
            records: records
        )
        let fileName = SyncFileNaming.opFileName(
            epoch: state.currentEpoch,
            hlcMs: nowMs,
            deviceId: state.localDeviceId,
            seq: nextSeq
        )
        return SyncOutgoingBatchPlan(
            tokens: tokens,
            document: doc,
            fileName: fileName,
            nextDeviceSeq: nextSeq
        )
    }

    /// 上传 2xx 成功后精确清理对应 Outbox（若上传途中本机又修改了同记录，则保留较新 revision 不误删）
    func markOutgoingBatchUploaded(_ plan: SyncOutgoingBatchPlan) throws {
        guard ledgerStore.supportsSyncMetadata else { return }
        if let state = ledgerStore.ensureSyncState() {
            state.localDeviceSeq = max(state.localDeviceSeq, plan.nextDeviceSeq)
        }
        for token in plan.tokens {
            let key = token.changeKey
            let pred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
            if let current = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first,
               current.revision <= token.expectedRevision {
                ledgerStore.modelContext.delete(current)
            }
        }
        recordProcessedRemoteFileWithoutCommit(
            fileName: plan.fileName,
            category: "op",
            epoch: plan.document.epoch,
            etag: ""
        )
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    // MARK: - 远端文件游标

    func processedRemoteFileNames(category: String) -> Set<String> {
        guard ledgerStore.supportsSyncMetadata else { return [] }
        let pred = #Predicate<SyncRemoteFileCursorRecord> { $0.categoryRaw == category }
        let list = (try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred))) ?? []
        return Set(list.map(\.fileName))
    }

    func recordProcessedRemoteFile(fileName: String, category: String, epoch: Int, etag: String) throws {
        guard ledgerStore.supportsSyncMetadata else { return }
        recordProcessedRemoteFileWithoutCommit(fileName: fileName, category: category, epoch: epoch, etag: etag)
        try ledgerStore.commitChanges(notifyLocalMutation: false)
    }

    private func recordProcessedRemoteFileWithoutCommit(fileName: String, category: String, epoch: Int, etag: String) {
        let pred = #Predicate<SyncRemoteFileCursorRecord> { $0.fileName == fileName }
        if let existing = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first {
            existing.etag = etag
            existing.processedAtMs = SyncFileNaming.currentUtcMillis()
        } else {
            let cursor = SyncRemoteFileCursorRecord(
                fileName: fileName,
                categoryRaw: category,
                epoch: epoch,
                etag: etag,
                processedAtMs: SyncFileNaming.currentUtcMillis()
            )
            ledgerStore.modelContext.insert(cursor)
        }
    }

    // MARK: - 事务化应用远端记录 + 借还重算 + 冲突持久化

    func applyRemoteRecords(
        _ remoteRecords: [SyncEntityRecord],
        sourceFileName: String?,
        sourceCategory: String,
        epoch: Int,
        etag: String = ""
    ) throws -> SyncApplyResult {
        var applied = 0
        var ignored = 0
        var newConflicts = 0
        var resolvedConflicts = 0
        var touchedLoans = false
        var insertedActiveTxUids: [String] = []
        var rebroadcastItems: [(SyncEntityType, String, Int64, String)] = []

        try ledgerStore.performRemoteSyncMutation {
            let state = ledgerStore.ensureSyncState()
            let devId = state?.localDeviceId ?? "ios_local"
            var lastClock = HybridLogicalClock.parse(state?.lastHlc ?? "")
            let nowMs = SyncFileNaming.currentUtcMillis()

            for remote in remoteRecords {
                // 推进 HLC 吸收远端时钟
                if let remoteClock = HybridLogicalClock.parse(remote.hlc) {
                    lastClock = HybridLogicalClock.receive(
                        nowMs: nowMs,
                        last: lastClock,
                        remote: remoteClock,
                        deviceId: devId
                    )
                }

                // 恶意或异常远端输入校验
                guard validateRemoteRecord(remote) else {
                    ignored += 1
                    continue
                }

                // 远端若携带冲突解决清单，自动关闭本地对应冲突
                if !remote.resolvedConflictIds.isEmpty {
                    resolvedConflicts += markConflictsResolvedWithoutCommit(ids: remote.resolvedConflictIds)
                }

                guard let entityType = remote.entityType else {
                    ignored += 1
                    continue
                }

                let localRecord = loadLocalEntityRecord(type: entityType, entityId: remote.entityId, fallbackDev: devId)
                let pendingKey = SyncPendingChangeRecord.makeKey(entityTypeRaw: entityType.rawValue, entityId: remote.entityId)
                let hasPending = hasPendingChange(key: pendingKey)

                let outcome = ConflictResolver.resolve(
                    local: localRecord,
                    remote: remote,
                    hasLocalPendingOutbox: hasPending
                )

                if let conflict = outcome.conflictDraft {
                    upsertConflictRecordWithoutCommit(conflict)
                    newConflicts += 1
                }

                switch outcome.action {
                case .ignoreRemote:
                    ignored += 1
                case .applyRecord(let winning):
                    let wasNewActiveTx = (entityType == .transaction && localRecord == nil && !winning.isDeleted)
                    applyWinningRecordWithoutCommit(winning)
                    applied += 1
                    if wasNewActiveTx {
                        insertedActiveTxUids.append(winning.entityId)
                    }
                    if entityType == .loan {
                        touchedLoans = true
                    } else if entityType == .transaction,
                              case .transaction(let p) = winning.payload,
                              p.loanUid != nil {
                        touchedLoans = true
                    }
                    // 仅当远端严格更新并覆盖了本地且无需回推时，才移除本地更旧的 Outbox 条目
                    if !outcome.needsRebroadcast, hasPending, outcome.conflictDraft == nil,
                       winning.updatedByDeviceId != devId {
                        deletePendingChangeIfOlder(key: pendingKey, thanHlc: winning.hlc)
                    } else if outcome.needsRebroadcast {
                        rebroadcastItems.append((entityType, winning.entityId, winning.revision, winning.hlc))
                    }
                }
            }

            // 跨设备重复导入与周期账单去重检查
            if !insertedActiveTxUids.isEmpty {
                newConflicts += checkDedupCollisionsWithoutCommit(newUids: insertedActiveTxUids, localDeviceId: devId, lastClock: &lastClock)
            }

            // 借还衍生字段确定性重算
            var recomputedLoans = 0
            if touchedLoans {
                let res = recomputeAllActiveLoansWithoutCommit(localDeviceId: devId)
                recomputedLoans = res.recomputed
                newConflicts += res.overRepaidConflicts
            }

            if let state, let lastClock {
                state.lastHlc = lastClock.formatted
            }

            if let sourceFileName {
                recordProcessedRemoteFileWithoutCommit(
                    fileName: sourceFileName,
                    category: sourceCategory,
                    epoch: epoch,
                    etag: etag
                )
            }

            // 若有字段级自动合并产物需要回推，写入 Outbox（不触发本次同步内循环）
            for item in rebroadcastItems {
                let entry = SyncPendingChangeRecord(
                    entityTypeRaw: item.0.rawValue,
                    entityId: item.1,
                    hlc: item.3,
                    revision: item.2,
                    baseRevision: max(0, item.2 - 1),
                    isTombstone: false,
                    enqueuedAtMs: nowMs
                )
                let key = entry.changeKey
                let pred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
                if let existing = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first {
                    existing.hlc = entry.hlc
                    existing.revision = entry.revision
                } else {
                    ledgerStore.modelContext.insert(entry)
                }
            }

            _ = recomputedLoans
        }

        return SyncApplyResult(
            appliedCount: applied,
            ignoredCount: ignored,
            newConflictsCount: newConflicts,
            resolvedConflictsCount: resolvedConflicts,
            recomputedLoansCount: touchedLoans ? ledgerStore.loans.count : 0
        )
    }

    // MARK: - 冲突查询与用户确认解决

    func fetchUnresolvedConflicts() -> [SyncConflictItemDTO] {
        let records = fetchUnresolvedConflictRecords()
        let decoder = JSONDecoder()
        return records.compactMap { rec in
            guard let type = SyncEntityType(rawValue: rec.entityTypeRaw),
                  let kind = SyncConflictKind(rawValue: rec.conflictKindRaw) else { return nil }
            let local = rec.localPayloadJson.data(using: .utf8).flatMap { try? decoder.decode(SyncEntityRecord.self, from: $0) }
            let remote = rec.remotePayloadJson.data(using: .utf8).flatMap { try? decoder.decode(SyncEntityRecord.self, from: $0) }
            return SyncConflictItemDTO(
                conflictId: rec.conflictId,
                entityType: type,
                entityId: rec.entityId,
                kind: kind,
                localRecord: local,
                remoteRecord: remote,
                localHlc: rec.localHlc,
                remoteHlc: rec.remoteHlc,
                remoteDeviceId: rec.remoteDeviceId,
                autoChosenSide: rec.autoChosenSide,
                summaryText: rec.summaryText,
                createdAtMs: rec.createdAtMs
            )
        }
    }

    func resolveConflict(conflictId: String, choice: SyncConflictResolutionChoice) throws {
        guard ledgerStore.supportsSyncMetadata else { return }
        let pred = #Predicate<SyncConflictRecord> { $0.conflictId == conflictId }
        guard let conflictRec = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first else { return }
        guard let entityType = SyncEntityType(rawValue: conflictRec.entityTypeRaw) else { return }

        let decoder = JSONDecoder()
        let localSnap = conflictRec.localPayloadJson.data(using: .utf8).flatMap { try? decoder.decode(SyncEntityRecord.self, from: $0) }
        let remoteSnap = conflictRec.remotePayloadJson.data(using: .utf8).flatMap { try? decoder.decode(SyncEntityRecord.self, from: $0) }

        let nowMs = SyncFileNaming.currentUtcMillis()
        let state = ledgerStore.ensureSyncState()
        let devId = state?.localDeviceId ?? "ios_local"
        let nextClock = HybridLogicalClock.tick(
            nowMs: nowMs,
            last: HybridLogicalClock.parse(state?.lastHlc ?? ""),
            deviceId: devId
        )
        state?.lastHlc = nextClock.formatted

        let chosenTemplate: SyncEntityRecord?
        let finalDeleted: Bool
        switch choice {
        case .keepLocal:
            chosenTemplate = localSnap
            finalDeleted = localSnap?.isDeleted ?? false
        case .useRemote:
            chosenTemplate = remoteSnap
            finalDeleted = remoteSnap?.isDeleted ?? false
        case .deleteBoth:
            chosenTemplate = localSnap ?? remoteSnap
            finalDeleted = true
        }

        if let tpl = chosenTemplate {
            let nextRev = max(localSnap?.revision ?? 0, remoteSnap?.revision ?? 0) + 1
            let resolvedRecord = SyncEntityRecord(
                entityType: entityType,
                entityId: conflictRec.entityId,
                hlc: nextClock.formatted,
                revision: nextRev,
                baseRevision: nextRev - 1,
                isDeleted: finalDeleted,
                createdAtMs: tpl.createdAtMs == 0 ? nowMs : tpl.createdAtMs,
                updatedAtMs: nowMs,
                deletedAtMs: finalDeleted ? nowMs : nil,
                updatedByDeviceId: devId,
                resolvedConflictIds: [conflictId],
                payload: tpl.payload
            )
            applyWinningRecordWithoutCommit(resolvedRecord)

            // 将带 resolvedConflictIds 的最终决策入队 Outbox，广播给全端收敛
            let key = SyncPendingChangeRecord.makeKey(entityTypeRaw: entityType.rawValue, entityId: conflictRec.entityId)
            let outPred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
            if let existing = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: outPred)).first {
                existing.hlc = nextClock.formatted
                existing.revision = nextRev
                existing.isTombstone = finalDeleted
                existing.enqueuedAtMs = nowMs
                existing.resolvedConflictIds = Array(Set(existing.resolvedConflictIds + [conflictId]))
            } else {
                let entry = SyncPendingChangeRecord(
                    entityTypeRaw: entityType.rawValue,
                    entityId: conflictRec.entityId,
                    hlc: nextClock.formatted,
                    revision: nextRev,
                    baseRevision: nextRev - 1,
                    isTombstone: finalDeleted,
                    enqueuedAtMs: nowMs,
                    resolvedConflictIds: [conflictId]
                )
                ledgerStore.modelContext.insert(entry)
            }
        }

        // 若为借还相关冲突，顺带重算余额
        if entityType == .loan || entityType == .transaction {
            _ = recomputeAllActiveLoansWithoutCommit(localDeviceId: devId)
        }

        conflictRec.isResolved = true
        conflictRec.resolvedAtMs = nowMs
        try ledgerStore.commitChanges(notifyLocalMutation: true)
    }

    // MARK: - 本地安全备份（覆盖/整本恢复前兜底）

    @discardableResult
    func createLocalSafetyBackup(reason: String) -> URL? {
        do {
            let json = try BackupManager.buildBackupJson(
                transactions: ledgerStore.transactions,
                loans: ledgerStore.loans,
                budgets: ledgerStore.budgets,
                recurringRules: ledgerStore.recurringRules,
                customCategories: preferences.customCategories,
                paymentMethods: preferences.paymentMethods,
                quickTemplates: preferences.quickTemplates,
                fundingSources: preferences.fundingSources,
                merchantAliases: preferences.merchantAliases
            )
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = docs.appendingPathComponent("SafetyBackups", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = "safety_\(reason)_\(SyncFileNaming.currentUtcMillis()).json"
            let url = dir.appendingPathComponent(name)
            try Data(json.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - 内部辅助方法

    private func enqueuePreferenceChange(type: SyncEntityType, entityId: String, isDeleted: Bool) {
        guard ledgerStore.supportsSyncMetadata, !ledgerStore.isApplyingRemoteSync else { return }
        if (type == .quickTemplate || type == .merchantCategoryRule || type == .categoryOrder),
           !syncOptionalTemplatesAndRules {
            return
        }
        guard let state = ledgerStore.ensureSyncState() else { return }
        let nowMs = SyncFileNaming.currentUtcMillis()
        let nextClock = HybridLogicalClock.tick(
            nowMs: nowMs,
            last: HybridLogicalClock.parse(state.lastHlc),
            deviceId: state.localDeviceId
        )
        state.lastHlc = nextClock.formatted

        let idsToEnqueue: [String]
        if entityId == "batch" {
            switch type {
            case .customCategory: idsToEnqueue = preferences.customCategories.map(\.id)
            case .billTag: idsToEnqueue = preferences.billTags.map(\.id)
            case .merchantAlias: idsToEnqueue = Array(preferences.merchantAliases.keys)
            case .quickTemplate: idsToEnqueue = preferences.quickTemplates.map(\.id)
            case .merchantCategoryRule:
                idsToEnqueue = preferences.merchantCategoryRules.map { "\($0.transactionType.rawValue)::\($0.normalizedMerchant)" }
            default: idsToEnqueue = [entityId]
            }
        } else {
            idsToEnqueue = [entityId]
        }

        for id in idsToEnqueue where !id.isEmpty {
            savePrefEntityHlc(type: type, entityId: id, hlc: nextClock.formatted)
            let key = SyncPendingChangeRecord.makeKey(entityTypeRaw: type.rawValue, entityId: id)
            let pred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
            if let existing = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first {
                existing.hlc = nextClock.formatted
                existing.revision += 1
                existing.isTombstone = isDeleted
                existing.enqueuedAtMs = nowMs
            } else {
                let entry = SyncPendingChangeRecord(
                    entityTypeRaw: type.rawValue,
                    entityId: id,
                    hlc: nextClock.formatted,
                    revision: 1,
                    baseRevision: 0,
                    isTombstone: isDeleted,
                    enqueuedAtMs: nowMs
                )
                ledgerStore.modelContext.insert(entry)
            }
        }

        try? ledgerStore.commitChanges(notifyLocalMutation: true)
        onLocalSyncableChange?()
    }

    private func clearRemoteCursorsAndOutbox() throws {
        guard ledgerStore.supportsSyncMetadata else { return }
        try ledgerStore.modelContext.delete(model: SyncPendingChangeRecord.self)
        try ledgerStore.modelContext.delete(model: SyncRemoteFileCursorRecord.self)
    }

    private func fetchUnresolvedConflictRecords() -> [SyncConflictRecord] {
        guard ledgerStore.supportsSyncMetadata else { return [] }
        let desc = FetchDescriptor<SyncConflictRecord>(
            predicate: #Predicate<SyncConflictRecord> { !$0.isResolved },
            sortBy: [SortDescriptor(\.createdAtMs, order: .reverse)]
        )
        return (try? ledgerStore.modelContext.fetch(desc)) ?? []
    }

    private func hasPendingChange(key: String) -> Bool {
        guard ledgerStore.supportsSyncMetadata else { return false }
        let pred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
        return (try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first) != nil
    }

    private func deletePendingChangeIfOlder(key: String, thanHlc remoteHlc: String) {
        let pred = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
        if let entry = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first,
           HybridLogicalClock.compareRaw(entry.hlc, remoteHlc) == .orderedAscending {
            ledgerStore.modelContext.delete(entry)
        }
    }

    private func validateRemoteRecord(_ rec: SyncEntityRecord) -> Bool {
        guard !rec.entityId.isEmpty, !rec.hlc.isEmpty else { return false }
        if rec.isDeleted { return true }
        switch rec.payload {
        case .transaction(let p):
            if p.amountCents <= 0 { return false }
            if p.parentTransactionUid == rec.entityId { return false }
            return true
        case .loan(let p):
            return p.principalCents > 0
        case .budget(let p):
            return !p.monthKey.isEmpty && p.monthlyLimitCents >= 0
        case .recurringRule(let p):
            return p.amountCents > 0
        default:
            return true
        }
    }

    private func materializePendingRecord(
        entry: SyncPendingChangeRecord,
        entityType: SyncEntityType,
        deviceId: String
    ) -> SyncEntityRecord? {
        if let local = loadLocalEntityRecord(type: entityType, entityId: entry.entityId, fallbackDev: deviceId) {
            return SyncEntityRecord(
                entityType: entityType,
                entityId: local.entityId,
                hlc: entry.hlc.isEmpty ? local.hlc : entry.hlc,
                revision: max(local.revision, entry.revision),
                baseRevision: entry.baseRevision,
                isDeleted: entry.isTombstone || local.isDeleted,
                createdAtMs: local.createdAtMs,
                updatedAtMs: max(local.updatedAtMs, entry.enqueuedAtMs),
                deletedAtMs: (entry.isTombstone || local.isDeleted) ? (local.deletedAtMs ?? entry.enqueuedAtMs) : nil,
                updatedByDeviceId: local.updatedByDeviceId.isEmpty ? deviceId : local.updatedByDeviceId,
                resolvedConflictIds: entry.resolvedConflictIds,
                payload: local.payload
            )
        }
        // 配置类实体被删除后本机已无记录，发送 Tombstone
        if entry.isTombstone {
            return SyncEntityRecord(
                entityType: entityType,
                entityId: entry.entityId,
                hlc: entry.hlc,
                revision: entry.revision,
                baseRevision: entry.baseRevision,
                isDeleted: true,
                createdAtMs: entry.enqueuedAtMs,
                updatedAtMs: entry.enqueuedAtMs,
                deletedAtMs: entry.enqueuedAtMs,
                updatedByDeviceId: deviceId,
                resolvedConflictIds: entry.resolvedConflictIds,
                payload: .deletedEmpty
            )
        }
        return nil
    }

    private func loadLocalEntityRecord(type: SyncEntityType, entityId: String, fallbackDev: String) -> SyncEntityRecord? {
        let nowMs = SyncFileNaming.currentUtcMillis()
        let fallbackHlc = ""

        switch type {
        case .transaction:
            guard let rec = ledgerStore.fetchTransaction(uid: entityId, includeDeleted: true) else { return nil }
            return encodeTransactionRecord(rec, fallbackHlc: fallbackHlc, fallbackDev: fallbackDev)
        case .budget:
            guard let rec = ledgerStore.fetchBudget(compositeKey: entityId, includeDeleted: true) else { return nil }
            return encodeBudgetRecord(rec, fallbackHlc: fallbackHlc, fallbackDev: fallbackDev)
        case .loan:
            guard let rec = ledgerStore.fetchLoan(uid: entityId, includeDeleted: true) else { return nil }
            return encodeLoanRecord(rec, fallbackHlc: fallbackHlc, fallbackDev: fallbackDev)
        case .recurringRule:
            guard let rec = ledgerStore.fetchRecurringRule(uid: entityId, includeDeleted: true) else { return nil }
            return encodeRecurringRecord(rec, fallbackHlc: fallbackHlc, fallbackDev: fallbackDev)
        case .customCategory:
            guard let cat = preferences.customCategories.first(where: { $0.id == entityId }) else { return nil }
            let hlc = prefEntityHlc(type: .customCategory, entityId: entityId)
            return SyncEntityRecord(
                entityType: .customCategory, entityId: cat.id, hlc: hlc, revision: hlc.isEmpty ? 0 : 1, baseRevision: 0,
                isDeleted: false, createdAtMs: nowMs, updatedAtMs: nowMs, updatedByDeviceId: hlc.isEmpty ? "" : fallbackDev,
                payload: .customCategory(.init(name: cat.name, type: cat.type, iconKey: cat.iconKey, colorHex: cat.colorHex))
            )
        case .billTag:
            guard let tag = preferences.billTags.first(where: { $0.id == entityId }) else { return nil }
            let hlc = prefEntityHlc(type: .billTag, entityId: entityId)
            return SyncEntityRecord(
                entityType: .billTag, entityId: tag.id, hlc: hlc, revision: hlc.isEmpty ? 0 : 1, baseRevision: 0,
                isDeleted: false, createdAtMs: nowMs, updatedAtMs: nowMs, updatedByDeviceId: hlc.isEmpty ? "" : fallbackDev,
                payload: .billTag(.init(name: tag.name, colorHex: tag.colorHex))
            )
        case .merchantAlias:
            guard let unified = preferences.merchantAliases[entityId] else { return nil }
            let hlc = prefEntityHlc(type: .merchantAlias, entityId: entityId)
            return SyncEntityRecord(
                entityType: .merchantAlias, entityId: entityId, hlc: hlc, revision: hlc.isEmpty ? 0 : 1, baseRevision: 0,
                isDeleted: false, createdAtMs: nowMs, updatedAtMs: nowMs, updatedByDeviceId: hlc.isEmpty ? "" : fallbackDev,
                payload: .merchantAlias(.init(rawKey: entityId, unifiedName: unified))
            )
        case .paymentCatalog:
            let hlc = prefEntityHlc(type: .paymentCatalog, entityId: "default")
            return SyncEntityRecord(
                entityType: .paymentCatalog, entityId: "default", hlc: hlc, revision: hlc.isEmpty ? 0 : 1, baseRevision: 0,
                isDeleted: false, createdAtMs: nowMs, updatedAtMs: nowMs, updatedByDeviceId: hlc.isEmpty ? "" : fallbackDev,
                payload: .paymentCatalog(.init(paymentMethods: preferences.paymentMethods, fundingSources: preferences.fundingSources))
            )
        case .quickTemplate:
            guard let tpl = preferences.quickTemplates.first(where: { $0.id == entityId }) else { return nil }
            let hlc = prefEntityHlc(type: .quickTemplate, entityId: entityId)
            return SyncEntityRecord(
                entityType: .quickTemplate, entityId: tpl.id, hlc: hlc, revision: hlc.isEmpty ? 0 : 1, baseRevision: 0,
                isDeleted: false, createdAtMs: nowMs, updatedAtMs: nowMs, updatedByDeviceId: hlc.isEmpty ? "" : fallbackDev,
                payload: .quickTemplate(.init(
                    title: tpl.title, defaultAmountCents: tpl.defaultAmountCents, categoryId: tpl.categoryId,
                    defaultPaymentMethod: tpl.defaultPaymentMethod, iconKey: tpl.iconKey, colorHex: tpl.colorHex
                ))
            )
        case .merchantCategoryRule:
            guard let rule = preferences.merchantCategoryRules.first(where: {
                "\($0.transactionType.rawValue)::\($0.normalizedMerchant)" == entityId
            }) else { return nil }
            let ms = SyncFileNaming.currentUtcMillis(rule.updatedAt)
            let hlc = prefEntityHlc(type: .merchantCategoryRule, entityId: entityId)
            return SyncEntityRecord(
                entityType: .merchantCategoryRule, entityId: entityId, hlc: hlc, revision: hlc.isEmpty ? 0 : 1, baseRevision: 0,
                isDeleted: false, createdAtMs: ms, updatedAtMs: ms, updatedByDeviceId: hlc.isEmpty ? "" : fallbackDev,
                payload: .merchantCategoryRule(.init(
                    id: rule.id, normalizedMerchant: rule.normalizedMerchant, displayMerchant: rule.displayMerchant,
                    transactionType: rule.transactionType.rawValue, categoryId: rule.categoryId, updatedAtMs: ms
                ))
            )
        case .categoryOrder:
            let ids = entityId == TransactionType.income.rawValue ? preferences.incomeCategoryOrder : preferences.expenseCategoryOrder
            guard !ids.isEmpty else { return nil }
            let hlc = prefEntityHlc(type: .categoryOrder, entityId: entityId)
            return SyncEntityRecord(
                entityType: .categoryOrder, entityId: entityId, hlc: hlc, revision: hlc.isEmpty ? 0 : 1, baseRevision: 0,
                isDeleted: false, createdAtMs: nowMs, updatedAtMs: nowMs, updatedByDeviceId: hlc.isEmpty ? "" : fallbackDev,
                payload: .categoryOrder(.init(categoryIds: ids))
            )
        }
    }

    private func applyWinningRecordWithoutCommit(_ rec: SyncEntityRecord) {
        guard let type = rec.entityType else { return }
        switch type {
        case .transaction:
            applyTransactionWithoutCommit(rec)
        case .budget:
            applyBudgetWithoutCommit(rec)
        case .loan:
            applyLoanWithoutCommit(rec)
        case .recurringRule:
            applyRecurringWithoutCommit(rec)
        case .customCategory:
            savePrefEntityHlc(type: .customCategory, entityId: rec.entityId, hlc: rec.hlc)
            if rec.isDeleted {
                preferences.customCategories = preferences.customCategories.filter { $0.id != rec.entityId }
            } else if case .customCategory(let p) = rec.payload {
                let def = CustomCategoryDef(id: rec.entityId, name: p.name, type: p.type, iconKey: p.iconKey, colorHex: p.colorHex)
                var list = preferences.customCategories.filter { $0.id != def.id }
                list.append(def)
                preferences.customCategories = list
            }
        case .billTag:
            savePrefEntityHlc(type: .billTag, entityId: rec.entityId, hlc: rec.hlc)
            if rec.isDeleted {
                preferences.billTags = preferences.billTags.filter { $0.id != rec.entityId }
            } else if case .billTag(let p) = rec.payload {
                let tag = BillTagDef(id: rec.entityId, name: p.name, colorHex: p.colorHex)
                var list = preferences.billTags.filter { $0.id != tag.id }
                list.append(tag)
                preferences.billTags = list
            }
        case .merchantAlias:
            savePrefEntityHlc(type: .merchantAlias, entityId: rec.entityId, hlc: rec.hlc)
            if rec.isDeleted {
                preferences.merchantAliases.removeValue(forKey: rec.entityId)
            } else if case .merchantAlias(let p) = rec.payload {
                preferences.merchantAliases[p.rawKey] = p.unifiedName
            }
        case .paymentCatalog:
            savePrefEntityHlc(type: .paymentCatalog, entityId: "default", hlc: rec.hlc)
            if case .paymentCatalog(let p) = rec.payload {
                if !p.paymentMethods.isEmpty { preferences.paymentMethods = p.paymentMethods }
                preferences.fundingSources = p.fundingSources
            }
        case .quickTemplate:
            guard syncOptionalTemplatesAndRules else { return }
            savePrefEntityHlc(type: .quickTemplate, entityId: rec.entityId, hlc: rec.hlc)
            if rec.isDeleted {
                preferences.quickTemplates = preferences.quickTemplates.filter { $0.id != rec.entityId }
            } else if case .quickTemplate(let p) = rec.payload {
                let tpl = QuickTemplateDef(
                    id: rec.entityId, title: p.title, defaultAmountCents: p.defaultAmountCents,
                    categoryId: p.categoryId, defaultPaymentMethod: p.defaultPaymentMethod,
                    iconKey: p.iconKey, colorHex: p.colorHex
                )
                var list = preferences.quickTemplates.filter { $0.id != tpl.id }
                list.append(tpl)
                preferences.quickTemplates = list
            }
        case .merchantCategoryRule:
            guard syncOptionalTemplatesAndRules else { return }
            savePrefEntityHlc(type: .merchantCategoryRule, entityId: rec.entityId, hlc: rec.hlc)
            if rec.isDeleted {
                preferences.merchantCategoryRules = preferences.merchantCategoryRules.filter {
                    "\($0.transactionType.rawValue)::\($0.normalizedMerchant)" != rec.entityId
                }
            } else if case .merchantCategoryRule(let p) = rec.payload {
                let txType = TransactionType(rawValue: p.transactionType) ?? .expense
                let rule = MerchantCategoryRule(
                    id: p.id, normalizedMerchant: p.normalizedMerchant, displayMerchant: p.displayMerchant,
                    transactionType: txType, categoryId: p.categoryId,
                    updatedAt: Date(timeIntervalSince1970: Double(p.updatedAtMs) / 1000.0)
                )
                var list = preferences.merchantCategoryRules.filter {
                    "\($0.transactionType.rawValue)::\($0.normalizedMerchant)" != rec.entityId
                }
                list.insert(rule, at: 0)
                preferences.merchantCategoryRules = list
            }
        case .categoryOrder:
            guard syncOptionalTemplatesAndRules else { return }
            savePrefEntityHlc(type: .categoryOrder, entityId: rec.entityId, hlc: rec.hlc)
            if case .categoryOrder(let p) = rec.payload {
                if rec.entityId == TransactionType.income.rawValue {
                    preferences.incomeCategoryOrder = p.categoryIds
                } else {
                    preferences.expenseCategoryOrder = p.categoryIds
                }
            }
        }
    }

    private func applyTransactionWithoutCommit(_ rec: SyncEntityRecord) {
        let existing = ledgerStore.fetchTransaction(uid: rec.entityId, includeDeleted: true)
        if case .transaction(let p) = rec.payload {
            let txType = TransactionType(rawValue: p.type) ?? .expense
            let direction = CashFlowDirection(rawValue: p.cashFlowDirection) ?? txType.cashFlowDirection
            let source = TransactionSource(rawValue: p.source) ?? .manual
            let ts = Date(timeIntervalSince1970: Double(p.timestampMs) / 1000.0)

            let target: TransactionRecord
            if let existing {
                target = existing
            } else {
                target = TransactionRecord(uid: rec.entityId, type: txType, amountCents: p.amountCents, categoryId: p.categoryId)
                ledgerStore.modelContext.insert(target)
            }
            target.type = txType
            target.cashFlowDirection = direction
            target.amountCents = p.amountCents
            target.categoryId = p.categoryId
            target.paymentMethod = p.paymentMethod
            target.fundingSource = p.fundingSource
            target.transactionContent = p.transactionContent
            target.merchant = p.merchant
            target.merchantNote = p.merchantNote
            target.counterparty = p.counterparty
            target.loanUid = p.loanUid
            target.parentTransactionUid = p.parentTransactionUid
            target.timestamp = ts
            target.source = source
            target.externalDedupKey = p.externalDedupKey
            target.tags = p.tags
            target.receiptSha256 = p.attachmentSha256
            target.syncCreatedAtMs = rec.createdAtMs
            target.syncUpdatedAtMs = rec.updatedAtMs
            target.syncHlc = rec.hlc
            target.syncRevision = rec.revision
            target.syncUpdatedByDeviceId = rec.updatedByDeviceId
            target.isSoftDeleted = rec.isDeleted
            target.deletedAtMs = rec.isDeleted ? (rec.deletedAtMs ?? rec.updatedAtMs) : nil
            if !rec.isDeleted {
                target.isPurgedFromTrash = false
            }
        } else if rec.isDeleted, let existing {
            existing.syncUpdatedAtMs = rec.updatedAtMs
            existing.syncHlc = rec.hlc
            existing.syncRevision = rec.revision
            existing.syncUpdatedByDeviceId = rec.updatedByDeviceId
            existing.isSoftDeleted = true
            existing.deletedAtMs = rec.deletedAtMs ?? rec.updatedAtMs
        }
    }

    private func applyBudgetWithoutCommit(_ rec: SyncEntityRecord) {
        let existing = ledgerStore.fetchBudget(compositeKey: rec.entityId, includeDeleted: true)
        if case .budget(let p) = rec.payload {
            let target: BudgetRecord
            if let existing {
                target = existing
            } else {
                target = BudgetRecord(monthKey: p.monthKey, categoryId: p.categoryId, monthlyLimitCents: p.monthlyLimitCents)
                ledgerStore.modelContext.insert(target)
            }
            target.monthlyLimitCents = p.monthlyLimitCents
            target.syncCreatedAtMs = rec.createdAtMs
            target.syncUpdatedAtMs = rec.updatedAtMs
            target.syncHlc = rec.hlc
            target.syncRevision = rec.revision
            target.syncUpdatedByDeviceId = rec.updatedByDeviceId
            target.isSoftDeleted = rec.isDeleted || p.monthlyLimitCents <= 0
            target.deletedAtMs = target.isSoftDeleted ? (rec.deletedAtMs ?? rec.updatedAtMs) : nil
        } else if rec.isDeleted, let existing {
            existing.monthlyLimitCents = 0
            existing.syncUpdatedAtMs = rec.updatedAtMs
            existing.syncHlc = rec.hlc
            existing.syncRevision = rec.revision
            existing.syncUpdatedByDeviceId = rec.updatedByDeviceId
            existing.isSoftDeleted = true
            existing.deletedAtMs = rec.deletedAtMs ?? rec.updatedAtMs
        }
    }

    private func applyLoanWithoutCommit(_ rec: SyncEntityRecord) {
        let existing = ledgerStore.fetchLoan(uid: rec.entityId, includeDeleted: true)
        if case .loan(let p) = rec.payload {
            let dir = LoanDirection(rawValue: p.direction) ?? .lend
            let target: LoanRecord
            if let existing {
                target = existing
            } else {
                target = LoanRecord(uid: rec.entityId, direction: dir, counterparty: p.counterparty, principalCents: p.principalCents)
                ledgerStore.modelContext.insert(target)
            }
            target.direction = dir
            target.counterparty = p.counterparty
            target.principalCents = p.principalCents
            target.createdAt = Date(timeIntervalSince1970: Double(p.createdAtMs) / 1000.0)
            target.dueAt = p.dueAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
            target.note = p.note
            target.paymentMethod = p.paymentMethod
            target.linkedExpenseUid = p.linkedExpenseUid
            if let rem = p.remainingCents { target.remainingCents = rem }
            if let stRaw = p.status, let st = LoanStatus(rawValue: stRaw) { target.status = st }
            target.syncCreatedAtMs = rec.createdAtMs
            target.syncUpdatedAtMs = rec.updatedAtMs
            target.syncHlc = rec.hlc
            target.syncRevision = rec.revision
            target.syncUpdatedByDeviceId = rec.updatedByDeviceId
            target.isSoftDeleted = rec.isDeleted
            target.deletedAtMs = rec.isDeleted ? (rec.deletedAtMs ?? rec.updatedAtMs) : nil
            if !rec.isDeleted {
                target.isPurgedFromTrash = false
            }
        } else if rec.isDeleted, let existing {
            existing.syncUpdatedAtMs = rec.updatedAtMs
            existing.syncHlc = rec.hlc
            existing.syncRevision = rec.revision
            existing.syncUpdatedByDeviceId = rec.updatedByDeviceId
            existing.isSoftDeleted = true
            existing.deletedAtMs = rec.deletedAtMs ?? rec.updatedAtMs
        }
    }

    private func applyRecurringWithoutCommit(_ rec: SyncEntityRecord) {
        let existing = ledgerStore.fetchRecurringRule(uid: rec.entityId, includeDeleted: true)
        if case .recurringRule(let p) = rec.payload {
            let target: RecurringRuleRecord
            if let existing {
                target = existing
            } else {
                target = RecurringRuleRecord(uid: rec.entityId, title: p.title, amountCents: p.amountCents, categoryId: p.categoryId)
                ledgerStore.modelContext.insert(target)
            }
            target.title = p.title
            target.amountCents = p.amountCents
            target.categoryId = p.categoryId
            target.paymentMethod = p.paymentMethod
            target.fundingSource = p.fundingSource
            target.note = p.note ?? ""
            target.cycleRaw = p.cycle ?? RecurringCycle.monthly.rawValue
            target.dayOfMonth = min(max(p.dayOfMonth, 1), 31)
            target.anchorMonth = min(max(p.anchorMonth ?? 1, 1), 12)
            target.anchorWeekday = min(max(p.anchorWeekday ?? 2, 1), 7)
            target.autoPostModeRaw = p.autoPostMode ?? RecurringAutoPostMode.confirm.rawValue
            target.reminderDaysBefore = p.reminderDaysBefore ?? 1
            target.isActive = p.isActive
            target.lastPostedMonth = p.lastPostedMonth
            target.lastHandledPeriodKey = p.lastHandledPeriodKey ?? p.lastPostedMonth
            target.syncCreatedAtMs = rec.createdAtMs
            target.syncUpdatedAtMs = rec.updatedAtMs
            target.syncHlc = rec.hlc
            target.syncRevision = rec.revision
            target.syncUpdatedByDeviceId = rec.updatedByDeviceId
            target.isSoftDeleted = rec.isDeleted
            target.deletedAtMs = rec.isDeleted ? (rec.deletedAtMs ?? rec.updatedAtMs) : nil
            if !rec.isDeleted {
                target.isPurgedFromTrash = false
            }
        } else if rec.isDeleted, let existing {
            existing.syncUpdatedAtMs = rec.updatedAtMs
            existing.syncHlc = rec.hlc
            existing.syncRevision = rec.revision
            existing.syncUpdatedByDeviceId = rec.updatedByDeviceId
            existing.isSoftDeleted = true
            existing.deletedAtMs = rec.deletedAtMs ?? rec.updatedAtMs
        }
    }

    private func recomputeAllActiveLoansWithoutCommit(localDeviceId: String) -> (recomputed: Int, overRepaidConflicts: Int) {
        let activeLoans = (try? ledgerStore.modelContext.fetch(
            FetchDescriptor<LoanRecord>(predicate: #Predicate { !$0.isSoftDeleted })
        )) ?? []
        guard !activeLoans.isEmpty else { return (0, 0) }

        let activeTxs = (try? ledgerStore.modelContext.fetch(
            FetchDescriptor<TransactionRecord>(predicate: #Predicate { !$0.isSoftDeleted })
        )) ?? []

        var repaymentsByLoan: [String: [Int64]] = [:]
        for tx in activeTxs where tx.type == .lendRepay || tx.type == .borrowRepay {
            if let lid = tx.loanUid, !lid.isEmpty {
                repaymentsByLoan[lid, default: []].append(tx.amountCents)
            }
        }

        var overRepaidCount = 0
        for loan in activeLoans {
            let res = ConflictResolver.recomputeLoanBalance(
                principalCents: loan.principalCents,
                activeRepaymentAmounts: repaymentsByLoan[loan.uid] ?? []
            )
            loan.remainingCents = res.remainingCents
            loan.status = res.status

            if res.isOverRepaid {
                let snap = encodeLoanRecord(loan, fallbackHlc: loan.syncHlc, fallbackDev: localDeviceId)
                let draft = SyncConflictDraft(
                    entityType: .loan,
                    entityId: loan.uid,
                    kind: .loanOverRepaid,
                    localRecord: snap,
                    remoteRecord: snap,
                    autoChosenSide: "local",
                    summaryText: "「\(loan.counterparty)」累计还款（\(Formatters.formatCompactYuan(cents: res.totalRepaidCents))）超出本金（\(Formatters.formatCompactYuan(cents: loan.principalCents))），请核对重复还款记录"
                )
                upsertConflictRecordWithoutCommit(draft)
                overRepaidCount += 1
            }
        }
        return (activeLoans.count, overRepaidCount)
    }

    private func checkDedupCollisionsWithoutCommit(
        newUids: [String],
        localDeviceId: String,
        lastClock: inout HybridLogicalClock?
    ) -> Int {
        let activeTxs = (try? ledgerStore.modelContext.fetch(
            FetchDescriptor<TransactionRecord>(predicate: #Predicate { !$0.isSoftDeleted })
        )) ?? []
        var byDedup: [String: [TransactionRecord]] = [:]
        for tx in activeTxs {
            if let key = tx.externalDedupKey, !key.isEmpty {
                byDedup[key, default: []].append(tx)
            }
        }

        var conflictCount = 0
        let newSet = Set(newUids)
        let nowMs = SyncFileNaming.currentUtcMillis()

        for (dedupKey, group) in byDedup where group.count > 1 {
            guard group.contains(where: { newSet.contains($0.uid) }) else { continue }
            let sorted = group.sorted { $0.uid < $1.uid }
            let keeper = sorted[0]
            for dup in sorted.dropFirst() {
                switch ConflictResolver.evaluateExternalDedupCollision(
                    dedupKey: dedupKey,
                    existingUid: keeper.uid,
                    incomingUid: dup.uid
                ) {
                case .none:
                    break
                case .autoSoftDeleteUid(let targetUid):
                    if let victim = group.first(where: { $0.uid == targetUid }) {
                        let next = HybridLogicalClock.tick(nowMs: nowMs, last: lastClock, deviceId: localDeviceId)
                        lastClock = next
                        victim.isSoftDeleted = true
                        victim.deletedAtMs = nowMs
                        victim.syncHlc = next.formatted
                        victim.syncRevision += 1
                    }
                case .reportDuplicateConflict:
                    let localSnap = encodeTransactionRecord(keeper, fallbackHlc: keeper.syncHlc, fallbackDev: localDeviceId)
                    let remoteSnap = encodeTransactionRecord(dup, fallbackHlc: dup.syncHlc, fallbackDev: localDeviceId)
                    let draft = SyncConflictDraft(
                        entityType: .transaction,
                        entityId: dup.uid,
                        kind: .duplicateImport,
                        localRecord: localSnap,
                        remoteRecord: remoteSnap,
                        autoChosenSide: "local",
                        summaryText: "检测到两台设备导入了同一笔支付账单（\(Formatters.formatCompactYuan(cents: dup.amountCents))），建议删除重复项"
                    )
                    upsertConflictRecordWithoutCommit(draft)
                    conflictCount += 1
                }
            }
        }
        return conflictCount
    }

    private func upsertConflictRecordWithoutCommit(_ draft: SyncConflictDraft) {
        guard ledgerStore.supportsSyncMetadata else { return }
        let encoder = JSONEncoder()
        let localJson = (try? encoder.encode(draft.localRecord)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let remoteJson = (try? encoder.encode(draft.remoteRecord)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let entityTypeRaw = draft.entityType.rawValue
        let entityId = draft.entityId
        let kindRaw = draft.kind.rawValue

        // 同一实体同类未解冲突聚合成单条，避免连续冲突轰炸
        let pred = #Predicate<SyncConflictRecord> {
            !$0.isResolved && $0.entityTypeRaw == entityTypeRaw && $0.entityId == entityId && $0.conflictKindRaw == kindRaw
        }
        if let existing = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first {
            existing.remotePayloadJson = remoteJson
            existing.remoteHlc = draft.remoteRecord.hlc
            existing.remoteDeviceId = draft.remoteRecord.updatedByDeviceId
            existing.autoChosenSide = draft.autoChosenSide
            existing.summaryText = draft.summaryText
        } else {
            let record = SyncConflictRecord(
                entityTypeRaw: entityTypeRaw,
                entityId: entityId,
                conflictKindRaw: kindRaw,
                localPayloadJson: localJson,
                remotePayloadJson: remoteJson,
                localHlc: draft.localRecord.hlc,
                remoteHlc: draft.remoteRecord.hlc,
                remoteDeviceId: draft.remoteRecord.updatedByDeviceId,
                autoChosenSide: draft.autoChosenSide,
                summaryText: draft.summaryText,
                createdAtMs: SyncFileNaming.currentUtcMillis()
            )
            ledgerStore.modelContext.insert(record)
        }
    }

    private func markConflictsResolvedWithoutCommit(ids: [String]) -> Int {
        guard ledgerStore.supportsSyncMetadata else { return 0 }
        let nowMs = SyncFileNaming.currentUtcMillis()
        var resolved = 0
        for cid in ids {
            let pred = #Predicate<SyncConflictRecord> { $0.conflictId == cid && !$0.isResolved }
            if let rec = try? ledgerStore.modelContext.fetch(FetchDescriptor(predicate: pred)).first {
                rec.isResolved = true
                rec.resolvedAtMs = nowMs
                resolved += 1
            }
        }
        return resolved
    }

    // MARK: - 实体编码辅助

    private func encodeTransactionRecord(_ tx: TransactionRecord, fallbackHlc: String, fallbackDev: String) -> SyncEntityRecord {
        let payload = SyncTransactionPayload(
            type: tx.type.rawValue,
            cashFlowDirection: tx.cashFlowDirection.rawValue,
            amountCents: tx.amountCents,
            currency: "CNY",
            categoryId: tx.categoryId,
            paymentMethod: tx.paymentMethod,
            fundingSource: tx.fundingSource,
            transactionContent: tx.transactionContent,
            merchant: tx.merchant,
            merchantNote: tx.merchantNote,
            counterparty: tx.counterparty,
            loanUid: tx.loanUid,
            parentTransactionUid: tx.parentTransactionUid,
            timestampMs: SyncFileNaming.currentUtcMillis(tx.timestamp),
            source: tx.source.rawValue,
            externalDedupKey: tx.externalDedupKey,
            tags: tx.tags,
            attachmentSha256: tx.receiptSha256
        )
        return SyncEntityRecord(
            entityType: .transaction,
            entityId: tx.uid,
            hlc: tx.syncHlc.isEmpty ? fallbackHlc : tx.syncHlc,
            revision: max(1, tx.syncRevision),
            baseRevision: max(0, tx.syncRevision - 1),
            isDeleted: tx.isSoftDeleted,
            createdAtMs: tx.syncCreatedAtMs == 0 ? SyncFileNaming.currentUtcMillis(tx.timestamp) : tx.syncCreatedAtMs,
            updatedAtMs: tx.syncUpdatedAtMs == 0 ? SyncFileNaming.currentUtcMillis(tx.timestamp) : tx.syncUpdatedAtMs,
            deletedAtMs: tx.deletedAtMs,
            updatedByDeviceId: tx.syncUpdatedByDeviceId.isEmpty ? fallbackDev : tx.syncUpdatedByDeviceId,
            payload: .transaction(payload)
        )
    }

    private func encodeBudgetRecord(_ b: BudgetRecord, fallbackHlc: String, fallbackDev: String) -> SyncEntityRecord {
        let nowMs = SyncFileNaming.currentUtcMillis()
        return SyncEntityRecord(
            entityType: .budget,
            entityId: b.compositeKey,
            hlc: b.syncHlc.isEmpty ? fallbackHlc : b.syncHlc,
            revision: max(1, b.syncRevision),
            baseRevision: max(0, b.syncRevision - 1),
            isDeleted: b.isSoftDeleted,
            createdAtMs: b.syncCreatedAtMs == 0 ? nowMs : b.syncCreatedAtMs,
            updatedAtMs: b.syncUpdatedAtMs == 0 ? nowMs : b.syncUpdatedAtMs,
            deletedAtMs: b.deletedAtMs,
            updatedByDeviceId: b.syncUpdatedByDeviceId.isEmpty ? fallbackDev : b.syncUpdatedByDeviceId,
            payload: .budget(SyncBudgetPayload(monthKey: b.monthKey, categoryId: b.categoryId, monthlyLimitCents: b.monthlyLimitCents))
        )
    }

    private func encodeLoanRecord(_ loan: LoanRecord, fallbackHlc: String, fallbackDev: String) -> SyncEntityRecord {
        let createdMs = SyncFileNaming.currentUtcMillis(loan.createdAt)
        return SyncEntityRecord(
            entityType: .loan,
            entityId: loan.uid,
            hlc: loan.syncHlc.isEmpty ? fallbackHlc : loan.syncHlc,
            revision: max(1, loan.syncRevision),
            baseRevision: max(0, loan.syncRevision - 1),
            isDeleted: loan.isSoftDeleted,
            createdAtMs: loan.syncCreatedAtMs == 0 ? createdMs : loan.syncCreatedAtMs,
            updatedAtMs: loan.syncUpdatedAtMs == 0 ? createdMs : loan.syncUpdatedAtMs,
            deletedAtMs: loan.deletedAtMs,
            updatedByDeviceId: loan.syncUpdatedByDeviceId.isEmpty ? fallbackDev : loan.syncUpdatedByDeviceId,
            payload: .loan(
                SyncLoanPayload(
                    direction: loan.direction.rawValue,
                    counterparty: loan.counterparty,
                    principalCents: loan.principalCents,
                    remainingCents: loan.remainingCents,
                    status: loan.status.rawValue,
                    createdAtMs: createdMs,
                    dueAtMs: loan.dueAt.map(SyncFileNaming.currentUtcMillis),
                    note: loan.note,
                    paymentMethod: loan.paymentMethod,
                    linkedExpenseUid: loan.linkedExpenseUid
                )
            )
        )
    }

    private func encodeRecurringRecord(_ rule: RecurringRuleRecord, fallbackHlc: String, fallbackDev: String) -> SyncEntityRecord {
        let nowMs = SyncFileNaming.currentUtcMillis()
        return SyncEntityRecord(
            entityType: .recurringRule,
            entityId: rule.uid,
            hlc: rule.syncHlc.isEmpty ? fallbackHlc : rule.syncHlc,
            revision: max(1, rule.syncRevision),
            baseRevision: max(0, rule.syncRevision - 1),
            isDeleted: rule.isSoftDeleted,
            createdAtMs: rule.syncCreatedAtMs == 0 ? nowMs : rule.syncCreatedAtMs,
            updatedAtMs: rule.syncUpdatedAtMs == 0 ? nowMs : rule.syncUpdatedAtMs,
            deletedAtMs: rule.deletedAtMs,
            updatedByDeviceId: rule.syncUpdatedByDeviceId.isEmpty ? fallbackDev : rule.syncUpdatedByDeviceId,
            payload: .recurringRule(
                SyncRecurringRulePayload(
                    title: rule.title,
                    amountCents: rule.amountCents,
                    categoryId: rule.categoryId,
                    paymentMethod: rule.paymentMethod,
                    dayOfMonth: rule.dayOfMonth,
                    isActive: rule.isActive,
                    lastPostedMonth: rule.lastPostedMonth,
                    cycle: rule.cycleRaw,
                    anchorMonth: rule.anchorMonth,
                    anchorWeekday: rule.anchorWeekday,
                    fundingSource: rule.fundingSource,
                    note: rule.note,
                    autoPostMode: rule.autoPostModeRaw,
                    reminderDaysBefore: rule.reminderDaysBefore,
                    lastHandledPeriodKey: rule.lastHandledPeriodKey
                )
            )
        )
    }
}
