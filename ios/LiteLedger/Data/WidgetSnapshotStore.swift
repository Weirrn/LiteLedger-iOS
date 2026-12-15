import Foundation

struct WidgetBudgetSnapshot: Codable, Sendable {
    let month: Int
    let totalBudgetLimitCents: Int64?
    let budgetRemainingCents: Int64?
    let budgetRatio: Double
    let todayExpenseCents: Int64
    let dailyAvailableCents: Int64?
    let daysRemaining: Int
    let privacyBlurEnabled: Bool
    let updatedAt: Date

    static let placeholder = WidgetBudgetSnapshot(
        month: Calendar.current.component(.month, from: Date()),
        totalBudgetLimitCents: 4500_00,
        budgetRemainingCents: 2860_00,
        budgetRatio: 0.36,
        todayExpenseCents: 74_00,
        dailyAvailableCents: 190_66,
        daysRemaining: 15,
        privacyBlurEnabled: false,
        updatedAt: Date()
    )
}

enum WidgetSnapshotStore {
    static let appGroupId = "group.com.liteledger.ios"
    private static let key = "liteledger_widget_budget_snapshot_v1"

    private static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupId) ?? .standard
    }

    static func save(_ snapshot: WidgetBudgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        sharedDefaults.set(data, forKey: key)
    }

    static func load() -> WidgetBudgetSnapshot? {
        guard let data = sharedDefaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetBudgetSnapshot.self, from: data)
    }
}
