import SwiftData
import XCTest
@testable import LiteLedger

final class TrashAndRecurringTests: XCTestCase {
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
    private func makeHarness(includeSync: Bool = true) throws -> TestHarness {
        let schema = LedgerSchema.makeSchema(includeSync: includeSync)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let suite = "test.trash.recurring.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let prefs = PreferencesStore(defaults: defaults)
        let store = LedgerStore(modelContext: container.mainContext, preferences: prefs)
        return TestHarness(container: container, store: store, preferences: prefs, defaultsSuite: suite)
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 10, minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var chinaCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    // MARK: - 1. 回收站软删除与关联安全恢复

    @MainActor
    func testSoftDeleteMovesToTrashAndRestoresLinkedRefundParent() throws {
        let h = try makeHarness()
        defer { h.cleanup() }

        let expenseUid = try h.store.saveManualTransaction(
            type: .expense, amountCents: 188_00, categoryId: "food_homemade",
            paymentMethod: "微信支付", merchant: "盒马鲜生", merchantNote: "", timestamp: Date()
        )
        let refundUid = try h.store.recordRefund(
            parentExpenseUid: expenseUid, refundCents: 28_00, timestamp: Date(), note: "水果退款"
        )

        // 先删退款，再删原支出
        try h.store.deleteTransactionSafely(uid: refundUid, allowUndoToast: false)
        try h.store.deleteTransactionSafely(uid: expenseUid, allowUndoToast: false)

        XCTAssertEqual(h.store.transactions.count, 0)
        XCTAssertEqual(h.store.trashedTransactions.count, 2)
        XCTAssertTrue(h.store.trashedTransactions.allSatisfy { $0.daysRemaining >= 29 && $0.daysRemaining <= 30 })

        // 仅勾选恢复退款时，应自动连带恢复其原支出账单
        let report = try h.store.restoreFromTrash(uids: [refundUid])
        XCTAssertEqual(report.restoredCount, 1)
        XCTAssertEqual(report.alsoRestoredParentsCount, 1)
        XCTAssertEqual(h.store.transactions.count, 2)
        XCTAssertEqual(h.store.trashedTransactions.count, 0)
    }

    // MARK: - 2. 回收站恢复借还归还流水时正确重算借还余额

    @MainActor
    func testRestoreLoanRepaymentRecomputesLoanRemaining() throws {
        let h = try makeHarness()
        defer { h.cleanup() }

        let loanUid = try h.store.createLoan(
            direction: .lend, counterparty: "小王", amountCents: 500_00,
            createdAt: Date(), dueAt: nil, note: "垫付", paymentMethod: "微信支付"
        )
        try h.store.recordLoanRepayment(
            loanUid: loanUid, repayCents: 200_00, timestamp: Date(), paymentMethod: "微信支付", note: "归还200"
        )
        XCTAssertEqual(h.store.loans.first?.remainingCents, 300_00)

        let repayUid = try XCTUnwrap(h.store.repayments(for: loanUid).first?.uid)
        try h.store.deleteTransactionSafely(uid: repayUid, allowUndoToast: false)
        XCTAssertEqual(h.store.loans.first?.remainingCents, 500_00)
        XCTAssertEqual(h.store.trashedTransactions.count, 1)

        _ = try h.store.restoreFromTrash(uids: [repayUid])
        XCTAssertEqual(h.store.loans.first?.remainingCents, 300_00)
        XCTAssertEqual(h.store.loans.first?.status, .open)
        XCTAssertEqual(h.store.trashedTransactions.count, 0)
    }

    // MARK: - 3. 彻底删除保留云同步脱敏墓碑 + 30 天自动清理过期记录

    @MainActor
    func testPermanentDeletePreservesSyncTombstoneAndAutoPurgesExpired() throws {
        let h = try makeHarness(includeSync: true)
        defer { h.cleanup() }

        // 模拟已开启云同步
        let state = try XCTUnwrap(h.store.ensureSyncState())
        state.isSyncEnabled = true
        try h.store.commitChanges(notifyLocalMutation: false)

        let uid1 = try h.store.saveManualTransaction(
            type: .expense, amountCents: 50_00, categoryId: "food_takeout",
            paymentMethod: "支付宝", merchant: "敏感商户名", merchantNote: "私密备注", timestamp: Date()
        )
        let uid2 = try h.store.saveManualTransaction(
            type: .expense, amountCents: 80_00, categoryId: "transport",
            paymentMethod: "微信支付", merchant: "过期账单", merchantNote: "", timestamp: Date()
        )

        try h.store.deleteTransactionSafely(uid: uid1, allowUndoToast: false)
        try h.store.deleteTransactionSafely(uid: uid2, allowUndoToast: false)

        // 彻底删除 uid1：界面消失，但同步墓碑保留且 PII 已清空
        try h.store.permanentlyDeleteFromTrash(uids: [uid1])
        XCTAssertFalse(h.store.trashedTransactions.contains { $0.id == uid1 })
        let raw1 = try XCTUnwrap(h.store.fetchTransaction(uid: uid1, includeDeleted: true))
        XCTAssertTrue(raw1.isSoftDeleted)
        XCTAssertTrue(raw1.isPurgedFromTrash)
        XCTAssertEqual(raw1.merchant, "")
        XCTAssertEqual(raw1.merchantNote, "")

        // 将 uid2 的删除时间设为 31 天前并执行过期自动清理
        let raw2 = try XCTUnwrap(h.store.fetchTransaction(uid: uid2, includeDeleted: true))
        raw2.deletedAtMs = SyncFileNaming.currentUtcMillis() - Int64(31) * 86_400_000
        try h.store.commitChanges(notifyLocalMutation: false)

        let purgedCount = h.store.purgeExpiredTrashIfNeeded()
        XCTAssertEqual(purgedCount, 1)
        XCTAssertTrue(raw2.isPurgedFromTrash)
        XCTAssertTrue(h.store.trashedTransactions.isEmpty)
    }

    // MARK: - 4. 周期日程引擎：多周期、短月月末钳制与成本折算

    func testRecurringScheduleEngineMultiCyclesAndCostNormalization() {
        let cal = chinaCalendar
        // 2026-02-20（2026年2月仅 28 天）
        let febNow = makeDate(year: 2026, month: 2, day: 20)

        let monthEndRule = RecurringRuleSnapshot(
            uid: "r_end", title: "月末账单", amountCents: 300_00, categoryId: "housing",
            paymentMethod: "银行卡", cycle: .monthly, dayOfMonth: 31, isActive: true, lastPostedMonth: nil
        )
        let febSched = RecurringScheduleEngine.currentPeriodSchedule(for: monthEndRule, reference: febNow, calendar: cal)
        XCTAssertEqual(cal.component(.month, from: febSched.date), 2)
        XCTAssertEqual(cal.component(.day, from: febSched.date), 28)
        XCTAssertEqual(febSched.periodKey, "2026-02")

        let yearlyRule = RecurringRuleSnapshot(
            uid: "r_year", title: "88VIP", amountCents: 120_00, categoryId: "shopping",
            paymentMethod: "支付宝", cycle: .yearly, dayOfMonth: 10, anchorMonth: 10, isActive: true, lastPostedMonth: nil
        )
        let quarterlyRule = RecurringRuleSnapshot(
            uid: "r_quarter", title: "季付物业", amountCents: 900_00, categoryId: "housing",
            paymentMethod: "银行卡", cycle: .quarterly, dayOfMonth: 15, anchorMonth: 1, isActive: true, lastPostedMonth: nil
        )
        let pausedRule = RecurringRuleSnapshot(
            uid: "r_paused", title: "已暂停会员", amountCents: 500_00, categoryId: "entertainment",
            paymentMethod: "", cycle: .monthly, dayOfMonth: 5, isActive: false, lastPostedMonth: nil
        )

        XCTAssertEqual(RecurringScheduleEngine.monthlyEquivalentCents(amountCents: 120_00, cycle: .yearly), 10_00)
        XCTAssertEqual(RecurringScheduleEngine.monthlyEquivalentCents(amountCents: 900_00, cycle: .quarterly), 300_00)
        XCTAssertEqual(RecurringScheduleEngine.yearlyEquivalentCents(amountCents: 300_00, cycle: .monthly), 3600_00)

        let summary = RecurringScheduleEngine.computeCostSummary(
            rules: [monthEndRule, yearlyRule, quarterlyRule, pausedRule],
            now: febNow,
            calendar: cal
        )
        XCTAssertEqual(summary.activeCount, 3)
        XCTAssertEqual(summary.pausedCount, 1)
        // 月度折算：300 + 10 + 300 = 610 元（暂停项不计入）
        XCTAssertEqual(summary.monthlyFixedCents, 610_00)
        // 全年预计：3600 + 120 + 3600 = 7320 元
        XCTAssertEqual(summary.yearlyFixedCents, 7320_00)
        XCTAssertEqual(summary.categoryBreakdown.first?.categoryId, "housing")
    }

    // MARK: - 5. 到期周期规则：幂等生成待确认 vs 自动直接入账

    @MainActor
    func testDueRecurringGeneratesIdempotentPendingAndAutoPostsConfiguredRule() throws {
        let h = try makeHarness()
        defer { h.cleanup() }

        let now = makeDate(year: 2026, month: 6, day: 10)
        try h.store.upsertRecurringRule(
            title: "电费", amountCents: 200_00, categoryId: "housing",
            paymentMethod: "支付宝", cycle: .monthly, dayOfMonth: 5,
            autoPostMode: .confirm, reminderDaysBefore: 1, isActive: true
        )
        try h.store.upsertRecurringRule(
            title: "iCloud+", amountCents: 21_00, categoryId: "entertainment",
            paymentMethod: "Apple Pay", cycle: .monthly, dayOfMonth: 8,
            autoPostMode: .autoPost, reminderDaysBefore: 1, isActive: true
        )
        try h.store.upsertRecurringRule(
            title: "未来扣费", amountCents: 99_00, categoryId: "other",
            paymentMethod: "", cycle: .monthly, dayOfMonth: 25,
            autoPostMode: .confirm, reminderDaysBefore: 1, isActive: true
        )

        let firstRun = h.store.processDueRecurringRulesIfNeeded(now: now)
        XCTAssertEqual(firstRun.autoPosted, 1)
        XCTAssertEqual(firstRun.generatedPending, 1)
        XCTAssertEqual(h.store.transactions.count, 1)
        XCTAssertEqual(h.store.transactions.first?.transactionContent, "iCloud+")
        XCTAssertEqual(h.store.pendingRecurringItems.count, 1)
        XCTAssertEqual(h.store.pendingRecurringItems.first?.title, "电费")

        // 重复扫描必须严格幂等
        let secondRun = h.store.processDueRecurringRulesIfNeeded(now: now)
        XCTAssertEqual(secondRun.autoPosted, 0)
        XCTAssertEqual(secondRun.generatedPending, 0)
        XCTAssertEqual(h.store.transactions.count, 1)
        XCTAssertEqual(h.store.pendingRecurringItems.count, 1)
    }

    // MARK: - 6. 待确认账单调额确认、更新默认金额与跳过本期

    @MainActor
    func testConfirmPendingWithOverrideAndSkipPending() throws {
        let h = try makeHarness()
        defer { h.cleanup() }

        let now = makeDate(year: 2026, month: 6, day: 10)
        try h.store.upsertRecurringRule(
            title: "水电费", amountCents: 200_00, categoryId: "housing",
            paymentMethod: "微信支付", cycle: .monthly, dayOfMonth: 5,
            autoPostMode: .confirm, isActive: true
        )
        try h.store.upsertRecurringRule(
            title: "视频会员", amountCents: 25_00, categoryId: "entertainment",
            paymentMethod: "支付宝", cycle: .monthly, dayOfMonth: 6,
            autoPostMode: .confirm, isActive: true
        )

        _ = h.store.processDueRecurringRulesIfNeeded(now: now)
        XCTAssertEqual(h.store.pendingRecurringItems.count, 2)

        let waterPending = try XCTUnwrap(h.store.pendingRecurringItems.first { $0.title == "水电费" })
        let videoPending = try XCTUnwrap(h.store.pendingRecurringItems.first { $0.title == "视频会员" })

        // 水电费调额为 238.50 元并同步更新默认金额
        try h.store.confirmPendingRecurring(
            uid: waterPending.uid,
            overrideAmountCents: 238_50,
            updateRuleDefaultAmount: true,
            actualDate: now
        )
        XCTAssertEqual(h.store.transactions.count, 1)
        XCTAssertEqual(h.store.transactions.first?.amountCents, 238_50)
        XCTAssertEqual(h.store.recurringRules.first { $0.title == "水电费" }?.amountCents, 238_50)

        // 视频会员跳过本期：不产生流水，再次扫描也不重复生成
        try h.store.skipPendingRecurring(uid: videoPending.uid)
        XCTAssertEqual(h.store.transactions.count, 1)
        XCTAssertTrue(h.store.pendingRecurringItems.isEmpty)

        let rescan = h.store.processDueRecurringRulesIfNeeded(now: now)
        XCTAssertEqual(rescan.generatedPending, 0)
        XCTAssertTrue(h.store.pendingRecurringItems.isEmpty)
    }

    // MARK: - 7. 扣费前提醒排期纯函数测试

    func testReminderNotificationPayloadsRespectLeadDaysAndPausedRules() {
        let cal = chinaCalendar
        let now = makeDate(year: 2026, month: 6, day: 1, hour: 8, minute: 0)

        let r1 = RecurringRuleSnapshot(
            uid: "r1", title: "房租", amountCents: 3000_00, categoryId: "housing",
            paymentMethod: "银行卡", cycle: .monthly, dayOfMonth: 5,
            autoPostMode: .confirm, reminderDaysBefore: 3, isActive: true, lastPostedMonth: nil
        )
        let rDisabled = RecurringRuleSnapshot(
            uid: "r2", title: "无提醒", amountCents: 10_00, categoryId: "other",
            paymentMethod: "", cycle: .monthly, dayOfMonth: 5,
            autoPostMode: .confirm, reminderDaysBefore: -1, isActive: true, lastPostedMonth: nil
        )
        let rPaused = RecurringRuleSnapshot(
            uid: "r3", title: "已暂停", amountCents: 10_00, categoryId: "other",
            paymentMethod: "", cycle: .monthly, dayOfMonth: 5,
            autoPostMode: .confirm, reminderDaysBefore: 1, isActive: false, lastPostedMonth: nil
        )

        let payloads = RecurringReminderScheduler.buildNotificationPayloads(
            rules: [r1, rDisabled, rPaused],
            reminderHour: 9,
            reminderMinute: 30,
            now: now,
            calendar: cal
        )
        // 仅 r1 生成最近 2 个周期的提醒（6月2日 09:30 与 7月2日 09:30）
        XCTAssertEqual(payloads.count, 2)
        let firstFire = payloads[0].fireDate
        XCTAssertEqual(cal.component(.month, from: firstFire), 6)
        XCTAssertEqual(cal.component(.day, from: firstFire), 2)
        XCTAssertEqual(cal.component(.hour, from: firstFire), 9)
        XCTAssertEqual(cal.component(.minute, from: firstFire), 30)
        XCTAssertTrue(payloads[0].title.contains("房租"))
        XCTAssertTrue(payloads[0].title.contains("3 天后"))
    }

    // MARK: - 8. Schema v4 备份往返与旧版无扩展字段兼容

    @MainActor
    func testBackupV4RoundTripAndLegacyRecurringImportCompatibility() throws {
        let h1 = try makeHarness()
        let h2 = try makeHarness()
        defer { h1.cleanup(); h2.cleanup() }

        try h1.store.upsertRecurringRule(
            title: "年度云盘", amountCents: 168_00, categoryId: "entertainment",
            paymentMethod: "支付宝", fundingSource: "余额宝", note: "每年续费",
            cycle: .yearly, dayOfMonth: 18, anchorMonth: 9,
            autoPostMode: .confirm, reminderDaysBefore: 7, isActive: true
        )

        let json = try BackupManager.buildBackupJson(
            transactions: h1.store.transactions,
            loans: h1.store.loans,
            budgets: h1.store.budgets,
            recurringRules: h1.store.recurringRules,
            customCategories: h1.preferences.customCategories,
            paymentMethods: h1.preferences.paymentMethods,
            quickTemplates: h1.preferences.quickTemplates
        )
        let res = try BackupManager.importIdempotently(jsonText: json, into: h2.store)
        XCTAssertEqual(res.addedRecurringRules, 1)

        let imported = try XCTUnwrap(h2.store.recurringRules.first)
        XCTAssertEqual(imported.cycle, .yearly)
        XCTAssertEqual(imported.anchorMonth, 9)
        XCTAssertEqual(imported.dayOfMonth, 18)
        XCTAssertEqual(imported.fundingSource, "余额宝")
        XCTAssertEqual(imported.reminderDaysBefore, 7)
        XCTAssertEqual(imported.autoPostMode, .confirm)

        // 旧版仅含基础字段的 Android Schema v4 JSON 应安全默认回落为 MONTHLY + CONFIRM
        let legacyJson = """
        {
          "app": "LiteLedger",
          "schemaVersion": 4,
          "exportedAt": 1766000000000,
          "recurringRules": [
            {
              "uid": "legacy_r1",
              "title": "旧版宽带",
              "amountCents": 9900,
              "categoryId": "housing",
              "paymentMethod": "微信支付",
              "dayOfMonth": 12,
              "isActive": true,
              "lastPostedMonth": "2026-05"
            }
          ]
        }
        """
        let legacyRes = try BackupManager.importIdempotently(jsonText: legacyJson, into: h2.store)
        XCTAssertEqual(legacyRes.addedRecurringRules, 1)
        let legacyRule = try XCTUnwrap(h2.store.recurringRules.first { $0.uid == "legacy_r1" })
        XCTAssertEqual(legacyRule.cycle, .monthly)
        XCTAssertEqual(legacyRule.autoPostMode, .confirm)
        XCTAssertEqual(legacyRule.effectiveLastHandledKey, "2026-05")
    }
}
