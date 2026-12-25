import Foundation

// MARK: - 目录授权状态

enum FolderAuthorizationStatus: String, Codable, Equatable, Sendable {
    case notConfigured = "NOT_CONFIGURED"
    case authorized = "AUTHORIZED"
    case authorizationExpired = "AUTHORIZATION_EXPIRED"
    case folderMissing = "FOLDER_MISSING"
    case accessDenied = "ACCESS_DENIED"

    var label: String {
        switch self {
        case .notConfigured: return "未设置"
        case .authorized: return "正常"
        case .authorizationExpired: return "授权已失效"
        case .folderMissing: return "目录不存在"
        case .accessDenied: return "无访问权限"
        }
    }

    var needsAttention: Bool {
        switch self {
        case .authorizationExpired, .folderMissing, .accessDenied: return true
        case .notConfigured, .authorized: return false
        }
    }

    var guidanceMessage: String {
        switch self {
        case .notConfigured:
            return "请选择用于存放支付截图的文件夹（支持「我的 iPhone」或「iCloud 云盘」）。"
        case .authorized:
            return "已获得目录读取授权，打开轻记或回到前台时将自动检测新增支付截图。"
        case .authorizationExpired:
            return "目录访问授权已失效（常见于系统更新或 LiveContainer 重启/切换实例），已有待处理记录已安全保留，请重新授权该文件夹。"
        case .folderMissing:
            return "原识别文件夹已被移动或删除，已有待处理记录已安全保留，请重新选择识别目录。"
        case .accessDenied:
            return "当前无法访问该目录，请重新授权或改选「iCloud 云盘」中的文件夹，也可使用一次性手动导入。"
        }
    }
}

// MARK: - 截图保留与外部文件处理策略

enum ScreenshotRetentionPolicy: String, CaseIterable, Codable, Identifiable, Sendable {
    case immediate = "IMMEDIATE"
    case days7 = "DAYS_7"
    case days30 = "DAYS_30"
    case days90 = "DAYS_90"
    case permanent = "PERMANENT"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .immediate: return "入账后立即清理"
        case .days7: return "保留 7 天"
        case .days30: return "保留 30 天"
        case .days90: return "保留 90 天"
        case .permanent: return "永久保留"
        }
    }

    var shortSummary: String {
        switch self {
        case .immediate: return "确认入账后即清理截图"
        case .days7: return "入账 7 天后自动清理"
        case .days30: return "入账 30 天后自动清理"
        case .days90: return "入账 90 天后自动清理"
        case .permanent: return "长期保留交易凭证截图"
        }
    }

    var retentionDays: Int? {
        switch self {
        case .immediate: return 0
        case .days7: return 7
        case .days30: return 30
        case .days90: return 90
        case .permanent: return nil
        }
    }

    /// 计算给定入账时间对应的到期清理时刻（永久保留返回 nil）
    func expirationDate(from confirmedAt: Date) -> Date? {
        guard let days = retentionDays else { return nil }
        if days == 0 { return confirmedAt }
        return confirmedAt.addingTimeInterval(TimeInterval(days) * 86_400)
    }

    func isExpired(confirmedAt: Date, now: Date = Date()) -> Bool {
        guard let expiry = expirationDate(from: confirmedAt) else { return false }
        return now >= expiry
    }
}

/// 确认入账且内部凭证复制成功后，对外部识别目录原图的处理方式
enum ExternalSourceHandlingPolicy: String, CaseIterable, Codable, Identifiable, Sendable {
    case keepInFolder = "KEEP_IN_FOLDER"
    case moveToProcessedSubfolder = "MOVE_TO_PROCESSED"
    case deleteAfterImport = "DELETE_AFTER_IMPORT"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .keepInFolder: return "保留外部原图"
        case .moveToProcessedSubfolder: return "移至「已处理」子目录"
        case .deleteAfterImport: return "复制到轻记后清理外部原图"
        }
    }

    var detailDescription: String {
        switch self {
        case .keepInFolder:
            return "不改动外部文件夹内的任何文件；已处理截图按内容指纹自动跳过，不会重复识别。"
        case .moveToProcessedSubfolder:
            return "账单保存且凭证复制成功后，将对应截图移至授权目录内的「已处理」子文件夹，避免目录杂乱。"
        case .deleteAfterImport:
            return "账单保存且凭证安全复制到轻记后，校验文件内容指纹一致再删除外部原图，避免双份占用空间。"
        }
    }
}

// MARK: - 自动记账本地设置

struct AutoAccountingSettings: Codable, Equatable, Sendable {
    var isEnabled: Bool = false
    var autoScanOnForeground: Bool = true
    var autoPresentConfirmSheet: Bool = true
    var smartClassificationEnabled: Bool = true
    var duplicateDetectionEnabled: Bool = true
    var attachVoucherToBill: Bool = true
    var retentionPolicy: ScreenshotRetentionPolicy = .days7
    var externalSourceHandling: ExternalSourceHandlingPolicy = .keepInFolder

    var authorizedFolderName: String = ""
    var authorizedFolderDisplayHint: String = ""
    var isAuthorizedFolderUbiquitous: Bool = false
    var lastFolderVerifiedAt: Date? = nil
    var lastScanAt: Date? = nil
    var lastCleanupAt: Date? = nil
    /// 记录用户点击「稍后处理」时的待处理签名，防止短时间对同一批未变更数据反复弹窗
    var dismissedBatchSignature: String = ""
    var dismissedBatchAt: Date? = nil
}

// MARK: - 任务队列状态与持久化模型

enum AutoTaskStatus: String, Codable, Equatable, Sendable {
    case pending = "PENDING"
    case recognizing = "RECOGNIZING"
    case readyToConfirm = "READY_TO_CONFIRM"
    case needsReview = "NEEDS_REVIEW"
    case suspectedDuplicate = "SUSPECTED_DUPLICATE"
    case failed = "FAILED"
    case confirmed = "CONFIRMED"
    case ignored = "IGNORED"

    var label: String {
        switch self {
        case .pending: return "待识别"
        case .recognizing: return "识别中"
        case .readyToConfirm: return "待入账"
        case .needsReview: return "需要核对"
        case .suspectedDuplicate: return "疑似重复"
        case .failed: return "识别失败"
        case .confirmed: return "已入账"
        case .ignored: return "已忽略"
        }
    }

    var isActionablePending: Bool {
        switch self {
        case .readyToConfirm, .needsReview, .suspectedDuplicate, .failed:
            return true
        case .pending, .recognizing, .confirmed, .ignored:
            return false
        }
    }

    var isInProgress: Bool {
        self == .pending || self == .recognizing
    }

    var isTerminal: Bool {
        self == .confirmed || self == .ignored
    }
}

enum AutoDuplicateSourceKind: String, Codable, Equatable, Sendable {
    case existingLedger = "EXISTING_LEDGER"
    case currentBatch = "CURRENT_BATCH"
    case pendingQueue = "PENDING_QUEUE"

    var badgeLabel: String {
        switch self {
        case .existingLedger: return "已有账单"
        case .currentBatch: return "本批次重复"
        case .pendingQueue: return "待处理重复"
        }
    }
}

struct AutoDuplicateAlert: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let sourceKind: AutoDuplicateSourceKind
    let relatedTransactionUid: String?
    let relatedTaskId: String?
    let title: String
    let amountCents: Int64
    let timestamp: Date?
    let reasons: [String]
    let isHighConfidence: Bool

    init(
        id: String = UUID().uuidString,
        sourceKind: AutoDuplicateSourceKind,
        relatedTransactionUid: String? = nil,
        relatedTaskId: String? = nil,
        title: String,
        amountCents: Int64,
        timestamp: Date? = nil,
        reasons: [String],
        isHighConfidence: Bool
    ) {
        self.id = id
        self.sourceKind = sourceKind
        self.relatedTransactionUid = relatedTransactionUid
        self.relatedTaskId = relatedTaskId
        self.title = title
        self.amountCents = amountCents
        self.timestamp = timestamp
        self.reasons = reasons
        self.isHighConfidence = isHighConfidence
    }
}

/// 持久化候选交易草稿（不存储明文交易单号、银行卡号或完整原始支付文本，保护本机与日志隐私）
struct PersistedRecognizedDraft: Codable, Equatable, Sendable {
    var amountCents: Int64
    var type: TransactionType
    var merchant: String
    var categoryId: String
    var categoryName: String
    var subCategory: String?
    var paymentMethod: String
    var fundingSource: String
    var transactionContent: String
    var tags: [String]
    var transactionDate: Date
    var timeSource: TransactionTimeSource
    var originalAmountCents: Int64
    var discountCents: Int64
    var remark: String
    var counterparty: String
    /// 仅保存脱敏哈希后的单号指纹（如 wechat:1a2b3c4d），不存明文完整交易单号
    var transactionIdHash: String?
    var textFingerprint: String
    var confidence: Double
    var needsReview: Bool
    var uncertainFields: [String]
    var paymentPlatform: PaymentPlatform
    var statusHint: TransactionStatusHint
    var categoryMatchSource: CategoryMatchSource
    var specialScenarioNotice: String?
    var rememberMerchantRule: Bool

    init(from draft: RecognizedTransactionDraft, textFingerprint: String, fallbackDate: Date) {
        self.amountCents = draft.amountCents
        self.type = draft.type
        self.merchant = draft.merchant
        self.categoryId = draft.categoryId
        self.categoryName = draft.categoryName
        self.subCategory = draft.subCategory
        self.paymentMethod = draft.paymentMethod
        self.fundingSource = draft.fundingSource
        self.transactionContent = draft.transactionContent
        self.tags = draft.tags
        self.transactionDate = draft.transactionDate ?? fallbackDate
        self.timeSource = draft.timeSource
        self.originalAmountCents = draft.originalAmountCents
        self.discountCents = draft.discountCents
        self.remark = draft.remark
        self.counterparty = draft.counterparty
        if let rawTxId = draft.transactionId {
            self.transactionIdHash = TextNormalizer.computeTransactionIdHash(
                platform: draft.paymentPlatform,
                transactionId: rawTxId
            )
        } else {
            self.transactionIdHash = nil
        }
        self.textFingerprint = textFingerprint
        self.confidence = draft.confidence
        self.needsReview = draft.needsReview
        self.uncertainFields = draft.uncertainFields
        self.paymentPlatform = draft.paymentPlatform
        self.statusHint = draft.statusHint
        self.categoryMatchSource = draft.categoryMatchSource
        self.specialScenarioNotice = draft.specialScenarioNotice
        self.rememberMerchantRule = false
    }

    func toRecognizedDraft(id: String) -> RecognizedTransactionDraft {
        RecognizedTransactionDraft(
            id: id,
            amountCents: amountCents,
            type: type,
            merchant: merchant,
            categoryId: categoryId,
            categoryName: categoryName,
            subCategory: subCategory,
            paymentMethod: paymentMethod,
            fundingSource: fundingSource,
            transactionContent: transactionContent,
            tags: tags,
            transactionDate: transactionDate,
            originalAmountCents: originalAmountCents,
            discountCents: discountCents,
            remark: remark,
            counterparty: counterparty,
            transactionId: nil,
            confidence: confidence,
            needsReview: needsReview,
            uncertainFields: uncertainFields,
            selectedForSave: true,
            duplicateMatches: [],
            paymentPlatform: paymentPlatform,
            statusHint: statusHint,
            categoryMatchSource: categoryMatchSource,
            entrySource: .autoFolder,
            timeSource: timeSource,
            specialScenarioNotice: specialScenarioNotice
        )
    }

    /// 判断草稿是否具备可直接安全入账的关键字段
    var isCompleteForSafeConfirm: Bool {
        guard amountCents > 0 else { return false }
        let blockingUncertain: Set<String> = ["amount", "merchant", "type"]
        if uncertainFields.contains(where: { blockingUncertain.contains($0) }) {
            return false
        }
        if merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if statusHint.isBlocking {
            return false
        }
        return true
    }
}

struct AutoAccountingTask: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var sourceFileIdentifier: String
    var sourceFileName: String
    var fileContentSha256: String
    var fileSizeBytes: Int64
    var capturedAt: Date?
    var capturedTimeSource: TransactionTimeSource
    var discoveredAt: Date
    var recognizedAt: Date?
    var status: AutoTaskStatus
    var draft: PersistedRecognizedDraft?
    var duplicateAlerts: [AutoDuplicateAlert]
    var isSelectedForConfirm: Bool
    var confidence: Double
    var recognitionSourceLabel: String
    var failureReason: String?
    var linkedTransactionUid: String?
    var stagingImageName: String?
    var voucherStoredPath: String?
    var externalRelativePath: String?
    var externalHandled: Bool
    var confirmedAt: Date?
    var cleanedAt: Date?
    var batchId: String

    init(
        id: String = UUID().uuidString,
        sourceFileIdentifier: String,
        sourceFileName: String,
        fileContentSha256: String,
        fileSizeBytes: Int64,
        capturedAt: Date?,
        capturedTimeSource: TransactionTimeSource,
        discoveredAt: Date = Date(),
        recognizedAt: Date? = nil,
        status: AutoTaskStatus = .pending,
        draft: PersistedRecognizedDraft? = nil,
        duplicateAlerts: [AutoDuplicateAlert] = [],
        isSelectedForConfirm: Bool = false,
        confidence: Double = 0,
        recognitionSourceLabel: String = "",
        failureReason: String? = nil,
        linkedTransactionUid: String? = nil,
        stagingImageName: String? = nil,
        voucherStoredPath: String? = nil,
        externalRelativePath: String? = nil,
        externalHandled: Bool = false,
        confirmedAt: Date? = nil,
        cleanedAt: Date? = nil,
        batchId: String = UUID().uuidString
    ) {
        self.id = id
        self.sourceFileIdentifier = sourceFileIdentifier
        self.sourceFileName = sourceFileName
        self.fileContentSha256 = fileContentSha256
        self.fileSizeBytes = fileSizeBytes
        self.capturedAt = capturedAt
        self.capturedTimeSource = capturedTimeSource
        self.discoveredAt = discoveredAt
        self.recognizedAt = recognizedAt
        self.status = status
        self.draft = draft
        self.duplicateAlerts = duplicateAlerts
        self.isSelectedForConfirm = isSelectedForConfirm
        self.confidence = confidence
        self.recognitionSourceLabel = recognitionSourceLabel
        self.failureReason = failureReason
        self.linkedTransactionUid = linkedTransactionUid
        self.stagingImageName = stagingImageName
        self.voucherStoredPath = voucherStoredPath
        self.externalRelativePath = externalRelativePath
        self.externalHandled = externalHandled
        self.confirmedAt = confirmedAt
        self.cleanedAt = cleanedAt
        self.batchId = batchId
    }

    var canSafelyDefaultSelect: Bool {
        status == .readyToConfirm
            && duplicateAlerts.isEmpty
            && (draft?.isCompleteForSafeConfirm ?? false)
    }

    var canBeSelectedByUser: Bool {
        switch status {
        case .readyToConfirm, .needsReview, .suspectedDuplicate:
            return (draft?.amountCents ?? 0) > 0
        default:
            return false
        }
    }

    var hasRiskWarning: Bool {
        status == .needsReview || status == .suspectedDuplicate || !duplicateAlerts.isEmpty
    }
}

// MARK: - 凭证生命周期记录

enum AutoVoucherStatus: String, Codable, Equatable, Sendable {
    case active = "ACTIVE"
    case cleanedByPolicy = "CLEANED_BY_POLICY"
    case removedByUser = "REMOVED_BY_USER"
    case missingOnDisk = "MISSING_ON_DISK"

    var label: String {
        switch self {
        case .active: return "已关联凭证"
        case .cleanedByPolicy: return "已按保留策略清理"
        case .removedByUser: return "已手动移除"
        case .missingOnDisk: return "本地凭证文件已失效"
        }
    }
}

struct AutoVoucherRecord: Codable, Identifiable, Equatable, Sendable {
    let transactionUid: String
    let taskId: String
    var voucherStoredPath: String?
    let fileContentSha256: String
    var externalRelativePath: String?
    let confirmedAt: Date
    var isPinnedPermanent: Bool
    var status: AutoVoucherStatus
    var cleanedAt: Date?
    var fileSizeBytes: Int64

    var id: String { transactionUid }

    func isEligibleForPolicyCleanup(policy: ScreenshotRetentionPolicy, now: Date = Date()) -> Bool {
        guard status == .active, !isPinnedPermanent else { return false }
        return policy.isExpired(confirmedAt: confirmedAt, now: now)
    }
}

// MARK: - 进度与执行报告模型

struct AutoAccountingProgress: Equatable, Sendable {
    var isScanning: Bool = false
    var isRecognizing: Bool = false
    var totalCount: Int = 0
    var completedCount: Int = 0
    var downloadingICloudCount: Int = 0
    var startedAt: Date? = nil

    var isActive: Bool {
        isScanning || isRecognizing
    }

    var fraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalCount)))
    }
}

struct AutoAccountingCleanupPreview: Equatable, Sendable {
    let expiredVoucherCount: Int
    let expiredVoucherBytes: Int64
    let staleStagingCount: Int
    let staleStagingBytes: Int64
    let pinnedVoucherCount: Int

    var totalCleanableCount: Int { expiredVoucherCount + staleStagingCount }
    var totalCleanableBytes: Int64 { expiredVoucherBytes + staleStagingBytes }
}

struct AutoAccountingCleanupReport: Equatable, Sendable {
    let cleanedVouchersCount: Int
    let cleanedExternalFilesCount: Int
    let cleanedStagingCount: Int
    let freedBytes: Int64
    let failedExternalCount: Int
}

struct AutoAccountingBatchCommitReport: Equatable, Sendable {
    let confirmedTransactionUids: [String]
    let failedTaskIds: [String]
    let failureMessages: [String]
    let externalActionFailures: Int
}

struct AutoAccountingStorageStats: Equatable, Sendable {
    let activeVoucherCount: Int
    let pinnedVoucherCount: Int
    let voucherBytes: Int64
    let stagingCount: Int
    let stagingBytes: Int64

    var totalBytes: Int64 { voucherBytes + stagingBytes }
}
