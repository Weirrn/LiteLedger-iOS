import Foundation

struct CloudBackupEntry: Identifiable, Equatable, Sendable {
    let fileName: String
    let relativePath: String
    let header: SyncBackupHeader
    let sizeBytes: Int64?

    var id: String { fileName }
}

struct CloudBackupTransactionItem: Identifiable, Equatable, Sendable {
    let uid: String
    let type: TransactionType
    let amountCents: Int64
    let categoryId: String
    let paymentMethod: String
    let fundingSource: String?
    let transactionContent: String
    let merchant: String
    let merchantNote: String
    let timestampMs: Int64
    let tags: [String]
    let existsLocally: Bool

    var id: String { uid }
}

struct CloudBackupFullRestoreReport: Equatable, Sendable {
    let newEpoch: Int
    let restoredTransactions: Int
    let restoredBudgets: Int
    let restoredLoans: Int
    let safetyBackupPath: String?
}

struct PendingEpochSwitchInfo: Equatable, Sendable {
    let remoteEpoch: Int
    let sourceDeviceName: String
    let createdAtMs: Int64
    let restoredBackupTimeMs: Int64?
    let unsyncedLocalCount: Int
}

/// 独立于日常同步的云端历史备份与三模式恢复管理器（.llbak 格式，内部兼容 Schema v4 JSON）
actor CloudBackupManager {
    private let repository: SyncRepository
    private let engine: SyncEngine
    private let deviceNameProvider: @Sendable () -> String

    /// 保留最近 7 份日常备份 + 近 6 个月每月保留 1 份
    private let dailyRetentionCount: Int = 7
    private let monthlyRetentionMonths: Int = 6

    init(
        repository: SyncRepository,
        engine: SyncEngine,
        deviceNameProvider: @escaping @Sendable () -> String = { "iPhone" }
    ) {
        self.repository = repository
        self.engine = engine
        self.deviceNameProvider = deviceNameProvider
    }

    // MARK: - 创建与列举云备份

    func createBackup(
        note: String = "手动云备份",
        using provider: any CloudStorageProvider
    ) async throws -> CloudBackupEntry {
        try await provider.ensureDirectory("backups")
        let (header, jsonData) = try await buildLocalBackupPackage(note: note)
        let encoded = try SyncEnvelopeCodec.encodeBackup(header: header, payloadJsonData: jsonData, compress: true)

        let state = await repository.readState()
        let fileName = SyncFileNaming.backupFileName(date: Date(), deviceId: state.localDeviceId)
        let relPath = "backups/\(fileName)"
        try await provider.upload(relPath, data: encoded)

        await pruneOldBackups(using: provider)

        return CloudBackupEntry(
            fileName: fileName,
            relativePath: relPath,
            header: header,
            sizeBytes: Int64(encoded.count)
        )
    }

    func listBackups(using provider: any CloudStorageProvider) async throws -> [CloudBackupEntry] {
        let entries: [CloudRemoteEntry]
        do {
            entries = try await provider.listDirectory("backups")
        } catch CloudStorageError.notFound {
            return []
        }
        var results: [CloudBackupEntry] = []
        for entry in entries where !entry.isDirectory && entry.name.hasSuffix(".llbak") {
            // 优先仅下载前 64KB 摘要头（Range 206），避免备份列表浏览消耗完整备份下载流量
            if let data = try? await provider.downloadPrefix(entry.relativePath, maxBytes: SyncEnvelopeCodec.maxBackupHeaderBytes + 16),
               let header = try? SyncEnvelopeCodec.decodeBackupHeader(from: data) {
                results.append(
                    CloudBackupEntry(
                        fileName: entry.name,
                        relativePath: entry.relativePath,
                        header: header,
                        sizeBytes: entry.contentLength ?? Int64(data.count)
                    )
                )
            }
        }
        return results.sorted { $0.header.createdAtMs > $1.header.createdAtMs }
    }

    func deleteBackup(_ entry: CloudBackupEntry, using provider: any CloudStorageProvider) async throws {
        try await provider.delete(entry.relativePath)
    }

    // MARK: - 浏览备份内账单（供单笔/部分恢复挑选）

    func loadBackupTransactions(
        entry: CloudBackupEntry,
        using provider: any CloudStorageProvider
    ) async throws -> [CloudBackupTransactionItem] {
        let raw = try await provider.download(entry.relativePath)
        let (_, jsonData) = try SyncEnvelopeCodec.decodeBackup(from: raw)
        let decoded = try JSONDecoder().decode(LightweightBackupDocument.self, from: jsonData)
        let existingUids = await MainActor.run {
            Set(repository.ledgerStore.transactions.map(\.uid))
        }

        return (decoded.transactions ?? []).compactMap { tx in
            guard let uid = tx.uid, !uid.isEmpty, let amount = tx.amountCents, amount > 0 else { return nil }
            let type = TransactionType(rawValue: tx.type ?? "EXPENSE") ?? .expense
            return CloudBackupTransactionItem(
                uid: uid,
                type: type,
                amountCents: amount,
                categoryId: tx.categoryId ?? "other",
                paymentMethod: tx.paymentMethod ?? "",
                fundingSource: tx.fundingSource,
                transactionContent: tx.transactionContent ?? "",
                merchant: tx.merchant ?? "",
                merchantNote: tx.merchantNote ?? "",
                timestampMs: tx.timestamp ?? 0,
                tags: tx.tags ?? [],
                existsLocally: existingUids.contains(uid)
            )
        }.sorted { $0.timestampMs > $1.timestampMs }
    }

    // MARK: - 恢复模式 1：恢复单条或部分账单（走当前代际 Outbox 安全同步）

    func restoreSelectedTransactions(
        entry: CloudBackupEntry,
        selectedUids: Set<String>,
        using provider: any CloudStorageProvider
    ) async throws -> BackupImportResult {
        guard !selectedUids.isEmpty else {
            return BackupImportResult(
                addedTransactions: 0, skippedTransactions: 0, addedLoans: 0, skippedLoans: 0,
                upsertedBudgets: 0, addedRecurringRules: 0, importedCustomCategories: [],
                importedPaymentMethods: [], importedQuickTemplates: [], migratedItems: []
            )
        }
        let raw = try await provider.download(entry.relativePath)
        let (_, jsonData) = try SyncEnvelopeCodec.decodeBackup(from: raw)
        guard var rootObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw BackupError.invalidFormat("无法解析云备份 JSON 内容")
        }

        let allTxs = (rootObj["transactions"] as? [[String: Any]]) ?? []
        let filteredTxs = allTxs.filter { dict in
            if let uid = dict["uid"] as? String {
                return selectedUids.contains(uid)
            }
            return false
        }
        // 只导入用户选中的账单（并附带自定义分类以防分类缺失）
        rootObj["transactions"] = filteredTxs
        rootObj["budgets"] = []
        rootObj["loans"] = []
        rootObj["recurringRules"] = []

        let subsetData = try JSONSerialization.data(withJSONObject: rootObj)
        guard let subsetJson = String(data: subsetData, encoding: .utf8) else {
            throw BackupError.invalidFormat("构造单笔恢复数据失败")
        }

        return try await MainActor.run {
            try BackupManager.importIdempotently(jsonText: subsetJson, into: repository.ledgerStore)
        }
    }

    // MARK: - 恢复模式 2：合并历史备份（幂等补录，走当前代际 Outbox）

    func mergeBackup(
        entry: CloudBackupEntry,
        using provider: any CloudStorageProvider
    ) async throws -> BackupImportResult {
        let raw = try await provider.download(entry.relativePath)
        let (_, jsonData) = try SyncEnvelopeCodec.decodeBackup(from: raw)
        guard let jsonText = String(data: jsonData, encoding: .utf8) else {
            throw BackupError.invalidFormat("云备份编码无效")
        }
        return try await MainActor.run {
            try BackupManager.importIdempotently(jsonText: jsonText, into: repository.ledgerStore)
        }
    }

    // MARK: - 恢复模式 3：整本恢复到历史状态（先本地安全备份 + 递增 Epoch 广播，彻底防他端回滚或复活旧数据）

    func restoreFullBackup(
        entry: CloudBackupEntry,
        using provider: any CloudStorageProvider
    ) async throws -> CloudBackupFullRestoreReport {
        // 1. 先完整下载并校验目标备份，确认可用再动本地数据
        let raw = try await provider.download(entry.relativePath)
        let (header, jsonData) = try SyncEnvelopeCodec.decodeBackup(from: raw)
        guard let jsonText = String(data: jsonData, encoding: .utf8) else {
            throw BackupError.invalidFormat("云备份编码无效")
        }
        _ = try BackupManager.parsePreview(jsonText: jsonText)

        // 2. 自动创建本地安全备份（失败回滚兜底）
        let safetyUrl = await repository.createLocalSafetyBackup(reason: "before_full_restore")
        let localState = await repository.readState()
        let remoteMaxEpoch = await detectMaxEpoch(using: provider)
        let newEpoch = max(localState.currentEpoch, remoteMaxEpoch) + 1

        // 3. 在本地原子清空旧代际数据并导入目标备份；若异常自动回滚安全备份
        let importResult: BackupImportResult
        do {
            try await repository.wipeLocalDataForCloudOverwrite(newEpoch: newEpoch)
            importResult = try await MainActor.run {
                try BackupManager.importIdempotently(jsonText: jsonText, into: repository.ledgerStore)
            }
            try await repository.backfillMissingHlcIfNeeded()
        } catch {
            if let safetyUrl,
               let fallbackText = try? String(contentsOf: safetyUrl, encoding: .utf8) {
                try? await repository.wipeLocalDataForCloudOverwrite(newEpoch: localState.currentEpoch)
                _ = try? await MainActor.run {
                    try BackupManager.importIdempotently(jsonText: fallbackText, into: repository.ledgerStore)
                }
            }
            throw error
        }

        // 4. 若当前已开启云同步，则上传新代际基线快照并广播 epoch_<newEpoch>
        if localState.isSyncEnabled && !localState.spaceId.isEmpty {
            try await engine.publishNewEpochAfterFullRestore(
                newEpoch: newEpoch,
                restoredBackupTimeMs: header.createdAtMs,
                using: provider
            )
        }

        return CloudBackupFullRestoreReport(
            newEpoch: newEpoch,
            restoredTransactions: importResult.addedTransactions,
            restoredBudgets: importResult.upsertedBudgets,
            restoredLoans: importResult.addedLoans,
            safetyBackupPath: safetyUrl?.lastPathComponent
        )
    }

    // MARK: - 保留与清理策略（最近 7 份 + 近 6 个月每月保留 1 份）

    private func pruneOldBackups(using provider: any CloudStorageProvider) async {
        guard let all = try? await listBackups(using: provider),
              all.count > dailyRetentionCount else { return }

        var keepIds = Set(all.prefix(dailyRetentionCount).map(\.fileName))
        let cal = Calendar.current
        let cutoff = cal.date(byAdding: .month, value: -monthlyRetentionMonths, to: Date()) ?? Date()
        var keptMonths: Set<String> = []

        for item in all.dropFirst(dailyRetentionCount) {
            let date = Date(timeIntervalSince1970: Double(item.header.createdAtMs) / 1000.0)
            guard date >= cutoff else { continue }
            let monthKey = Formatters.formatMonthKey(date: date, calendar: cal)
            if !keptMonths.contains(monthKey) {
                keptMonths.insert(monthKey)
                keepIds.insert(item.fileName)
            }
        }

        for item in all where !keepIds.contains(item.fileName) {
            try? await provider.delete(item.relativePath)
        }
    }

    private func detectMaxEpoch(using provider: any CloudStorageProvider) async -> Int {
        let entries = (try? await provider.listDirectory("epochs")) ?? []
        return entries.compactMap { SyncFileNaming.parseEpochNumber(from: $0.name) }.max() ?? 1
    }

    @MainActor
    private func buildLocalBackupPackage(note: String) throws -> (SyncBackupHeader, Data) {
        let store = repository.ledgerStore
        let prefs = repository.preferences
        let state = repository.readState()
        let jsonStr = try BackupManager.buildBackupJson(
            transactions: store.transactions,
            loans: store.loans,
            budgets: store.budgets,
            recurringRules: store.recurringRules,
            customCategories: prefs.customCategories,
            paymentMethods: prefs.paymentMethods,
            quickTemplates: prefs.quickTemplates,
            fundingSources: prefs.fundingSources,
            merchantAliases: prefs.merchantAliases
        )
        let header = SyncBackupHeader(
            backupId: UUID().uuidString,
            createdAtMs: SyncFileNaming.currentUtcMillis(),
            deviceId: state.localDeviceId,
            deviceName: deviceNameProvider(),
            platform: "ios",
            schemaVersion: BackupManager.schemaVersion,
            transactionCount: store.transactions.count,
            loanCount: store.loans.count,
            budgetCount: store.budgets.count,
            recurringCount: store.recurringRules.count,
            note: note
        )
        return (header, Data(jsonStr.utf8))
    }

    // 仅用于快速预览账单列表的轻量解码结构
    private struct LightweightBackupDocument: Decodable {
        struct Tx: Decodable {
            let uid: String?
            let type: String?
            let amountCents: Int64?
            let categoryId: String?
            let paymentMethod: String?
            let fundingSource: String?
            let transactionContent: String?
            let merchant: String?
            let merchantNote: String?
            let timestamp: Int64?
            let tags: [String]?
        }
        let transactions: [Tx]?
    }
}
