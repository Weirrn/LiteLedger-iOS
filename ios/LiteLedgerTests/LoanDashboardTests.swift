import SwiftData
import XCTest
@testable import LiteLedger

final class LoanDashboardTests: XCTestCase {
    @MainActor
    private struct TestHarness {
        let container: ModelContainer
        let store: LedgerStore
        let preferences: PreferencesStore
        let defaultsSuite: String

        func cleanup() {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        }
    }

    @MainActor
    private func makeHarness() throws -> TestHarness {
        let schema = LedgerSchema.makeSchema(includeSync: true)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let suite = "test.loans.dashboard.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let prefs = PreferencesStore(defaults: defaults)
        let store = LedgerStore(modelContext: container.mainContext, preferences: prefs)
        return TestHarness(container: container, store: store, preferences: prefs, defaultsSuite: suite)
    }

    private var chinaCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func makeDate(year: Int, month: Int, day: Int) -> Date {
        chinaCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12, minute: 0))!
    }

    // MARK: - 1. 借还总览指标、逾期紧迫度与还款进度

    func testDashboardMetricsAndUrgencyClassification() {
        let cal = chinaCalendar
        let now = makeDate(year: 2026, month: 6, day: 10)

        let overdueLoan = LoanSnapshot(
            uid: "l1", direction: .lend, counterparty: "小王",
            principalCents: 500_00, remainingCents: 300_00,
            createdAt: makeDate(year: 2026, month: 5, day: 1),
            dueAt: makeDate(year: 2026, month: 6, day: 7),
            note: "聚餐垫付", paymentMethod: "微信支付", linkedExpenseUid: nil, status: .open
        )
        let soonLoan = LoanSnapshot(
            uid: "l2", direction: .borrow, counterparty: "小李",
            principalCents: 200_00, remainingCents: 120_00,
            createdAt: makeDate(year: 2026, month: 6, day: 1),
            dueAt: makeDate(year: 2026, month: 6, day: 12),
            note: "借现金", paymentMethod: "支付宝", linkedExpenseUid: nil, status: .open
        )
        let settledLoan = LoanSnapshot(
            uid: "l3", direction: .lend, counterparty: "小张",
            principalCents: 100_00, remainingCents: 0,
            createdAt: makeDate(year: 2026, month: 4, day: 1),
            dueAt: makeDate(year: 2026, month: 4, day: 10),
            note: "已还", paymentMethod: "微信支付", linkedExpenseUid: nil, status: .settled
        )

        XCTAssertEqual(LoanDashboardCalculator.dueUrgency(for: overdueLoan, now: now, calendar: cal), .overdue(days: 3))
        XCTAssertEqual(LoanDashboardCalculator.dueUrgency(for: soonLoan, now: now, calendar: cal), .dueSoon(days: 2))
        XCTAssertEqual(LoanDashboardCalculator.dueUrgency(for: settledLoan, now: now, calendar: cal), .none)
        XCTAssertEqual(LoanDashboardCalculator.repaidRatio(for: overdueLoan), 0.4, accuracy: 0.001)

        let metrics = LoanDashboardCalculator.computeDashboardMetrics(
            loans: [overdueLoan, soonLoan, settledLoan],
            now: now,
            calendar: cal
        )
        XCTAssertEqual(metrics.totalReceivableCents, 300_00)
        XCTAssertEqual(metrics.totalPayableCents, 120_00)
        XCTAssertEqual(metrics.netBalanceCents, 180_00)
        XCTAssertEqual(metrics.openReceivableCount, 1)
        XCTAssertEqual(metrics.openPayableCount, 1)
        XCTAssertEqual(metrics.overdueCount, 1)
        XCTAssertEqual(metrics.dueSoonCount, 1)
        XCTAssertEqual(metrics.settledCount, 1)
    }

    // MARK: - 2. 按人轧差汇总（同一对象双向往来自动计算净额）

    func testCounterpartyGroupingAndCrossDirectionNetting() {
        let cal = chinaCalendar
        let now = makeDate(year: 2026, month: 6, day: 10)

        let l1 = LoanSnapshot(
            uid: "a1", direction: .lend, counterparty: "小王",
            principalCents: 500_00, remainingCents: 500_00,
            createdAt: makeDate(year: 2026, month: 6, day: 1), dueAt: nil,
            note: "聚餐", paymentMethod: "", linkedExpenseUid: nil, status: .open
        )
        let l2 = LoanSnapshot(
            uid: "a2", direction: .borrow, counterparty: " 小王 ",
            principalCents: 120_00, remainingCents: 120_00,
            createdAt: makeDate(year: 2026, month: 6, day: 3), dueAt: nil,
            note: "电影票", paymentMethod: "", linkedExpenseUid: nil, status: .open
        )
        let l3 = LoanSnapshot(
            uid: "b1", direction: .borrow, counterparty: "小陈",
            principalCents: 200_00, remainingCents: 200_00,
            createdAt: makeDate(year: 2026, month: 6, day: 2), dueAt: makeDate(year: 2026, month: 6, day: 5),
            note: "车费", paymentMethod: "", linkedExpenseUid: nil, status: .open
        )

        let groups = LoanDashboardCalculator.groupByCounterparty(loans: [l1, l2, l3], now: now, calendar: cal)
        XCTAssertEqual(groups.count, 2)
        // 有逾期的小陈排在最前
        XCTAssertEqual(groups[0].counterparty, "小陈")
        XCTAssertEqual(groups[0].overdueCount, 1)
        XCTAssertEqual(groups[0].netCents, -200_00)

        // 小王双向往来自动轧差：待收 500 - 待还 120 = 净待收 380
        XCTAssertEqual(groups[1].counterparty, "小王")
        XCTAssertEqual(groups[1].openCount, 2)
        XCTAssertEqual(groups[1].receivableCents, 500_00)
        XCTAssertEqual(groups[1].payableCents, 120_00)
        XCTAssertEqual(groups[1].netCents, 380_00)
    }

    // MARK: - 3. 编辑借还信息、一键结清与安全删除进入回收站

    @MainActor
    func testUpdateLoanMetadataSettleFullyAndDeleteSafely() throws {
        let h = try makeHarness()
        defer { h.cleanup() }

        let due = makeDate(year: 2026, month: 7, day: 1)
        let loanUid = try h.store.createLoan(
            direction: .lend, counterparty: "小赵", amountCents: 300_00,
            createdAt: Date(), dueAt: nil, note: "初始备注", paymentMethod: "微信支付"
        )

        // 编辑对方称呼、约定还款日与备注
        try h.store.updateLoanMetadata(
            loanUid: loanUid,
            counterparty: "赵同学",
            dueAt: due,
            note: "旅行酒店垫付"
        )
        let updatedLoan = try XCTUnwrap(h.store.loans.first { $0.uid == loanUid })
        XCTAssertEqual(updatedLoan.counterparty, "赵同学")
        XCTAssertEqual(updatedLoan.dueAt, due)
        XCTAssertEqual(updatedLoan.note, "旅行酒店垫付")
        XCTAssertEqual(h.store.transactions.first { $0.loanUid == loanUid }?.counterparty, "赵同学")

        // 一键全额结清
        try h.store.settleLoanFully(loanUid: loanUid)
        let settledLoan = try XCTUnwrap(h.store.loans.first { $0.uid == loanUid })
        XCTAssertEqual(settledLoan.status, .settled)
        XCTAssertEqual(settledLoan.remainingCents, 0)
        XCTAssertEqual(h.store.repayments(for: loanUid).count, 1)

        // 存在归还流水时安全删除应拦截
        XCTAssertThrowsError(try h.store.deleteLoanSafely(loanUid: loanUid))

        // 新建一笔无归还记录的借还并安全删除 -> 移入回收站
        let loan2Uid = try h.store.createLoan(
            direction: .borrow, counterparty: "老周", amountCents: 150_00,
            createdAt: Date(), dueAt: nil, note: "测试删除", paymentMethod: "支付宝"
        )
        try h.store.deleteLoanSafely(loanUid: loan2Uid)
        XCTAssertFalse(h.store.loans.contains { $0.uid == loan2Uid })
        XCTAssertTrue(h.store.trashedTransactions.contains { $0.transaction.loanUid == loan2Uid })
    }
}
