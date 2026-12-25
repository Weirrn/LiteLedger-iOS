import Foundation

struct RecurringCategoryShare: Identifiable, Equatable, Sendable {
    let categoryId: String
    let monthlyCents: Int64
    let ratio: Double

    var id: String { categoryId }
}

struct RecurringCostSummary: Equatable, Sendable {
    let activeCount: Int
    let pausedCount: Int
    let monthlyFixedCents: Int64
    let yearlyFixedCents: Int64
    let remainingThisMonthCents: Int64
    let upcoming7DaysCents: Int64
    let upcoming7DaysCount: Int
    let categoryBreakdown: [RecurringCategoryShare]
}

struct RecurringUpcomingItem: Identifiable, Equatable, Sendable {
    let rule: RecurringRuleSnapshot
    let dueDate: Date
    let daysUntil: Int
    let periodKey: String
    let monthlyEquivalentCents: Int64
    let isHandledForCurrentPeriod: Bool

    var id: String { rule.uid }
}

/// 纯函数周期订阅日程推算与成本折算引擎（Sendable，便于单元测试）
enum RecurringScheduleEngine {
    static let weekdayLabels: [(value: Int, short: String, full: String)] = [
        (2, "一", "周一"),
        (3, "二", "周二"),
        (4, "三", "周三"),
        (5, "四", "周四"),
        (6, "五", "周五"),
        (7, "六", "周六"),
        (1, "日", "周日")
    ]

    static let reminderDayOptions: [(days: Int, label: String)] = [
        (-1, "不提醒"),
        (0, "扣费当天"),
        (1, "提前 1 天"),
        (3, "提前 3 天"),
        (7, "提前 7 天")
    ]

    static func weekdayName(for weekday: Int) -> String {
        weekdayLabels.first(where: { $0.value == weekday })?.full ?? "周一"
    }

    static func reminderLabel(daysBefore: Int) -> String {
        switch daysBefore {
        case ..<0: return "不提醒"
        case 0: return "当天提醒"
        default: return "提前 \(daysBefore) 天"
        }
    }

    static func cycleDescription(for rule: RecurringRuleSnapshot) -> String {
        switch rule.cycle {
        case .weekly:
            return "每\(weekdayName(for: rule.anchorWeekday))"
        case .monthly:
            return rule.dayOfMonth >= 31 ? "每月月末" : "每月 \(rule.dayOfMonth) 日"
        case .quarterly:
            let months = quarterlyMonths(anchorMonth: rule.anchorMonth).map(String.init).joined(separator: "/")
            let dayText = rule.dayOfMonth >= 31 ? "月末" : "\(rule.dayOfMonth) 日"
            return "每季(\(months)月) \(dayText)"
        case .yearly:
            let dayText = rule.dayOfMonth >= 31 ? "月末" : "\(rule.dayOfMonth) 日"
            return "每年 \(rule.anchorMonth) 月 \(dayText)"
        }
    }

    static func quarterlyMonths(anchorMonth: Int) -> [Int] {
        let base = ((anchorMonth - 1) % 3 + 3) % 3 + 1
        return [base, base + 3, base + 6, base + 9]
    }

    // MARK: - 成本折算

    static func monthlyEquivalentCents(amountCents: Int64, cycle: RecurringCycle) -> Int64 {
        switch cycle {
        case .weekly:
            return Int64((Double(amountCents) * 52.0 / 12.0).rounded())
        case .monthly:
            return amountCents
        case .quarterly:
            return Int64((Double(amountCents) / 3.0).rounded())
        case .yearly:
            return Int64((Double(amountCents) / 12.0).rounded())
        }
    }

    static func yearlyEquivalentCents(amountCents: Int64, cycle: RecurringCycle) -> Int64 {
        switch cycle {
        case .weekly:
            return amountCents * 52
        case .monthly:
            return amountCents * 12
        case .quarterly:
            return amountCents * 4
        case .yearly:
            return amountCents
        }
    }

    // MARK: - 周期标识与日期推算

    static func periodKey(for date: Date, cycle: RecurringCycle, calendar: Calendar = .current) -> String {
        switch cycle {
        case .monthly:
            return Formatters.formatMonthKey(date: date, calendar: calendar)
        case .weekly:
            var isoCal = calendar
            isoCal.firstWeekday = 2
            isoCal.minimumDaysInFirstWeek = 4
            let year = isoCal.component(.yearForWeekOfYear, from: date)
            let week = isoCal.component(.weekOfYear, from: date)
            return String(format: "%04d-W%02d", year, week)
        case .quarterly:
            let year = calendar.component(.year, from: date)
            let month = calendar.component(.month, from: date)
            let quarter = ((month - 1) / 3) + 1
            return String(format: "%04d-Q%d", year, quarter)
        case .yearly:
            let year = calendar.component(.year, from: date)
            return String(format: "%04d", year)
        }
    }

    /// 构造某年某月（自动将 29/30/31 钳制到该月真实月末）的 09:00 本地日期
    static func clampedDate(year: Int, month: Int, day: Int, calendar: Calendar = .current) -> Date {
        let clampedMonth = min(max(month, 1), 12)
        let firstOfMonth = calendar.date(from: DateComponents(year: year, month: clampedMonth, day: 1)) ?? Date()
        let maxDay = calendar.range(of: .day, in: .month, for: firstOfMonth)?.count ?? 28
        let actualDay = min(max(day, 1), maxDay)
        return calendar.date(
            from: DateComponents(year: year, month: clampedMonth, day: actualDay, hour: 9, minute: 0, second: 0)
        ) ?? firstOfMonth
    }

    /// 计算规则在 `reference` 所在当前周期的计划扣费日与周期标识
    static func currentPeriodSchedule(
        for rule: RecurringRuleSnapshot,
        reference: Date = Date(),
        calendar: Calendar = .current
    ) -> (date: Date, periodKey: String) {
        let year = calendar.component(.year, from: reference)
        let month = calendar.component(.month, from: reference)

        switch rule.cycle {
        case .monthly:
            let date = clampedDate(year: year, month: month, day: rule.dayOfMonth, calendar: calendar)
            return (date, periodKey(for: date, cycle: .monthly, calendar: calendar))

        case .weekly:
            var isoCal = calendar
            isoCal.firstWeekday = 2
            isoCal.minimumDaysInFirstWeek = 4
            let startOfRef = isoCal.startOfDay(for: reference)
            let refWeekday = isoCal.component(.weekday, from: startOfRef)
            // 转为周一=0 ... 周日=6，计算本周目标星期几
            let refIndex = (refWeekday + 5) % 7
            let targetIndex = (min(max(rule.anchorWeekday, 1), 7) + 5) % 7
            let delta = targetIndex - refIndex
            let targetDay = isoCal.date(byAdding: .day, value: delta, to: startOfRef) ?? startOfRef
            let scheduled = isoCal.date(bySettingHour: 9, minute: 0, second: 0, of: targetDay) ?? targetDay
            return (scheduled, periodKey(for: scheduled, cycle: .weekly, calendar: calendar))

        case .quarterly:
            let qMonths = quarterlyMonths(anchorMonth: rule.anchorMonth)
            let quarterIdx = (month - 1) / 3
            let targetMonth = qMonths[min(max(quarterIdx, 0), 3)]
            let date = clampedDate(year: year, month: targetMonth, day: rule.dayOfMonth, calendar: calendar)
            return (date, periodKey(for: date, cycle: .quarterly, calendar: calendar))

        case .yearly:
            let date = clampedDate(year: year, month: rule.anchorMonth, day: rule.dayOfMonth, calendar: calendar)
            return (date, periodKey(for: date, cycle: .yearly, calendar: calendar))
        }
    }

    /// 计算规则从某周期扣费日向前推进一个周期后的下一次扣费日
    static func advanceOnePeriod(
        from date: Date,
        rule: RecurringRuleSnapshot,
        calendar: Calendar = .current
    ) -> Date {
        let year = calendar.component(.year, from: date)
        let month = calendar.component(.month, from: date)

        switch rule.cycle {
        case .weekly:
            let nextDay = calendar.date(byAdding: .day, value: 7, to: date) ?? date
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: nextDay) ?? nextDay
        case .monthly:
            let nextMonthDate = calendar.date(byAdding: .month, value: 1, to: clampedDate(year: year, month: month, day: 1, calendar: calendar)) ?? date
            let ny = calendar.component(.year, from: nextMonthDate)
            let nm = calendar.component(.month, from: nextMonthDate)
            return clampedDate(year: ny, month: nm, day: rule.dayOfMonth, calendar: calendar)
        case .quarterly:
            let nextQDate = calendar.date(byAdding: .month, value: 3, to: clampedDate(year: year, month: month, day: 1, calendar: calendar)) ?? date
            let ny = calendar.component(.year, from: nextQDate)
            let nm = calendar.component(.month, from: nextQDate)
            return clampedDate(year: ny, month: nm, day: rule.dayOfMonth, calendar: calendar)
        case .yearly:
            return clampedDate(year: year + 1, month: rule.anchorMonth, day: rule.dayOfMonth, calendar: calendar)
        }
    }

    /// 计算规则当前是否已到期且尚未处理（用于生成待确认记录或自动入账）
    static func duePeriodIfUnprocessed(
        for rule: RecurringRuleSnapshot,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (date: Date, periodKey: String)? {
        guard rule.isActive else { return nil }
        let current = currentPeriodSchedule(for: rule, reference: now, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let scheduledStart = calendar.startOfDay(for: current.date)
        guard scheduledStart <= todayStart else { return nil }
        if rule.effectiveLastHandledKey == current.periodKey {
            return nil
        }
        return current
    }

    /// 计算用于展示「下次扣费」与「扣费时间轴」的目标扣费日
    static func nextUpcomingOccurrence(
        for rule: RecurringRuleSnapshot,
        now: Date = Date(),
        hasPendingForCurrentPeriod: Bool = false,
        calendar: Calendar = .current
    ) -> RecurringUpcomingItem {
        let current = currentPeriodSchedule(for: rule, reference: now, calendar: calendar)
        let handled = rule.effectiveLastHandledKey == current.periodKey
        let todayStart = calendar.startOfDay(for: now)
        let currentStart = calendar.startOfDay(for: current.date)

        let targetDate: Date
        let targetKey: String
        if handled || (!hasPendingForCurrentPeriod && currentStart < todayStart && rule.effectiveLastHandledKey != nil) {
            let next = advanceOnePeriod(from: current.date, rule: rule, calendar: calendar)
            targetDate = next
            targetKey = periodKey(for: next, cycle: rule.cycle, calendar: calendar)
        } else {
            targetDate = current.date
            targetKey = current.periodKey
        }

        let targetStart = calendar.startOfDay(for: targetDate)
        let days = calendar.dateComponents([.day], from: todayStart, to: targetStart).day ?? 0
        return RecurringUpcomingItem(
            rule: rule,
            dueDate: targetDate,
            daysUntil: days,
            periodKey: targetKey,
            monthlyEquivalentCents: monthlyEquivalentCents(amountCents: rule.amountCents, cycle: rule.cycle),
            isHandledForCurrentPeriod: handled
        )
    }

    /// 汇总周期订阅总成本、本月剩余待扣、7 天内即将扣费及分类占比
    static func computeCostSummary(
        rules: [RecurringRuleSnapshot],
        pendingItems: [PendingRecurringSnapshot] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> RecurringCostSummary {
        let activeRules = rules.filter(\.isActive)
        let pausedCount = rules.count - activeRules.count
        let pendingRulePeriods = Set(pendingItems.map { "\($0.ruleUid)::\($0.periodKey)" })

        var monthlyTotal: Int64 = 0
        var yearlyTotal: Int64 = 0
        var remainingThisMonth: Int64 = 0
        var upcoming7DaysCents: Int64 = 0
        var upcoming7DaysCount = 0
        var byCategory: [String: Int64] = [:]

        let currentMonthKey = Formatters.formatMonthKey(date: now, calendar: calendar)

        for rule in activeRules {
            let mCents = monthlyEquivalentCents(amountCents: rule.amountCents, cycle: rule.cycle)
            let yCents = yearlyEquivalentCents(amountCents: rule.amountCents, cycle: rule.cycle)
            monthlyTotal += mCents
            yearlyTotal += yCents
            byCategory[rule.categoryId, default: 0] += mCents

            let cur = currentPeriodSchedule(for: rule, reference: now, calendar: calendar)
            let hasPending = pendingRulePeriods.contains("\(rule.uid)::\(cur.periodKey)")
            let upcoming = nextUpcomingOccurrence(
                for: rule,
                now: now,
                hasPendingForCurrentPeriod: hasPending,
                calendar: calendar
            )

            // 7 天内即将扣费（含已到期待确认的 0 天或负天数）
            if upcoming.daysUntil <= 7 {
                upcoming7DaysCents += rule.amountCents
                upcoming7DaysCount += 1
            }

            // 本月剩余待扣：计算该规则在本自然月内尚未处理的扣费总和（支持周付一月多次）
            var cursor = upcoming.dueDate
            var guardCount = 0
            while Formatters.formatMonthKey(date: cursor, calendar: calendar) == currentMonthKey && guardCount < 6 {
                let pKey = periodKey(for: cursor, cycle: rule.cycle, calendar: calendar)
                if rule.effectiveLastHandledKey != pKey {
                    remainingThisMonth += rule.amountCents
                }
                cursor = advanceOnePeriod(from: cursor, rule: rule, calendar: calendar)
                guardCount += 1
            }
        }

        let breakdown: [RecurringCategoryShare] = byCategory
            .map { catId, cents in
                let ratio = monthlyTotal > 0 ? Double(cents) / Double(monthlyTotal) : 0
                return RecurringCategoryShare(categoryId: catId, monthlyCents: cents, ratio: ratio)
            }
            .sorted { $0.monthlyCents > $1.monthlyCents }

        return RecurringCostSummary(
            activeCount: activeRules.count,
            pausedCount: pausedCount,
            monthlyFixedCents: monthlyTotal,
            yearlyFixedCents: yearlyTotal,
            remainingThisMonthCents: remainingThisMonth,
            upcoming7DaysCents: upcoming7DaysCents,
            upcoming7DaysCount: upcoming7DaysCount,
            categoryBreakdown: breakdown
        )
    }

    static func upcomingTimeline(
        rules: [RecurringRuleSnapshot],
        pendingItems: [PendingRecurringSnapshot] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [RecurringUpcomingItem] {
        let pendingKeys = Set(pendingItems.map { "\($0.ruleUid)::\($0.periodKey)" })
        return rules
            .filter(\.isActive)
            .map { rule in
                let cur = currentPeriodSchedule(for: rule, reference: now, calendar: calendar)
                let hasPending = pendingKeys.contains("\(rule.uid)::\(cur.periodKey)")
                return nextUpcomingOccurrence(
                    for: rule,
                    now: now,
                    hasPendingForCurrentPeriod: hasPending,
                    calendar: calendar
                )
            }
            .sorted { lhs, rhs in
                if lhs.daysUntil != rhs.daysUntil { return lhs.daysUntil < rhs.daysUntil }
                return lhs.rule.amountCents > rhs.rule.amountCents
            }
    }

    static func countdownLabel(daysUntil: Int) -> String {
        switch daysUntil {
        case ..<0: return "已到期"
        case 0: return "今天"
        case 1: return "明天"
        case 2: return "后天"
        default: return "\(daysUntil) 天后"
        }
    }
}
