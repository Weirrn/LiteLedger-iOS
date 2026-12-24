import Foundation

struct AnalyticsDay: Identifiable {
    let id: Int
    let date: Date
    let cents: Int64
    let cumulative: Int64
    let hasRecords: Bool
    let hasExpense: Bool
    let isFuture: Bool
}

/// 抗极值 5 档离散热力标尺（1...5；0 表示无非零净额）
struct AnalyticsHeatmapScale: Sendable {
    let sampleCount: Int
    let minValue: UInt64
    let maxValue: UInt64
    let ceiling: Double

    init(days: [AnalyticsDay]) {
        let sorted = days
            .filter { !$0.isFuture && $0.hasRecords && $0.cents != 0 }
            .map { $0.cents.magnitude }
            .sorted()
        self.sampleCount = sorted.count
        self.minValue = sorted.first ?? 0
        self.maxValue = sorted.last ?? 0
        self.ceiling = Self.percentile(sorted, p: 0.90)
    }

    func level(for day: AnalyticsDay) -> Int {
        guard !day.isFuture, day.hasRecords, day.cents != 0, sampleCount > 0 else { return 0 }
        return level(forMagnitude: day.cents.magnitude)
    }

    func level(forMagnitude value: UInt64) -> Int {
        guard value > 0, sampleCount > 0 else { return 0 }
        // 单日记录或所有有效日金额完全相等时落中档，避免全月过曝
        if sampleCount == 1 || minValue == maxValue {
            return 3
        }
        let denom = max(1.0, ceiling)
        let ratio = min(1.0, Double(value) / denom)
        let score = sqrt(ratio)
        let rawLevel: Int
        switch score {
        case ..<0.20: rawLevel = 1
        case ..<0.42: rawLevel = 2
        case ..<0.68: rawLevel = 3
        case ..<0.95: rawLevel = 4
        default: rawLevel = 5
        }
        // 仅有两天记录且两者差距不足 2 倍时，最高只给到 4 档，避免轻微差异触发满档视觉冲击
        let doubled = minValue.multipliedReportingOverflow(by: 2)
        if sampleCount == 2 && rawLevel == 5 && (doubled.overflow || maxValue < doubled.partialValue) {
            return 4
        }
        return rawLevel
    }

    private static func percentile(_ sorted: [UInt64], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return Double(sorted[0]) }
        let position = Double(sorted.count - 1) * p
        let lower = Int(floor(position))
        let upper = min(sorted.count - 1, Int(ceil(position)))
        let fraction = position - Double(lower)
        let lowVal = Double(sorted[lower])
        let highVal = Double(sorted[upper])
        return lowVal + (highVal - lowVal) * fraction
    }
}

enum AnalyticsSeries {
    static func month(_ snapshot: AnalyticsSnapshot, now: Date, calendar: Calendar = .current) -> [AnalyticsDay] {
        guard let start = snapshot.buckets.first?.startDate,
              let days = calendar.range(of: .day, in: .month, for: start) else { return [] }
        let grouped = Dictionary(grouping: snapshot.periodTransactions) {
            calendar.component(.day, from: $0.timestamp)
        }
        var total: Int64 = 0
        return days.compactMap { day in
            guard let date = calendar.date(byAdding: .day, value: day - 1, to: start) else { return nil }
            let records = grouped[day] ?? []
            let net = records.reduce(Int64.zero) { sum, tx in
                sum + (tx.type == .refund ? -tx.amountCents : tx.amountCents)
            }
            total += net
            return AnalyticsDay(id: day, date: date, cents: net, cumulative: total,
                                hasRecords: !records.isEmpty, hasExpense: records.contains { $0.type == .expense },
                                isFuture: date > now)
        }
    }

    static func offset(to date: Date, unit: Calendar.Component, now: Date, calendar: Calendar = .current) -> Int {
        guard let origin = calendar.dateInterval(of: unit, for: now)?.start,
              let target = calendar.dateInterval(of: unit, for: date)?.start else { return 0 }
        return min(0, calendar.dateComponents([unit], from: origin, to: target).value(for: unit) ?? 0)
    }

    static func startOfWeek(for date: Date, calendar: Calendar = .current) -> Date {
        var cal = calendar
        cal.firstWeekday = 2
        let dayStart = cal.startOfDay(for: date)
        let weekday = cal.component(.weekday, from: dayStart)
        let daysSinceMonday = (weekday + 5) % 7
        return cal.date(byAdding: .day, value: -daysSinceMonday, to: dayStart) ?? dayStart
    }

    static func offset(to date: Date, period: AnalyticsPeriod, now: Date, calendar: Calendar = .current) -> Int {
        var cal = calendar
        cal.firstWeekday = 2
        let startOfToday = cal.startOfDay(for: now)
        let targetDay = cal.startOfDay(for: date)
        switch period {
        case .day:
            return min(0, cal.dateComponents([.day], from: startOfToday, to: targetDay).day ?? 0)
        case .week:
            let todayMonday = startOfWeek(for: startOfToday, calendar: cal)
            let targetMonday = startOfWeek(for: targetDay, calendar: cal)
            let days = cal.dateComponents([.day], from: todayMonday, to: targetMonday).day ?? 0
            return min(0, days / 7)
        case .month:
            let nowMonth = cal.date(from: cal.dateComponents([.year, .month], from: startOfToday)) ?? startOfToday
            let targetMonth = cal.date(from: cal.dateComponents([.year, .month], from: targetDay)) ?? targetDay
            return min(0, cal.dateComponents([.month], from: nowMonth, to: targetMonth).month ?? 0)
        case .year:
            let nowYear = cal.component(.year, from: startOfToday)
            let targetYear = cal.component(.year, from: targetDay)
            return min(0, targetYear - nowYear)
        }
    }

    static func anchorDate(period: AnalyticsPeriod, offset: Int, now: Date, calendar: Calendar = .current) -> Date {
        var cal = calendar
        cal.firstWeekday = 2
        let startOfToday = cal.startOfDay(for: now)
        switch period {
        case .day:
            return cal.date(byAdding: .day, value: offset, to: startOfToday) ?? startOfToday
        case .week:
            let monday = startOfWeek(for: startOfToday, calendar: cal)
            return cal.date(byAdding: .day, value: offset * 7, to: monday) ?? monday
        case .month:
            let comps = cal.dateComponents([.year, .month], from: startOfToday)
            let thisFirst = cal.date(from: DateComponents(year: comps.year, month: comps.month, day: 1)) ?? startOfToday
            return cal.date(byAdding: .month, value: offset, to: thisFirst) ?? thisFirst
        case .year:
            let year = cal.component(.year, from: startOfToday) + offset
            return cal.date(from: DateComponents(year: year, month: 1, day: 1)) ?? startOfToday
        }
    }

    static func sortedTimeline(_ records: [TransactionSnapshot], ascending: Bool) -> [TransactionSnapshot] {
        records.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return ascending ? lhs.timestamp < rhs.timestamp : lhs.timestamp > rhs.timestamp
            }
            return ascending ? lhs.uid < rhs.uid : lhs.uid > rhs.uid
        }
    }

    static func missingExpenseDays(_ days: [AnalyticsDay], now: Date, calendar: Calendar = .current) -> Int {
        let completed = days.filter { $0.date < calendar.startOfDay(for: now) }
        guard let first = completed.firstIndex(where: \.hasExpense) else { return 0 }
        return completed[first...].filter { !$0.hasExpense }.count
    }

    // Only compare categories recorded in both periods, using the same number of calendar days.
    static func largestChange(current: AnalyticsSnapshot, previous: AnalyticsSnapshot, through day: Int,
                              calendar: Calendar = .current) -> (name: String, delta: Int64)? {
        func totals(_ snapshot: AnalyticsSnapshot) -> [String: Int64] {
            var result = [String: Int64]()
            for tx in snapshot.periodTransactions where calendar.component(.day, from: tx.timestamp) <= day {
                result[tx.categoryId, default: 0] += tx.type == .refund ? -tx.amountCents : tx.amountCents
            }
            return result
        }
        let currentTotals = totals(current)
        let priorTotals = totals(previous)
        var best: (name: String, delta: Int64)?
        for part in current.categoryBreakdown {
            guard let value = currentTotals[part.id], let prior = priorTotals[part.id] else { continue }
            let delta = value - prior
            if delta.magnitude > (best?.delta.magnitude ?? 0) { best = (part.category.name, delta) }
        }
        return best
    }
}
