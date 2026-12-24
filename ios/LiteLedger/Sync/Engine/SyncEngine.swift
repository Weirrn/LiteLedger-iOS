import Foundation

enum InitialSyncStrategy: Sendable {
    case initializeEmptyCloud
    case mergeWithCloud
    case overwriteLocalWithCloud
}

struct RemoteSpaceInspection: Equatable, Sendable {
    let isEmpty: Bool
    let spaceMeta: SyncSpaceMeta?
    let remoteEpoch: Int
    let remoteTransactionEstimate: Int
    let remoteOpFileCount: Int
    let latestSnapshotFileName: String?
}

struct SyncCycleReport: Equatable, Sendable {
    let pulledFiles: Int
    let appliedRecords: Int
    let pushedBatches: Int
    let pushedRecords: Int
    let newConflicts: Int
    let corruptedFilesSkipped: Int
    let compactedSnapshot: Bool
    let finishedAtMs: Int64
}

enum SyncEngineError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case protocolUpgradeRequired(minVersion: Int)
    case encryptedSpaceUnsupported
    case spaceMismatch(local: String, remote: String)
    case remoteEpochAdvanced(remoteEpoch: Int, sourceDeviceName: String)
    case remoteSpaceCorrupted(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置 WebDAV 云同步"
        case .protocolUpgradeRequired(let v):
            return "云端同步空间需要更高版本协议（v\(v)），请先升级轻记 App"
        case .encryptedSpaceUnsupported:
            return "该云端同步空间已启用加密，当前版本暂未开启解密支持"
        case .spaceMismatch:
            return "云端目录对应的同步空间已变化，请重新确认连接设置"
        case .remoteEpochAdvanced(let epoch, let dev):
            return "设备「\(dev)」已将账本整本恢复至新版本（代际 #\(epoch)），请确认后再同步"
        case .remoteSpaceCorrupted(let msg):
            return "检测到云端同步文件缺失或异常：\(msg)"
        }
    }
}

/// 核心云同步引擎（Swift `actor` 天然保证单设备互斥、所有网络与编解码脱离主线程）
actor SyncEngine {
    struct Policy: Sendable {
        var maxBatchRecords: Int = 200
        var compactionOpThreshold: Int = 120
        var compactionAgeDays: Int = 30
        var compactionAgeMinOps: Int = 40
        var opRetentionDaysAfterSnapshot: Int = 14
        var maxOpsBeforeForcePrune: Int = 300
        var retainedSnapshotsCount: Int = 2
        var heartbeatIntervalMs: Int64 = 60 * 60 * 1000
    }

    private let repository: SyncRepository
    private let policy: Policy
    private let deviceNameProvider: @Sendable () -> String

    private var isRunning = false
    private var needsFollowUp = false

    init(
        repository: SyncRepository,
        policy: Policy = Policy(),
        deviceNameProvider: @escaping @Sendable () -> String = { "iPhone" }
    ) {
        self.repository = repository
        self.policy = policy
        self.deviceNameProvider = deviceNameProvider
    }

    // MARK: - 首次连接探测（只读）

    func inspectRemoteSpace(using provider: any CloudStorageProvider) async throws -> RemoteSpaceInspection {
        try await provider.testConnection()

        let spaceData: Data
        do {
            spaceData = try await provider.download("space.json")
        } catch CloudStorageError.notFound {
            return RemoteSpaceInspection(
                isEmpty: true,
                spaceMeta: nil,
                remoteEpoch: 1,
                remoteTransactionEstimate: 0,
                remoteOpFileCount: 0,
                latestSnapshotFileName: nil
            )
        }

        let meta: SyncSpaceMeta
        do {
            meta = try JSONDecoder().decode(SyncSpaceMeta.self, from: spaceData)
        } catch {
            throw SyncEngineError.remoteSpaceCorrupted("space.json 解析失败")
        }

        guard meta.app == "LiteLedger" else {
            throw SyncEngineError.remoteSpaceCorrupted("该目录不是轻记同步目录")
        }
        guard meta.minReaderProtocolVersion <= SyncProtocolVersion.maxSupportedReader else {
            throw SyncEngineError.protocolUpgradeRequired(minVersion: meta.minReaderProtocolVersion)
        }
        if meta.encryptionMode != SyncEncryptionMode.none.rawValue {
            throw SyncEngineError.encryptedSpaceUnsupported
        }

        let latestEpoch = try await detectLatestRemoteEpoch(using: provider)
        let snapEntries = (try? await provider.listDirectory("snapshots")) ?? []
        let epochSnaps = snapEntries
            .filter { !$0.isDirectory && $0.name.hasPrefix(String(format: "e%04d_snap_", latestEpoch)) }
            .sorted { $0.name < $1.name }
        let latestSnap = epochSnaps.last

        var txEstimate = 0
        if let latestSnap {
            if let snapBytes = try? await provider.download(latestSnap.relativePath),
               let snapDoc = try? SyncEnvelopeCodec.decodeJSON(SyncSnapshotDocument.self, from: snapBytes) {
                txEstimate = snapDoc.records.filter { $0.entityType == .transaction && !$0.isDeleted }.count
            }
        }

        let opEntries = (try? await provider.listDirectory("ops")) ?? []
        let epochOps = opEntries.filter {
            !$0.isDirectory && $0.name.hasPrefix(String(format: "e%04d_", latestEpoch))
        }

        return RemoteSpaceInspection(
            isEmpty: false,
            spaceMeta: meta,
            remoteEpoch: latestEpoch,
            remoteTransactionEstimate: txEstimate,
            remoteOpFileCount: epochOps.count,
            latestSnapshotFileName: latestSnap?.name
        )
    }

    // MARK: - 首次连接初始化与首轮同步

    func connectAndInitialize(
        config: CloudStorageConfig,
        strategy: InitialSyncStrategy,
        using provider: any CloudStorageProvider
    ) async throws -> SyncCycleReport {
        try await ensureAllBaseDirectories(using: provider)

        let inspection = try await inspectRemoteSpace(using: provider)
        let nowMs = SyncFileNaming.currentUtcMillis()
        let localState = await repository.readState()

        if inspection.isEmpty || strategy == .initializeEmptyCloud {
            let newSpaceId = "sp_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"
            let meta = SyncSpaceMeta(
                spaceId: newSpaceId,
                encryptionMode: .none,
                createdAtMs: nowMs,
                createdByDeviceId: localState.localDeviceId,
                createdByPlatform: "ios"
            )
            try await repository.saveConnection(config: config, spaceId: newSpaceId, epoch: 1, enableSync: true)
            try await repository.backfillMissingHlcIfNeeded()

            // 1. 先上传初始快照，再写 epoch 与 space.json（保证其他设备看到 space.json 时基线已完整）
            let records = await repository.buildAllLocalRecordsSnapshot(tombstoneRetentionDays: 90)
            let snapId = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased())
            let snapName = SyncFileNaming.snapshotFileName(epoch: 1, hlcMs: nowMs, deviceId: localState.localDeviceId, id8: snapId)
            let updatedState = await repository.readState()
            let snapDoc = SyncSnapshotDocument(
                protocolVersion: SyncProtocolVersion.current,
                minReaderProtocolVersion: 1,
                snapshotId: snapId,
                spaceId: newSpaceId,
                epoch: 1,
                createdAtMs: nowMs,
                createdByDeviceId: localState.localDeviceId,
                maxHlc: updatedState.lastHlc,
                absorbedOpFiles: [],
                deviceWatermarks: [:],
                records: records
            )
            let snapBytes = try SyncEnvelopeCodec.encodeJSON(snapDoc, compress: true)
            try await provider.upload("snapshots/\(snapName)", data: snapBytes)
            try await repository.recordProcessedRemoteFile(fileName: snapName, category: "snapshot", epoch: 1, etag: "")
            try await repository.markSnapshotCreated(atMs: nowMs)

            let epochDoc = SyncEpochDocument(
                protocolVersion: SyncProtocolVersion.current,
                minReaderProtocolVersion: 1,
                spaceId: newSpaceId,
                epoch: 1,
                reason: "init",
                baseSnapshotFile: snapName,
                sourceDeviceId: localState.localDeviceId,
                sourceDeviceName: deviceNameProvider(),
                createdAtMs: nowMs,
                restoredBackupTimeMs: nil
            )
            let epochName = SyncFileNaming.epochFileName(epoch: 1, hlcMs: nowMs, deviceId: localState.localDeviceId)
            try await provider.upload("epochs/\(epochName)", data: try SyncEnvelopeCodec.encodeJSON(epochDoc, compress: true))
            try await repository.recordProcessedRemoteFile(fileName: epochName, category: "epoch", epoch: 1, etag: "")

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try await provider.upload("space.json", data: try encoder.encode(meta))

            // 初始快照已包含当前所有本地数据，清空初始化前可能残留的旧 Outbox
            try await clearOutboxAfterBootstrap()
            try await sendDeviceHeartbeat(using: provider, spaceId: newSpaceId, epoch: 1, force: true)
            try await repository.markSyncSuccess(atMs: SyncFileNaming.currentUtcMillis())

            return SyncCycleReport(
                pulledFiles: 0,
                appliedRecords: 0,
                pushedBatches: 1,
                pushedRecords: records.count,
                newConflicts: 0,
                corruptedFilesSkipped: 0,
                compactedSnapshot: true,
                finishedAtMs: SyncFileNaming.currentUtcMillis()
            )
        }

        // 云端已有同步空间
        guard let remoteMeta = inspection.spaceMeta else {
            throw SyncEngineError.remoteSpaceCorrupted("缺少 space.json")
        }

        switch strategy {
        case .overwriteLocalWithCloud:
            _ = await repository.createLocalSafetyBackup(reason: "before_cloud_overwrite")
            try await repository.saveConnection(config: config, spaceId: remoteMeta.spaceId, epoch: inspection.remoteEpoch, enableSync: true)
            try await repository.wipeLocalDataForCloudOverwrite(newEpoch: inspection.remoteEpoch)
        case .mergeWithCloud, .initializeEmptyCloud:
            try await repository.saveConnection(config: config, spaceId: remoteMeta.spaceId, epoch: inspection.remoteEpoch, enableSync: true)
            let isLocalEmpty = localState.localTransactionCount == 0
                && localState.localBudgetCount == 0
                && localState.localLoanCount == 0
            if !isLocalEmpty {
                try await repository.enqueueAllLocalRecordsForUpload()
            }
        }

        return try await syncNow(using: provider)
    }

    // MARK: - 日常双向同步周期

    func syncNow(using provider: any CloudStorageProvider) async throws -> SyncCycleReport {
        if isRunning {
            needsFollowUp = true
            return SyncCycleReport(
                pulledFiles: 0, appliedRecords: 0, pushedBatches: 0, pushedRecords: 0,
                newConflicts: 0, corruptedFilesSkipped: 0, compactedSnapshot: false,
                finishedAtMs: SyncFileNaming.currentUtcMillis()
            )
        }
        isRunning = true
        defer { isRunning = false }

        var aggregate = SyncCycleReport(
            pulledFiles: 0, appliedRecords: 0, pushedBatches: 0, pushedRecords: 0,
            newConflicts: 0, corruptedFilesSkipped: 0, compactedSnapshot: false,
            finishedAtMs: SyncFileNaming.currentUtcMillis()
        )

        repeat {
            needsFollowUp = false
            let round = try await executeSingleSyncRound(using: provider)
            aggregate = SyncCycleReport(
                pulledFiles: aggregate.pulledFiles + round.pulledFiles,
                appliedRecords: aggregate.appliedRecords + round.appliedRecords,
                pushedBatches: aggregate.pushedBatches + round.pushedBatches,
                pushedRecords: aggregate.pushedRecords + round.pushedRecords,
                newConflicts: aggregate.newConflicts + round.newConflicts,
                corruptedFilesSkipped: aggregate.corruptedFilesSkipped + round.corruptedFilesSkipped,
                compactedSnapshot: aggregate.compactedSnapshot || round.compactedSnapshot,
                finishedAtMs: round.finishedAtMs
            )
        } while needsFollowUp

        return aggregate
    }

    func fetchConnectedDevices(using provider: any CloudStorageProvider) async throws -> [SyncDeviceHeartbeat] {
        let entries = (try? await provider.listDirectory("devices")) ?? []
        var result: [SyncDeviceHeartbeat] = []
        for entry in entries where !entry.isDirectory && entry.name.hasSuffix(".llbin") {
            if let data = try? await provider.download(entry.relativePath),
               let hb = try? SyncEnvelopeCodec.decodeJSON(SyncDeviceHeartbeat.self, from: data) {
                result.append(hb)
            }
        }
        return result.sorted { $0.lastSeenAtMs > $1.lastSeenAtMs }
    }

    /// 整本恢复历史备份后由恢复发起端发布新代际基线快照与 epoch 声明文件
    func publishNewEpochAfterFullRestore(
        newEpoch: Int,
        restoredBackupTimeMs: Int64?,
        using provider: any CloudStorageProvider
    ) async throws {
        try await ensureAllBaseDirectories(using: provider)
        let state = await repository.readState()
        guard !state.spaceId.isEmpty else { return }

        let nowMs = SyncFileNaming.currentUtcMillis()
        let records = await repository.buildAllLocalRecordsSnapshot(tombstoneRetentionDays: 90)
        let snapId = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased())
        let snapName = SyncFileNaming.snapshotFileName(
            epoch: newEpoch,
            hlcMs: nowMs,
            deviceId: state.localDeviceId,
            id8: snapId
        )
        let snapDoc = SyncSnapshotDocument(
            protocolVersion: SyncProtocolVersion.current,
            minReaderProtocolVersion: 1,
            snapshotId: snapId,
            spaceId: state.spaceId,
            epoch: newEpoch,
            createdAtMs: nowMs,
            createdByDeviceId: state.localDeviceId,
            maxHlc: state.lastHlc,
            absorbedOpFiles: [],
            deviceWatermarks: [:],
            records: records
        )
        try await provider.upload("snapshots/\(snapName)", data: try SyncEnvelopeCodec.encodeJSON(snapDoc, compress: true))
        try await repository.recordProcessedRemoteFile(fileName: snapName, category: "snapshot", epoch: newEpoch, etag: "")
        try await repository.markSnapshotCreated(atMs: nowMs)

        let epochDoc = SyncEpochDocument(
            protocolVersion: SyncProtocolVersion.current,
            minReaderProtocolVersion: 1,
            spaceId: state.spaceId,
            epoch: newEpoch,
            reason: "full_restore",
            baseSnapshotFile: snapName,
            sourceDeviceId: state.localDeviceId,
            sourceDeviceName: deviceNameProvider(),
            createdAtMs: nowMs,
            restoredBackupTimeMs: restoredBackupTimeMs
        )
        let epochName = SyncFileNaming.epochFileName(epoch: newEpoch, hlcMs: nowMs, deviceId: state.localDeviceId)
        try await provider.upload("epochs/\(epochName)", data: try SyncEnvelopeCodec.encodeJSON(epochDoc, compress: true))
        try await repository.recordProcessedRemoteFile(fileName: epochName, category: "epoch", epoch: newEpoch, etag: "")

        try await clearOutboxAfterBootstrap()
        try await sendDeviceHeartbeat(using: provider, spaceId: state.spaceId, epoch: newEpoch, force: true)
        try await repository.markSyncSuccess(atMs: SyncFileNaming.currentUtcMillis())
    }

    /// 其他设备收到 `remoteEpochAdvanced` 经用户确认后，安全切换至新代际（可选保留本机未上传的新记账）
    func adoptRemoteEpoch(
        targetEpoch: Int,
        preserveUnsyncedLocal: Bool,
        using provider: any CloudStorageProvider
    ) async throws -> SyncCycleReport {
        _ = await repository.createLocalSafetyBackup(reason: "before_adopt_epoch_\(targetEpoch)")
        let preservedRecords = preserveUnsyncedLocal
            ? await repository.exportUnsyncedLocalActiveRecords()
            : []

        try await repository.wipeLocalDataForCloudOverwrite(newEpoch: targetEpoch)
        let pullReport = try await syncNow(using: provider)

        if !preservedRecords.isEmpty {
            try await repository.reimportPreservedLocalRecords(preservedRecords)
            let pushReport = try await syncNow(using: provider)
            return SyncCycleReport(
                pulledFiles: pullReport.pulledFiles + pushReport.pulledFiles,
                appliedRecords: pullReport.appliedRecords + pushReport.appliedRecords,
                pushedBatches: pullReport.pushedBatches + pushReport.pushedBatches,
                pushedRecords: pullReport.pushedRecords + pushReport.pushedRecords,
                newConflicts: pullReport.newConflicts + pushReport.newConflicts,
                corruptedFilesSkipped: pullReport.corruptedFilesSkipped + pushReport.corruptedFilesSkipped,
                compactedSnapshot: pullReport.compactedSnapshot || pushReport.compactedSnapshot,
                finishedAtMs: pushReport.finishedAtMs
            )
        }
        return pullReport
    }

    func fetchEpochDocument(epoch: Int, using provider: any CloudStorageProvider) async -> SyncEpochDocument? {
        let entries = (try? await provider.listDirectory("epochs")) ?? []
        let prefix = String(format: "epoch_%04d_", epoch)
        guard let target = entries.first(where: { $0.name.hasPrefix(prefix) }),
              let data = try? await provider.download(target.relativePath) else { return nil }
        return try? SyncEnvelopeCodec.decodeJSON(SyncEpochDocument.self, from: data)
    }

    // MARK: - 单轮同步实现

    private func executeSingleSyncRound(using provider: any CloudStorageProvider) async throws -> SyncCycleReport {
        let state = await repository.readState()
        guard state.isSyncEnabled, !state.spaceId.isEmpty else {
            throw SyncEngineError.notConfigured
        }

        // 1. 校验云端代际（Epoch）
        let remoteEpoch = try await detectLatestRemoteEpoch(using: provider)
        if remoteEpoch > state.currentEpoch {
            _ = await repository.createLocalSafetyBackup(reason: "before_epoch_\(remoteEpoch)")
            let devName = await fetchEpochSourceDeviceName(epoch: remoteEpoch, using: provider) ?? "其他设备"
            throw SyncEngineError.remoteEpochAdvanced(remoteEpoch: remoteEpoch, sourceDeviceName: devName)
        }

        let currentEpoch = state.currentEpoch
        let epochOpPrefix = String(format: "e%04d_", currentEpoch)
        let epochSnapPrefix = String(format: "e%04d_snap_", currentEpoch)

        var pulledFiles = 0
        var appliedRecords = 0
        var newConflicts = 0
        var corruptedSkipped = 0

        // 2. 检查是否需要拉取最新全量快照（首次接入或长期离线出现清理断层）
        let processedSnapshots = await repository.processedRemoteFileNames(category: "snapshot")
        let processedOps = await repository.processedRemoteFileNames(category: "op")
        let remoteSnapEntries = ((try? await provider.listDirectory("snapshots")) ?? [])
            .filter { !$0.isDirectory && $0.name.hasPrefix(epochSnapPrefix) }
            .sorted { $0.name < $1.name }

        var absorbedOpsFromLatestSnap: Set<String> = []
        if let latestSnap = remoteSnapEntries.last, !processedSnapshots.contains(latestSnap.name) {
            do {
                let snapData = try await provider.download(latestSnap.relativePath)
                let snapDoc = try SyncEnvelopeCodec.decodeJSON(SyncSnapshotDocument.self, from: snapData)
                guard snapDoc.minReaderProtocolVersion <= SyncProtocolVersion.maxSupportedReader else {
                    throw SyncEngineError.protocolUpgradeRequired(minVersion: snapDoc.minReaderProtocolVersion)
                }
                guard snapDoc.spaceId == state.spaceId else {
                    throw SyncEngineError.spaceMismatch(local: state.spaceId, remote: snapDoc.spaceId)
                }
                let res = try await repository.applyRemoteRecords(
                    snapDoc.records,
                    sourceFileName: latestSnap.name,
                    sourceCategory: "snapshot",
                    epoch: currentEpoch,
                    etag: latestSnap.etag ?? ""
                )
                pulledFiles += 1
                appliedRecords += res.appliedCount
                newConflicts += res.newConflictsCount
                absorbedOpsFromLatestSnap = Set(snapDoc.absorbedOpFiles)
            } catch let err as SyncEnvelopeError {
                _ = err
                corruptedSkipped += 1
            }
        }

        // 3. 拉取并按文件名顺序消费所有未处理增量批次（1 次 PROPFIND 覆盖全部设备）
        let remoteOpEntries = ((try? await provider.listDirectory("ops")) ?? [])
            .filter { !$0.isDirectory && $0.name.hasPrefix(epochOpPrefix) && $0.name.hasSuffix(".llbin") }
            .sorted { $0.name < $1.name }

        for entry in remoteOpEntries {
            if processedOps.contains(entry.name) { continue }
            // 若已被本次刚消费的最新快照吸收，直接记游标跳过重复下载
            if absorbedOpsFromLatestSnap.contains(entry.name) {
                try await repository.recordProcessedRemoteFile(
                    fileName: entry.name,
                    category: "op",
                    epoch: currentEpoch,
                    etag: entry.etag ?? ""
                )
                continue
            }
            // 过滤本机已知的旧上传（防止极端重装场景下漏掉，只跳过已在游标里的）
            do {
                let data = try await provider.download(entry.relativePath)
                let batch = try SyncEnvelopeCodec.decodeJSON(SyncBatchDocument.self, from: data)
                guard batch.minReaderProtocolVersion <= SyncProtocolVersion.maxSupportedReader else {
                    throw SyncEngineError.protocolUpgradeRequired(minVersion: batch.minReaderProtocolVersion)
                }
                guard batch.spaceId == state.spaceId else {
                    throw SyncEngineError.spaceMismatch(local: state.spaceId, remote: batch.spaceId)
                }
                let res = try await repository.applyRemoteRecords(
                    batch.records,
                    sourceFileName: entry.name,
                    sourceCategory: "op",
                    epoch: currentEpoch,
                    etag: entry.etag ?? ""
                )
                pulledFiles += 1
                appliedRecords += res.appliedCount
                newConflicts += res.newConflictsCount
            } catch is SyncEnvelopeError {
                // 单份批次上传中断/损坏时跳过，保护本地数据并避免阻塞后续健康批次
                corruptedSkipped += 1
            } catch is DecodingError {
                corruptedSkipped += 1
            }
        }

        // 4. 分片串行推送本地 Outbox
        var pushedBatches = 0
        var pushedRecords = 0
        var uploadedOpNames: [String] = []
        while let plan = await repository.prepareOutgoingBatch(maxRecords: policy.maxBatchRecords) {
            let encoded = try SyncEnvelopeCodec.encodeJSON(plan.document, compress: true)
            try await provider.upload("ops/\(plan.fileName)", data: encoded)
            try await repository.markOutgoingBatchUploaded(plan)
            pushedBatches += 1
            pushedRecords += plan.document.records.count
            uploadedOpNames.append(plan.fileName)
        }

        // 5. 周期快照压缩与延迟清理（严控 ops/ 远低于坚果云 750 单次列举上限）
        let totalOpsAfterPush = remoteOpEntries.count + uploadedOpNames.count
        let nowMs = SyncFileNaming.currentUtcMillis()
        let ageSinceSnapMs = state.lastSnapshotAtMs > 0 ? (nowMs - state.lastSnapshotAtMs) : Int64.max
        let ageThresholdMs = Int64(policy.compactionAgeDays) * 86_400_000
        let shouldCompact = totalOpsAfterPush >= policy.compactionOpThreshold
            || (totalOpsAfterPush >= policy.compactionAgeMinOps && ageSinceSnapMs >= ageThresholdMs)

        var compacted = false
        if shouldCompact {
            compacted = try await compactSnapshotAndPruneOldOps(
                using: provider,
                currentEpoch: currentEpoch,
                existingOpEntries: remoteOpEntries,
                newlyUploadedOpNames: uploadedOpNames,
                existingSnapEntries: remoteSnapEntries
            )
        }

        // 6. 低频设备心跳（每 60 分钟更新一次，日常推送不再强制多发一次 PUT）
        try await sendDeviceHeartbeat(
            using: provider,
            spaceId: state.spaceId,
            epoch: currentEpoch,
            force: false
        )

        let finishMs = SyncFileNaming.currentUtcMillis()
        try await repository.markSyncSuccess(atMs: finishMs)

        return SyncCycleReport(
            pulledFiles: pulledFiles,
            appliedRecords: appliedRecords,
            pushedBatches: pushedBatches,
            pushedRecords: pushedRecords,
            newConflicts: newConflicts,
            corruptedFilesSkipped: corruptedSkipped,
            compactedSnapshot: compacted,
            finishedAtMs: finishMs
        )
    }

    // MARK: - 周期快照压缩与安全延迟清理

    private func compactSnapshotAndPruneOldOps(
        using provider: any CloudStorageProvider,
        currentEpoch: Int,
        existingOpEntries: [CloudRemoteEntry],
        newlyUploadedOpNames: [String],
        existingSnapEntries: [CloudRemoteEntry]
    ) async throws -> Bool {
        let state = await repository.readState()
        let nowMs = SyncFileNaming.currentUtcMillis()
        let allRecords = await repository.buildAllLocalRecordsSnapshot(tombstoneRetentionDays: 90)
        let absorbed = (existingOpEntries.map(\.name) + newlyUploadedOpNames).uniquedNames.sorted()

        var watermarks: [String: Int64] = [:]
        for name in absorbed {
            if let parsed = SyncFileNaming.parseOpFileName(name) {
                watermarks[parsed.deviceId] = max(watermarks[parsed.deviceId] ?? 0, parsed.seq)
            }
        }

        let snapId = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased())
        let snapName = SyncFileNaming.snapshotFileName(
            epoch: currentEpoch,
            hlcMs: nowMs,
            deviceId: state.localDeviceId,
            id8: snapId
        )
        let snapDoc = SyncSnapshotDocument(
            protocolVersion: SyncProtocolVersion.current,
            minReaderProtocolVersion: 1,
            snapshotId: snapId,
            spaceId: state.spaceId,
            epoch: currentEpoch,
            createdAtMs: nowMs,
            createdByDeviceId: state.localDeviceId,
            maxHlc: state.lastHlc,
            absorbedOpFiles: absorbed,
            deviceWatermarks: watermarks,
            records: allRecords
        )
        let snapBytes = try SyncEnvelopeCodec.encodeJSON(snapDoc, compress: true)
        try await provider.upload("snapshots/\(snapName)", data: snapBytes)
        try await repository.recordProcessedRemoteFile(fileName: snapName, category: "snapshot", epoch: currentEpoch, etag: "")
        try await repository.markSnapshotCreated(atMs: nowMs)

        // 保留最近 N 份快照，安全删除更旧快照
        let allSnapsSorted = (existingSnapEntries.map(\.name) + [snapName]).sorted()
        if allSnapsSorted.count > policy.retainedSnapshotsCount {
            let obsoleteSnaps = allSnapsSorted.dropLast(policy.retainedSnapshotsCount)
            for oldSnap in obsoleteSnaps {
                try? await provider.delete("snapshots/\(oldSnap)")
            }
        }

        // 延迟清理旧 ops：超过保留天数，或总量超出强清理红线时从最旧开始裁剪
        let retentionCutoffMs = nowMs - Int64(policy.opRetentionDaysAfterSnapshot) * 86_400_000
        let forcePruneOverflow = max(0, absorbed.count - min(policy.maxOpsBeforeForcePrune, 100))
        var pruned = 0
        for opName in absorbed {
            guard let parsed = SyncFileNaming.parseOpFileName(opName) else { continue }
            let isExpired = parsed.hlcMs < retentionCutoffMs
            let needForcePrune = absorbed.count > policy.maxOpsBeforeForcePrune && pruned < forcePruneOverflow
            if isExpired || needForcePrune {
                try? await provider.delete("ops/\(opName)")
                pruned += 1
            }
        }
        return true
    }

    // MARK: - 辅助方法

    private func ensureAllBaseDirectories(using provider: any CloudStorageProvider) async throws {
        for dir in ["", "epochs", "devices", "ops", "snapshots", "backups"] {
            try await provider.ensureDirectory(dir)
        }
    }

    private func detectLatestRemoteEpoch(using provider: any CloudStorageProvider) async throws -> Int {
        let entries: [CloudRemoteEntry]
        do {
            entries = try await provider.listDirectory("epochs")
        } catch CloudStorageError.notFound {
            return 1
        }
        let maxEpoch = entries
            .compactMap { SyncFileNaming.parseEpochNumber(from: $0.name) }
            .max()
        return maxEpoch ?? 1
    }

    private func fetchEpochSourceDeviceName(epoch: Int, using provider: any CloudStorageProvider) async -> String? {
        let entries = (try? await provider.listDirectory("epochs")) ?? []
        let prefix = String(format: "epoch_%04d_", epoch)
        guard let target = entries.first(where: { $0.name.hasPrefix(prefix) }),
              let data = try? await provider.download(target.relativePath),
              let doc = try? SyncEnvelopeCodec.decodeJSON(SyncEpochDocument.self, from: data) else {
            return nil
        }
        return doc.sourceDeviceName
    }

    private func sendDeviceHeartbeat(
        using provider: any CloudStorageProvider,
        spaceId: String,
        epoch: Int,
        force: Bool
    ) async throws {
        let state = await repository.readState()
        let nowMs = SyncFileNaming.currentUtcMillis()
        if !force && state.lastHeartbeatAtMs > 0 && (nowMs - state.lastHeartbeatAtMs) < policy.heartbeatIntervalMs {
            return
        }
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let hb = SyncDeviceHeartbeat(
            protocolVersion: SyncProtocolVersion.current,
            spaceId: spaceId,
            epoch: epoch,
            deviceId: state.localDeviceId,
            deviceName: deviceNameProvider(),
            platform: "ios",
            appVersion: appVersion,
            lastSeenAtMs: nowMs,
            lastUploadedSeq: state.localDeviceSeq,
            lastAbsorbedHlc: state.lastHlc
        )
        let fileName = SyncFileNaming.deviceFileName(deviceId: state.localDeviceId)
        try? await provider.upload("devices/\(fileName)", data: try SyncEnvelopeCodec.encodeJSON(hb, compress: true))
        try? await repository.markHeartbeatSent(atMs: nowMs)
    }

    private func clearOutboxAfterBootstrap() async throws {
        while let plan = await repository.prepareOutgoingBatch(maxRecords: 500) {
            try await repository.markOutgoingBatchUploaded(plan)
        }
    }
}
