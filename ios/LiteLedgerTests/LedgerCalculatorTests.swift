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
        XCTAssertEqual(preview.legacyWalletCount, 1)
        XCTAssertTrue(preview.hasLegacyMappings)

        XCTAssertEqual(BackupManager.migrateLegacyCategoryId("food").mappedValue, "food_takeout")
        XCTAssertEqual(BackupManager.migrateLegacyPaymentMethod("微信支付").mappedValue, "零钱")
        XCTAssertEqual(BackupManager.migrateLegacyPaymentMethod("支付宝").mappedValue, "余额宝")
        XCTAssertEqual(BackupManager.migrateLegacyPaymentMethod("银行卡").mappedValue, "储蓄卡")
    }
}
