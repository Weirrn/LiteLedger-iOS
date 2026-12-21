import SwiftData
import XCTest
@testable import LiteLedger

final class LedgerUndoTests: XCTestCase {
    @MainActor
    private func withStore(_ test: (LedgerStore) throws -> Void) throws {
        let schema = Schema([TransactionRecord.self, BudgetRecord.self, LoanRecord.self, RecurringRuleRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let suite = "LedgerUndoTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PreferencesStore(defaults: defaults)
        try test(LedgerStore(modelContext: container.mainContext, preferences: preferences))
    }

    @MainActor
    func testUndoDeleteRestoresCompleteSnapshotOnce() async throws {
        try withStore { store in
            let uid = try store.saveManualTransaction(
                type: .expense, amountCents: 1234, categoryId: "food_takeout",
                paymentMethod: "测试支付", fundingSource: "招商银行储蓄卡",
                transactionContent: "生椰拿铁", merchant: "测试商户", merchantNote: "样本",
                timestamp: Date(), tags: ["标签甲", "标签乙"]
            )
            let original = try XCTUnwrap(store.transactions.first)
            try store.deleteTransactionSafely(uid: uid)
            let id = try XCTUnwrap(store.toastMessage?.id)
            store.undoToast(id: id)
            store.undoToast(id: id)
            XCTAssertEqual(store.transactions, [original])
        }
    }

    @MainActor
    func testMerchantRankingAndBackupRoundTrip() async throws {
        try withStore { store in
            let now = Date()
            store.preferences.merchantAliases["luckin coffee"] = "瑞幸咖啡"
            for merchant in ["Luckin Coffee", "瑞幸咖啡"] {
                try store.saveManualTransaction(
                    type: .expense, amountCents: 1590, categoryId: "food_takeout",
                    paymentMethod: "支付宝", fundingSource: "招商银行储蓄卡",
                    transactionContent: "生椰拿铁", merchant: merchant, merchantNote: "使用了优惠券",
                    timestamp: now, tags: ["下午茶", "非刚需"]
                )
            }
            let report = LedgerCalculator.computeAnalytics(
                transactions: store.transactions, period: .month, type: .expense, periodOffset: 0, now: now
            )
            XCTAssertEqual(report.topMerchants.count, 1)
            XCTAssertEqual(report.topMerchants.first?.merchantName, "瑞幸咖啡")
            XCTAssertEqual(report.topMerchants.first?.totalCents, 3180)
            let json = try BackupManager.buildBackupJson(
                transactions: store.transactions, loans: [], budgets: [], recurringRules: [],
                customCategories: [], paymentMethods: ["支付宝"], quickTemplates: [],
                fundingSources: ["招商银行储蓄卡"], merchantAliases: store.preferences.merchantAliases
            )
            try withStore { restored in
                _ = try BackupManager.importIdempotently(jsonText: json, into: restored)
                let tx = try XCTUnwrap(restored.transactions.first { $0.merchant == "Luckin Coffee" })
                XCTAssertEqual(tx.merchantName, "瑞幸咖啡")
                XCTAssertEqual(tx.paymentMethod, "支付宝")
                XCTAssertEqual(tx.fundingSource, "招商银行储蓄卡")
                XCTAssertEqual(tx.transactionContent, "生椰拿铁")
                XCTAssertEqual(tx.merchantNote, "使用了优惠券")
                XCTAssertEqual(tx.tags, ["下午茶", "非刚需"])
            }
        }
    }

    @MainActor
    func testUndoCreationProtectsChangedTransaction() async throws {
        try withStore { store in
            let uid = try store.saveManualTransaction(
                type: .income, amountCents: 500, categoryId: "salary",
                paymentMethod: "", merchantNote: "", timestamp: Date()
            )
            let original = try XCTUnwrap(store.transactions.first)
            store.showToast("已保存", undo: .remove(original))
            let id = try XCTUnwrap(store.toastMessage?.id)
            let record = try XCTUnwrap(store.fetchTransaction(uid: uid))
            record.merchantNote = "已修改"
            try store.modelContext.save()
            store.refreshAll()
            store.undoToast(id: id)
            let changed = try XCTUnwrap(store.transactions.first)
            XCTAssertEqual(changed.merchantNote, "已修改")

            store.showToast("已保存", undo: .remove(changed))
            store.undoToast(id: try XCTUnwrap(store.toastMessage?.id))
            XCTAssertTrue(store.transactions.isEmpty)
        }
    }
}
