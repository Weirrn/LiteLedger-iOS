import Foundation

struct MonthSummaryMetrics: Sendable {
    let grossExpenseCents: Int64
    let refundCents: Int64
    let netExpenseCents: Int64
    let incomeCents: Int64
    let netBalanceCents: Int64
    let totalBudgetLimitCents: Int64?
    let budgetRemainingCents: Int64?
    let budgetRatio: Double
    let daysRemainingIncludingToday: Int
    let dailyAvailableCents: Int64?
    let daysElapsedInMonth: Int
    let totalDaysInMonth: Int
    let timeProgressRatio: Double
    let projectedMonthEndExpenseCents: Int64
    let todayExpenseCents: Int64
}

struct CategoryBudgetProgress: Identifiable, Sendable {
    let categoryId: String?
    let title: String
    let grossSpentCents: Int64
    let refundCents: Int64
    let netSpentCents: Int64
    let limitCents: Int64
    let isConfigured: Bool
    let ratio: Double
    let isWarning: Bool
    let isExceeded: Bool

    var id: String { categoryId ?? "TOTAL" }
}

struct OfflineBudgetInsights: Sendable {
    let paceStatusTitle: String
    let paceSummaryText: String
    let isPaceWarning: Bool
    let isProjectedOverspend: Bool
    let projectedMonthEndCents: Int64
    let projectedDeltaVsBudgetCents: Int64?
    let recommendedDailyCents: Int64?
    let nearLimitCategories: [CategoryBudgetProgress]
    let samePeriodLastMonthDeltaPercent: Double?
}

struct LoanSummaryMetrics: Sendable {
    let totalReceivableCents: Int64
    let totalPayableCents: Int64
    let openReceivableCount: Int
    let openPayableCount: Int
}

struct TrendBucket: Identifiable, Sendable {
    let id: String
    let label: String
    let detailTitle: String
    let amountCents: Int64
    let count: Int
    let startDate: Date
    let endDate: Date
}

struct CategoryBreakdownItem: Identifiable, Sendable {
    let category: LedgerCategory
    let grossCents: Int64
    let refundCents: Int64
    let netCents: Int64
    let count: Int
    let sharePercent: Double

    var id: String { category.id }
}

struct MerchantRankItem: Identifiable, Sendable {
    let merchantName: String
    let totalCents: Int64
    let count: Int
    let primaryCategoryId: String

    var id: String { merchantName }
}

struct DayTransactionGroup: Identifiable, Sendable {
    let dateKey: String
    let headerTitle: String
    let dayNetExpenseCents: Int64
    let dayIncomeCents: Int64
    let transactions: [TransactionSnapshot]

    var id: String { dateKey }
}

struct AnalyticsSnapshot: Sendable {
    let periodTitle: String
    let comparisonLabel: String?
    let grossExpenseCents: Int64
    let refundCents: Int64
    let netExpenseCents: Int64
    let incomeCents: Int64
    let totalDisplayCents: Int64
    let savingsRatePercent: Int?
    let averageLabel: String
    let averageCents: Int64
    let maxSingleCents: Int64
    let previousDeltaPercent: Double?
    let transactionCount: Int
    let topCategoryName: String
    let buckets: [TrendBucket]
    let categoryBreakdown: [CategoryBreakdownItem]
    let topTransactions: [TransactionSnapshot]
    let isLineChartPreferred: Bool
    let topMerchants: [MerchantRankItem]
    let anomalousTransactions: [TransactionSnapshot]
    let periodTransactions: [TransactionSnapshot]
}

/// 全局财务计算单一事实来源（与 Android LedgerCalculator.kt 口径 100% 一致）
/// - EXPENSE: +总消费, +净消费, 占用预算
/// - REFUND:  +退款, -净消费（按退款日期归属原分类）, 释放预算
/// - INCOME:  +收入, 不增加预算
/// - LEND / LEND_REPAY / BORROW / BORROW_REPAY: 不计入消费、收入与预算
enum LedgerCalculator {

    static func computeMonthSummary(
        transactions: [TransactionSnapshot],
        budgets: [BudgetSnapshot],
        year: Int,
        month: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> MonthSummaryMetrics {
        let monthKey = Formatters.formatMonthKey(year: year, month: month)
        let todayKey = Formatters.formatDateKey(date: now, calendar: calendar)

        let monthTxs = transactions.filter { Formatters.formatMonthKey(date: $0.timestamp, calendar: calendar) == monthKey }
        let grossExpense = monthTxs.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
        let refund = monthTxs.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        let netExpense = grossExpense - refund
        let income = monthTxs.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }

        let todayTxs = transactions.filter { Formatters.formatDateKey(date: $0.timestamp, calendar: calendar) == todayKey }
        let todayGross = todayTxs.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
        let todayRefund = todayTxs.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        let todayNetExpense = max(Int64(0), todayGross - todayRefund)

        let totalBudgetLimit = budgets
            .first(where: { $0.monthKey == monthKey && $0.categoryId == nil })
            .flatMap { $0.monthlyLimitCents > 0 ? $0.monthlyLimitCents : nil }

        let remaining = totalBudgetLimit.map { $0 - netExpense }
        let ratio: Double = {
            guard let limit = totalBudgetLimit, limit > 0 else { return 0 }
            return max(0, Double(netExpense) / Double(limit))
        }()

        let nowComps = calendar.dateComponents([.year, .month, .day], from: now)
        let nowYear = nowComps.year ?? year
        let nowMonth = nowComps.month ?? month
        let nowDay = nowComps.day ?? 1

        let targetFirstDay = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? now
        let maxDays = calendar.range(of: .day, in: .month, for: targetFirstDay)?.count ?? 30

        let daysLeftInclusive: Int
        let daysElapsed: Int
        if year == nowYear && month == nowMonth {
            daysLeftInclusive = max(1, maxDays - nowDay + 1)
            daysElapsed = min(max(nowDay, 1), maxDays)
        } else if year > nowYear || (year == nowYear && month > nowMonth) {
            daysLeftInclusive = maxDays
            daysElapsed = 0
        } else {
            daysLeftInclusive = 0
            daysElapsed = maxDays
        }

        let timeRatio = maxDays > 0 ? min(max(Double(daysElapsed) / Double(maxDays), 0), 1) : 0
        let projectedMonthEnd: Int64
        if daysElapsed <= 0 {
            projectedMonthEnd = 0
        } else if daysElapsed >= maxDays {
            projectedMonthEnd = max(0, netExpense)
        } else {
            projectedMonthEnd = Int64((Double(max(0, netExpense)) / Double(daysElapsed)) * Double(maxDays))
        }

        let dailyAvailable: Int64?
        if let rem = remaining, rem > 0, daysLeftInclusive > 0 {
            dailyAvailable = rem / Int64(daysLeftInclusive)
        } else if let rem = remaining, rem >= 0, daysLeftInclusive == 0 {
            dailyAvailable = rem
        } else {
            dailyAvailable = nil
        }

        return MonthSummaryMetrics(
            grossExpenseCents: grossExpense,
            refundCents: refund,
            netExpenseCents: netExpense,
            incomeCents: income,
            netBalanceCents: income - netExpense,
            totalBudgetLimitCents: totalBudgetLimit,
            budgetRemainingCents: remaining,
            budgetRatio: ratio,
            daysRemainingIncludingToday: daysLeftInclusive,
            dailyAvailableCents: dailyAvailable,
            daysElapsedInMonth: daysElapsed,
            totalDaysInMonth: maxDays,
            timeProgressRatio: timeRatio,
            projectedMonthEndExpenseCents: projectedMonthEnd,
            todayExpenseCents: todayNetExpense
        )
    }

    static func computeBudgetProgressForMonth(
        transactions: [TransactionSnapshot],
        budgets: [BudgetSnapshot],
        year: Int,
        month: Int,
        customCategories: [CustomCategoryDef] = [],
        calendar: Calendar = .current
    ) -> [CategoryBudgetProgress] {
        let monthKey = Formatters.formatMonthKey(year: year, month: month)
        let monthTxs = transactions.filter { Formatters.formatMonthKey(date: $0.timestamp, calendar: calendar) == monthKey }
        let monthBudgets = budgets.filter { $0.monthKey == monthKey }

        let totalGross = monthTxs.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
        let totalRefund = monthTxs.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        let totalNet = totalGross - totalRefund

        let totalRec = monthBudgets.first(where: { $0.categoryId == nil })
        let totalLimit = totalRec?.monthlyLimitCents ?? 0
        let totalConfigured = totalLimit > 0
        let totalRatio = totalConfigured ? max(0, Double(totalNet) / Double(totalLimit)) : 0

        let totalItem = CategoryBudgetProgress(
            categoryId: nil,
            title: "月度总预算",
            grossSpentCents: totalGross,
            refundCents: totalRefund,
            netSpentCents: totalNet,
            limitCents: totalLimit,
            isConfigured: totalConfigured,
            ratio: totalRatio,
            isWarning: totalConfigured && totalRatio >= 0.8 && totalRatio < 1.0,
            isExceeded: totalConfigured && totalRatio >= 1.0
        )

        var grossByCat: [String: Int64] = [:]
        var refundByCat: [String: Int64] = [:]
        for tx in monthTxs {
            if tx.type == .expense {
                grossByCat[tx.categoryId, default: 0] += tx.amountCents
            } else if tx.type == .refund {
                refundByCat[tx.categoryId, default: 0] += tx.amountCents
            }
        }

        let baseCats = CategoryCatalog.expenseCategories(custom: customCategories)
        let knownIds = Set(baseCats.map(\.id))
        let extraIds = monthBudgets.compactMap(\.categoryId).filter { !knownIds.contains($0) }
        var seen = Set<String>()
        let uniqueExtra = extraIds.filter { seen.insert($0).inserted }
        let allCats = baseCats + uniqueExtra.map { CategoryCatalog.byId($0, custom: customCategories) }

        let catItems = allCats.map { cat -> CategoryBudgetProgress in
            let limit = monthBudgets.first(where: { $0.categoryId == cat.id })?.monthlyLimitCents ?? 0
            let configured = limit > 0
            let gross = grossByCat[cat.id] ?? 0
            let refund = refundByCat[cat.id] ?? 0
            let net = gross - refund
            let ratio = configured ? max(0, Double(net) / Double(limit)) : 0
            return CategoryBudgetProgress(
                categoryId: cat.id,
                title: cat.name,
                grossSpentCents: gross,
                refundCents: refund,
                netSpentCents: net,
                limitCents: limit,
                isConfigured: configured,
                ratio: ratio,
                isWarning: configured && ratio >= 0.8 && ratio < 1.0,
                isExceeded: configured && ratio >= 1.0
            )
        }

        return [totalItem] + catItems
    }

    static func computeOfflineBudgetInsights(
        transactions: [TransactionSnapshot],
        budgets: [BudgetSnapshot],
        year: Int,
        month: Int,
        customCategories: [CustomCategoryDef] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> OfflineBudgetInsights {
        let summary = computeMonthSummary(transactions: transactions, budgets: budgets, year: year, month: month, now: now, calendar: calendar)
        let progressList = computeBudgetProgressForMonth(
            transactions: transactions,
            budgets: budgets,
            year: year,
            month: month,
            customCategories: customCategories,
            calendar: calendar
        )
        let nearLimit = progressList
            .filter { $0.categoryId != nil && $0.isConfigured && $0.ratio >= 0.8 }
            .sorted { $0.ratio > $1.ratio }

        let targetFirst = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? now
        let prevFirst = calendar.date(byAdding: .month, value: -1, to: targetFirst) ?? targetFirst
        let prevMaxDays = calendar.range(of: .day, in: .month, for: prevFirst)?.count ?? 30
        let compareDay = min(max(summary.daysElapsedInMonth, 1), prevMaxDays)
        let prevEnd = calendar.date(byAdding: .day, value: compareDay, to: prevFirst) ?? prevFirst

        let prevTxs = transactions.filter { $0.timestamp >= prevFirst && $0.timestamp < prevEnd }
        let prevNet = prevTxs.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
            - prevTxs.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }

        let momDelta: Double? = prevNet > 0
            ? (Double(summary.netExpenseCents - prevNet) / Double(prevNet)) * 100.0
            : nil

        let limit = summary.totalBudgetLimitCents
        let projectedDelta = limit.map { summary.projectedMonthEndExpenseCents - $0 }
        let isProjectedOver = (projectedDelta ?? 0) > 0
        let isAlreadyOver = (summary.budgetRemainingCents ?? 0) < 0
        let isPaceFast = limit != nil && summary.timeProgressRatio > 0 && summary.budgetRatio > summary.timeProgressRatio + 0.1

        let title: String
        let text: String
        if limit == nil {
            title = "未设置月度总预算"
            text = "建议设定本月总预算，系统将自动离线跟踪日均可用额度与月末超支风险。"
        } else if isAlreadyOver, let rem = summary.budgetRemainingCents {
            title = "本月预算已超支"
            text = "净支出已超过预算 \(Formatters.formatCompactYuan(cents: abs(rem)))，建议暂停非必要消费。"
        } else if isProjectedOver, let delta = projectedDelta {
            title = "预计月末将超支"
            text = "按当前消费速度，预计月末支出 \(Formatters.formatCompactYuan(cents: summary.projectedMonthEndExpenseCents))，超出预算 \(Formatters.formatCompactYuan(cents: delta))。"
        } else if isPaceFast {
            title = "消费节奏略偏快"
            text = "已用预算 \(Int(summary.budgetRatio * 100))%，高于时间进度 \(Int(summary.timeProgressRatio * 100))%，建议把日均控制在 \(Formatters.formatCompactYuan(cents: summary.dailyAvailableCents ?? 0)) 内。"
        } else {
            title = "消费节奏健康平稳"
            text = "预算余量充足，预计月末支出 \(Formatters.formatCompactYuan(cents: summary.projectedMonthEndExpenseCents))，仍在计划范围内。"
        }

        return OfflineBudgetInsights(
            paceStatusTitle: title,
            paceSummaryText: text,
            isPaceWarning: isAlreadyOver || isProjectedOver || isPaceFast,
            isProjectedOverspend: isAlreadyOver || isProjectedOver,
            projectedMonthEndCents: summary.projectedMonthEndExpenseCents,
            projectedDeltaVsBudgetCents: projectedDelta,
            recommendedDailyCents: summary.dailyAvailableCents,
            nearLimitCategories: nearLimit,
            samePeriodLastMonthDeltaPercent: momDelta
        )
    }

    static func computeLoanSummary(loans: [LoanSnapshot]) -> LoanSummaryMetrics {
        let openLends = loans.filter { $0.direction == .lend && $0.remainingCents > 0 }
        let openBorrows = loans.filter { $0.direction == .borrow && $0.remainingCents > 0 }
        return LoanSummaryMetrics(
            totalReceivableCents: openLends.reduce(0) { $0 + $1.remainingCents },
            totalPayableCents: openBorrows.reduce(0) { $0 + $1.remainingCents },
            openReceivableCount: openLends.count,
            openPayableCount: openBorrows.count
        )
    }

    static func rankCategoriesByFrequency(
        transactions: [TransactionSnapshot],
        type: TransactionType,
        customCategories: [CustomCategoryDef] = [],
        customOrderIds: [String] = []
    ) -> [LedgerCategory] {
        let base = CategoryCatalog.forType(type, custom: customCategories)
        if !customOrderIds.isEmpty {
            let indexMap = Dictionary(uniqueKeysWithValues: customOrderIds.enumerated().map { ($1, $0) })
            return base.sorted { (indexMap[$0.id] ?? Int.max) < (indexMap[$1.id] ?? Int.max) }
        }
        var counts: [String: Int] = [:]
        for tx in transactions where tx.type == type {
            counts[tx.categoryId, default: 0] += 1
        }
        guard !counts.isEmpty else { return base }
        return base.sorted { (counts[$0.id] ?? 0) > (counts[$1.id] ?? 0) }
    }

    static func groupByDay(
        transactions: [TransactionSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DayTransactionGroup] {
        let grouped = Dictionary(grouping: transactions) { Formatters.formatDateKey(date: $0.timestamp, calendar: calendar) }
        return grouped.keys.sorted(by: >).compactMap { key -> DayTransactionGroup? in
            guard let list = grouped[key], let sample = list.first else { return nil }
            let sortedList = list.sorted { $0.timestamp > $1.timestamp }
            let gross = sortedList.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
            let refund = sortedList.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
            let income = sortedList.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }
            return DayTransactionGroup(
                dateKey: key,
                headerTitle: Formatters.formatDayHeader(date: sample.timestamp, now: now, calendar: calendar),
                dayNetExpenseCents: gross - refund,
                dayIncomeCents: income,
                transactions: sortedList
            )
        }
    }

    static func computeAnalytics(
        transactions: [TransactionSnapshot],
        period: AnalyticsPeriod,
        type: TransactionType, // .expense 或 .income
        periodOffset: Int,
        customCategories: [CustomCategoryDef] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> AnalyticsSnapshot {
        let bounds = resolvePeriodBounds(period: period, offset: periodOffset, now: now, calendar: calendar)
        let inPeriod = transactions.filter { $0.timestamp >= bounds.currentStart && $0.timestamp < bounds.currentEnd }
        let prevInPeriod = transactions.filter { $0.timestamp >= bounds.prevStart && $0.timestamp < bounds.prevEnd }

        let grossExpense = inPeriod.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
        let refund = inPeriod.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        let netExpense = grossExpense - refund
        let income = inPeriod.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }

        let prevMetric: Int64
        if type == .expense {
            prevMetric = prevInPeriod.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
                - prevInPeriod.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        } else {
            prevMetric = prevInPeriod.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }
        }

        let currentMetric = type == .expense ? netExpense : income
        let deltaPercent: Double? = prevMetric > 0
            ? (Double(currentMetric - prevMetric) / Double(prevMetric)) * 100.0
            : nil

        let savingsRate: Int? = income > 0
            ? min(max(Int((Double(income - netExpense) / Double(income)) * 100.0), -999), 100)
            : nil

        let relevantTxs = type == .expense
            ? inPeriod.filter { $0.type == .expense || $0.type == .refund }
            : inPeriod.filter { $0.type == .income }
        let primaryTxs = inPeriod.filter { $0.type == type }

        let buckets = buildBuckets(txs: relevantTxs, type: type, period: period, startDate: bounds.currentStart, calendar: calendar)

        let breakdown: [CategoryBreakdownItem]
        if type == .expense {
            let catIds = Set(relevantTxs.map(\.categoryId))
            let raw: [(String, Int64, Int64, Int64, Int)] = catIds.map { catId in
                let g = relevantTxs.filter { $0.categoryId == catId && $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
                let r = relevantTxs.filter { $0.categoryId == catId && $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
                let cnt = relevantTxs.filter { $0.categoryId == catId && $0.type == .expense }.count
                return (catId, g, r, g - r, cnt)
            }.sorted { $0.3 > $1.3 }

            let positiveTotal = raw.reduce(Int64(0)) { $0 + max(0, $1.3) }
            breakdown = raw.map { (catId, g, r, net, cnt) in
                let share = (positiveTotal > 0 && net > 0) ? Double(net) / Double(positiveTotal) : 0
                return CategoryBreakdownItem(
                    category: CategoryCatalog.byId(catId, custom: customCategories),
                    grossCents: g,
                    refundCents: r,
                    netCents: net,
                    count: cnt,
                    sharePercent: share
                )
            }
        } else {
            let grouped = Dictionary(grouping: primaryTxs, by: \.categoryId)
            breakdown = grouped.map { (catId, list) in
                let sum = list.reduce(Int64(0)) { $0 + $1.amountCents }
                return CategoryBreakdownItem(
                    category: CategoryCatalog.byId(catId, custom: customCategories),
                    grossCents: sum,
                    refundCents: 0,
                    netCents: sum,
                    count: list.count,
                    sharePercent: income > 0 ? Double(sum) / Double(income) : 0
                )
            }.sorted { $0.netCents > $1.netCents }
        }

        let topTransactions = Array(primaryTxs.sorted { $0.amountCents > $1.amountCents }.prefix(3))
        let maxSingleCents = topTransactions.first?.amountCents ?? 0
        let topCategoryName: String
        if let top = breakdown.first(where: { $0.netCents > 0 }) {
            topCategoryName = top.category.name
        } else {
            topCategoryName = "--"
        }

        let merchantGroups = Dictionary(grouping: primaryTxs.filter { !$0.merchantNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            $0.merchantNote.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let topMerchants = merchantGroups.map { (merchant, list) in
            MerchantRankItem(
                merchantName: merchant,
                totalCents: list.reduce(0) { $0 + $1.amountCents },
                count: list.count,
                primaryCategoryId: list.first?.categoryId ?? "other"
            )
        }
        .sorted { $0.totalCents > $1.totalCents }
        .prefix(5)

        let anomalous: [TransactionSnapshot]
        if type == .expense && primaryTxs.count >= 3 {
            let avgPerTx = Double(primaryTxs.reduce(Int64(0)) { $0 + $1.amountCents }) / Double(primaryTxs.count)
            let threshold = max(Int64(avgPerTx * 2.2), 100_00)
            anomalous = Array(primaryTxs.filter { $0.amountCents >= threshold }.sorted { $0.amountCents > $1.amountCents }.prefix(3))
        } else {
            anomalous = []
        }

        let (avgLabel, avgCents) = computeAverageMetric(
            period: period,
            type: type,
            periodOffset: periodOffset,
            currentMetric: currentMetric,
            primaryCount: primaryTxs.count,
            periodStart: bounds.currentStart,
            now: now,
            calendar: calendar
        )

        return AnalyticsSnapshot(
            periodTitle: bounds.title,
            comparisonLabel: formatDeltaLabel(delta: deltaPercent, isSamePeriod: bounds.isSamePeriodComparison),
            grossExpenseCents: grossExpense,
            refundCents: refund,
            netExpenseCents: netExpense,
            incomeCents: income,
            totalDisplayCents: currentMetric,
            savingsRatePercent: savingsRate,
            averageLabel: avgLabel,
            averageCents: avgCents,
            maxSingleCents: maxSingleCents,
            previousDeltaPercent: deltaPercent,
            transactionCount: primaryTxs.count,
            topCategoryName: topCategoryName,
            buckets: buckets,
            categoryBreakdown: breakdown,
            topTransactions: topTransactions,
            isLineChartPreferred: period == .year,
            topMerchants: Array(topMerchants),
            anomalousTransactions: anomalous,
            periodTransactions: relevantTxs.sorted { $0.timestamp > $1.timestamp }
        )
    }

    static func formatDeltaLabel(delta: Double?, isSamePeriod: Bool = false) -> String? {
        guard let delta else { return nil }
        let arrow = delta <= 0 ? "↓" : "↑"
        let prefix = isSamePeriod ? "较上期同期" : "较上期"
        return String(format: "%@ %@ %.1f%%", prefix, arrow, abs(delta))
    }

    // MARK: - Private Helpers

    private struct PeriodBounds {
        let currentStart: Date
        let currentEnd: Date
        let prevStart: Date
        let prevEnd: Date
        let title: String
        let isSamePeriodComparison: Bool
    }

    private static func resolvePeriodBounds(
        period: AnalyticsPeriod,
        offset: Int,
        now: Date,
        calendar: Calendar
    ) -> PeriodBounds {
        var cal = calendar
        cal.firstWeekday = 2 // 周一为每周第一天
        let startOfToday = cal.startOfDay(for: now)

        switch period {
        case .day:
            let start = cal.date(byAdding: .day, value: offset, to: startOfToday) ?? startOfToday
            let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
            let prevStart = cal.date(byAdding: .day, value: -1, to: start) ?? start
            let comps = cal.dateComponents([.year, .month, .day], from: start)
            let m = comps.month ?? 1
            let d = comps.day ?? 1
            let y = comps.year ?? 2026
            let title: String
            switch offset {
            case 0: title = "今日 (\(m)月\(d)日)"
            case -1: title = "昨日 (\(m)月\(d)日)"
            default: title = "\(y)年\(m)月\(d)日"
            }
            return PeriodBounds(currentStart: start, currentEnd: end, prevStart: prevStart, prevEnd: start, title: title, isSamePeriodComparison: false)

        case .week:
            let weekday = cal.component(.weekday, from: startOfToday)
            let daysSinceMonday = (weekday + 5) % 7
            let thisMonday = cal.date(byAdding: .day, value: -daysSinceMonday, to: startOfToday) ?? startOfToday
            let start = cal.date(byAdding: .day, value: offset * 7, to: thisMonday) ?? thisMonday
            let end = cal.date(byAdding: .day, value: 7, to: start) ?? start
            let prevStart = cal.date(byAdding: .day, value: -7, to: start) ?? start
            let endLabelDate = cal.date(byAdding: .day, value: 6, to: start) ?? start
            let sC = cal.dateComponents([.month, .day], from: start)
            let eC = cal.dateComponents([.month, .day], from: endLabelDate)
            let range = "\(sC.month ?? 1)/\(sC.day ?? 1)-\(eC.month ?? 1)/\(eC.day ?? 1)"
            let title = offset == 0 ? "本周 (\(range))" : "周度 (\(range))"
            let prevEnd: Date
            if offset == 0 {
                let elapsed = min(max(now.timeIntervalSince(start), 86400), 7 * 86400)
                prevEnd = prevStart.addingTimeInterval(elapsed)
            } else {
                prevEnd = start
            }
            return PeriodBounds(currentStart: start, currentEnd: end, prevStart: prevStart, prevEnd: prevEnd, title: title, isSamePeriodComparison: offset == 0)

        case .month:
            let nowComps = cal.dateComponents([.year, .month, .day], from: now)
            let thisFirst = cal.date(from: DateComponents(year: nowComps.year, month: nowComps.month, day: 1)) ?? startOfToday
            let start = cal.date(byAdding: .month, value: offset, to: thisFirst) ?? thisFirst
            let end = cal.date(byAdding: .month, value: 1, to: start) ?? start
            let prevStart = cal.date(byAdding: .month, value: -1, to: start) ?? start
            let sComps = cal.dateComponents([.year, .month], from: start)
            let y = sComps.year ?? 2026
            let m = sComps.month ?? 1
            let title = offset == 0 ? "本月 (\(y)年\(m)月)" : "\(y)年\(m)月"

            let maxDays = cal.range(of: .day, in: .month, for: start)?.count ?? 30
            let isOngoing = offset == 0 && (nowComps.day ?? 1) < maxDays
            let prevEnd: Date
            if isOngoing {
                let prevMax = cal.range(of: .day, in: .month, for: prevStart)?.count ?? 30
                let sameDay = min(nowComps.day ?? 1, prevMax)
                prevEnd = cal.date(byAdding: .day, value: sameDay, to: prevStart) ?? start
            } else {
                prevEnd = start
            }
            return PeriodBounds(currentStart: start, currentEnd: end, prevStart: prevStart, prevEnd: prevEnd, title: title, isSamePeriodComparison: isOngoing)

        case .year:
            let nowYear = cal.component(.year, from: now)
            let start = cal.date(from: DateComponents(year: nowYear + offset, month: 1, day: 1)) ?? startOfToday
            let end = cal.date(byAdding: .year, value: 1, to: start) ?? start
            let prevStart = cal.date(byAdding: .year, value: -1, to: start) ?? start
            let y = nowYear + offset
            let title = offset == 0 ? "今年 (\(y)年)" : "\(y)年"
            return PeriodBounds(currentStart: start, currentEnd: end, prevStart: prevStart, prevEnd: start, title: title, isSamePeriodComparison: false)
        }
    }

    private static func signedBucketAmount(_ txs: [TransactionSnapshot], type: TransactionType) -> Int64 {
        if type == .expense {
            let gross = txs.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
            let ref = txs.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
            return max(0, gross - ref)
        }
        return txs.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }
    }

    private static func buildBuckets(
        txs: [TransactionSnapshot],
        type: TransactionType,
        period: AnalyticsPeriod,
        startDate: Date,
        calendar: Calendar
    ) -> [TrendBucket] {
        switch period {
        case .day:
            let labels = [("凌晨", "00:00-06:00"), ("上午", "06:00-12:00"), ("下午", "12:00-18:00"), ("晚间", "18:00-24:00")]
            return labels.enumerated().map { idx, pair in
                let bStart = startDate.addingTimeInterval(Double(idx) * 6 * 3600)
                let bEnd = bStart.addingTimeInterval(6 * 3600)
                let matching = txs.filter { $0.timestamp >= bStart && $0.timestamp < bEnd }
                return TrendBucket(
                    id: "day_\(idx)",
                    label: pair.0,
                    detailTitle: pair.1,
                    amountCents: signedBucketAmount(matching, type: type),
                    count: matching.filter { $0.type == type }.count,
                    startDate: bStart,
                    endDate: bEnd
                )
            }

        case .week:
            let labels = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
            return labels.enumerated().map { idx, label in
                let bStart = calendar.date(byAdding: .day, value: idx, to: startDate) ?? startDate
                let bEnd = calendar.date(byAdding: .day, value: 1, to: bStart) ?? bStart
                let matching = txs.filter { $0.timestamp >= bStart && $0.timestamp < bEnd }
                return TrendBucket(
                    id: "week_\(idx)",
                    label: label,
                    detailTitle: label,
                    amountCents: signedBucketAmount(matching, type: type),
                    count: matching.filter { $0.type == type }.count,
                    startDate: bStart,
                    endDate: bEnd
                )
            }

        case .month:
            let maxDay = calendar.range(of: .day, in: .month, for: startDate)?.count ?? 30
            let ranges: [(ClosedRange<Int>, String, String)] = [
                (1...5, "1日", "1-5日"),
                (6...10, "6日", "6-10日"),
                (11...15, "11日", "11-15日"),
                (16...20, "16日", "16-20日"),
                (21...25, "21日", "21-25日"),
                (26...maxDay, "26日", "26-月末")
            ]
            return ranges.enumerated().map { idx, item in
                let bStart = calendar.date(byAdding: .day, value: item.0.lowerBound - 1, to: startDate) ?? startDate
                let bEnd = calendar.date(byAdding: .day, value: min(item.0.upperBound, maxDay), to: startDate) ?? startDate
                let matching = txs.filter { $0.timestamp >= bStart && $0.timestamp < bEnd }
                return TrendBucket(
                    id: "month_\(idx)",
                    label: item.1,
                    detailTitle: item.2,
                    amountCents: signedBucketAmount(matching, type: type),
                    count: matching.filter { $0.type == type }.count,
                    startDate: bStart,
                    endDate: bEnd
                )
            }

        case .year:
            return (0..<12).map { monthIdx in
                let bStart = calendar.date(byAdding: .month, value: monthIdx, to: startDate) ?? startDate
                let bEnd = calendar.date(byAdding: .month, value: 1, to: bStart) ?? bStart
                let matching = txs.filter { $0.timestamp >= bStart && $0.timestamp < bEnd }
                return TrendBucket(
                    id: "year_\(monthIdx)",
                    label: "\(monthIdx + 1)月",
                    detailTitle: "\(monthIdx + 1)月汇总",
                    amountCents: signedBucketAmount(matching, type: type),
                    count: matching.filter { $0.type == type }.count,
                    startDate: bStart,
                    endDate: bEnd
                )
            }
        }
    }

    private static func computeAverageMetric(
        period: AnalyticsPeriod,
        type: TransactionType,
        periodOffset: Int,
        currentMetric: Int64,
        primaryCount: Int,
        periodStart: Date,
        now: Date,
        calendar: Calendar
    ) -> (String, Int64) {
        switch period {
        case .day:
            let label = type == .expense ? "笔均消费" : "笔均收入"
            let avg = primaryCount > 0 ? currentMetric / Int64(primaryCount) : 0
            return (label, avg)
        case .week:
            let elapsed: Int
            if periodOffset == 0 {
                let weekday = calendar.component(.weekday, from: now)
                elapsed = weekday == 1 ? 7 : min(max(weekday - 1, 1), 7)
            } else {
                elapsed = 7
            }
            let label = type == .expense
                ? (periodOffset == 0 ? "本周日均(已过\(elapsed)天)" : "周日均消费")
                : "日均收入"
            return (label, currentMetric / Int64(elapsed))
        case .month:
            let days: Int
            if periodOffset == 0 {
                days = max(1, calendar.component(.day, from: now))
            } else {
                days = calendar.range(of: .day, in: .month, for: periodStart)?.count ?? 30
            }
            let label = type == .expense ? "日均净消费" : "日均收入"
            return (label, currentMetric / Int64(days))
        case .year:
            let months = periodOffset == 0 ? max(1, calendar.component(.month, from: now)) : 12
            let label = type == .expense ? "月均净消费" : "月均收入"
            return (label, currentMetric / Int64(months))
        }
    }
}
