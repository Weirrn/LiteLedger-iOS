import Foundation

/// 支付平台识别结果
enum PaymentPlatform: String, CaseIterable, Codable, Identifiable, Sendable {
    case wechat = "WECHAT"
    case alipay = "ALIPAY"
    case unionPay = "UNIONPAY"
    case bank = "BANK"
    case unknown = "UNKNOWN"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wechat: return "微信支付"
        case .alipay: return "支付宝"
        case .unionPay: return "云闪付"
        case .bank: return "银行卡"
        case .unknown: return "支付凭证"
        }
    }

    var dedupNamespace: String {
        rawValue.lowercased()
    }

    static func fromQueryHint(_ raw: String?) -> PaymentPlatform? {
        guard let cleaned = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !cleaned.isEmpty else {
            return nil
        }
        switch cleaned {
        case "wechat", "wx", "weixin", "微信", "微信支付": return .wechat
        case "alipay", "zfb", "支付宝": return .alipay
        case "unionpay", "云闪付": return .unionPay
        case "bank", "银行", "银行卡": return .bank
        default: return nil
        }
    }
}

/// 交易页面状态判定
enum TransactionStatusHint: String, Codable, Sendable {
    case succeeded = "SUCCEEDED"
    case refunded = "REFUNDED"
    case pendingPayment = "PENDING_PAYMENT"
    case failedOrClosed = "FAILED_OR_CLOSED"
    case unknown = "UNKNOWN"

    var isBlocking: Bool {
        self == .pendingPayment || self == .failedOrClosed
    }
}

/// 快捷记账 / 识图统一输入来源
enum CaptureEntrySource: String, Codable, Sendable {
    case shortcutUrl = "SHORTCUT_URL"
    case clipboard = "CLIPBOARD"
    case photoLibrary = "PHOTO_LIBRARY"
    case camera = "CAMERA"
    case appIntent = "APP_INTENT"
    case autoFolder = "AUTO_FOLDER"
    case testSample = "TEST_SAMPLE"

    var shortLabel: String {
        switch self {
        case .shortcutUrl: return "快捷指令"
        case .clipboard: return "剪贴板导入"
        case .photoLibrary: return "相册识图"
        case .camera: return "拍照识图"
        case .appIntent: return "快捷指令"
        case .autoFolder: return "自动截屏"
        case .testSample: return "模拟测试"
        }
    }
}

/// 分类匹配命中层级（4 级智能分类）
enum CategoryMatchSource: String, Codable, Sendable {
    case userRule = "USER_RULE"
    case historyRecord = "HISTORY_RECORD"
    case localKeyword = "LOCAL_KEYWORD"
    case cloudAi = "CLOUD_AI"
    case fallback = "FALLBACK"
}

/// 统一账单采集输入（支持截图、快捷指令文本、剪贴板与 App Intent）
enum CaptureInput: Equatable, Sendable {
    case image(data: Data, source: CaptureEntrySource, requestId: String? = nil)
    case text(
        rawText: String,
        source: CaptureEntrySource,
        platformHint: PaymentPlatform? = nil,
        requestId: String? = nil,
        wasTruncated: Bool = false
    )
    case clipboardPrompt(requestId: String? = nil)

    var entrySource: CaptureEntrySource {
        switch self {
        case .image(_, let source, _): return source
        case .text(_, let source, _, _, _): return source
        case .clipboardPrompt: return .clipboard
        }
    }

    var requestId: String? {
        switch self {
        case .image(_, _, let req): return req
        case .text(_, _, _, let req, _): return req
        case .clipboardPrompt(let req): return req
        }
    }
}

/// 用户自定义的「商户 -> 分类」规则（存储在 PreferencesStore，零数据库迁移）
struct MerchantCategoryRule: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var normalizedMerchant: String
    var displayMerchant: String
    var transactionType: TransactionType
    var categoryId: String
    var updatedAt: Date

    init(
        id: String = UUID().uuidString,
        normalizedMerchant: String,
        displayMerchant: String,
        transactionType: TransactionType = .expense,
        categoryId: String,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.normalizedMerchant = normalizedMerchant
        self.displayMerchant = displayMerchant
        self.transactionType = transactionType
        self.categoryId = categoryId
        self.updatedAt = updatedAt
    }
}

/// 内置脱敏快捷记账测试样本（用于设置页测试与单元测试）
struct QuickCaptureTestSample: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let platform: PaymentPlatform
    let ocrText: String

    static let samples: [QuickCaptureTestSample] = [
        QuickCaptureTestSample(
            id: "wechat_coffee",
            title: "微信支付 · 普通消费",
            subtitle: "瑞幸咖啡 · 实付 ¥19.90 · 零钱",
            platform: .wechat,
            ocrText: """
            微信支付
            支付成功
            瑞幸咖啡(科技园店)
            ¥19.90
            当前状态 支付成功
            商品说明 生椰拿铁 大杯
            支付时间 2026-12-18 09:24:10
            支付方式 零钱
            交易单号 42000024992026121800112233
            """
        ),
        QuickCaptureTestSample(
            id: "alipay_coupon",
            title: "支付宝 · 优惠券实付",
            subtitle: "商品 ¥35.00 · 优惠 ¥7.00 · 实付 ¥28.00",
            platform: .alipay,
            ocrText: """
            支付宝
            支付成功
            收款方
            麦当劳餐厅
            商品金额：¥35.00
            优惠金额：-¥7.00
            实际支付：¥28.00
            付款方式：余额宝
            创建时间：2026-12-18 12:15:08
            订单号：202612182200148899001122
            """
        ),
        QuickCaptureTestSample(
            id: "wechat_refund",
            title: "微信支付 · 商家退款",
            subtitle: "京东自营 · 退款 ¥89.00",
            platform: .wechat,
            ocrText: """
            微信支付
            退款成功
            收款商户：京东自营
            退款金额：¥89.00
            原路退回至 零钱
            退款时间：2026-12-18 14:05:32
            交易单号：42000024992026121899887766
            """
        ),
        QuickCaptureTestSample(
            id: "wechat_transfer",
            title: "微信 · 好友转账（需核对类型）",
            subtitle: "转账 ¥200.00 · 提示核对支出或借还",
            platform: .wechat,
            ocrText: """
            微信转账
            已收钱
            转账给 张明
            ¥200.00
            转账时间 2026-12-18 13:40:00
            付款方式 零钱
            """
        ),
        QuickCaptureTestSample(
            id: "multi_amount_ambiguous",
            title: "多金额页面（歧义核对）",
            subtitle: "多个无锚点金额，提示人工确认",
            platform: .alipay,
            ocrText: """
            账单凭证
            商户名称：城市超市
            门店标价 ¥68.00
            会员价 ¥45.50
            2026-12-18 18:20:00
            """
        ),
        QuickCaptureTestSample(
            id: "payment_failed",
            title: "支付失败 / 待支付（自动拦截）",
            subtitle: "拦截异常交易，不生成有效账单",
            platform: .wechat,
            ocrText: """
            微信支付
            支付失败
            当前状态：余额不足，交易已关闭
            收款方：城市便利店
            ¥15.00
            """
        )
    ]
}
