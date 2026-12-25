import Foundation

/// 仅在用户于设置页主动点击「导入演示数据」时触发；全新安装默认空白账本
enum SeedData {
    @MainActor
    static func populate(into store: LedgerStore, now: Date = Date()) {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: now)
        let monthKey = Formatters.formatMonthKey(year: comps.year ?? 2026, month: comps.month ?? 1)

        func ts(daysAgo: Int, hour: Int, minute: Int) -> Date {
            let base = cal.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
        }

        // 预算
        store.upsertBudget(monthKey: monthKey, categoryId: nil, monthlyLimitCents: 4500_00)
        store.upsertBudget(monthKey: monthKey, categoryId: "food_takeout", monthlyLimitCents: 1000_00)
        store.upsertBudget(monthKey: monthKey, categoryId: "food_homemade", monthlyLimitCents: 600_00)
        store.upsertBudget(monthKey: monthKey, categoryId: "shopping", monthlyLimitCents: 800_00)
        store.upsertBudget(monthKey: monthKey, categoryId: "transport", monthlyLimitCents: 400_00)

        // 基础消费与收入
        _ = try? store.saveManualTransaction(
            type: .expense, amountCents: 15_90, categoryId: "food_takeout",
            paymentMethod: "支付宝", fundingSource: "招商银行储蓄卡",
            transactionContent: "生椰拿铁", merchant: "瑞幸咖啡", merchantNote: "使用了优惠券",
            timestamp: ts(daysAgo: 0, hour: 15, minute: 30), source: .ocr, tags: ["下午茶", "非刚需"]
        )
        _ = try? store.saveManualTransaction(
            type: .expense, amountCents: 32_00, categoryId: "food_takeout",
            paymentMethod: "支付宝", fundingSource: "余额宝", transactionContent: "轻食沙拉", merchantNote: "工作午餐",
            timestamp: ts(daysAgo: 0, hour: 12, minute: 20), source: .template
        )
        _ = try? store.saveManualTransaction(
            type: .expense, amountCents: 36_50, categoryId: "transport",
            paymentMethod: "支付宝", fundingSource: "余额宝", transactionContent: "快车", merchant: "滴滴出行", merchantNote: "软件园到万象天地",
            timestamp: ts(daysAgo: 1, hour: 18, minute: 40), source: .manual
        )
        _ = try? store.saveManualTransaction(
            type: .income, amountCents: 16500_00, categoryId: "salary",
            paymentMethod: "储蓄卡", merchantNote: "本月工资到账",
            timestamp: ts(daysAgo: 3, hour: 10, minute: 0), source: .manual
        )

        // 消费 + 部分退款示例
        if let hemaUid = try? store.saveManualTransaction(
            type: .expense, amountCents: 188_00, categoryId: "food_homemade",
            paymentMethod: "微信支付", fundingSource: "信用卡", transactionContent: "生鲜食材采购", merchant: "盒马鲜生", merchantNote: "",
            timestamp: ts(daysAgo: 2, hour: 19, minute: 10), source: .manual
        ) {
            _ = try? store.recordRefund(
                parentExpenseUid: hemaUid,
                refundCents: 28_00,
                timestamp: ts(daysAgo: 1, hour: 11, minute: 30),
                note: "盒马水果售后部分退款"
            )
        }

        // 借出 + 部分收回示例
        if let loanUid = try? store.createLoan(
            direction: .lend,
            counterparty: "小王",
            amountCents: 500_00,
            createdAt: ts(daysAgo: 4, hour: 20, minute: 0),
            dueAt: ts(daysAgo: -10, hour: 18, minute: 0),
            note: "聚餐垫付周转",
            paymentMethod: "零钱"
        ) {
            try? store.recordLoanRepayment(
                loanUid: loanUid,
                repayCents: 200_00,
                timestamp: ts(daysAgo: 1, hour: 15, minute: 0),
                paymentMethod: "零钱",
                note: "小王先还一部分"
            )
        }

        // 周期规则（展示多周期与提醒配置）
        try? store.upsertRecurringRule(
            title: "月租房租", amountCents: 2400_00, categoryId: "housing",
            paymentMethod: "银行卡", fundingSource: "储蓄卡",
            cycle: .monthly, dayOfMonth: 5, autoPostMode: .confirm, reminderDaysBefore: 3, isActive: true
        )
        try? store.upsertRecurringRule(
            title: "iCloud+ 与云存储", amountCents: 21_00, categoryId: "entertainment",
            paymentMethod: "Apple Pay", fundingSource: "信用卡",
            cycle: .monthly, dayOfMonth: 15, autoPostMode: .autoPost, reminderDaysBefore: 1, isActive: true
        )
        try? store.upsertRecurringRule(
            title: "88VIP 年度会员", amountCents: 88_00, categoryId: "shopping",
            paymentMethod: "支付宝", fundingSource: "余额宝",
            cycle: .yearly, dayOfMonth: 10, anchorMonth: 10, autoPostMode: .confirm, reminderDaysBefore: 7, isActive: true
        )
    }
}
