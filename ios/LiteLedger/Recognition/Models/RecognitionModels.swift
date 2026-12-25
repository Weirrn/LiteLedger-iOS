import Foundation

enum RecognitionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case smart = "SMART"
    case offlineOnly = "OFFLINE_ONLY"
    case cloudAI = "CLOUD_AI"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .smart: return "智能识别"
        case .offlineOnly: return "纯离线识别"
        case .cloudAI: return "AI 在线识别"
        }
    }

    var description: String {
        switch self {
        case .smart:
            return "优先 Apple Vision 本地离线识别；仅在结果不完整且已配置 API Key 时调用云端 AI"
        case .offlineOnly:
            return "仅使用 Apple Vision 中文 OCR 与本地规则，禁止上传任何图片或文本"
        case .cloudAI:
            return "主动使用云端多模态 AI 解析复杂小票、长账单与多笔交易；异常时可自动降级本地"
        }
    }
}

struct AiModelPreset: Identifiable, Hashable, Sendable {
    let modelId: String
    let label: String
    var id: String { modelId }
}

enum AiProviderType: String, CaseIterable, Identifiable, Codable, Sendable {
    case volcengineArk = "VOLCENGINE_ARK"
    case aliyunBailian = "ALIYUN_BAILIAN"
    case openAICompatible = "OPENAI_COMPATIBLE"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .volcengineArk: return "火山方舟"
        case .aliyunBailian: return "阿里云百炼"
        case .openAICompatible: return "自定义 OpenAI 兼容"
        }
    }

    var defaultBaseUrl: String {
        switch self {
        case .volcengineArk: return "https://ark.cn-beijing.volces.com/api/v3"
        case .aliyunBailian: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .openAICompatible: return ""
        }
    }

    var defaultModelId: String {
        switch self {
        case .volcengineArk: return "doubao-seed-2-1-lite-260915"
        case .aliyunBailian: return "qwen-vl-plus"
        case .openAICompatible: return ""
        }
    }

    var presetModels: [AiModelPreset] {
        switch self {
        case .volcengineArk:
            return [
                AiModelPreset(modelId: "doubao-seed-2-1-lite-260915", label: "Doubao Seed 2.1 Lite（默认推荐）"),
                AiModelPreset(modelId: "doubao-seed-2-0-mini-260428", label: "Doubao Seed 2.0 Mini（低成本）")
            ]
        case .aliyunBailian:
            return [
                AiModelPreset(modelId: "qwen-vl-plus", label: "Qwen VL Plus（视觉理解）"),
                AiModelPreset(modelId: "qwen2.5-vl-7b-instruct", label: "Qwen 2.5 VL 7B（轻量）")
            ]
        case .openAICompatible:
            return []
        }
    }

    var supportsThinkingToggle: Bool {
        self == .volcengineArk
    }
}

struct ProviderEndpointConfig: Codable, Hashable, Sendable {
    var baseUrl: String
    var modelId: String
    var timeoutSeconds: Int
    var disableThinking: Bool

    static func defaultConfig(for provider: AiProviderType) -> ProviderEndpointConfig {
        ProviderEndpointConfig(
            baseUrl: provider.defaultBaseUrl,
            modelId: provider.defaultModelId,
            timeoutSeconds: 35,
            disableThinking: true
        )
    }
}

struct TokenUsageStats: Codable, Hashable, Sendable {
    var totalCalls: Int64 = 0
    var totalPromptTokens: Int64 = 0
    var totalCompletionTokens: Int64 = 0

    var totalTokens: Int64 { totalPromptTokens + totalCompletionTokens }
}

struct TokenUsageInfo: Sendable {
    let promptTokens: Int
    let completionTokens: Int
    var totalTokens: Int { promptTokens + completionTokens }
}

struct AiRecognitionConfig: Codable, Sendable {
    var recognitionMode: RecognitionMode = .smart
    var cloudAiEnabled: Bool = false
    var autoFallbackToLocal: Bool = true
    var preferOcrTextForAi: Bool = true
    var cloudImageConsentAccepted: Bool = false
    var activeProvider: AiProviderType = .volcengineArk
    var providerConfigs: [String: ProviderEndpointConfig] = Dictionary(
        uniqueKeysWithValues: AiProviderType.allCases.map { ($0.rawValue, ProviderEndpointConfig.defaultConfig(for: $0)) }
    )
    var usageStats: TokenUsageStats = TokenUsageStats()

    func endpoint(for provider: AiProviderType) -> ProviderEndpointConfig {
        providerConfigs[provider.rawValue] ?? ProviderEndpointConfig.defaultConfig(for: provider)
    }

    func currentEndpoint() -> ProviderEndpointConfig {
        endpoint(for: activeProvider)
    }
}

// MARK: - 坐标感知 OCR 结构

struct OcrBoundingBox: Sendable {
    let left: Int
    let top: Int
    let right: Int
    let bottom: Int

    var width: Int { max(0, right - left) }
    var height: Int { max(0, bottom - top) }
    var centerX: Int { (left + right) / 2 }
    var centerY: Int { (top + bottom) / 2 }
}

/// 交易时间来源（区分截图明确解析与采集时间回退，用于确认页核对提示）
enum TransactionTimeSource: String, Codable, Hashable, Sendable {
    case ocrExtracted = "OCR_EXTRACTED"
    case filenameTimestamp = "FILENAME_TIMESTAMP"
    case fileCreationDate = "FILE_CREATION_DATE"
    case fallbackCurrentTime = "FALLBACK_CURRENT_TIME"

    var displayHint: String? {
        switch self {
        case .ocrExtracted: return nil
        case .filenameTimestamp: return "时间取自截图采集时间，请核对"
        case .fileCreationDate: return "时间取自文件创建时间，请核对"
        case .fallbackCurrentTime: return "未识别到交易时间，请核对"
        }
    }
}

struct OcrTextLine: Sendable {
    let text: String
    let boundingBox: OcrBoundingBox?
    let confidence: Float?
}

struct OcrDocument: Sendable {
    let fullText: String
    let lines: [OcrTextLine]
    let imageWidth: Int
    let imageHeight: Int
    let segmentCount: Int

    init(
        fullText: String,
        lines: [OcrTextLine] = [],
        imageWidth: Int = 0,
        imageHeight: Int = 0,
        segmentCount: Int = 1
    ) {
        self.fullText = fullText
        if lines.isEmpty {
            self.lines = fullText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { OcrTextLine(text: $0, boundingBox: nil, confidence: nil) }
        } else {
            self.lines = lines
        }
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.segmentCount = segmentCount
    }
}

enum RecognitionSource: String, Sendable {
    case localOcr = "本地 Vision OCR 识别"
    case shortcutLocal = "快捷指令本地解析"
    case cloudAiText = "AI 文本智能识别"
    case cloudAiVision = "AI 视觉智能识别"
    case localFallback = "本地识别（AI 降级）"
}

enum RecognitionStage: String, Sendable {
    case preprocessing = "正在预处理图片与方向校正…"
    case localOcr = "正在使用 Apple Vision 本地中文 OCR…"
    case localParsing = "正在解析金额、商户与交易时间…"
    case cloudAiText = "正在调用云端 AI 解析脱敏文本…"
    case cloudAiVision = "正在调用云端多模态 AI 解析图片…"
}

struct DuplicateMatchInfo: Identifiable, Equatable, Sendable {
    let existingTransaction: TransactionSnapshot
    let matchReasons: [String]
    let isHighConfidenceDuplicate: Bool

    var id: String { existingTransaction.uid }
}

/// 识图草稿 DTO（严禁直接写入 SwiftData，必须经用户在确认页核对后再保存）
struct RecognizedTransactionDraft: Identifiable, Sendable {
    let id: String
    var amountCents: Int64
    var currency: String
    var type: TransactionType
    var merchant: String
    var categoryId: String
    var categoryName: String
    var subCategory: String?
    var paymentMethod: String
    var fundingSource: String
    var transactionContent: String
    var tags: [String] = []
    var transactionDate: Date?
    var originalAmountCents: Int64
    var discountCents: Int64
    var remark: String
    var counterparty: String
    var transactionId: String?
    var confidence: Double
    var needsReview: Bool
    var uncertainFields: [String]
    var selectedForSave: Bool
    var duplicateMatches: [DuplicateMatchInfo]
    var paymentPlatform: PaymentPlatform
    var statusHint: TransactionStatusHint
    var categoryMatchSource: CategoryMatchSource
    var entrySource: CaptureEntrySource
    var timeSource: TransactionTimeSource
    var specialScenarioNotice: String?

    init(
        id: String = UUID().uuidString,
        amountCents: Int64,
        currency: String = "CNY",
        type: TransactionType = .expense,
        merchant: String = "",
        categoryId: String = "other",
        categoryName: String = "其他",
        subCategory: String? = nil,
        paymentMethod: String = "",
        fundingSource: String = "",
        transactionContent: String = "",
        tags: [String] = [],
        transactionDate: Date? = nil,
        originalAmountCents: Int64 = 0,
        discountCents: Int64 = 0,
        remark: String = "",
        counterparty: String = "",
        transactionId: String? = nil,
        confidence: Double = 0.0,
        needsReview: Bool = false,
        uncertainFields: [String] = [],
        selectedForSave: Bool = true,
        duplicateMatches: [DuplicateMatchInfo] = [],
        paymentPlatform: PaymentPlatform = .unknown,
        statusHint: TransactionStatusHint = .unknown,
        categoryMatchSource: CategoryMatchSource = .fallback,
        entrySource: CaptureEntrySource = .photoLibrary,
        timeSource: TransactionTimeSource = .ocrExtracted,
        specialScenarioNotice: String? = nil
    ) {
        self.id = id
        self.amountCents = amountCents
        self.currency = currency
        self.type = type
        self.merchant = merchant
        self.categoryId = categoryId
        self.categoryName = categoryName
        self.subCategory = subCategory
        self.paymentMethod = paymentMethod
        self.fundingSource = fundingSource
        self.transactionContent = transactionContent
        self.tags = tags
        self.transactionDate = transactionDate
        self.originalAmountCents = originalAmountCents
        self.discountCents = discountCents
        self.remark = remark
        self.counterparty = counterparty
        self.transactionId = transactionId
        self.confidence = confidence
        self.needsReview = needsReview
        self.uncertainFields = uncertainFields
        self.selectedForSave = selectedForSave
        self.duplicateMatches = duplicateMatches
        self.paymentPlatform = paymentPlatform
        self.statusHint = statusHint
        self.categoryMatchSource = categoryMatchSource
        self.entrySource = entrySource
        self.timeSource = timeSource
        self.specialScenarioNotice = specialScenarioNotice
    }
}

struct BillRecognitionResult: Sendable {
    var isBill: Bool
    var transactions: [RecognizedTransactionDraft]
    var warnings: [String]
    var source: RecognitionSource
    var imageHash: String
    var rawOcrText: String
    var reliabilityScore: Double
    var fallbackReason: String?
    var tokenUsage: TokenUsageInfo?
    var paymentFailedDetected: Bool
    var maskedFields: [String]
    var fromCache: Bool
    var textFingerprint: String = ""
    var paymentPlatform: PaymentPlatform = .unknown
    var statusHint: TransactionStatusHint = .unknown
    var entrySource: CaptureEntrySource = .photoLibrary

    var hasNeedsReview: Bool {
        !isBill || transactions.isEmpty || transactions.contains(where: { $0.needsReview || $0.amountCents <= 0 })
    }
}

struct AiConnectionTestResult: Sendable {
    let success: Bool
    let message: String
    let latencyMs: Int
    let tokenUsage: TokenUsageInfo?
}

enum AiProviderError: LocalizedError, Sendable {
    case invalidEndpoint(String)
    case authError(String)
    case httpError(Int, String)
    case invalidResponse(String)
    case networkError(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let msg),
             .authError(let msg),
             .invalidResponse(let msg),
             .networkError(let msg):
            return msg
        case .httpError(let code, let msg):
            return "服务返回 HTTP \(code)：\(msg)"
        }
    }
}
