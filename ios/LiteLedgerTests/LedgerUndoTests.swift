import SwiftData
import XCTest
import UIKit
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

final class AdaptiveNavigationTests: XCTestCase {
    @MainActor
    func testNavigationSymbolsExistOnDevice() async {
        let names = AppTab.allCases.map(\.systemImage) + [
            "photo", "plus", "magnifyingglass", "ellipsis", "chevron.down", "eye", "eye.slash",
            "arrow.up.and.down", "bolt.circle.fill", "xmark", "xmark.circle.fill",
            "line.3.horizontal.decrease", "arrow.up", "arrow.down", "clock.badge.questionmark"
        ]
        for name in names {
            XCTAssertNotNil(UIImage(systemName: name), "缺少图标 \(name)")
        }
    }

    func testNavigationWidthsAndCollapsedAlignment() {
        XCTAssertEqual(LedgerBarLayout.inset, 16)
        XCTAssertEqual(LedgerBarLayout.controlVisual, 40)
        XCTAssertEqual(LedgerBarLayout.topEntryWidth, 80)
        XCTAssertEqual(LedgerBarLayout.bottomEntryWidth, 106)
        XCTAssertEqual(FloatingLedgerBottomBar.dockHeight, 60)
        XCTAssertEqual(FloatingLedgerBottomBar.contentBottomClearance, 96)
        for width: CGFloat in [320, 375, 390, 402, 430, 440] {
            let titleRoomTop = LedgerBarLayout.ledgerTitleWidth(in: width, topEntry: true)
            let titleRoomBottom = LedgerBarLayout.ledgerTitleWidth(in: width, topEntry: false)
            XCTAssertGreaterThanOrEqual(titleRoomTop, 72)
            XCTAssertGreaterThan(titleRoomBottom, titleRoomTop)
            for available in [width - 32, width - 32 - LedgerBarLayout.bottomEntryWidth - 10] {
                let bar = NavigationCapsuleLayout(available: available, collapsed: false)
                let small = NavigationCapsuleLayout(available: available, collapsed: true)
                XCTAssertGreaterThanOrEqual(bar.itemWidth, 40)
                var edge: CGFloat = 4
                for tab in AppTab.allCases {
                    XCTAssertEqual(bar.leading(for: tab), edge)
                    edge += bar.itemWidth
                    XCTAssertEqual(small.leading(for: tab) + small.itemWidth / 2, small.width / 2)
                }
                XCTAssertEqual(edge, available - 4)
            }
        }
    }

    func testAnalyticsPeriodOffsetAndTimelineSorting() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        cal.firstWeekday = 2

        // 2026-12-22 是周二
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 15, minute: 0)))
        let dec18 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 0)))
        let dec21Mon = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 0)))
        let dec20Sun = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 20, minute: 0)))
        let nov05 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 10, minute: 0)))
        let yr2024 = try XCTUnwrap(cal.date(from: DateComponents(year: 2024, month: 6, day: 1, hour: 10, minute: 0)))
        let future = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 10, minute: 0)))

        XCTAssertEqual(AnalyticsSeries.offset(to: dec18, period: .day, now: now, calendar: cal), -4)
        XCTAssertEqual(AnalyticsSeries.offset(to: future, period: .day, now: now, calendar: cal), 0)
        XCTAssertEqual(AnalyticsSeries.offset(to: dec21Mon, period: .week, now: now, calendar: cal), 0)
        XCTAssertEqual(AnalyticsSeries.offset(to: dec20Sun, period: .week, now: now, calendar: cal), -1)
        XCTAssertEqual(AnalyticsSeries.offset(to: nov05, period: .month, now: now, calendar: cal), -1)
        XCTAssertEqual(AnalyticsSeries.offset(to: yr2024, period: .year, now: now, calendar: cal), -2)

        let weekAnchor = AnalyticsSeries.anchorDate(period: .week, offset: -1, now: now, calendar: cal)
        XCTAssertEqual(cal.component(.day, from: weekAnchor), 14)

        let early = TransactionSnapshot(
            uid: "tx-a", type: .expense, cashFlowDirection: .out, amountCents: 300, categoryId: "food",
            paymentMethod: "支付宝", merchant: "早餐", merchantNote: "", counterparty: "",
            loanUid: nil, parentTransactionUid: nil,
            timestamp: try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 8, minute: 31))),
            source: .manual, receiptLocalPath: nil, externalDedupKey: nil
        )
        let late = TransactionSnapshot(
            uid: "tx-b", type: .expense, cashFlowDirection: .out, amountCents: 15500, categoryId: "food",
            paymentMethod: "支付宝", merchant: "烧烤", merchantNote: "", counterparty: "",
            loanUid: nil, parentTransactionUid: nil,
            timestamp: try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 21, minute: 11))),
            source: .manual, receiptLocalPath: nil, externalDedupKey: nil
        )
        XCTAssertEqual(AnalyticsSeries.sortedTimeline([late, early], ascending: true).map(\.uid), ["tx-a", "tx-b"])
        XCTAssertEqual(AnalyticsSeries.sortedTimeline([early, late], ascending: false).map(\.uid), ["tx-b", "tx-a"])
    }

    func testHeaderScrollCompactHysteresis() {
        var state = HeaderScrollState()
        XCTAssertFalse(state.isScrolled)
        XCTAssertFalse(state.isCompact)

        state.update(offsetY: 12, enterCompact: 120, exitCompact: 72)
        XCTAssertTrue(state.isScrolled)
        XCTAssertFalse(state.isCompact)

        // 滞回区间内不误切换
        state.update(offsetY: 119, enterCompact: 120, exitCompact: 72)
        XCTAssertFalse(state.isCompact)

        // 越过进入阈值切为单行紧凑汇总
        state.update(offsetY: 120, enterCompact: 120, exitCompact: 72)
        XCTAssertTrue(state.isCompact)

        // 回滚到滞回带内保持紧凑，避免边界抖动
        state.update(offsetY: 85, enterCompact: 120, exitCompact: 72)
        XCTAssertTrue(state.isCompact)

        // 越过退出阈值恢复年月
        state.update(offsetY: 72, enterCompact: 120, exitCompact: 72)
        XCTAssertFalse(state.isCompact)
        XCTAssertTrue(state.isScrolled)

        state.update(offsetY: 0, enterCompact: 120, exitCompact: 72)
        XCTAssertFalse(state.isScrolled)
        XCTAssertFalse(state.isCompact)

        state.update(offsetY: 160, enterCompact: 120, exitCompact: 72)
        state.reset()
        XCTAssertEqual(state, HeaderScrollState())
    }

    @MainActor
    func testStrongReversalRestoresWhileBottomBounceDoesNot() async {
        let controller = BottomBarScrollController()
        func scroll(_ y: CGFloat) {
            controller.handleScroll(tab: .ledger, activeTab: .ledger, metrics: .init(offsetY: y, maxOffsetY: 600))
        }
        scroll(0)
        scroll(180)
        XCTAssertTrue(controller.isCollapsed)
        scroll(100)
        XCTAssertFalse(controller.isCollapsed)
        scroll(600)
        XCTAssertTrue(controller.isCollapsed)
        scroll(680)
        scroll(590)
        XCTAssertTrue(controller.isCollapsed)
        scroll(500)
        XCTAssertFalse(controller.isCollapsed)
    }

    @MainActor
    func testNavigationPreferencesUpgradeAndReload() async throws {
        let suite = "NavigationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PreferencesStore(defaults: defaults)
        XCTAssertEqual(store.quickEntryPosition, .bottom)
        XCTAssertTrue(store.collapseNavigationOnScroll)
        store.privacyBlurEnabled = true
        for position in QuickEntryPosition.allCases {
            store.quickEntryPosition = position
            for collapse in [false, true] {
                store.collapseNavigationOnScroll = collapse
                let restored = PreferencesStore(defaults: defaults)
                XCTAssertEqual(restored.quickEntryPosition, position)
                XCTAssertEqual(restored.collapseNavigationOnScroll, collapse)
                XCTAssertTrue(restored.privacyBlurEnabled)
            }
        }
    }

    @MainActor
    func testScrollFiltersShortContentInactiveTabsAndKeyboard() async {
        let controller = BottomBarScrollController()
        func scroll(_ y: CGFloat, limit: CGFloat = 600, tab: AppTab = .ledger) {
            controller.handleScroll(tab: tab, activeTab: .ledger, metrics: .init(offsetY: y, maxOffsetY: limit))
        }
        scroll(0)
        scroll(60, limit: 60)
        scroll(0)
        scroll(200, tab: .settings)
        scroll(26)
        scroll(32)
        XCTAssertFalse(controller.isCollapsed)
        scroll(42)
        XCTAssertTrue(controller.isCollapsed)
        controller.setAutomaticCollapse(false)
        scroll(0)
        scroll(180)
        XCTAssertFalse(controller.isCollapsed)
        controller.setAutomaticCollapse(true)
        controller.isHiddenForKeyboard = true
        scroll(0)
        scroll(160)
        XCTAssertFalse(controller.isCollapsed)
        controller.onTabChanged(to: .ledger)
        scroll(90)
        scroll(140)
        XCTAssertTrue(controller.isCollapsed)
        scroll(0)
        XCTAssertFalse(controller.isCollapsed)
        scroll(40, limit: 40)
        XCTAssertFalse(controller.isCollapsed)
    }

    @MainActor
    func testNavigationRestoresOnTapAndTabChange() async {
        let controller = BottomBarScrollController()
        for y in [0, 55] {
            controller.handleScroll(tab: .ledger, activeTab: .ledger, metrics: .init(offsetY: CGFloat(y), maxOffsetY: 500))
        }
        XCTAssertTrue(controller.isCollapsed)
        controller.expand()
        XCTAssertFalse(controller.isCollapsed)
        controller.handleScroll(tab: .ledger, activeTab: .ledger, metrics: .init(offsetY: 115, maxOffsetY: 500))
        XCTAssertTrue(controller.isCollapsed)
        controller.onTabChanged(to: .settings)
        XCTAssertFalse(controller.isCollapsed)
    }
}
