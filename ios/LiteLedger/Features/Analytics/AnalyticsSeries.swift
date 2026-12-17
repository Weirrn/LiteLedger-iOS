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
