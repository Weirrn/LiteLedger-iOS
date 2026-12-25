import Foundation
import Observation
import SwiftUI

enum QuickEntryPosition: String, CaseIterable, Sendable {
    case bottom, top
}

@MainActor
@Observable
final class PreferencesStore {
    private enum Keys {
        static let quickEntryPosition = "pref_quick_entry_position"
        static let collapseNavigationOnScroll = "pref_collapse_navigation_on_scroll"
        static let recurringAutoPost = "pref_recurring_auto_post"
        static let recurringReminderHour = "pref_recurring_reminder_hour"
        static let recurringReminderMinute = "pref_recurring_reminder_minute"
        static let privacyBlur = "pref_privacy_blur"
        static let lastExpenseCategory = "pref_last_expense_category"
        static let lastIncomeCategory = "pref_last_income_category"
        static let customCategories = "pref_custom_categories_json"
        static let fundingSources = "pref_funding_sources_json"
        static let merchantAliases = "pref_merchant_aliases_json"
        static let paymentMethods = "pref_payment_methods_json"
        static let quickTemplates = "pref_quick_templates_json"
        static let expenseCategoryOrder = "pref_expense_category_order_json"
        static let incomeCategoryOrder = "pref_income_category_order_json"
        static let billTags = "pref_bill_tags_json"
        static let lastBackupTimestamp = "pref_last_backup_timestamp"
        static let merchantCategoryRules = "pref_merchant_category_rules_json"
        static let liveContainerLaunchURL = "pref_quick_capture_lc_launch_url"
    }

    private let defaults: UserDefaults
    private var suppressSyncNotification = false

    /// 可同步业务配置发生本地变更时的回调（entityType, entityId, isDeleted）
    var onSyncableChange: ((SyncEntityType, String, Bool) -> Void)?

    /// 远端同步写入配置时调用，避免触发循环同步
    func performWithoutSyncNotification(_ work: () -> Void) {
        let previous = suppressSyncNotification
        suppressSyncNotification = true
        defer { suppressSyncNotification = previous }
        work()
    }

    private func notifySyncable(_ type: SyncEntityType, entityId: String, isDeleted: Bool = false) {
        guard !suppressSyncNotification else { return }
        onSyncableChange?(type, entityId, isDeleted)
    }

    var quickEntryPosition: QuickEntryPosition {
        didSet { defaults.set(quickEntryPosition.rawValue, forKey: Keys.quickEntryPosition) }
    }

    var collapseNavigationOnScroll: Bool {
        didSet { defaults.set(collapseNavigationOnScroll, forKey: Keys.collapseNavigationOnScroll) }
    }

    var recurringAutoPost: Bool {
        didSet { defaults.set(recurringAutoPost, forKey: Keys.recurringAutoPost) }
    }

    var recurringReminderHour: Int {
        didSet { defaults.set(min(max(recurringReminderHour, 0), 23), forKey: Keys.recurringReminderHour) }
    }

    var recurringReminderMinute: Int {
        didSet { defaults.set(min(max(recurringReminderMinute, 0), 59), forKey: Keys.recurringReminderMinute) }
    }

    var privacyBlurEnabled: Bool {
        didSet { defaults.set(privacyBlurEnabled, forKey: Keys.privacyBlur) }
    }

    var lastExpenseCategoryId: String {
        didSet { defaults.set(lastExpenseCategoryId, forKey: Keys.lastExpenseCategory) }
    }

    var lastIncomeCategoryId: String {
        didSet { defaults.set(lastIncomeCategoryId, forKey: Keys.lastIncomeCategory) }
    }

    var customCategories: [CustomCategoryDef] {
        didSet {
            Self.encode(customCategories, forKey: Keys.customCategories, in: defaults)
            notifySyncable(.customCategory, entityId: "batch")
        }
    }

    var fundingSources: [String] {
        didSet {
            Self.encode(fundingSources, forKey: Keys.fundingSources, in: defaults)
            notifySyncable(.paymentCatalog, entityId: "default")
        }
    }

    var merchantAliases: [String: String] {
        didSet {
            Self.encode(merchantAliases, forKey: Keys.merchantAliases, in: defaults)
            notifySyncable(.merchantAlias, entityId: "batch")
        }
    }

    func merchantName(for raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return merchantAliases[name.lowercased()] ?? name
    }

    var paymentMethods: [String] {
        didSet {
            Self.encode(paymentMethods, forKey: Keys.paymentMethods, in: defaults)
            notifySyncable(.paymentCatalog, entityId: "default")
        }
    }

    var quickTemplates: [QuickTemplateDef] {
        didSet {
            Self.encode(quickTemplates, forKey: Keys.quickTemplates, in: defaults)
            notifySyncable(.quickTemplate, entityId: "batch")
        }
    }

    var expenseCategoryOrder: [String] {
        didSet {
            Self.encode(expenseCategoryOrder, forKey: Keys.expenseCategoryOrder, in: defaults)
            notifySyncable(.categoryOrder, entityId: TransactionType.expense.rawValue)
        }
    }

    var incomeCategoryOrder: [String] {
        didSet {
            Self.encode(incomeCategoryOrder, forKey: Keys.incomeCategoryOrder, in: defaults)
            notifySyncable(.categoryOrder, entityId: TransactionType.income.rawValue)
        }
    }

    var billTags: [BillTagDef] {
        didSet {
            Self.encode(billTags, forKey: Keys.billTags, in: defaults)
            notifySyncable(.billTag, entityId: "batch")
        }
    }

    var lastBackupDate: Date? {
        didSet {
            if let lastBackupDate {
                defaults.set(lastBackupDate.timeIntervalSince1970, forKey: Keys.lastBackupTimestamp)
            } else {
                defaults.removeObject(forKey: Keys.lastBackupTimestamp)
            }
        }
    }

    var merchantCategoryRules: [MerchantCategoryRule] {
        didSet {
            Self.encode(merchantCategoryRules, forKey: Keys.merchantCategoryRules, in: defaults)
            notifySyncable(.merchantCategoryRule, entityId: "batch")
        }
    }

    var liveContainerLaunchURL: String {
        didSet { defaults.set(liveContainerLaunchURL, forKey: Keys.liveContainerLaunchURL) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        quickEntryPosition = QuickEntryPosition(rawValue: defaults.string(forKey: Keys.quickEntryPosition) ?? "") ?? .bottom
        collapseNavigationOnScroll = defaults.object(forKey: Keys.collapseNavigationOnScroll) as? Bool ?? true
        self.recurringAutoPost = defaults.object(forKey: Keys.recurringAutoPost) as? Bool ?? true
        let savedHour = defaults.object(forKey: Keys.recurringReminderHour) as? Int ?? 9
        let savedMin = defaults.object(forKey: Keys.recurringReminderMinute) as? Int ?? 0
        self.recurringReminderHour = min(max(savedHour, 0), 23)
        self.recurringReminderMinute = min(max(savedMin, 0), 59)
        self.privacyBlurEnabled = defaults.bool(forKey: Keys.privacyBlur)

        let rawExpense = defaults.string(forKey: Keys.lastExpenseCategory) ?? "food_takeout"
        self.lastExpenseCategoryId = rawExpense == "food" ? "food_takeout" : rawExpense
        self.lastIncomeCategoryId = defaults.string(forKey: Keys.lastIncomeCategory) ?? "salary"

        self.customCategories = Self.decode([CustomCategoryDef].self, forKey: Keys.customCategories, in: defaults) ?? []
        let decodedPay = Self.decode([String].self, forKey: Keys.paymentMethods, in: defaults)
        let sources = Self.decode([String].self, forKey: Keys.fundingSources, in: defaults)
        let old = (decodedPay ?? []).map { PaymentMethodDefaults.split($0, source: nil) }
        if sources == nil {
            self.paymentMethods = (PaymentMethodDefaults.all + old.map(\.method)).filter { !$0.isEmpty }.uniquedNames
            self.fundingSources = (PaymentMethodDefaults.sources + old.map(\.source)).filter { !$0.isEmpty }.uniquedNames
        } else {
            self.paymentMethods = decodedPay ?? PaymentMethodDefaults.all
            self.fundingSources = sources ?? []
        }
        self.merchantAliases = Self.decode([String: String].self, forKey: Keys.merchantAliases, in: defaults) ?? [:]
        self.quickTemplates = Self.decode([QuickTemplateDef].self, forKey: Keys.quickTemplates, in: defaults) ?? QuickTemplateDef.defaults
        self.expenseCategoryOrder = Self.decode([String].self, forKey: Keys.expenseCategoryOrder, in: defaults) ?? []
        self.incomeCategoryOrder = Self.decode([String].self, forKey: Keys.incomeCategoryOrder, in: defaults) ?? []
        if defaults.data(forKey: Keys.billTags) != nil {
            self.billTags = Self.decode([BillTagDef].self, forKey: Keys.billTags, in: defaults) ?? []
        } else {
            self.billTags = BillTagDef.defaults
        }
        if let ts = defaults.object(forKey: Keys.lastBackupTimestamp) as? Double, ts > 0 {
            self.lastBackupDate = Date(timeIntervalSince1970: ts)
        } else {
            self.lastBackupDate = nil
        }
        self.merchantCategoryRules = Self.decode([MerchantCategoryRule].self, forKey: Keys.merchantCategoryRules, in: defaults) ?? []
        self.liveContainerLaunchURL = defaults.string(forKey: Keys.liveContainerLaunchURL) ?? ""
        if sources == nil {
            Self.encode(paymentMethods, forKey: Keys.paymentMethods, in: defaults)
            Self.encode(fundingSources, forKey: Keys.fundingSources, in: defaults)
        }
    }

    func addOrUpdateCustomCategory(_ def: CustomCategoryDef) {
        var list = customCategories.filter { $0.id != def.id }
        list.append(def)
        performWithoutSyncNotification { customCategories = list }
        notifySyncable(.customCategory, entityId: def.id, isDeleted: false)
    }

    func deleteCustomCategory(id: String) {
        performWithoutSyncNotification {
            customCategories = customCategories.filter { $0.id != id }
        }
        notifySyncable(.customCategory, entityId: id, isDeleted: true)
    }

    func addOrUpdateBillTag(_ tag: BillTagDef) {
        let clean = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let normalized = BillTagDef(id: tag.id, name: clean, colorHex: tag.colorHex)
        performWithoutSyncNotification {
            if let idx = billTags.firstIndex(where: { $0.id == tag.id }) {
                billTags[idx] = normalized
            } else if !billTags.contains(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
                billTags.append(normalized)
            }
        }
        notifySyncable(.billTag, entityId: normalized.id, isDeleted: false)
    }

    func deleteBillTag(id: String) {
        performWithoutSyncNotification {
            billTags = billTags.filter { $0.id != id }
        }
        notifySyncable(.billTag, entityId: id, isDeleted: true)
    }

    func tagColor(for name: String) -> Color {
        if let found = billTags.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return found.color
        }
        return .accentColor
    }

    func mergeCustomCategories(_ incoming: [CustomCategoryDef]) {
        guard !incoming.isEmpty else { return }
        let existingIds = Set(customCategories.map(\.id))
        let newItems = incoming.filter { !existingIds.contains($0.id) }
        if !newItems.isEmpty {
            customCategories += newItems
        }
    }

    func savePaymentMethods(_ methods: [String]) {
        let cleaned = Array(NSOrderedSet(array: methods.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })) as? [String] ?? []
        guard !cleaned.isEmpty else { return }
        paymentMethods = cleaned
    }

    func mergePaymentMethods(_ incoming: [String]) {
        let cleaned = incoming.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        var merged = paymentMethods
        for item in cleaned where !merged.contains(item) {
            merged.append(item)
        }
        paymentMethods = merged
    }

    func mergeQuickTemplates(_ incoming: [QuickTemplateDef]) {
        guard !incoming.isEmpty else { return }
        let existingIds = Set(quickTemplates.map(\.id))
        let newItems = incoming.filter { !existingIds.contains($0.id) }
        if !newItems.isEmpty {
            quickTemplates += newItems
        }
    }

    func setCategoryOrder(_ ids: [String], for type: TransactionType) {
        if type == .income {
            incomeCategoryOrder = ids
        } else {
            expenseCategoryOrder = ids
        }
    }

    func upsertMerchantCategoryRule(
        merchant: String,
        type: TransactionType,
        categoryId: String,
        now: Date = Date()
    ) {
        let display = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = MerchantCategoryMatcher.normalizeMerchant(display)
        guard normalized.count >= 2, !categoryId.isEmpty else { return }
        let effectiveType: TransactionType = type == .income ? .income : .expense

        var rules = merchantCategoryRules
        if let idx = rules.firstIndex(where: {
            $0.normalizedMerchant == normalized && $0.transactionType == effectiveType
        }) {
            rules[idx].displayMerchant = display
            rules[idx].categoryId = categoryId
            rules[idx].updatedAt = now
        } else {
            rules.insert(
                MerchantCategoryRule(
                    normalizedMerchant: normalized,
                    displayMerchant: display,
                    transactionType: effectiveType,
                    categoryId: categoryId,
                    updatedAt: now
                ),
                at: 0
            )
        }
        merchantCategoryRules = rules
    }

    func updateMerchantCategoryRule(_ rule: MerchantCategoryRule, now: Date = Date()) {
        let display = rule.displayMerchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = MerchantCategoryMatcher.normalizeMerchant(display)
        guard normalized.count >= 2 else { return }

        var rules = merchantCategoryRules.filter { $0.id != rule.id }
        // 若修改后的商户名与另一条规则重合，保留最新规则
        rules.removeAll { $0.normalizedMerchant == normalized && $0.transactionType == rule.transactionType }
        var updated = rule
        updated.displayMerchant = display
        updated.normalizedMerchant = normalized
        updated.updatedAt = now
        rules.insert(updated, at: 0)
        merchantCategoryRules = rules
    }

    func deleteMerchantCategoryRule(id: String) {
        let removed = merchantCategoryRules.first { $0.id == id }
        performWithoutSyncNotification {
            merchantCategoryRules = merchantCategoryRules.filter { $0.id != id }
        }
        if let removed {
            let entityId = "\(removed.transactionType.rawValue)::\(removed.normalizedMerchant)"
            notifySyncable(.merchantCategoryRule, entityId: entityId, isDeleted: true)
        }
    }

    private static func encode<T: Encodable>(_ value: T, forKey key: String, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, forKey key: String, in defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

extension Array where Element == String {
    var uniquedNames: [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}
