import Foundation
import SwiftUI

/// 7 种标准账务类型（严格区分资金流向与消费/预算口径，与 Android TransactionType 完全一致）
enum TransactionType: String, CaseIterable, Codable, Identifiable, Sendable {
    case expense = "EXPENSE"
    case income = "INCOME"
    case lend = "LEND"
    case lendRepay = "LEND_REPAY"
    case borrow = "BORROW"
    case borrowRepay = "BORROW_REPAY"
    case refund = "REFUND"

    var id: String { rawValue }

    var cashFlowDirection: CashFlowDirection {
        switch self {
        case .expense, .lend, .borrowRepay: return .out
        case .income, .lendRepay, .borrow, .refund: return .in
        }
    }

    var displayLabel: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .lend: return "借出/垫付"
        case .lendRepay: return "收回借款"
        case .borrow: return "向人借入"
        case .borrowRepay: return "归还借款"
        case .refund: return "商家退款"
        }
    }

    var shortBadge: String? {
        switch self {
        case .lend: return "借出"
        case .lendRepay: return "收回"
        case .borrow: return "借入"
        case .borrowRepay: return "还款"
        case .refund: return "退款"
        case .expense, .income: return nil
        }
    }
}

enum CashFlowDirection: String, Codable, Sendable {
    case out = "OUT"
    case `in` = "IN"
    case `internal` = "INTERNAL"

    var displayLabel: String {
        switch self {
        case .in: return "流入"
        case .out: return "流出"
        case .internal: return "内部"
        }
    }
}

enum LoanDirection: String, CaseIterable, Codable, Identifiable, Sendable {
    case lend = "LEND"       // 借给别人 -> 待收
    case borrow = "BORROW"   // 向别人借 -> 待还

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .lend: return "借出 / 垫付"
        case .borrow: return "向人借入"
        }
    }
}

enum LoanStatus: String, Codable, Sendable {
    case open = "OPEN"
    case settled = "SETTLED"
}

enum TransactionSource: String, Codable, Sendable {
    case manual = "MANUAL"
    case ocr = "OCR"
    case notification = "NOTIFICATION"
    case recurring = "RECURRING"
    case template = "TEMPLATE"
    case `import` = "IMPORT"

    var displayLabel: String {
        switch self {
        case .ocr: return "AI 识图记账"
        case .notification: return "支付通知确认"
        case .recurring: return "周期账单入账"
        case .template: return "模板快记"
        case .import: return "账单导入"
        case .manual: return "手动记账"
        }
    }

    var badgeLabel: String? {
        switch self {
        case .ocr: return "识图"
        case .notification: return "通知"
        case .recurring: return "周期"
        case .template: return "快记"
        case .manual, .import: return nil
        }
    }

    var sfSymbol: String {
        switch self {
        case .ocr: return "sparkles"
        case .notification: return "bell.fill"
        case .recurring: return "repeat"
        case .template: return "bolt.fill"
        case .import: return "square.and.arrow.down"
        case .manual: return "pencil"
        }
    }
}

enum AnalyticsPeriod: String, CaseIterable, Identifiable, Sendable {
    case day = "DAY"
    case week = "WEEK"
    case month = "MONTH"
    case year = "YEAR"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        case .year: return "年"
        }
    }
}

// MARK: - 支付方式默认列表

enum PaymentMethodDefaults {
    static let all: [String] = ["支付宝", "微信支付", "云闪付", "Apple Pay", "银行卡", "现金"]
    static let sources = ["零钱", "零钱通", "支付宝余额", "余额宝", "花呗", "信用卡", "储蓄卡", "现金"]

    static func split(_ method: String, source: String?) -> (method: String, source: String) {
        if let source { return (method, source) }
        switch method {
        case "零钱", "零钱通", "微信零钱": return ("微信支付", method)
        case "支付宝余额", "余额宝", "花呗": return ("支付宝", method)
        case "现金": return ("现金", method)
        default:
            if ["储蓄卡", "借记卡", "信用卡"].contains(where: { method.contains($0) }) {
                return ("", method)
            }
            return (method, "")
        }
    }
}

// MARK: - 分类与 SF Symbols / Emoji 目录

struct CategoryIconOption: Identifiable, Hashable, Sendable {
    let key: String
    let label: String
    let sfSymbol: String

    var id: String { key }
}

enum CategoryIconCatalog {
    static let emojiPrefix = "emoji:"

    static let options: [CategoryIconOption] = [
        CategoryIconOption(key: "category", label: "通用", sfSymbol: "square.grid.2x2.fill"),
        CategoryIconOption(key: "kitchen", label: "下厨", sfSymbol: "frying.pan.fill"),
        CategoryIconOption(key: "restaurant", label: "美食", sfSymbol: "fork.knife"),
        CategoryIconOption(key: "fastfood", label: "零食", sfSymbol: "takeoutbag.and.cup.and.straw.fill"),
        CategoryIconOption(key: "cafe", label: "饮品", sfSymbol: "cup.and.saucer.fill"),
        CategoryIconOption(key: "subway", label: "通勤", sfSymbol: "tram.fill"),
        CategoryIconOption(key: "car", label: "汽车", sfSymbol: "car.fill"),
        CategoryIconOption(key: "shopping", label: "购物", sfSymbol: "bag.fill"),
        CategoryIconOption(key: "cart", label: "日用", sfSymbol: "cart.fill"),
        CategoryIconOption(key: "checkroom", label: "服饰", sfSymbol: "tshirt.fill"),
        CategoryIconOption(key: "beauty", label: "美妆", sfSymbol: "sparkles"),
        CategoryIconOption(key: "home", label: "居家", sfSymbol: "house.fill"),
        CategoryIconOption(key: "water", label: "水电", sfSymbol: "drop.fill"),
        CategoryIconOption(key: "phone", label: "通讯", sfSymbol: "iphone"),
        CategoryIconOption(key: "devices", label: "数码", sfSymbol: "laptopcomputer"),
        CategoryIconOption(key: "medical", label: "医疗", sfSymbol: "cross.case.fill"),
        CategoryIconOption(key: "fitness", label: "运动", sfSymbol: "figure.run"),
        CategoryIconOption(key: "game", label: "游戏", sfSymbol: "gamecontroller.fill"),
        CategoryIconOption(key: "movie", label: "影音", sfSymbol: "film.fill"),
        CategoryIconOption(key: "music", label: "音乐", sfSymbol: "music.note"),
        CategoryIconOption(key: "school", label: "学习", sfSymbol: "graduationcap.fill"),
        CategoryIconOption(key: "book", label: "阅读", sfSymbol: "book.fill"),
        CategoryIconOption(key: "flight", label: "旅行", sfSymbol: "airplane"),
        CategoryIconOption(key: "pets", label: "宠物", sfSymbol: "pawprint.fill"),
        CategoryIconOption(key: "baby", label: "母婴", sfSymbol: "figure.and.child.holdinghands"),
        CategoryIconOption(key: "gift", label: "人情", sfSymbol: "gift.fill"),
        CategoryIconOption(key: "favorite", label: "爱好", sfSymbol: "heart.fill"),
        CategoryIconOption(key: "payments", label: "薪资", sfSymbol: "banknote.fill"),
        CategoryIconOption(key: "work", label: "副业", sfSymbol: "briefcase.fill"),
        CategoryIconOption(key: "savings", label: "黄金", sfSymbol: "bitcoinsign.circle.fill"),
        CategoryIconOption(key: "trending", label: "基金", sfSymbol: "chart.line.uptrend.xyaxis"),
        CategoryIconOption(key: "build", label: "维修", sfSymbol: "wrench.and.screwdriver.fill"),
        CategoryIconOption(key: "sparkle", label: "其他", sfSymbol: "wand.and.stars")
    ]

    static let quickEmojis: [String] = [
        "🍜", "☕", "🧋", "🍰", "🛒", "🚕", "🏠", "🎮",
        "🎬", "🎵", "📚", "✈️", "🐱", "🐶", "💄", "👕",
        "📱", "💊", "🏋️", "🎁", "🧧", "💰", "🪙", "📈"
    ]

    static func encodeCustomSymbolKey(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "category" }
        let limited = String(cleaned.prefix(2))
        return emojiPrefix + limited
    }

    static func extractCustomSymbol(from key: String) -> String? {
        guard key.hasPrefix(emojiPrefix) else { return nil }
        let content = String(key.dropFirst(emojiPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return content.isEmpty ? nil : content
    }

    static func sfSymbol(for key: String) -> String {
        options.first(where: { $0.key == key })?.sfSymbol ?? "square.grid.2x2.fill"
    }
}

enum CategoryColorCatalog {
    static let hexOptions: [Int64] = [
        0xFFEA580C, // 暖橙
        0xFF006D5B, // 翡翠
        0xFF2563EB, // 蓝
        0xFFD946EF, // 洋红
        0xFF7C3AED, // 紫
        0xFFE11D48, // 玫瑰红
        0xFF0D9488, // 青绿
        0xFFD97706, // 琥珀金
        0xFF16A34A, // 翠绿
        0xFF0284C7, // 天蓝
        0xFF4F46E5, // 靛蓝
        0xFF64748B  // 石板灰
    ]
}

struct LedgerCategory: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let type: TransactionType
    let iconKey: String
    let colorHex: Int64
    let isCustom: Bool

    var sfSymbol: String { CategoryIconCatalog.sfSymbol(for: iconKey) }
    var customEmoji: String? { CategoryIconCatalog.extractCustomSymbol(from: iconKey) }
    var color: Color { Color(argbHexSigned: colorHex) }
}

struct CustomCategoryDef: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let type: String
    let iconKey: String
    let colorHex: Int64

    func toLedgerCategory() -> LedgerCategory {
        LedgerCategory(
            id: id,
            name: name,
            type: type == TransactionType.income.rawValue ? .income : .expense,
            iconKey: iconKey,
            colorHex: colorHex,
            isCustom: true
        )
    }
}

struct BillTagDef: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let colorHex: Int64

    var color: Color { Color(argbHexSigned: colorHex) }

    static let defaults: [BillTagDef] = [
        BillTagDef(id: "tag_reimburse", name: "可报销", colorHex: 0xFF2563EB),
        BillTagDef(id: "tag_trip", name: "出差", colorHex: 0xFF0D9488),
        BillTagDef(id: "tag_essential", name: "刚需", colorHex: 0xFF006D5B),
        BillTagDef(id: "tag_party", name: "聚餐", colorHex: 0xFFEA580C),
        BillTagDef(id: "tag_online", name: "网购", colorHex: 0xFFD946EF),
        BillTagDef(id: "tag_impulse", name: "冲动消费", colorHex: 0xFFE11D48)
    ]
}

enum CategoryCatalog {
    static let defaultExpenseCategories: [LedgerCategory] = [
        LedgerCategory(id: "food_homemade", name: "自做", type: .expense, iconKey: "kitchen", colorHex: 0xFFF59E0B, isCustom: false),
        LedgerCategory(id: "food_takeout", name: "餐饮", type: .expense, iconKey: "restaurant", colorHex: 0xFFEA580C, isCustom: false),
        LedgerCategory(id: "transport", name: "交通", type: .expense, iconKey: "subway", colorHex: 0xFF2563EB, isCustom: false),
        LedgerCategory(id: "shopping", name: "购物", type: .expense, iconKey: "shopping", colorHex: 0xFFEC4899, isCustom: false),
        LedgerCategory(id: "housing", name: "居住", type: .expense, iconKey: "home", colorHex: 0xFF4F46E5, isCustom: false),
        LedgerCategory(id: "entertainment", name: "娱乐", type: .expense, iconKey: "game", colorHex: 0xFF7C3AED, isCustom: false),
        LedgerCategory(id: "education", name: "学习", type: .expense, iconKey: "school", colorHex: 0xFF0D9488, isCustom: false),
        LedgerCategory(id: "medical", name: "医疗", type: .expense, iconKey: "medical", colorHex: 0xFFEF4444, isCustom: false),
        LedgerCategory(id: "invest_gold", name: "黄金", type: .expense, iconKey: "savings", colorHex: 0xFFD97706, isCustom: false),
        LedgerCategory(id: "invest_fund", name: "基金", type: .expense, iconKey: "trending", colorHex: 0xFF2563EB, isCustom: false),
        LedgerCategory(id: "other", name: "其他", type: .expense, iconKey: "category", colorHex: 0xFF64748B, isCustom: false)
    ]

    static let defaultIncomeCategories: [LedgerCategory] = [
        LedgerCategory(id: "salary", name: "工资", type: .income, iconKey: "payments", colorHex: 0xFF006D5B, isCustom: false),
        LedgerCategory(id: "bonus", name: "奖金", type: .income, iconKey: "gift", colorHex: 0xFFF59E0B, isCustom: false),
        LedgerCategory(id: "income_gold", name: "黄金", type: .income, iconKey: "savings", colorHex: 0xFFD97706, isCustom: false),
        LedgerCategory(id: "income_fund", name: "基金", type: .income, iconKey: "trending", colorHex: 0xFF2563EB, isCustom: false),
        LedgerCategory(id: "investment", name: "理财收益", type: .income, iconKey: "trending", colorHex: 0xFF0D9488, isCustom: false),
        LedgerCategory(id: "parttime", name: "副业", type: .income, iconKey: "work", colorHex: 0xFF7C3AED, isCustom: false)
    ]

    static let legacyFoodCategory = LedgerCategory(id: "food", name: "餐饮(旧)", type: .expense, iconKey: "restaurant", colorHex: 0xFFEA580C, isCustom: false)
    static let loanCategory = LedgerCategory(id: "loan", name: "借还", type: .lend, iconKey: "favorite", colorHex: 0xFF7C3AED, isCustom: false)
    static let refundCategory = LedgerCategory(id: "refund", name: "退款", type: .refund, iconKey: "sparkle", colorHex: 0xFF0D9488, isCustom: false)

    static func expenseCategories(custom: [CustomCategoryDef]) -> [LedgerCategory] {
        defaultExpenseCategories + custom
            .filter { $0.type != TransactionType.income.rawValue }
            .map { $0.toLedgerCategory() }
    }

    static func incomeCategories(custom: [CustomCategoryDef]) -> [LedgerCategory] {
        defaultIncomeCategories + custom
            .filter { $0.type == TransactionType.income.rawValue }
            .map { $0.toLedgerCategory() }
    }

    static func forType(_ type: TransactionType, custom: [CustomCategoryDef]) -> [LedgerCategory] {
        type == .income ? incomeCategories(custom: custom) : expenseCategories(custom: custom)
    }

    static func byId(_ id: String, custom: [CustomCategoryDef] = []) -> LedgerCategory {
        let all = expenseCategories(custom: custom) + incomeCategories(custom: custom) + [loanCategory, refundCategory]
        if let found = all.first(where: { $0.id == id }) { return found }
        if id == "food" { return legacyFoodCategory }
        return defaultExpenseCategories.last!
    }
}

// MARK: - 常用快记模板

struct QuickTemplateDef: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let defaultAmountCents: Int64
    let categoryId: String
    let defaultPaymentMethod: String
    let iconKey: String
    let colorHex: Int64

    var sfSymbol: String { CategoryIconCatalog.sfSymbol(for: iconKey) }
    var customEmoji: String? { CategoryIconCatalog.extractCustomSymbol(from: iconKey) }
    var accentColor: Color { Color(argbHexSigned: colorHex) }

    static let defaults: [QuickTemplateDef] = [
        QuickTemplateDef(id: "lunch", title: "工作午餐", defaultAmountCents: 3200, categoryId: "food_takeout", defaultPaymentMethod: "零钱", iconKey: "restaurant", colorHex: 0xFF006D5B),
        QuickTemplateDef(id: "subway", title: "地铁", defaultAmountCents: 500, categoryId: "transport", defaultPaymentMethod: "零钱", iconKey: "subway", colorHex: 0xFF2563EB),
        QuickTemplateDef(id: "coffee", title: "咖啡饮品", defaultAmountCents: 1800, categoryId: "food_takeout", defaultPaymentMethod: "余额宝", iconKey: "cafe", colorHex: 0xFFEA580C),
        QuickTemplateDef(id: "groceries", title: "买菜食材", defaultAmountCents: 3500, categoryId: "food_homemade", defaultPaymentMethod: "零钱", iconKey: "kitchen", colorHex: 0xFFEC4899)
    ]
}

// MARK: - 内置示例票据（便于识图测试）

struct ReceiptSamplePreset: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let merchantHeader: String
    let itemsText: [String]
    let totalCents: Int64
    let channelLabel: String
    let sfSymbol: String
    let colorHex: Int64

    var sampleOcrText: String {
        ([merchantHeader] + itemsText + ["实付金额 ¥\(Formatters.formatYuan(cents: totalCents, includeSymbol: false))"]).joined(separator: "\n")
    }

    static let presets: [ReceiptSamplePreset] = [
        ReceiptSamplePreset(
            id: "starbucks",
            title: "星巴克纸质小票",
            subtitle: "原价 ¥48.00，优惠 -¥6.00，实付 ¥42.00",
            merchantHeader: "STARBUCKS 星巴克咖啡",
            itemsText: [
                "大杯冰美式 + 法式牛角包 原价 ¥48.00",
                "会员立减优惠 -¥6.00",
                "实付合计 ¥42.00",
                "支付方式：零钱"
            ],
            totalCents: 4200,
            channelLabel: "零钱",
            sfSymbol: "cup.and.saucer.fill",
            colorHex: 0xFF006C4C
        ),
        ReceiptSamplePreset(
            id: "hema",
            title: "生鲜采购截图 (盒马鲜生)",
            subtitle: "生鲜蔬果食材、零钱支付、实付 ¥128.60",
            merchantHeader: "零钱 · 支付成功",
            itemsText: [
                "收款商户：盒马鲜生(万象城店)",
                "商品详情：生鲜蔬果与日用食材采购",
                "支付方式：零钱"
            ],
            totalCents: 12860,
            channelLabel: "零钱",
            sfSymbol: "bag.fill",
            colorHex: 0xFF2563EB
        ),
        ReceiptSamplePreset(
            id: "didi",
            title: "滴滴打车电子账单",
            subtitle: "快车行程、交通出行、实付 ¥36.50",
            merchantHeader: "滴滴出行 · 电子行程单",
            itemsText: [
                "车型服务：滴滴快车",
                "行程路线：软件园二期 -> 万象天地",
                "支付方式：余额宝"
            ],
            totalCents: 3650,
            channelLabel: "余额宝",
            sfSymbol: "tram.fill",
            colorHex: 0xFFEA580C
        )
    ]
}

// MARK: - 纯值类型快照（用于 Sendable 计算引擎与单元测试）

struct TransactionSnapshot: Identifiable, Hashable, Sendable {
    let uid: String
    let type: TransactionType
    let cashFlowDirection: CashFlowDirection
    let amountCents: Int64
    let categoryId: String
    let paymentMethod: String
    let fundingSource: String
    let transactionContent: String
    var merchantName: String
    let merchant: String
    let merchantNote: String
    let counterparty: String
    let loanUid: String?
    let parentTransactionUid: String?
    let timestamp: Date
    let source: TransactionSource
    let receiptLocalPath: String?
    let receiptSha256: String?
    let externalDedupKey: String?
    let tags: [String]

    var id: String { uid }

    init(
        uid: String,
        type: TransactionType,
        cashFlowDirection: CashFlowDirection,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String,
        fundingSource: String = "",
        transactionContent: String = "",
        merchant: String = "",
        merchantNote: String,
        counterparty: String,
        loanUid: String?,
        parentTransactionUid: String?,
        timestamp: Date,
        source: TransactionSource,
        receiptLocalPath: String?,
        receiptSha256: String? = nil,
        externalDedupKey: String?,
        tags: [String] = []
    ) {
        self.uid = uid
        self.type = type
        self.cashFlowDirection = cashFlowDirection
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.paymentMethod = paymentMethod
        self.fundingSource = fundingSource
        self.transactionContent = transactionContent
        self.merchantName = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        self.merchant = merchant
        self.merchantNote = merchantNote
        self.counterparty = counterparty
        self.loanUid = loanUid
        self.parentTransactionUid = parentTransactionUid
        self.timestamp = timestamp
        self.source = source
        self.receiptLocalPath = receiptLocalPath
        self.receiptSha256 = receiptSha256
        self.externalDedupKey = externalDedupKey
        self.tags = tags
    }

    func displayTitle(categoryName: String) -> String {
        if !merchantName.isEmpty { return merchantName }
        if !transactionContent.isEmpty { return transactionContent }
        if !merchantNote.isEmpty { return merchantNote }
        if !counterparty.isEmpty { return "\(type.displayLabel) · \(counterparty)" }
        return categoryName
    }
}

struct BudgetSnapshot: Identifiable, Hashable, Sendable {
    let compositeKey: String
    let monthKey: String
    let categoryId: String?
    let monthlyLimitCents: Int64

    var id: String { compositeKey }
}

struct LoanSnapshot: Identifiable, Hashable, Sendable {
    let uid: String
    let direction: LoanDirection
    let counterparty: String
    let principalCents: Int64
    let remainingCents: Int64
    let createdAt: Date
    let dueAt: Date?
    let note: String
    let paymentMethod: String
    let linkedExpenseUid: String?
    let status: LoanStatus

    var id: String { uid }
}

enum RecurringCycle: String, CaseIterable, Codable, Identifiable, Sendable {
    case weekly = "WEEKLY"
    case monthly = "MONTHLY"
    case quarterly = "QUARTERLY"
    case yearly = "YEARLY"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .weekly: return "每周"
        case .monthly: return "每月"
        case .quarterly: return "每季"
        case .yearly: return "每年"
        }
    }

    var shortUnit: String {
        switch self {
        case .weekly: return "周"
        case .monthly: return "月"
        case .quarterly: return "季"
        case .yearly: return "年"
        }
    }
}

enum RecurringAutoPostMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case confirm = "CONFIRM"
    case autoPost = "AUTO_POST"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .confirm: return "生成待确认"
        case .autoPost: return "到期自动入账"
        }
    }

    var detailHint: String {
        switch self {
        case .confirm: return "到期后先生成待确认记录，核对金额后再入账"
        case .autoPost: return "到期自动按设定金额写入明细与预算"
        }
    }
}

enum PendingRecurringStatus: String, Codable, Sendable {
    case pending = "PENDING"
    case confirmed = "CONFIRMED"
    case skipped = "SKIPPED"
}

struct RecurringRuleSnapshot: Identifiable, Hashable, Sendable {
    let uid: String
    let title: String
    let amountCents: Int64
    let categoryId: String
    let paymentMethod: String
    let fundingSource: String
    let note: String
    let cycle: RecurringCycle
    let dayOfMonth: Int
    let anchorMonth: Int
    let anchorWeekday: Int
    let autoPostMode: RecurringAutoPostMode
    let reminderDaysBefore: Int
    let isActive: Bool
    let lastPostedMonth: String?
    let lastHandledPeriodKey: String?

    var id: String { uid }

    var effectiveLastHandledKey: String? {
        if let key = lastHandledPeriodKey, !key.isEmpty { return key }
        if let legacy = lastPostedMonth, !legacy.isEmpty { return legacy }
        return nil
    }

    init(
        uid: String,
        title: String,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String,
        fundingSource: String = "",
        note: String = "",
        cycle: RecurringCycle = .monthly,
        dayOfMonth: Int,
        anchorMonth: Int = 1,
        anchorWeekday: Int = 2,
        autoPostMode: RecurringAutoPostMode = .confirm,
        reminderDaysBefore: Int = 1,
        isActive: Bool,
        lastPostedMonth: String?,
        lastHandledPeriodKey: String? = nil
    ) {
        self.uid = uid
        self.title = title
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.paymentMethod = paymentMethod
        self.fundingSource = fundingSource
        self.note = note
        self.cycle = cycle
        self.dayOfMonth = dayOfMonth
        self.anchorMonth = anchorMonth
        self.anchorWeekday = anchorWeekday
        self.autoPostMode = autoPostMode
        self.reminderDaysBefore = reminderDaysBefore
        self.isActive = isActive
        self.lastPostedMonth = lastPostedMonth
        self.lastHandledPeriodKey = lastHandledPeriodKey
    }
}

struct PendingRecurringSnapshot: Identifiable, Hashable, Sendable {
    let uid: String
    let ruleUid: String
    let periodKey: String
    let scheduledDate: Date
    let title: String
    let amountCents: Int64
    let categoryId: String
    let paymentMethod: String
    let fundingSource: String
    let note: String
    let cycle: RecurringCycle
    let status: PendingRecurringStatus
    let postedTransactionUid: String?
    let createdAt: Date

    var id: String { uid }
}

struct TrashedTransactionItem: Identifiable, Hashable, Sendable {
    let transaction: TransactionSnapshot
    let deletedAt: Date
    let daysRemaining: Int

    var id: String { transaction.uid }
    var isExpiringSoon: Bool { daysRemaining <= 3 }
}
