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
                paymentMethod: "测试支付", merchant: "测试商户", merchantNote: "样本",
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
