import Foundation

enum LoanDueUrgency: Equatable, Sendable {
    case overdue(days: Int)
    case dueToday
    case dueSoon(days: Int)   // 1...3 天内到期
    case upcoming(days: Int)  // > 3 天
    case none

    var sortRank: Int {
        switch self {
        case .overdue(let days): return -10_000 - days
        case .dueToday: return 0
        case .dueSoon(let days): return days
        case .upcoming(let days): return days
        case .none: return 100_000
        }
    }

    var isOverdue: Bool {
        if case .overdue = self { return true }
        return false
    }

    var isDueSoonOrToday: Bool {
        switch self {
        case .dueToday, .dueSoon: return true
        default: return false
        }
    }
}

struct LoanDashboardMetrics: Equatable, Sendable {
    let netBalanceCents: Int64       // 待收 - 待还（>0 净待收，<0 净待还）
    let totalReceivableCents: Int64
    let openReceivableCount: Int
    let totalPayableCents: Int64
    let openPayableCount: Int
    let overdueCount: Int
    let dueSoonCount: Int
    let settledCount: Int
    let totalCount: Int

    var openTotalCount: Int { openReceivableCount + openPayableCount }
}

struct LoanCounterpartyGroup: Identifiable, Equatable, Sendable {
    let key: String
    let counterparty: String
    let netCents: Int64              // >0 对方净欠你，<0 你净欠对方
    let receivableCents: Int64
    let payableCents: Int64
    let openCount: Int
    let settledCount: Int
    let overdueCount: Int
    let nearestDueAt: Date?
    let loans: [LoanSnapshot]

    var id: String { key }
}

/// 纯函数借还往来总览、逾期紧迫度与按人轧差聚合引擎（Sendable，便于单元测试）
enum LoanDashboardCalculator {
    static func dueUrgency(
        for loan: LoanSnapshot,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> LoanDueUrgency {
        guard loan.status == .open, let dueAt = loan.dueAt else { return .none }
        let today = calendar.startOfDay(for: now)
        let dueDay = calendar.startOfDay(for: dueAt)
        let diff = calendar.dateComponents([.day], from: today, to: dueDay).day ?? 0
        if diff < 0 { return .overdue(days: abs(diff)) }
        if diff == 0 { return .dueToday }
        if diff <= 3 { return .dueSoon(days: diff) }
        return .upcoming(days: diff)
    }

    static func dueBadgeText(for urgency: LoanDueUrgency, dueAt: Date? = nil, calendar: Calendar = .current) -> String? {
        switch urgency {
        case .overdue(let days):
            return "已逾期 \(days) 天"
        case .dueToday:
            return "今天到期"
        case .dueSoon(let days):
            return days == 1 ? "明天到期" : "\(days) 天后到期"
        case .upcoming:
            guard let dueAt else { return nil }
            let m = calendar.component(.month, from: dueAt)
            let d = calendar.component(.day, from: dueAt)
            return "约定 \(m)月\(d)日"
        case .none:
            return nil
        }
    }

    static func repaidCents(for loan: LoanSnapshot) -> Int64 {
        max(0, loan.principalCents - loan.remainingCents)
    }

    static func repaidRatio(for loan: LoanSnapshot) -> Double {
        guard loan.principalCents > 0 else { return loan.status == .settled ? 1.0 : 0.0 }
        let ratio = Double(repaidCents(for: loan)) / Double(loan.principalCents)
        return min(max(ratio, 0), 1)
    }

    static func avatarInitial(for counterparty: String) -> String {
        let trimmed = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "友" }
        return String(first).uppercased()
    }

    static func computeDashboardMetrics(
        loans: [LoanSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> LoanDashboardMetrics {
        var receivable: Int64 = 0
        var receivableCount = 0
        var payable: Int64 = 0
        var payableCount = 0
        var overdueCount = 0
        var dueSoonCount = 0
        var settledCount = 0

        for loan in loans {
            if loan.status == .settled {
                settledCount += 1
                continue
            }
            if loan.direction == .lend {
                receivable += loan.remainingCents
                receivableCount += 1
            } else {
                payable += loan.remainingCents
                payableCount += 1
            }

            let urgency = dueUrgency(for: loan, now: now, calendar: calendar)
            if urgency.isOverdue {
                overdueCount += 1
            } else if urgency.isDueSoonOrToday {
                dueSoonCount += 1
            }
        }

        return LoanDashboardMetrics(
            netBalanceCents: receivable - payable,
            totalReceivableCents: receivable,
            openReceivableCount: receivableCount,
            totalPayableCents: payable,
            openPayableCount: payableCount,
            overdueCount: overdueCount,
            dueSoonCount: dueSoonCount,
            settledCount: settledCount,
            totalCount: loans.count
        )
    }

    static func sortLoansForDisplay(
        _ loans: [LoanSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [LoanSnapshot] {
        loans.sorted { lhs, rhs in
            if lhs.status != rhs.status { return lhs.status == .open }
            if lhs.status == .open {
                let lu = dueUrgency(for: lhs, now: now, calendar: calendar)
                let ru = dueUrgency(for: rhs, now: now, calendar: calendar)
                if (lu.isOverdue || lu.isDueSoonOrToday) != (ru.isOverdue || ru.isDueSoonOrToday) {
                    return lu.isOverdue || lu.isDueSoonOrToday
                }
                if lu.sortRank != ru.sortRank && (lu.isOverdue || lu.isDueSoonOrToday) {
                    return lu.sortRank < ru.sortRank
                }
            }
            return lhs.createdAt > rhs.createdAt
        }
    }

    /// 按往来对象分组并轧差计算净待收/净待还
    static func groupByCounterparty(
        loans: [LoanSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [LoanCounterpartyGroup] {
        var buckets: [String: [LoanSnapshot]] = [:]
        var canonicalNames: [String: String] = [:]

        for loan in loans {
            let trimmed = loan.counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = trimmed.isEmpty ? "未命名对象" : trimmed
            let key = display.lowercased()
            buckets[key, default: []].append(loan)
            if canonicalNames[key] == nil {
                canonicalNames[key] = display
            }
        }

        return buckets.map { key, list in
            let sortedList = sortLoansForDisplay(list, now: now, calendar: calendar)
            var rec: Int64 = 0
            var pay: Int64 = 0
            var openCount = 0
            var settledCount = 0
            var overdueCount = 0
            var nearestDue: Date? = nil

            for loan in sortedList {
                if loan.status == .settled {
                    settledCount += 1
                    continue
                }
                openCount += 1
                if loan.direction == .lend {
                    rec += loan.remainingCents
                } else {
                    pay += loan.remainingCents
                }
                if dueUrgency(for: loan, now: now, calendar: calendar).isOverdue {
                    overdueCount += 1
                }
                if let due = loan.dueAt {
                    if let current = nearestDue {
                        if due < current { nearestDue = due }
                    } else {
                        nearestDue = due
                    }
                }
            }

            return LoanCounterpartyGroup(
                key: key,
                counterparty: canonicalNames[key] ?? "未命名对象",
                netCents: rec - pay,
                receivableCents: rec,
                payableCents: pay,
                openCount: openCount,
                settledCount: settledCount,
                overdueCount: overdueCount,
                nearestDueAt: nearestDue,
                loans: sortedList
            )
        }
        .sorted { lhs, rhs in
            if (lhs.openCount > 0) != (rhs.openCount > 0) { return lhs.openCount > 0 }
            if (lhs.overdueCount > 0) != (rhs.overdueCount > 0) { return lhs.overdueCount > 0 }
            if abs(lhs.netCents) != abs(rhs.netCents) { return abs(lhs.netCents) > abs(rhs.netCents) }
            return lhs.counterparty < rhs.counterparty
        }
    }
}
