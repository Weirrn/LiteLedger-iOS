import Foundation

// MARK: - 混合逻辑时钟（HLC）

/// 严格按跨平台协议 v1 规范实现的混合逻辑时钟：`<13位毫秒>:<4位计数>:<deviceId>`
struct HybridLogicalClock: Hashable, Comparable, Sendable, Codable {
    static let maxCounter: Int = 9999

    let physicalMs: Int64
    let counter: Int
    let deviceId: String

    init(physicalMs: Int64, counter: Int, deviceId: String) {
        self.physicalMs = max(0, physicalMs)
        self.counter = min(max(0, counter), Self.maxCounter)
        self.deviceId = deviceId
    }

    var formatted: String {
        let msPart = String(format: "%013lld", physicalMs)
        let cntPart = String(format: "%04d", counter)
        return "\(msPart):\(cntPart):\(deviceId)"
    }

    static func parse(_ raw: String) -> HybridLogicalClock? {
        let parts = raw.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3,
              let ms = Int64(parts[0]), ms >= 0,
              let cnt = Int(parts[1]), cnt >= 0 else {
            return nil
        }
        let dev = String(parts[2])
        guard !dev.isEmpty else { return nil }
        return HybridLogicalClock(physicalMs: ms, counter: cnt, deviceId: dev)
    }

    static func < (lhs: HybridLogicalClock, rhs: HybridLogicalClock) -> Bool {
        if lhs.physicalMs != rhs.physicalMs { return lhs.physicalMs < rhs.physicalMs }
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return lhs.deviceId < rhs.deviceId
    }

    /// 本地产生变更时推进时钟
    static func tick(nowMs: Int64, last: HybridLogicalClock?, deviceId: String) -> HybridLogicalClock {
        let safeNow = max(0, nowMs)
        guard let last else {
            return HybridLogicalClock(physicalMs: safeNow, counter: 0, deviceId: deviceId)
        }
        let pt = max(last.physicalMs, safeNow)
        if pt == last.physicalMs {
            if last.counter < maxCounter {
                return HybridLogicalClock(physicalMs: pt, counter: last.counter + 1, deviceId: deviceId)
            }
            return HybridLogicalClock(physicalMs: pt + 1, counter: 0, deviceId: deviceId)
        }
        return HybridLogicalClock(physicalMs: pt, counter: 0, deviceId: deviceId)
    }

    /// 接收远端变更时吸收其时钟并单调推进（免疫本机时钟倒拨）
    static func receive(
        nowMs: Int64,
        last: HybridLogicalClock?,
        remote: HybridLogicalClock,
        deviceId: String
    ) -> HybridLogicalClock {
        let safeNow = max(0, nowMs)
        let lastPt = last?.physicalMs ?? 0
        let lastCnt = last?.counter ?? 0
        let pt = max(max(lastPt, remote.physicalMs), safeNow)

        let nextCounter: Int
        if pt == lastPt && pt == remote.physicalMs {
            nextCounter = max(lastCnt, remote.counter) + 1
        } else if pt == lastPt {
            nextCounter = lastCnt + 1
        } else if pt == remote.physicalMs {
            nextCounter = remote.counter + 1
        } else {
            nextCounter = 0
        }

        if nextCounter <= maxCounter {
            return HybridLogicalClock(physicalMs: pt, counter: nextCounter, deviceId: deviceId)
        }
        return HybridLogicalClock(physicalMs: pt + 1, counter: 0, deviceId: deviceId)
    }

    /// 安全比较两段 HLC 字符串（兼容空字符串历史记录）
    static func compareRaw(_ lhs: String, _ rhs: String) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        if lhs.isEmpty { return .orderedAscending }
        if rhs.isEmpty { return .orderedDescending }
        if let l = parse(lhs), let r = parse(rhs) {
            if l < r { return .orderedAscending }
            if r < l { return .orderedDescending }
            return .orderedSame
        }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self.parse(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "无效 HLC 格式: \(raw)")
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(formatted)
    }
}

// MARK: - 协议常量与枚举

enum SyncProtocolVersion {
    static let current: Int = 1
    static let maxSupportedReader: Int = 1
}

enum SyncEncryptionMode: String, Codable, Sendable {
    case none = "none"
    case aes256gcm = "aes256gcm"
}

enum SyncEntityType: String, CaseIterable, Codable, Sendable {
    case transaction = "transaction"
    case budget = "budget"
    case loan = "loan"
    case recurringRule = "recurring_rule"
    case customCategory = "custom_category"
    case billTag = "bill_tag"
    case merchantAlias = "merchant_alias"
    case paymentCatalog = "payment_catalog"
    case quickTemplate = "quick_template"
    case merchantCategoryRule = "merchant_category_rule"
    case categoryOrder = "category_order"
}

enum SyncConflictKind: String, Codable, Sendable {
    case financialFieldConflict = "financial_field_conflict"
    case deleteVsEdit = "delete_vs_edit"
    case duplicateImport = "duplicate_import"
    case loanOverRepaid = "loan_over_repaid"

    var displayTitle: String {
        switch self {
        case .financialFieldConflict: return "金额或分类冲突"
        case .deleteVsEdit: return "删除与修改冲突"
        case .duplicateImport: return "疑似重复导入"
        case .loanOverRepaid: return "借还超额核销"
        }
    }
}

// MARK: - 云端顶层文档

struct SyncSpaceMeta: Codable, Equatable, Sendable {
    let app: String
    let protocolVersion: Int
    let minReaderProtocolVersion: Int
    let spaceId: String
    let encryptionMode: String
    let createdAtMs: Int64
    let createdByDeviceId: String
    let createdByPlatform: String

    init(
        app: String = "LiteLedger",
        protocolVersion: Int = SyncProtocolVersion.current,
        minReaderProtocolVersion: Int = 1,
        spaceId: String,
        encryptionMode: SyncEncryptionMode = .none,
        createdAtMs: Int64,
        createdByDeviceId: String,
        createdByPlatform: String = "ios"
    ) {
        self.app = app
        self.protocolVersion = protocolVersion
        self.minReaderProtocolVersion = minReaderProtocolVersion
        self.spaceId = spaceId
        self.encryptionMode = encryptionMode.rawValue
        self.createdAtMs = createdAtMs
        self.createdByDeviceId = createdByDeviceId
        self.createdByPlatform = createdByPlatform
    }
}

struct SyncEpochDocument: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let minReaderProtocolVersion: Int
    let spaceId: String
    let epoch: Int
    let reason: String // "init" | "full_restore"
    let baseSnapshotFile: String?
    let sourceDeviceId: String
    let sourceDeviceName: String
    let createdAtMs: Int64
    let restoredBackupTimeMs: Int64?
}

struct SyncDeviceHeartbeat: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let spaceId: String
    let epoch: Int
    let deviceId: String
    let deviceName: String
    let platform: String
    let appVersion: String
    let lastSeenAtMs: Int64
    let lastUploadedSeq: Int64
    let lastAbsorbedHlc: String
}

struct SyncBatchDocument: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let minReaderProtocolVersion: Int
    let batchId: String
    let spaceId: String
    let epoch: Int
    let deviceId: String
    let deviceSeq: Int64
    let createdAtMs: Int64
    let appPlatform: String
    let appVersion: String
    let records: [SyncEntityRecord]
}

struct SyncSnapshotDocument: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let minReaderProtocolVersion: Int
    let snapshotId: String
    let spaceId: String
    let epoch: Int
    let createdAtMs: Int64
    let createdByDeviceId: String
    let maxHlc: String
    let absorbedOpFiles: [String]
    let deviceWatermarks: [String: Int64]
    let records: [SyncEntityRecord]
}

struct SyncBackupHeader: Codable, Equatable, Sendable {
    let backupId: String
    let createdAtMs: Int64
    let deviceId: String
    let deviceName: String
    let platform: String
    let schemaVersion: Int
    let transactionCount: Int
    let loanCount: Int
    let budgetCount: Int
    let recurringCount: Int
    let note: String
}

// MARK: - 实体记录与强类型载荷（对未知类型安全降级）

struct SyncTransactionPayload: Codable, Equatable, Sendable {
    let type: String
    let cashFlowDirection: String
    let amountCents: Int64
    let currency: String?
    let categoryId: String
    let paymentMethod: String
    let fundingSource: String?
    let transactionContent: String
    let merchant: String
    let merchantNote: String
    let counterparty: String
    let loanUid: String?
    let parentTransactionUid: String?
    let timestampMs: Int64
    let source: String
    let externalDedupKey: String?
    let tags: [String]
    let attachmentSha256: String?
}

struct SyncBudgetPayload: Codable, Equatable, Sendable {
    let monthKey: String
    let categoryId: String?
    let monthlyLimitCents: Int64
}

struct SyncLoanPayload: Codable, Equatable, Sendable {
    let direction: String
    let counterparty: String
    let principalCents: Int64
    let remainingCents: Int64?
    let status: String?
    let createdAtMs: Int64
    let dueAtMs: Int64?
    let note: String
    let paymentMethod: String
    let linkedExpenseUid: String?
}

struct SyncRecurringRulePayload: Codable, Equatable, Sendable {
    let title: String
    let amountCents: Int64
    let categoryId: String
    let paymentMethod: String
    let dayOfMonth: Int
    let isActive: Bool
    let lastPostedMonth: String?
    let cycle: String?
    let anchorMonth: Int?
    let anchorWeekday: Int?
    let fundingSource: String?
    let note: String?
    let autoPostMode: String?
    let reminderDaysBefore: Int?
    let lastHandledPeriodKey: String?

    init(
        title: String,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String,
        dayOfMonth: Int,
        isActive: Bool,
        lastPostedMonth: String?,
        cycle: String? = nil,
        anchorMonth: Int? = nil,
        anchorWeekday: Int? = nil,
        fundingSource: String? = nil,
        note: String? = nil,
        autoPostMode: String? = nil,
        reminderDaysBefore: Int? = nil,
        lastHandledPeriodKey: String? = nil
    ) {
        self.title = title
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.paymentMethod = paymentMethod
        self.dayOfMonth = dayOfMonth
        self.isActive = isActive
        self.lastPostedMonth = lastPostedMonth
        self.cycle = cycle
        self.anchorMonth = anchorMonth
        self.anchorWeekday = anchorWeekday
        self.fundingSource = fundingSource
        self.note = note
        self.autoPostMode = autoPostMode
        self.reminderDaysBefore = reminderDaysBefore
        self.lastHandledPeriodKey = lastHandledPeriodKey
    }
}

struct SyncCustomCategoryPayload: Codable, Equatable, Sendable {
    let name: String
    let type: String
    let iconKey: String
    let colorHex: Int64
}

struct SyncBillTagPayload: Codable, Equatable, Sendable {
    let name: String
    let colorHex: Int64
}

struct SyncMerchantAliasPayload: Codable, Equatable, Sendable {
    let rawKey: String
    let unifiedName: String
}

struct SyncPaymentCatalogPayload: Codable, Equatable, Sendable {
    let paymentMethods: [String]
    let fundingSources: [String]
}

struct SyncQuickTemplatePayload: Codable, Equatable, Sendable {
    let title: String
    let defaultAmountCents: Int64
    let categoryId: String
    let defaultPaymentMethod: String
    let iconKey: String
    let colorHex: Int64
}

struct SyncMerchantCategoryRulePayload: Codable, Equatable, Sendable {
    let id: String
    let normalizedMerchant: String
    let displayMerchant: String
    let transactionType: String
    let categoryId: String
    let updatedAtMs: Int64
}

struct SyncCategoryOrderPayload: Codable, Equatable, Sendable {
    let categoryIds: [String]
}

enum SyncEntityPayload: Equatable, Sendable {
    case transaction(SyncTransactionPayload)
    case budget(SyncBudgetPayload)
    case loan(SyncLoanPayload)
    case recurringRule(SyncRecurringRulePayload)
    case customCategory(SyncCustomCategoryPayload)
    case billTag(SyncBillTagPayload)
    case merchantAlias(SyncMerchantAliasPayload)
    case paymentCatalog(SyncPaymentCatalogPayload)
    case quickTemplate(SyncQuickTemplatePayload)
    case merchantCategoryRule(SyncMerchantCategoryRulePayload)
    case categoryOrder(SyncCategoryOrderPayload)
    case deletedEmpty
    case unknown(entityTypeRaw: String)
}

struct SyncEntityRecord: Codable, Equatable, Sendable {
    let entityTypeRaw: String
    let entityId: String
    let hlc: String
    let revision: Int64
    let baseRevision: Int64
    let isDeleted: Bool
    let createdAtMs: Int64
    let updatedAtMs: Int64
    let deletedAtMs: Int64?
    let updatedByDeviceId: String
    let resolvedConflictIds: [String]
    let payload: SyncEntityPayload

    var entityType: SyncEntityType? {
        SyncEntityType(rawValue: entityTypeRaw)
    }

    init(
        entityType: SyncEntityType,
        entityId: String,
        hlc: String,
        revision: Int64,
        baseRevision: Int64,
        isDeleted: Bool,
        createdAtMs: Int64,
        updatedAtMs: Int64,
        deletedAtMs: Int64? = nil,
        updatedByDeviceId: String,
        resolvedConflictIds: [String] = [],
        payload: SyncEntityPayload
    ) {
        self.entityTypeRaw = entityType.rawValue
        self.entityId = entityId
        self.hlc = hlc
        self.revision = revision
        self.baseRevision = baseRevision
        self.isDeleted = isDeleted
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
        self.deletedAtMs = deletedAtMs
        self.updatedByDeviceId = updatedByDeviceId
        self.resolvedConflictIds = resolvedConflictIds
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
        case entityTypeRaw = "entityType"
        case entityId
        case hlc
        case revision
        case baseRevision
        case isDeleted
        case createdAtMs
        case updatedAtMs
        case deletedAtMs
        case updatedByDeviceId
        case resolvedConflictIds
        case payload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.entityTypeRaw = try c.decode(String.self, forKey: .entityTypeRaw)
        self.entityId = try c.decode(String.self, forKey: .entityId)
        self.hlc = try c.decode(String.self, forKey: .hlc)
        self.revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 1
        self.baseRevision = try c.decodeIfPresent(Int64.self, forKey: .baseRevision) ?? 0
        self.isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        self.createdAtMs = try c.decodeIfPresent(Int64.self, forKey: .createdAtMs) ?? 0
        self.updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
        self.deletedAtMs = try c.decodeIfPresent(Int64.self, forKey: .deletedAtMs)
        self.updatedByDeviceId = try c.decodeIfPresent(String.self, forKey: .updatedByDeviceId) ?? ""
        self.resolvedConflictIds = try c.decodeIfPresent([String].self, forKey: .resolvedConflictIds) ?? []

        if !c.contains(.payload) {
            self.payload = .deletedEmpty
            return
        }
        if try c.decodeNil(forKey: .payload) {
            self.payload = .deletedEmpty
            return
        }

        guard let knownType = SyncEntityType(rawValue: entityTypeRaw) else {
            self.payload = .unknown(entityTypeRaw: entityTypeRaw)
            return
        }

        switch knownType {
        case .transaction:
            self.payload = .transaction(try c.decode(SyncTransactionPayload.self, forKey: .payload))
        case .budget:
            self.payload = .budget(try c.decode(SyncBudgetPayload.self, forKey: .payload))
        case .loan:
            self.payload = .loan(try c.decode(SyncLoanPayload.self, forKey: .payload))
        case .recurringRule:
            self.payload = .recurringRule(try c.decode(SyncRecurringRulePayload.self, forKey: .payload))
        case .customCategory:
            self.payload = .customCategory(try c.decode(SyncCustomCategoryPayload.self, forKey: .payload))
        case .billTag:
            self.payload = .billTag(try c.decode(SyncBillTagPayload.self, forKey: .payload))
        case .merchantAlias:
            self.payload = .merchantAlias(try c.decode(SyncMerchantAliasPayload.self, forKey: .payload))
        case .paymentCatalog:
            self.payload = .paymentCatalog(try c.decode(SyncPaymentCatalogPayload.self, forKey: .payload))
        case .quickTemplate:
            self.payload = .quickTemplate(try c.decode(SyncQuickTemplatePayload.self, forKey: .payload))
        case .merchantCategoryRule:
            self.payload = .merchantCategoryRule(try c.decode(SyncMerchantCategoryRulePayload.self, forKey: .payload))
        case .categoryOrder:
            self.payload = .categoryOrder(try c.decode(SyncCategoryOrderPayload.self, forKey: .payload))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entityTypeRaw, forKey: .entityTypeRaw)
        try c.encode(entityId, forKey: .entityId)
        try c.encode(hlc, forKey: .hlc)
        try c.encode(revision, forKey: .revision)
        try c.encode(baseRevision, forKey: .baseRevision)
        try c.encode(isDeleted, forKey: .isDeleted)
        try c.encode(createdAtMs, forKey: .createdAtMs)
        try c.encode(updatedAtMs, forKey: .updatedAtMs)
        try c.encodeIfPresent(deletedAtMs, forKey: .deletedAtMs)
        try c.encode(updatedByDeviceId, forKey: .updatedByDeviceId)
        if !resolvedConflictIds.isEmpty {
            try c.encode(resolvedConflictIds, forKey: .resolvedConflictIds)
        }
        switch payload {
        case .transaction(let p): try c.encode(p, forKey: .payload)
        case .budget(let p): try c.encode(p, forKey: .payload)
        case .loan(let p): try c.encode(p, forKey: .payload)
        case .recurringRule(let p): try c.encode(p, forKey: .payload)
        case .customCategory(let p): try c.encode(p, forKey: .payload)
        case .billTag(let p): try c.encode(p, forKey: .payload)
        case .merchantAlias(let p): try c.encode(p, forKey: .payload)
        case .paymentCatalog(let p): try c.encode(p, forKey: .payload)
        case .quickTemplate(let p): try c.encode(p, forKey: .payload)
        case .merchantCategoryRule(let p): try c.encode(p, forKey: .payload)
        case .categoryOrder(let p): try c.encode(p, forKey: .payload)
        case .deletedEmpty, .unknown: try c.encodeNil(forKey: .payload)
        }
    }
}

// MARK: - 云端文件路径与命名规范

enum SyncFileNaming {
    static func epochFileName(epoch: Int, hlcMs: Int64, deviceId: String) -> String {
        String(format: "epoch_%04d_%013lld_%@.llbin", epoch, hlcMs, deviceId)
    }

    static func opFileName(epoch: Int, hlcMs: Int64, deviceId: String, seq: Int64) -> String {
        String(format: "e%04d_%013lld_%@_%06lld.llbin", epoch, hlcMs, deviceId, seq)
    }

    static func snapshotFileName(epoch: Int, hlcMs: Int64, deviceId: String, id8: String) -> String {
        String(format: "e%04d_snap_%013lld_%@_%@.llbin", epoch, hlcMs, deviceId, id8)
    }

    static func deviceFileName(deviceId: String) -> String {
        "dev_\(deviceId).llbin"
    }

    static func backupFileName(date: Date, deviceId: String) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        return "backup_\(fmt.string(from: date))_\(deviceId)_v4.llbak"
    }

    /// 从 epoch 文件名中解析代际号（例：`epoch_0002_...llbin` -> 2）
    static func parseEpochNumber(from fileName: String) -> Int? {
        guard fileName.hasPrefix("epoch_"), fileName.hasSuffix(".llbin") else { return nil }
        let parts = fileName.dropLast(6).split(separator: "_")
        guard parts.count >= 2 else { return nil }
        return Int(parts[1])
    }

    /// 从 op 文件名解析 `(epoch, hlcMs, deviceId, seq)`
    static func parseOpFileName(_ fileName: String) -> (epoch: Int, hlcMs: Int64, deviceId: String, seq: Int64)? {
        guard fileName.hasPrefix("e"), fileName.hasSuffix(".llbin") else { return nil }
        let stem = String(fileName.dropLast(6))
        let parts = stem.split(separator: "_")
        guard parts.count >= 4,
              let epoch = Int(parts[0].dropFirst()),
              let hlcMs = Int64(parts[1]),
              let seq = Int64(parts.last!) else {
            return nil
        }
        let deviceId = parts[2..<(parts.count - 1)].joined(separator: "_")
        guard !deviceId.isEmpty else { return nil }
        return (epoch, hlcMs, deviceId, seq)
    }

    static func currentUtcMillis(_ date: Date = Date()) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }
}
