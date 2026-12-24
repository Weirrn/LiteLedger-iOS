import XCTest
@testable import LiteLedger

final class LedgerCalculatorTests: XCTestCase {

    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: 0))!
    }

    private func makeTx(
        type: TransactionType,
        cents: Int64,
        categoryId: String = "food_takeout",
        date: Date,
        note: String = ""
    ) -> TransactionSnapshot {
        TransactionSnapshot(
            uid: UUID().uuidString,
            type: type,
            cashFlowDirection: type.cashFlowDirection,
            amountCents: cents,
            categoryId: categoryId,
            paymentMethod: "零钱",
            merchantNote: note,
            counterparty: "",
            loanUid: nil,
            parentTransactionUid: nil,
            timestamp: date,
            source: .manual,
            receiptLocalPath: nil,
            externalDedupKey: nil
        )
    }

    func testAllSevenTransactionTypesBudgetAndConsumptionIsolation() {
        let now = makeDate(year: 2026, month: 12, day: 15)
        let txs: [TransactionSnapshot] = [
            makeTx(type: .expense, cents: 100_00, categoryId: "food_takeout", date: now, note: "午餐"),
            makeTx(type: .refund, cents: 20_00, categoryId: "food_takeout", date: now, note: "退款"),
            makeTx(type: .income, cents: 10000_00, categoryId: "salary", date: now, note: "工资"),
            makeTx(type: .lend, cents: 500_00, categoryId: "loan", date: now, note: "借出"),
            makeTx(type: .lendRepay, cents: 200_00, categoryId: "loan", date: now, note: "收回"),
            makeTx(type: .borrow, cents: 300_00, categoryId: "loan", date: now, note: "借入"),
            makeTx(type: .borrowRepay, cents: 100_00, categoryId: "loan", date: now, note: "还款")
        ]
        let budgets = [
            BudgetSnapshot(compositeKey: "2026-12::ALL", monthKey: "2026-12", categoryId: nil, monthlyLimitCents: 1000_00),
            BudgetSnapshot(compositeKey: "2026-12::food_takeout", monthKey: "2026-12", categoryId: "food_takeout", monthlyLimitCents: 200_00)
        ]

        let summary = LedgerCalculator.computeMonthSummary(
            transactions: txs,
            budgets: budgets,
            year: 2026,
            month: 12,
            now: now,
            calendar: utcCalendar
        )

        // 借还 4 类绝不计入消费、收入或预算
        XCTAssertEqual(summary.grossExpenseCents, 100_00)
        XCTAssertEqual(summary.refundCents, 20_00)
        XCTAssertEqual(summary.netExpenseCents, 80_00)
        XCTAssertEqual(summary.incomeCents, 10000_00)
        XCTAssertEqual(summary.netBalanceCents, 9920_00)
        XCTAssertEqual(summary.budgetRemainingCents, 920_00)
        XCTAssertEqual(summary.todayExpenseCents, 80_00)
        XCTAssertEqual(summary.daysElapsedInMonth, 15)
        XCTAssertEqual(summary.daysRemainingIncludingToday, 17)

        let progress = LedgerCalculator.computeBudgetProgressForMonth(
            transactions: txs,
            budgets: budgets,
            year: 2026,
            month: 12,
            calendar: utcCalendar
        )
        let takeout = progress.first(where: { $0.categoryId == "food_takeout" })
        XCTAssertNotNil(takeout)
        XCTAssertEqual(takeout?.netSpentCents, 80_00)
        XCTAssertEqual(takeout?.ratio ?? 0, 0.4, accuracy: 0.0001)
    }

    func testEnteredAmountsKeepCentsAndAcceptCurrencyPaste() {
        XCTAssertEqual(LedgerAmountInput.cents("12."), 1200)
        XCTAssertEqual(LedgerAmountInput.cents("12.0"), 1200)
        XCTAssertEqual(LedgerAmountInput.cents("12.05"), 1205)
        XCTAssertEqual(LedgerAmountInput.cents(".09"), 9)
        XCTAssertEqual(LedgerAmountInput.cents(" ￥ 1,234.56 "), 123456)
        for cents: Int64 in [1, 10, 100, 1001, 123456, Int64.max] {
            XCTAssertEqual(LedgerAmountInput.cents(Formatters.centsToInputString(cents)), cents)
        }
    }

    func testEnteredAmountsRejectInvalidAndOverflowingValues() {
        for value in ["", ".", "0", "-1", "1.234", "1.2.3", "13元", "1e3", "0.00",
                      "2,50", "1,2,345", "1 20", "92233720368547758.08"] {
            XCTAssertNil(LedgerAmountInput.cents(value), value)
        }
    }

    func testExactCentsParsingWithoutFloatingPointDrift() {
        XCTAssertEqual(Formatters.parseYuanToCents("19.99"), 1999)
        XCTAssertEqual(Formatters.parseYuanToCents("¥1,234.56"), 123456)
        XCTAssertEqual(Formatters.parseYuanToCents("0.01"), 1)
        XCTAssertEqual(Formatters.parseYuanToCents("100"), 10000)
        XCTAssertNil(Formatters.parseYuanToCents("0"))
        XCTAssertNil(Formatters.parseYuanToCents("-12.3"))
        XCTAssertEqual(Formatters.formatYuan(cents: 123456), "¥1,234.56")
        XCTAssertEqual(Formatters.formatCompactYuan(cents: 450000), "¥4,500")
        XCTAssertEqual(Formatters.formatYuan(cents: 4200, privacyBlur: true), "¥****")
    }

    func testAndroidBackupSchemaV4PreviewAndLegacyMigration() throws {
        let json = """
        {
          "app": "LiteLedger",
          "schemaVersion": 4,
          "exportedAt": 1765780000000,
          "transactions": [
            {
              "uid": "tx-1",
              "type": "EXPENSE",
              "cashFlowDirection": "OUT",
              "amountCents": 4200,
              "categoryId": "food",
              "paymentMethod": "微信支付",
              "merchantNote": "星巴克",
              "counterparty": "",
              "timestamp": 1765780000000,
              "source": "MANUAL"
            }
          ],
          "loans": [],
          "budgets": [
            { "categoryId": "food", "monthlyLimitCents": 80000, "monthKey": "2026-12" }
          ],
          "recurringRules": []
        }
        """

        let preview = try BackupManager.parsePreview(jsonText: json)
        XCTAssertEqual(preview.schemaVersion, 4)
        XCTAssertEqual(preview.transactionCount, 1)
        XCTAssertEqual(preview.legacyFoodCount, 2)
        XCTAssertEqual(preview.legacyWalletCount, 0)
        XCTAssertTrue(preview.hasLegacyMappings)

        XCTAssertEqual(BackupManager.migrateLegacyCategoryId("food").mappedValue, "food_takeout")
        XCTAssertEqual(BackupManager.migrateLegacyPaymentMethod("微信支付").mappedValue, "微信支付")
        XCTAssertEqual(BackupManager.migrateLegacyPaymentMethod("支付宝").mappedValue, "支付宝")
        XCTAssertEqual(BackupManager.migrateLegacyPaymentMethod("银行卡").mappedValue, "银行卡")
    }

    func testLegacySourceSplitPreservesUnknownChannel() {
        let bank = PaymentMethodDefaults.split("招商银行储蓄卡", source: nil)
        XCTAssertEqual(bank.method, "")
        XCTAssertEqual(bank.source, "招商银行储蓄卡")
        let wallet = PaymentMethodDefaults.split("余额宝", source: nil)
        XCTAssertEqual(wallet.method, "支付宝")
        XCTAssertEqual(wallet.source, "余额宝")
        XCTAssertEqual(PaymentMethodDefaults.split("支付宝", source: nil).source, "")
    }

    private func monthlyStats(_ txs: [TransactionSnapshot], now: Date, offset: Int = 0,
                              type: TransactionType = .expense) -> AnalyticsSnapshot {
        LedgerCalculator.computeAnalytics(transactions: txs, period: .month, type: type,
                                          periodOffset: offset, now: now, calendar: utcCalendar)
    }

    func testAnalyticsLeapMonthUsesNetDailyTotalsAndSeparatesIncome() {
        let now = makeDate(year: 2024, month: 2, day: 29)
        let first = makeDate(year: 2024, month: 2, day: 1)
        let txs = [
            makeTx(type: .expense, cents: 1000, date: first),
            makeTx(type: .refund, cents: 300, date: first),
            makeTx(type: .refund, cents: 900, date: now),
            makeTx(type: .income, cents: 1200, date: now),
            makeTx(type: .lend, cents: 500, date: now)
        ]
        let data = monthlyStats(txs, now: now)
        let days = AnalyticsSeries.month(data, now: now, calendar: utcCalendar)
        XCTAssertEqual(days.count, 29)
        XCTAssertEqual(days.first?.cents, 700)
        XCTAssertEqual(days.last?.cents, -900)
        XCTAssertEqual(days.last?.cumulative, -200)
        XCTAssertEqual(days.last?.cumulative, data.netExpenseCents)
        let income = monthlyStats(txs, now: now, type: .income)
        XCTAssertEqual(AnalyticsSeries.month(income, now: now, calendar: utcCalendar).last?.cumulative, 1200)
    }

    func testAnalyticsDaysExcludeFutureAndDoNotInferMissingHistory() {
        let now = makeDate(year: 2026, month: 12, day: 17)
        let date = makeDate(year: 2026, month: 12, day: 14)
        let txs = [makeTx(type: .expense, cents: 500, date: date), makeTx(type: .refund, cents: 500, date: date)]
        let days = AnalyticsSeries.month(monthlyStats(txs, now: now), now: now, calendar: utcCalendar)
        XCTAssertEqual(days.filter(\.isFuture).count, 14)
        XCTAssertTrue(days[13].hasRecords)
        XCTAssertEqual(days[13].cents, 0)
        XCTAssertFalse(days[14].hasRecords)
        XCTAssertEqual(AnalyticsSeries.missingExpenseDays(days, now: now, calendar: utcCalendar), 2)
        let empty = AnalyticsSeries.month(monthlyStats([], now: now), now: now, calendar: utcCalendar)
        XCTAssertEqual(AnalyticsSeries.missingExpenseDays(empty, now: now, calendar: utcCalendar), 0)
    }

    func testAnalyticsCategoryChangeComparesMatchingDaysAcrossYears() {
        let now = makeDate(year: 2026, month: 1, day: 5)
        let prior = makeDate(year: 2025, month: 12, day: 5)
        let txs = [
            makeTx(type: .expense, cents: 1000, date: prior),
            makeTx(type: .expense, cents: 9000, date: makeDate(year: 2025, month: 12, day: 6)),
            makeTx(type: .expense, cents: 1500, date: now),
            makeTx(type: .refund, cents: 200, date: now),
            makeTx(type: .expense, cents: 8000, categoryId: "other", date: now)
        ]
        let change = AnalyticsSeries.largestChange(current: monthlyStats(txs, now: now),
                                                   previous: monthlyStats(txs, now: now, offset: -1),
                                                   through: 5, calendar: utcCalendar)
        XCTAssertEqual(change?.delta, 300)
        XCTAssertEqual(AnalyticsSeries.offset(to: prior, unit: .month, now: now, calendar: utcCalendar), -1)
        XCTAssertEqual(AnalyticsSeries.offset(to: prior, unit: .day, now: now, calendar: utcCalendar), -31)
        XCTAssertEqual(AnalyticsSeries.offset(to: now, unit: .month, now: prior, calendar: utcCalendar), 0)
    }

    func testCalendarAmountFormattingKeepsDecimalsUnderHundredAndCompactsLargeValues() {
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 0), "0")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 58), "0.58")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 400), "4")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 480), "4.8")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 860), "8.6")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 7154), "71.54")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 9999), "99.99")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 10000), "100")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 23460), "235")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 116490), "1165")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 161093), "1611")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 999949), "9999")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 999950), "1万")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 1248000), "1.2万")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 9995000), "10万")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: 12345600), "12万")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: -860), "-8.6")
        XCTAssertEqual(Formatters.formatCalendarAmount(cents: -26784), "-268")
    }

    func testHeatmapScaleResistsOutliersAndHandlesSparseOrUniformMonths() {
        let now = makeDate(year: 2026, month: 12, day: 23)
        // 1. 单日与全月等额均落中档 3
        let singleDay = AnalyticsSeries.month(
            monthlyStats([makeTx(type: .expense, cents: 2000, date: makeDate(year: 2026, month: 12, day: 1))], now: now),
            now: now, calendar: utcCalendar
        )
        let singleScale = AnalyticsHeatmapScale(days: singleDay)
        XCTAssertEqual(singleScale.level(for: singleDay[0]), 3)
        XCTAssertEqual(singleScale.level(for: singleDay[1]), 0) // 无记录
        XCTAssertEqual(singleScale.level(for: singleDay[24]), 0) // 未来

        let uniformTxs = [1, 2, 3].map {
            makeTx(type: .expense, cents: 5000, date: makeDate(year: 2026, month: 12, day: $0))
        }
        let uniformDays = AnalyticsSeries.month(monthlyStats(uniformTxs, now: now), now: now, calendar: utcCalendar)
        let uniformScale = AnalyticsHeatmapScale(days: uniformDays)
        XCTAssertEqual(uniformScale.level(for: uniformDays[0]), 3)
        XCTAssertEqual(uniformScale.level(for: uniformDays[2]), 3)

        // 2. 0 元抵消日返回 0，不误着消费热力色
        let offsetTxs = [
            makeTx(type: .expense, cents: 5000, date: makeDate(year: 2026, month: 12, day: 5)),
            makeTx(type: .refund, cents: 5000, date: makeDate(year: 2026, month: 12, day: 5)),
            makeTx(type: .expense, cents: 3000, date: makeDate(year: 2026, month: 12, day: 6))
        ]
        let offsetDays = AnalyticsSeries.month(monthlyStats(offsetTxs, now: now), now: now, calendar: utcCalendar)
        let offsetScale = AnalyticsHeatmapScale(days: offsetDays)
        XCTAssertTrue(offsetDays[4].hasRecords)
        XCTAssertEqual(offsetDays[4].cents, 0)
        XCTAssertEqual(offsetScale.level(for: offsetDays[4]), 0)

        // 3. 抗极值：17 日极端大额 12,000 元不应压扁其余日常消费层级
        let amountsCents: [(Int, Int64)] = [
            (1, 7154), (2, 860), (3, 480), (4, 23460), (5, 116490), (6, 20090),
            (7, 2049), (8, 400), (9, 3805), (10, 32930), (11, 23676), (12, 4800),
            (13, 8857), (14, 780), (15, 29989), (16, 10260), (17, 1200000), (18, 76800)
        ]
        let txs = amountsCents.map { day, cents in
            makeTx(type: .expense, cents: cents, date: makeDate(year: 2026, month: 12, day: day))
        }
        let days = AnalyticsSeries.month(monthlyStats(txs, now: now), now: now, calendar: utcCalendar)
        let scale = AnalyticsHeatmapScale(days: days)
        XCTAssertEqual(scale.level(for: days[7]), 1)   // 4 元
        XCTAssertEqual(scale.level(for: days[0]), 2)   // 71.54 元
        XCTAssertEqual(scale.level(for: days[3]), 3)   // 234.60 元
        XCTAssertEqual(scale.level(for: days[17]), 4)  // 768 元
        XCTAssertEqual(scale.level(for: days[4]), 5)   // 1164.90 元
        XCTAssertEqual(scale.level(for: days[16]), 5)  // 12000 元离群大额
    }
}
