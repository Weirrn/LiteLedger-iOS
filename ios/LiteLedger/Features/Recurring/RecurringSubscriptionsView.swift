import SwiftUI
import UIKit
import UserNotifications

/// 周期性账单与订阅管理二级页：
/// - 顶部固定支出总览卡（折算月固定成本、全年预计、本月剩余待扣、分类占比分段条）
/// - 到期待确认记录处理区（一键确认、调额入账、跳过本期、全部确认）
/// - 双视图切换（扣费时间轴 / 全部订阅）+ 扣费前本地通知设置 + 新建/编辑规则 Sheet
struct RecurringSubscriptionsView: View {
    private enum DisplayMode: String, CaseIterable, Identifiable {
        case timeline = "扣费时间轴"
        case all = "全部订阅"
        var id: String { rawValue }
    }

    private enum AllSortMode: String, CaseIterable {
        case nextDue = "最近扣费"
        case monthlyCost = "月成本最高"
    }

    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    var isPresentedInSheet: Bool = false

    @State private var displayMode: DisplayMode = .timeline
    @State private var sortMode: AllSortMode = .nextDue
    @State private var showPausedSection = false
    @State private var editorTarget: EditorTarget?
    @State private var adjustingPending: PendingRecurringSnapshot?
    @State private var showReminderSettings = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    private enum EditorTarget: Identifiable {
        case create
        case edit(RecurringRuleSnapshot)

        var id: String {
            switch self {
            case .create: return "create"
            case .edit(let rule): return "edit_\(rule.uid)"
            }
        }
    }

    private var now: Date { Date() }

    private var summary: RecurringCostSummary {
        RecurringScheduleEngine.computeCostSummary(
            rules: ledgerStore.recurringRules,
            pendingItems: ledgerStore.pendingRecurringItems,
            now: now
        )
    }

    private var timelineItems: [RecurringUpcomingItem] {
        RecurringScheduleEngine.upcomingTimeline(
            rules: ledgerStore.recurringRules,
            pendingItems: ledgerStore.pendingRecurringItems,
            now: now
        )
    }

    private var pausedRules: [RecurringRuleSnapshot] {
        ledgerStore.recurringRules.filter { !$0.isActive }
    }

    private var hasAnyReminderEnabled: Bool {
        ledgerStore.recurringRules.contains { $0.isActive && $0.reminderDaysBefore >= 0 }
    }

    var body: some View {
        let costSummary = summary
        let upcoming = timelineItems
        let pending = ledgerStore.pendingRecurringItems

        List {
            // 1. 顶部固定支出与订阅总览卡（与首页明细卡/预算卡同源视觉语言）
            Section {
                subscriptionHeroCard(costSummary)
            }
            .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .listRowBackground(SummaryBackground())

            // 2. 待确认周期账单区（有待确认时高亮置顶）
            if !pending.isEmpty {
                Section {
                    ForEach(pending) { item in
                        pendingRecurringCard(item)
                    }
                } header: {
                    HStack {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(financeColors.budgetWarning)
                                .frame(width: 6, height: 6)
                            Text("待确认账单（\(pending.count)）")
                        }
                        Spacer()
                        if pending.count > 1 {
                            Button("全部确认") {
                                confirmAllPending()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                        }
                    }
                    .textCase(nil)
                }
            }

            // 3. 系统通知权限柔和提醒（仅当开启了规则提醒但系统未授权时提示）
            if hasAnyReminderEnabled && notificationStatus == .denied {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "bell.slash.fill")
                            .font(.subheadline)
                            .foregroundStyle(financeColors.budgetWarning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("系统通知权限未开启")
                                .font(.footnote.weight(.semibold))
                            Text("开启后可在扣费前准时收到系统提醒；当前仍会在 App 内高亮即将扣费项。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 6)
                        Button("去设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }

            // 4. 视图切换与订阅列表 / 空状态
            if ledgerStore.recurringRules.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("暂无周期订阅账单", systemImage: "calendar.badge.clock")
                    } description: {
                        Text("添加房租、话费、iCloud+、视频会员等固定支出，自动汇总月/年成本并在扣费前提醒你。")
                    } actions: {
                        Button("添加第一条周期账单") {
                            editorTarget = .create
                        }
                        .ledgerAction()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            } else {
                Section {
                    Picker("视图切换", selection: $displayMode) {
                        ForEach(DisplayMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)

                if displayMode == .timeline {
                    timelineSections(upcoming)
                } else {
                    allSubscriptionsSections(upcoming)
                }

                // 提醒时间快捷配置入口
                Section {
                    Button {
                        showReminderSettings = true
                    } label: {
                        HStack(spacing: 11) {
                            ZStack {
                                Circle()
                                    .fill(accent.opacity(0.13))
                                    .frame(width: 34, height: 34)
                                Image(systemName: "bell.badge.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(accent)
                            }
                            .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("扣费前提醒时间")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(reminderStatusSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 8)

                            Text(String(format: "%02d:%02d", preferences.recurringReminderHour, preferences.recurringReminderMinute))
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .observeBottomBarScroll(for: .settings)
        .toolbar(isPresentedInSheet ? .visible : .hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("周期与订阅")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isPresentedInSheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorTarget = .create
                } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                }
                .accessibilityLabel("添加周期账单")
            }
        }
        .sheet(item: $editorTarget) { target in
            let existing: RecurringRuleSnapshot? = switch target {
            case .create: nil
            case .edit(let rule): rule
            }
            RecurringRuleEditorSheet(
                ledgerStore: ledgerStore,
                preferences: preferences,
                existingRule: existing,
                onSaved: {
                    Task { await syncLocalNotifications() }
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $adjustingPending) { item in
            PendingAmountAdjustSheet(
                item: item,
                preferences: preferences,
                onConfirm: { newAmountCents, updateDefault, actualDate in
                    confirmPending(item, overrideAmount: newAmountCents, updateDefault: updateDefault, actualDate: actualDate)
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showReminderSettings) {
            RecurringReminderTimeSheet(
                preferences: preferences,
                authorizationStatus: notificationStatus,
                onRequestPermission: {
                    Task {
                        notificationStatus = await RecurringReminderScheduler.shared.requestAuthorizationIfNeeded()
                        await syncLocalNotifications()
                    }
                },
                onChanged: {
                    Task { await syncLocalNotifications() }
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .task {
            _ = ledgerStore.processDueRecurringRulesIfNeeded()
            notificationStatus = await RecurringReminderScheduler.shared.authorizationStatus()
            await syncLocalNotifications()
        }
    }

    // MARK: - 顶部固定支出总览卡

    private func subscriptionHeroCard(_ summary: RecurringCostSummary) -> some View {
        let hidden = preferences.privacyBlurEnabled
        return VStack(alignment: .leading, spacing: 14) {
            // 第一层：折算月固定成本 + 添加微胶囊 + 近 7 天待扣提示
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text("每月固定成本（折算）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button {
                        editorTarget = .create
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                            Text("添加")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(accent.opacity(0.11), in: Capsule())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                HeroAmountText(
                    cents: summary.monthlyFixedCents,
                    privacyBlur: hidden,
                    wholeFont: .system(size: 36, weight: .bold, design: .rounded),
                    symbolFont: .system(size: 22, weight: .semibold, design: .rounded),
                    fractionFont: .system(size: 20, weight: .semibold, design: .rounded)
                )

                if summary.activeCount > 0 {
                    let hasUrgent = summary.upcoming7DaysCount > 0
                    let pillTint: Color = hasUrgent ? financeColors.budgetWarning : accent
                    let pillText: String = {
                        if hasUrgent {
                            return "生效 \(summary.activeCount) 项 · 近 7 天待扣 \(Formatters.formatCompactYuan(cents: summary.upcoming7DaysCents, privacyBlur: hidden))"
                        }
                        return "生效 \(summary.activeCount) 项 · 近 7 天无待扣订阅"
                    }()
                    HStack(spacing: 4.5) {
                        Image(systemName: hasUrgent ? "clock.badge.exclamationmark" : "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(pillText)
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(pillTint)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(pillTint.opacity(0.11), in: Capsule())
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 第二层：双列极浅圆角底槽（全年预计成本 / 本月剩余待扣）
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        heroMetricCell(
                            title: "全年预计成本",
                            value: Formatters.formatCompactYuan(cents: summary.yearlyFixedCents, privacyBlur: hidden)
                        )
                        Divider().opacity(0.6)
                        heroMetricCell(
                            title: "本月剩余待扣",
                            value: summary.remainingThisMonthCents > 0
                                ? Formatters.formatCompactYuan(cents: summary.remainingThisMonthCents, privacyBlur: hidden)
                                : "本月已全扣"
                        )
                    }
                } else {
                    HStack(spacing: 0) {
                        heroMetricCell(
                            title: "全年预计成本",
                            value: Formatters.formatCompactYuan(cents: summary.yearlyFixedCents, privacyBlur: hidden)
                        )
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 0.5, height: 26)
                            .padding(.horizontal, 12)
                            .accessibilityHidden(true)
                        heroMetricCell(
                            title: "本月剩余待扣",
                            value: summary.remainingThisMonthCents > 0
                                ? Formatters.formatCompactYuan(cents: summary.remainingThisMonthCents, privacyBlur: hidden)
                                : "本月已全扣"
                        )
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            // 第三层：分类固定成本占比分段条（至少 2 个分类且未隐藏金额时显示）
            if summary.categoryBreakdown.count >= 2 && !hidden {
                VStack(alignment: .leading, spacing: 7) {
                    GeometryReader { proxy in
                        let totalWidth = max(proxy.size.width, 1)
                        let spacing: CGFloat = 2
                        let segments = Array(summary.categoryBreakdown.prefix(5))
                        let available = max(1, totalWidth - spacing * CGFloat(max(0, segments.count - 1)))
                        HStack(spacing: spacing) {
                            ForEach(segments) { share in
                                let cat = CategoryCatalog.byId(share.categoryId, custom: preferences.customCategories)
                                Capsule()
                                    .fill(cat.color.gradient)
                                    .frame(width: max(6, available * share.ratio), height: 6)
                            }
                        }
                    }
                    .frame(height: 6)

                    HStack(spacing: 12) {
                        ForEach(summary.categoryBreakdown.prefix(3)) { share in
                            let cat = CategoryCatalog.byId(share.categoryId, custom: preferences.customCategories)
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(cat.color)
                                    .frame(width: 6, height: 6)
                                Text("\(cat.name) \(Int((share.ratio * 100).rounded()))%")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func heroMetricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 待确认账单卡片

    private func pendingRecurringCard(_ item: PendingRecurringSnapshot) -> some View {
        let cat = CategoryCatalog.byId(item.categoryId, custom: preferences.customCategories)
        let hidden = preferences.privacyBlurEnabled
        let dateText = formatMonthDay(item.scheduledDate)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                CategoryIconBadge(category: cat, size: 38)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text("应于 \(dateText) 扣费")
                        Text("·")
                        Text(item.cycle.label)
                        if !item.paymentMethod.isEmpty {
                            Text("·")
                            Text(item.paymentMethod)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text(Formatters.formatCompactYuan(cents: item.amountCents, privacyBlur: hidden))
                    .font(.system(.callout, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }

            HStack(spacing: 8) {
                Button {
                    confirmPending(item, overrideAmount: nil, updateDefault: false, actualDate: nil)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                        Text("确认入账")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .foregroundStyle(accent)
                }
                .buttonStyle(.plain)

                Button {
                    adjustingPending = item
                } label: {
                    Text("调额")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)

                Button {
                    skipPending(item)
                } label: {
                    Text("跳过")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 5)
    }

    // MARK: - 视图 A：扣费时间轴

    @ViewBuilder
    private func timelineSections(_ items: [RecurringUpcomingItem]) -> some View {
        let cal = Calendar.current
        let currentMonthKey = Formatters.formatMonthKey(date: now, calendar: cal)
        let soonItems = items.filter { $0.daysUntil <= 7 }
        let laterThisMonth = items.filter {
            $0.daysUntil > 7 && Formatters.formatMonthKey(date: $0.dueDate, calendar: cal) == currentMonthKey
        }
        let futureMonths = items.filter {
            $0.daysUntil > 7 && Formatters.formatMonthKey(date: $0.dueDate, calendar: cal) != currentMonthKey
        }

        if items.isEmpty {
            Section {
                Text("当前没有启用中的周期账单，点击下方已暂停分组可随时恢复。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else {
            if !soonItems.isEmpty {
                Section {
                    ForEach(soonItems) { item in
                        timelineRow(item)
                    }
                } header: {
                    let sum = soonItems.reduce(Int64(0)) { $0 + $1.rule.amountCents }
                    HStack {
                        Text("7 天内即将扣费")
                        Spacer()
                        Text("共 \(soonItems.count) 项 · \(Formatters.formatCompactYuan(cents: sum, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption)
                            .foregroundStyle(financeColors.budgetWarning)
                            .monospacedDigit()
                    }
                    .textCase(nil)
                }
            }

            if !laterThisMonth.isEmpty {
                Section {
                    ForEach(laterThisMonth) { item in
                        timelineRow(item)
                    }
                } header: {
                    Text("本月剩余")
                        .textCase(nil)
                }
            }

            if !futureMonths.isEmpty {
                Section {
                    ForEach(futureMonths) { item in
                        timelineRow(item)
                    }
                } header: {
                    Text("下月及以后")
                        .textCase(nil)
                }
            }
        }

        pausedSectionView
    }

    private func timelineRow(_ item: RecurringUpcomingItem) -> some View {
        let rule = item.rule
        let cat = CategoryCatalog.byId(rule.categoryId, custom: preferences.customCategories)
        let hidden = preferences.privacyBlurEnabled
        let cal = Calendar.current
        let m = cal.component(.month, from: item.dueDate)
        let d = cal.component(.day, from: item.dueDate)
        let urgent = item.daysUntil <= 3
        let badgeColor: Color = {
            if item.daysUntil <= 0 { return financeColors.budgetExceeded }
            if item.daysUntil <= 3 { return financeColors.budgetWarning }
            if item.daysUntil <= 7 { return accent }
            return .secondary
        }()

        return Button {
            editorTarget = .edit(rule)
        } label: {
            HStack(spacing: 11) {
                // 精致迷你日历徽章
                VStack(spacing: 0) {
                    Text("\(m)月")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 2)
                        .background(urgent ? badgeColor : cat.color)
                    Text("\(d)")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.tertiarySystemGroupedBackground))
                }
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(rule.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if rule.autoPostMode == .autoPost {
                            Text("自动")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(financeColors.income.opacity(0.12), in: Capsule())
                                .foregroundStyle(financeColors.income)
                        }
                    }
                    HStack(spacing: 5) {
                        Text(rule.cycle.label)
                        if !rule.paymentMethod.isEmpty {
                            Text("·")
                            Text(rule.paymentMethod)
                        }
                        if rule.reminderDaysBefore >= 0 {
                            Text("·")
                            Image(systemName: "bell.fill")
                                .font(.system(size: 9))
                            Text(RecurringScheduleEngine.reminderLabel(daysBefore: rule.reminderDaysBefore))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(Formatters.formatCompactYuan(cents: rule.amountCents, privacyBlur: hidden))
                        .font(.system(.callout, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(RecurringScheduleEngine.countdownLabel(daysUntil: item.daysUntil))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(urgent ? 0.12 : 0.08), in: Capsule())
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                postRuleManually(rule)
            } label: {
                Label("记一笔", systemImage: "checkmark.circle")
            }
            .tint(financeColors.income)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteRule(rule)
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                toggleRule(rule, active: false)
            } label: {
                Label("暂停", systemImage: "pause.circle")
            }
            .tint(.orange)
        }
    }

    // MARK: - 视图 B：全部订阅

    @ViewBuilder
    private func allSubscriptionsSections(_ items: [RecurringUpcomingItem]) -> some View {
        let sorted: [RecurringUpcomingItem] = switch sortMode {
        case .nextDue:
            items
        case .monthlyCost:
            items.sorted { $0.monthlyEquivalentCents > $1.monthlyEquivalentCents }
        }

        if !sorted.isEmpty {
            Section {
                ForEach(sorted) { item in
                    allSubscriptionRow(item)
                }
            } header: {
                HStack {
                    Text("生效中（\(sorted.count)）")
                    Spacer()
                    Menu {
                        ForEach(AllSortMode.allCases, id: \.self) { mode in
                            Button {
                                sortMode = mode
                            } label: {
                                if sortMode == mode {
                                    Label(mode.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(mode.rawValue)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(sortMode.rawValue)
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.caption2)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accent)
                    }
                }
                .textCase(nil)
            }
        }

        pausedSectionView
    }

    private func allSubscriptionRow(_ item: RecurringUpcomingItem) -> some View {
        let rule = item.rule
        let cat = CategoryCatalog.byId(rule.categoryId, custom: preferences.customCategories)
        let hidden = preferences.privacyBlurEnabled

        return Button {
            editorTarget = .edit(rule)
        } label: {
            HStack(spacing: 11) {
                CategoryIconBadge(category: cat, size: 38)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(rule.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(rule.autoPostMode == .autoPost ? "自动" : "待确认")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    Text("\(RecurringScheduleEngine.cycleDescription(for: rule)) · 下次 \(formatMonthDay(item.dueDate))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 2.5) {
                    Text("\(Formatters.formatCompactYuan(cents: rule.amountCents, privacyBlur: hidden))/\(rule.cycle.shortUnit)")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    if rule.cycle != .monthly {
                        Text("折合 \(Formatters.formatCompactYuan(cents: item.monthlyEquivalentCents, privacyBlur: hidden))/月")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else if rule.reminderDaysBefore >= 0 {
                        Text(RecurringScheduleEngine.reminderLabel(daysBefore: rule.reminderDaysBefore))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                postRuleManually(rule)
            } label: {
                Label("记一笔", systemImage: "checkmark.circle")
            }
            .tint(financeColors.income)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteRule(rule)
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                toggleRule(rule, active: false)
            } label: {
                Label("暂停", systemImage: "pause.circle")
            }
            .tint(.orange)
        }
    }

    // MARK: - 已暂停折叠区

    @ViewBuilder
    private var pausedSectionView: some View {
        if !pausedRules.isEmpty {
            Section {
                DisclosureGroup("已暂停（\(pausedRules.count)）", isExpanded: $showPausedSection) {
                    ForEach(pausedRules) { rule in
                        let cat = CategoryCatalog.byId(rule.categoryId, custom: preferences.customCategories)
                        HStack(spacing: 10) {
                            CategoryIconBadge(category: cat, size: 34)
                                .opacity(0.55)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text(RecurringScheduleEngine.cycleDescription(for: rule))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Button("恢复") {
                                toggleRule(rule, active: true)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleteRule(rule)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }

    // MARK: - 操作与辅助

    private var reminderStatusSubtitle: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral:
            return "系统通知已开启，按每条规则的提前天数推送"
        case .denied:
            return "系统通知已关闭（可在系统设置中重新开启）"
        default:
            return "开启规则提醒后将在设定时间推送扣费通知"
        }
    }

    private func formatMonthDay(_ date: Date) -> String {
        let cal = Calendar.current
        let m = cal.component(.month, from: date)
        let d = cal.component(.day, from: date)
        return "\(m)月\(d)日"
    }

    private func confirmPending(
        _ item: PendingRecurringSnapshot,
        overrideAmount: Int64?,
        updateDefault: Bool,
        actualDate: Date?
    ) {
        do {
            try ledgerStore.confirmPendingRecurring(
                uid: item.uid,
                overrideAmountCents: overrideAmount,
                updateRuleDefaultAmount: updateDefault,
                actualDate: actualDate
            )
            ledgerStore.showToast("已确认入账：\(item.title)")
            Task { await syncLocalNotifications() }
        } catch {
            ledgerStore.showToast(error.localizedDescription)
        }
    }

    private func confirmAllPending() {
        do {
            let count = try ledgerStore.confirmAllPendingRecurring()
            if count > 0 {
                ledgerStore.showToast("已批量确认入账 \(count) 笔周期账单")
                Task { await syncLocalNotifications() }
            }
        } catch {
            ledgerStore.showToast(error.localizedDescription)
        }
    }

    private func skipPending(_ item: PendingRecurringSnapshot) {
        do {
            try ledgerStore.skipPendingRecurring(uid: item.uid)
            ledgerStore.showToast("已跳过本期：\(item.title)")
            Task { await syncLocalNotifications() }
        } catch {
            ledgerStore.showToast(error.localizedDescription)
        }
    }

    private func postRuleManually(_ rule: RecurringRuleSnapshot) {
        do {
            try ledgerStore.postRecurringRule(uid: rule.uid)
            ledgerStore.showToast("已入账：\(rule.title)")
            Task { await syncLocalNotifications() }
        } catch {
            ledgerStore.showToast(error.localizedDescription)
        }
    }

    private func toggleRule(_ rule: RecurringRuleSnapshot, active: Bool) {
        ledgerStore.toggleRecurringRule(uid: rule.uid, isActive: active)
        ledgerStore.showToast(active ? "已恢复「\(rule.title)」" : "已暂停「\(rule.title)」")
        Task { await syncLocalNotifications() }
    }

    private func deleteRule(_ rule: RecurringRuleSnapshot) {
        ledgerStore.deleteRecurringRule(uid: rule.uid)
        ledgerStore.showToast("已删除周期规则「\(rule.title)」")
        Task { await syncLocalNotifications() }
    }

    private func syncLocalNotifications() async {
        await RecurringReminderScheduler.shared.refreshScheduledReminders(
            rules: ledgerStore.recurringRules,
            reminderHour: preferences.recurringReminderHour,
            reminderMinute: preferences.recurringReminderMinute
        )
    }
}

// MARK: - 调额确认 Sheet（针对单期浮动金额如水电/话费）

private struct PendingAmountAdjustSheet: View {
    private enum Field: Hashable { case amount }
    @FocusState private var field: Field?
    @Environment(\.dismiss) private var dismiss

    let item: PendingRecurringSnapshot
    let preferences: PreferencesStore
    let onConfirm: (Int64, Bool, Date) -> Void

    @State private var amountText: String = ""
    @State private var actualDate: Date = Date()
    @State private var updateDefaultAmount: Bool = false

    private var enteredCents: Int64? {
        LedgerAmountInput.cents(amountText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 6) {
                        Text("¥")
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(.secondary)
                        TextField("输入本次实付金额", text: $amountText)
                            .focused($field, equals: .amount)
                            .keyboardType(.decimalPad)
                            .font(.system(.title2, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)

                    if enteredCents == nil && !amountText.isEmpty {
                        InputWarning("请输入大于零的金额，最多两位小数")
                    }
                } header: {
                    Text("「\(item.title)」本次实付金额")
                } footer: {
                    Text("原计划金额 \(Formatters.formatCompactYuan(cents: item.amountCents))，修改后默认仅影响本期入账。")
                }

                Section {
                    DatePicker("入账时间", selection: $actualDate, displayedComponents: [.date, .hourAndMinute])
                    Toggle("同时更新后续周期默认金额", isOn: $updateDefaultAmount)
                        .font(.subheadline)
                }
            }
            .ledgerKeyboard($field)
            .navigationTitle("调整金额并入账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认入账") {
                        guard let cents = enteredCents else { return }
                        field = nil
                        onConfirm(cents, updateDefaultAmount, actualDate)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(enteredCents == nil)
                }
            }
            .onAppear {
                amountText = Formatters.centsToInputString(item.amountCents)
                actualDate = Date()
            }
        }
    }
}

// MARK: - 扣费提醒时间设置 Sheet

private struct RecurringReminderTimeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent

    let preferences: PreferencesStore
    let authorizationStatus: UNAuthorizationStatus
    let onRequestPermission: () -> Void
    let onChanged: () -> Void

    @State private var selectedTime: Date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("提醒时间", selection: $selectedTime, displayedComponents: [.hourAndMinute])
                } header: {
                    Text("每日推送时刻")
                } footer: {
                    Text("每条周期规则可独立设置提前 1 天、3 天、7 天或当天提醒，均在此刻触发。")
                }

                Section {
                    HStack {
                        Text("系统本地通知")
                        Spacer()
                        Text(statusText)
                            .foregroundStyle(statusColor)
                            .font(.subheadline.weight(.medium))
                    }

                    if authorizationStatus == .notDetermined {
                        Button("开启系统扣费提醒") {
                            onRequestPermission()
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(accent)
                    } else if authorizationStatus == .denied {
                        Button("前往系统设置开启通知") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } header: {
                    Text("通知状态")
                } footer: {
                    Text("提示：通过 LiveContainer 容器运行时，系统后台通知可能受宿主容器限制，App 内仍会在「周期与订阅」页自动高亮近 7 天即将扣费项目。")
                }
            }
            .navigationTitle("扣费提醒设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        let comps = Calendar.current.dateComponents([.hour, .minute], from: selectedTime)
                        preferences.recurringReminderHour = comps.hour ?? 9
                        preferences.recurringReminderMinute = comps.minute ?? 0
                        onChanged()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                selectedTime = Calendar.current.date(
                    bySettingHour: preferences.recurringReminderHour,
                    minute: preferences.recurringReminderMinute,
                    second: 0,
                    of: Date()
                ) ?? Date()
            }
        }
    }

    private var statusText: String {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: return "已开启"
        case .denied: return "未开启"
        default: return "未申请"
        }
    }

    private var statusColor: Color {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .green
        case .denied: return .orange
        default: return .secondary
        }
    }
}

// MARK: - 新建 / 编辑周期订阅 Sheet（对齐记一笔与账单编辑视觉体系）

struct RecurringRuleEditorSheet: View {
    private enum Field: Hashable { case amount, title, fundingSource, note }
    @FocusState private var focusedField: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let existingRule: RecurringRuleSnapshot?
    let onSaved: () -> Void

    @State private var title: String = ""
    @State private var amountText: String = ""
    @State private var categoryId: String = "housing"
    @State private var showCategoryGrid: Bool = false
    @State private var showAllCategories: Bool = false
    @State private var cycle: RecurringCycle = .monthly
    @State private var dayOfMonth: Int = 5
    @State private var anchorMonth: Int = Calendar.current.component(.month, from: Date())
    @State private var anchorWeekday: Int = 2
    @State private var autoPostMode: RecurringAutoPostMode = .confirm
    @State private var reminderDaysBefore: Int = 1
    @State private var paymentMethod: String = ""
    @State private var fundingSource: String = ""
    @State private var note: String = ""
    @State private var isActive: Bool = true
    @State private var showDeleteConfirm: Bool = false
    @State private var errorMessage: String?

    private struct QuickPreset: Identifiable {
        let id = UUID()
        let title: String
        let categoryId: String
        let cycle: RecurringCycle
        let defaultAmount: String
    }

    private static let presets: [QuickPreset] = [
        QuickPreset(title: "房租", categoryId: "housing", cycle: .monthly, defaultAmount: ""),
        QuickPreset(title: "iCloud+", categoryId: "entertainment", cycle: .monthly, defaultAmount: "21"),
        QuickPreset(title: "话费宽带", categoryId: "housing", cycle: .monthly, defaultAmount: ""),
        QuickPreset(title: "视频会员", categoryId: "entertainment", cycle: .monthly, defaultAmount: "25"),
        QuickPreset(title: "水电燃气", categoryId: "housing", cycle: .monthly, defaultAmount: ""),
        QuickPreset(title: "年度会员", categoryId: "shopping", cycle: .yearly, defaultAmount: "88")
    ]

    private var enteredCents: Int64? {
        LedgerAmountInput.cents(amountText)
    }

    private var expenseCategories: [LedgerCategory] {
        CategoryCatalog.expenseCategories(custom: preferences.customCategories)
    }

    private var selectedCategory: LedgerCategory {
        CategoryCatalog.byId(categoryId, custom: preferences.customCategories)
    }

    private var previewSnapshot: RecurringRuleSnapshot {
        RecurringRuleSnapshot(
            uid: existingRule?.uid ?? "preview",
            title: title.isEmpty ? "周期账单" : title,
            amountCents: enteredCents ?? 0,
            categoryId: categoryId,
            paymentMethod: paymentMethod,
            fundingSource: fundingSource,
            note: note,
            cycle: cycle,
            dayOfMonth: dayOfMonth,
            anchorMonth: anchorMonth,
            anchorWeekday: anchorWeekday,
            autoPostMode: autoPostMode,
            reminderDaysBefore: reminderDaysBefore,
            isActive: isActive,
            lastPostedMonth: existingRule?.lastPostedMonth,
            lastHandledPeriodKey: existingRule?.lastHandledPeriodKey
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. 顶部联动大金额区（与编辑账单页完全同源）
                Section {
                    HStack(spacing: 12) {
                        CategoryIconBadge(category: selectedCategory, size: 42)
                        HStack(spacing: 4) {
                            Text("¥")
                                .font(.system(size: 24, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                            TextField("0.00", text: $amountText)
                                .focused($focusedField, equals: .amount)
                                .keyboardType(.decimalPad)
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                                .monospacedDigit()
                        }
                    }
                    .padding(.vertical, 4)

                    if existingRule == nil {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(Self.presets) { preset in
                                    Button {
                                        title = preset.title
                                        categoryId = preset.categoryId
                                        cycle = preset.cycle
                                        if amountText.isEmpty && !preset.defaultAmount.isEmpty {
                                            amountText = preset.defaultAmount
                                        }
                                    } label: {
                                        Text(preset.title)
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Color.primary.opacity(0.06), in: Capsule())
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if let errorMessage {
                        InputWarning(errorMessage)
                    } else if !amountText.isEmpty && enteredCents == nil {
                        InputWarning("请输入大于零的金额，最多两位小数")
                    }
                }

                // 2. 基本信息（名称 + 可折叠彩色分类图标网格）
                Section("基本信息") {
                    HStack(spacing: 10) {
                        Image(systemName: "tag")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        TextField("名称（如：月租房租、iCloud+、88VIP）", text: $title)
                            .focused($focusedField, equals: .title)
                    }

                    Button {
                        focusedField = nil
                        if reduceMotion {
                            showCategoryGrid.toggle()
                        } else {
                            withAnimation(.snappy(duration: 0.22)) {
                                showCategoryGrid.toggle()
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.grid.2x2")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            Text("分类")
                                .foregroundStyle(.primary)
                            Spacer()
                            CategoryIconBadge(category: selectedCategory, size: 24)
                            Text(selectedCategory.name)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showCategoryGrid ? 180 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showCategoryGrid {
                        CategoryIconGridPicker(
                            categories: expenseCategories,
                            selection: $categoryId,
                            showAll: $showAllCategories,
                            onSelect: {
                                if reduceMotion {
                                    showCategoryGrid = false
                                } else {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        showCategoryGrid = false
                                    }
                                }
                            }
                        )
                        .padding(.vertical, 4)
                    }
                }

                // 3. 扣费周期与实时日程/成本预览
                Section {
                    Picker("周期", selection: $cycle) {
                        ForEach(RecurringCycle.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: cycle) { _, newCycle in
                        if newCycle == .quarterly {
                            anchorMonth = ((anchorMonth - 1) % 3 + 3) % 3 + 1
                        }
                    }

                    switch cycle {
                    case .weekly:
                        Picker("扣费星期", selection: $anchorWeekday) {
                            ForEach(RecurringScheduleEngine.weekdayLabels, id: \.value) { item in
                                Text("每\(item.full)").tag(item.value)
                            }
                        }
                    case .monthly:
                        Picker("每月扣费日", selection: $dayOfMonth) {
                            ForEach(1...30, id: \.self) { day in
                                Text("每月 \(day) 日").tag(day)
                            }
                            Text("每月月末（自动适配 28/30/31 日）").tag(31)
                        }
                    case .quarterly:
                        Picker("首扣月份（按季循环）", selection: $anchorMonth) {
                            Text("1 / 4 / 7 / 10 月").tag(1)
                            Text("2 / 5 / 8 / 11 月").tag(2)
                            Text("3 / 6 / 9 / 12 月").tag(3)
                        }
                        Picker("扣费日", selection: $dayOfMonth) {
                            ForEach(1...30, id: \.self) { day in
                                Text("\(day) 日").tag(day)
                            }
                            Text("月末").tag(31)
                        }
                    case .yearly:
                        Picker("扣费月份", selection: $anchorMonth) {
                            ForEach(1...12, id: \.self) { m in
                                Text("\(m) 月").tag(m)
                            }
                        }
                        Picker("扣费日", selection: $dayOfMonth) {
                            ForEach(1...30, id: \.self) { day in
                                Text("\(day) 日").tag(day)
                            }
                            Text("月末").tag(31)
                        }
                    }

                    // 实时预览：下次扣费日期与折合月/年成本
                    schedulePreviewBox
                } header: {
                    Text("扣费时间")
                }

                // 4. 入账方式与扣费前提醒
                Section {
                    Picker("到期处理", selection: $autoPostMode) {
                        ForEach(RecurringAutoPostMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }

                    Picker("扣费前提醒", selection: $reminderDaysBefore) {
                        ForEach(RecurringScheduleEngine.reminderDayOptions, id: \.days) { opt in
                            Text(opt.label).tag(opt.days)
                        }
                    }
                } header: {
                    Text("入账与提醒")
                } footer: {
                    Text(autoPostMode.detailHint)
                }

                // 5. 支付方式、资金来源与备注
                Section("支付与备注") {
                    HStack(spacing: 10) {
                        Image(systemName: "creditcard")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        Picker("支付方式", selection: $paymentMethod) {
                            Text("不填").tag("")
                            ForEach((preferences.paymentMethods + [paymentMethod]).filter { !$0.isEmpty }.uniquedNames, id: \.self) { m in
                                Text(m).tag(m)
                            }
                        }
                    }

                    FundingSourceField(
                        selection: $fundingSource,
                        sources: preferences.fundingSources
                    )
                    .focused($focusedField, equals: .fundingSource)

                    HStack(spacing: 10) {
                        Image(systemName: "note.text")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        TextField("备注（如：账号、续费取消方式）", text: $note)
                            .focused($focusedField, equals: .note)
                    }

                    if existingRule != nil {
                        Toggle("启用该周期规则", isOn: $isActive)
                    }
                }

                if existingRule != nil {
                    Section {
                        Button("删除该周期账单", role: .destructive) {
                            showDeleteConfirm = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .ledgerKeyboard($focusedField, order: [.amount, .title, .fundingSource, .note])
            .navigationTitle(existingRule == nil ? "新增周期账单" : "编辑周期账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveRule()
                    }
                    .fontWeight(.semibold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || enteredCents == nil)
                }
            }
            .confirmationDialog("删除「\(title)」？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除周期规则", role: .destructive) {
                    if let uid = existingRule?.uid {
                        ledgerStore.deleteRecurringRule(uid: uid)
                        onSaved()
                        ledgerStore.showToast("已删除周期账单")
                    }
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后不会影响历史已入账的明细记录。")
            }
            .onAppear {
                if let rule = existingRule {
                    title = rule.title
                    amountText = Formatters.centsToInputString(rule.amountCents)
                    categoryId = rule.categoryId
                    cycle = rule.cycle
                    dayOfMonth = rule.dayOfMonth
                    anchorMonth = rule.cycle == .quarterly
                        ? (((rule.anchorMonth - 1) % 3 + 3) % 3 + 1)
                        : rule.anchorMonth
                    anchorWeekday = rule.anchorWeekday
                    autoPostMode = rule.autoPostMode
                    reminderDaysBefore = rule.reminderDaysBefore
                    paymentMethod = rule.paymentMethod
                    fundingSource = rule.fundingSource
                    note = rule.note
                    isActive = rule.isActive
                } else {
                    paymentMethod = preferences.paymentMethods.first ?? ""
                }
            }
        }
    }

    private var schedulePreviewBox: some View {
        let upcoming = RecurringScheduleEngine.nextUpcomingOccurrence(for: previewSnapshot)
        let cal = Calendar.current
        let y = cal.component(.year, from: upcoming.dueDate)
        let m = cal.component(.month, from: upcoming.dueDate)
        let d = cal.component(.day, from: upcoming.dueDate)
        let dateStr = "\(y)年\(m)月\(d)日"
        let countdown = RecurringScheduleEngine.countdownLabel(daysUntil: upcoming.daysUntil)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "calendar.badge.clock")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text("下次扣费：\(dateStr)（\(countdown)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            }
            if let cents = enteredCents {
                let mCents = RecurringScheduleEngine.monthlyEquivalentCents(amountCents: cents, cycle: cycle)
                let yCents = RecurringScheduleEngine.yearlyEquivalentCents(amountCents: cents, cycle: cycle)
                Text("折合每月 \(Formatters.formatCompactYuan(cents: mCents)) · 全年 \(Formatters.formatCompactYuan(cents: yCents))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
    }

    private func saveRule() {
        guard let cents = enteredCents else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        focusedField = nil
        errorMessage = nil

        do {
            try ledgerStore.upsertRecurringRule(
                uid: existingRule?.uid,
                title: cleanTitle,
                amountCents: cents,
                categoryId: categoryId,
                paymentMethod: paymentMethod,
                fundingSource: fundingSource,
                note: note,
                cycle: cycle,
                dayOfMonth: dayOfMonth,
                anchorMonth: anchorMonth,
                anchorWeekday: anchorWeekday,
                autoPostMode: autoPostMode,
                reminderDaysBefore: reminderDaysBefore,
                isActive: isActive
            )
            _ = ledgerStore.processDueRecurringRulesIfNeeded()
            if reminderDaysBefore >= 0 {
                Task {
                    _ = await RecurringReminderScheduler.shared.requestAuthorizationIfNeeded()
                    onSaved()
                }
            } else {
                onSaved()
            }
            ledgerStore.showToast(existingRule == nil ? "已添加周期账单「\(cleanTitle)」" : "已更新「\(cleanTitle)」")
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
