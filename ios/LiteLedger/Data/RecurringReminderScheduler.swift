import Foundation
import UserNotifications

struct ScheduledRecurringReminderPayload: Equatable, Sendable {
    let identifier: String
    let ruleUid: String
    let periodKey: String
    let fireDate: Date
    let title: String
    let body: String
}

/// 周期性账单扣费前本地通知调度器（按需授权，点击直达周期与订阅页）
@MainActor
final class RecurringReminderScheduler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = RecurringReminderScheduler()
    nonisolated static let identifierPrefix = "liteledger.recurring."

    private var isDelegateInstalled = false

    private override init() {
        super.init()
    }

    func installDelegateIfNeeded() {
        guard !isDelegateInstalled else { return }
        UNUserNotificationCenter.current().delegate = self
        isDelegateInstalled = true
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> UNAuthorizationStatus {
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings().authorizationStatus
        if current == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            return await center.notificationSettings().authorizationStatus
        }
        return current
    }

    /// 刷新所有生效周期规则的扣费前本地提醒（未获授权时静默跳过，不强行弹窗）
    func refreshScheduledReminders(
        rules: [RecurringRuleSnapshot],
        reminderHour: Int,
        reminderMinute: Int,
        now: Date = Date()
    ) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let allowed: Bool = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }

        // 先清理旧的周期提醒通知
        let pending = await center.pendingNotificationRequests()
        let oldIds = pending.map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        if !oldIds.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: oldIds)
        }

        guard allowed else { return }

        let payloads = Self.buildNotificationPayloads(
            rules: rules,
            reminderHour: reminderHour,
            reminderMinute: reminderMinute,
            now: now
        )
        let cal = Calendar.current
        for item in payloads {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default
            content.userInfo = [
                "route": "recurring",
                "ruleUid": item.ruleUid,
                "periodKey": item.periodKey
            ]

            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: item.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let req = UNNotificationRequest(identifier: item.identifier, content: content, trigger: trigger)
            try? await center.add(req)
        }
    }

    /// 纯函数：生成未来待调度的扣费提醒列表（上限 48 条，远离 iOS 64 条系统配额）
    nonisolated static func buildNotificationPayloads(
        rules: [RecurringRuleSnapshot],
        reminderHour: Int,
        reminderMinute: Int,
        now: Date = Date(),
        calendar: Calendar = .current,
        maxRequests: Int = 48
    ) -> [ScheduledRecurringReminderPayload] {
        let safeHour = min(max(reminderHour, 0), 23)
        let safeMinute = min(max(reminderMinute, 0), 59)
        var candidates: [ScheduledRecurringReminderPayload] = []

        for rule in rules where rule.isActive && rule.reminderDaysBefore >= 0 {
            let upcoming = RecurringScheduleEngine.nextUpcomingOccurrence(for: rule, now: now, calendar: calendar)
            // 为每条规则排期最近 2 个周期，确保当前周期提醒刚过也能衔接下个周期
            var cursorDate = upcoming.dueDate
            for _ in 0..<2 {
                let pKey = RecurringScheduleEngine.periodKey(for: cursorDate, cycle: rule.cycle, calendar: calendar)
                if let shiftedDay = calendar.date(byAdding: .day, value: -rule.reminderDaysBefore, to: cursorDate),
                   let fireDate = calendar.date(bySettingHour: safeHour, minute: safeMinute, second: 0, of: shiftedDay),
                   fireDate > now {
                    let leadText: String = switch rule.reminderDaysBefore {
                    case 0: "今天即将扣费"
                    case 1: "明天即将扣费"
                    default: "\(rule.reminderDaysBefore) 天后即将扣费"
                    }
                    let amountText = Formatters.formatCompactYuan(cents: rule.amountCents)
                    let paySuffix = rule.paymentMethod.isEmpty ? "" : " · \(rule.paymentMethod)"
                    let actionHint = rule.autoPostMode == .confirm ? "轻点查看并确认入账或取消续费" : "到期将自动入账，轻点核对"

                    candidates.append(
                        ScheduledRecurringReminderPayload(
                            identifier: "\(identifierPrefix)\(rule.uid).\(pKey)",
                            ruleUid: rule.uid,
                            periodKey: pKey,
                            fireDate: fireDate,
                            title: "「\(rule.title)」\(leadText)",
                            body: "预计支出 \(amountText)\(paySuffix)，\(actionHint)"
                        )
                    )
                }
                cursorDate = RecurringScheduleEngine.advanceOnePeriod(from: cursorDate, rule: rule, calendar: calendar)
            }
        }

        return Array(
            candidates
                .sorted { $0.fireDate < $1.fireDate }
                .prefix(maxRequests)
        )
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let route = userInfo["route"] as? String
        if route == "recurring" {
            await MainActor.run {
                AppNavigationRouter.shared.trigger(.recurring)
            }
        }
    }
}
