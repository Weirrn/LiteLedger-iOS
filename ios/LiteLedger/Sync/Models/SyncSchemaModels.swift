import Foundation
import SwiftData

/// 应用完整 SwiftData 模型集合（5 张业务表 + 4 张云同步元数据表）
enum LedgerSchema {
    static let businessModels: [any PersistentModel.Type] = [
        TransactionRecord.self,
        BudgetRecord.self,
        LoanRecord.self,
        RecurringRuleRecord.self,
        PendingRecurringRecord.self
    ]

    static let syncModels: [any PersistentModel.Type] = [
        SyncStateRecord.self,
        SyncPendingChangeRecord.self,
        SyncRemoteFileCursorRecord.self,
        SyncConflictRecord.self
    ]

    static let allModels: [any PersistentModel.Type] = businessModels + syncModels

    static func makeSchema(includeSync: Bool = true) -> Schema {
        Schema(includeSync ? allModels : businessModels)
    }
}

/// 本地同步全局状态（单行表，固定 id = "default"，与业务数据同库原子提交）
@Model
final class SyncStateRecord {
    @Attribute(.unique) var id: String
    var spaceId: String = ""
    var currentEpoch: Int = 1
    var localDeviceId: String = ""
    var localDeviceSeq: Int64 = 0
    var lastHlc: String = ""
    var lastSyncAtMs: Int64 = 0
    var lastSnapshotAtMs: Int64 = 0
    var lastHeartbeatAtMs: Int64 = 0
    var isSyncEnabled: Bool = false
    var serverBaseUrl: String = "https://dav.jianguoyun.com/dav/"
    var remoteRootPath: String = "LiteLedger"
    var username: String = ""
    var pendingEpochSwitchJson: String? = nil

    init(
        id: String = "default",
        localDeviceId: String = SyncDeviceIdentity.generate(platform: "ios")
    ) {
        self.id = id
        self.localDeviceId = localDeviceId
    }
}

/// 待同步本地变更队列（Outbox）：按 entityType::entityId 去重，仅保留最新状态变更
@Model
final class SyncPendingChangeRecord {
    @Attribute(.unique) var changeKey: String
    var entityTypeRaw: String
    var entityId: String
    var hlc: String
    var revision: Int64
    var baseRevision: Int64
    var isTombstone: Bool
    var enqueuedAtMs: Int64
    var resolvedConflictIdsRaw: String = ""

    init(
        entityTypeRaw: String,
        entityId: String,
        hlc: String,
        revision: Int64,
        baseRevision: Int64,
        isTombstone: Bool,
        enqueuedAtMs: Int64,
        resolvedConflictIds: [String] = []
    ) {
        self.changeKey = Self.makeKey(entityTypeRaw: entityTypeRaw, entityId: entityId)
        self.entityTypeRaw = entityTypeRaw
        self.entityId = entityId
        self.hlc = hlc
        self.revision = revision
        self.baseRevision = baseRevision
        self.isTombstone = isTombstone
        self.enqueuedAtMs = enqueuedAtMs
        self.resolvedConflictIdsRaw = resolvedConflictIds.joined(separator: ",")
    }

    static func makeKey(entityTypeRaw: String, entityId: String) -> String {
        "\(entityTypeRaw)::\(entityId)"
    }

    var resolvedConflictIds: [String] {
        get {
            resolvedConflictIdsRaw
                .split(separator: ",")
                .map(String.init)
                .filter { !$0.isEmpty }
        }
        set {
            resolvedConflictIdsRaw = newValue.filter { !$0.isEmpty }.joined(separator: ",")
        }
    }
}

/// 已消费远端文件游标（避免重复下载与重复解析同一批次或快照）
@Model
final class SyncRemoteFileCursorRecord {
    @Attribute(.unique) var fileName: String
    var categoryRaw: String // "op" | "snapshot" | "epoch"
    var epoch: Int
    var etag: String = ""
    var processedAtMs: Int64

    init(
        fileName: String,
        categoryRaw: String,
        epoch: Int,
        etag: String = "",
        processedAtMs: Int64
    ) {
        self.fileName = fileName
        self.categoryRaw = categoryRaw
        self.epoch = epoch
        self.etag = etag
        self.processedAtMs = processedAtMs
    }
}

/// 待用户确认的同步冲突记录（保留本地与远端完整快照）
@Model
final class SyncConflictRecord {
    @Attribute(.unique) var conflictId: String
    var entityTypeRaw: String
    var entityId: String
    var conflictKindRaw: String
    var localPayloadJson: String
    var remotePayloadJson: String
    var localHlc: String
    var remoteHlc: String
    var remoteDeviceId: String
    var autoChosenSide: String // "local" | "remote"
    var summaryText: String
    var createdAtMs: Int64
    var isResolved: Bool = false
    var resolvedAtMs: Int64? = nil

    init(
        conflictId: String = UUID().uuidString,
        entityTypeRaw: String,
        entityId: String,
        conflictKindRaw: String,
        localPayloadJson: String,
        remotePayloadJson: String,
        localHlc: String,
        remoteHlc: String,
        remoteDeviceId: String,
        autoChosenSide: String,
        summaryText: String,
        createdAtMs: Int64,
        isResolved: Bool = false,
        resolvedAtMs: Int64? = nil
    ) {
        self.conflictId = conflictId
        self.entityTypeRaw = entityTypeRaw
        self.entityId = entityId
        self.conflictKindRaw = conflictKindRaw
        self.localPayloadJson = localPayloadJson
        self.remotePayloadJson = remotePayloadJson
        self.localHlc = localHlc
        self.remoteHlc = remoteHlc
        self.remoteDeviceId = remoteDeviceId
        self.autoChosenSide = autoChosenSide
        self.summaryText = summaryText
        self.createdAtMs = createdAtMs
        self.isResolved = isResolved
        self.resolvedAtMs = resolvedAtMs
    }
}

/// 设备 ID 生成工具（固定 `<platform>_<8位小写hex>` 格式，便于 HLC 与文件名统一）
enum SyncDeviceIdentity {
    static func generate(platform: String = "ios") -> String {
        let hex = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .prefix(8)
            .lowercased()
        return "\(platform)_\(hex)"
    }
}

/// SwiftData Schema 升级前的本地 SQLite 热备保护，避免迁移异常造成历史账本不可逆丢失
enum SwiftDataMigrationGuard {
    private static let schemaVersionKey = "liteledger_swiftdata_schema_version"
    private static let maxRetainedBackups = 3

    static func backupStoreBeforeSchemaUpgradeIfNeeded(
        storeURL: URL,
        targetSchemaVersion: Int,
        defaults: UserDefaults = .standard
    ) {
        let currentVersion = defaults.integer(forKey: schemaVersionKey)
        guard currentVersion < targetSchemaVersion else { return }

        let fm = FileManager.default
        guard fm.fileExists(atPath: storeURL.path) else { return }

        let backupRoot = storeURL
            .deletingLastPathComponent()
            .appendingPathComponent("MigrationBackups", isDirectory: true)
        do {
            try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
            let stamp = SyncFileNaming.currentUtcMillis()
            let folder = backupRoot.appendingPathComponent("v\(currentVersion)_to_v\(targetSchemaVersion)_\(stamp)", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)

            let relatedSuffixes = ["", "-wal", "-shm"]
            for suffix in relatedSuffixes {
                let src = URL(fileURLWithPath: storeURL.path + suffix)
                if fm.fileExists(atPath: src.path) {
                    let dst = folder.appendingPathComponent(src.lastPathComponent)
                    try fm.copyItem(at: src, to: dst)
                }
            }
            pruneOldBackups(in: backupRoot)
        } catch {
            // 热备失败不应阻断应用启动，保留原始库文件交由 SwiftData 轻量迁移处理
        }
    }

    static func markSchemaUpgraded(version: Int, defaults: UserDefaults = .standard) {
        if defaults.integer(forKey: schemaVersionKey) < version {
            defaults.set(version, forKey: schemaVersionKey)
        }
    }

    private static func pruneOldBackups(in root: URL) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let sorted = dirs.sorted { $0.lastPathComponent > $1.lastPathComponent }
        if sorted.count > maxRetainedBackups {
            for obsolete in sorted.dropFirst(maxRetainedBackups) {
                try? fm.removeItem(at: obsolete)
            }
        }
    }
}
