import Charts
import SwiftUI

private struct AnalyticsDetail: Identifiable {
    let id = UUID()
    let title: String
    let records: [TransactionSnapshot]
    var timeline = false
}

struct AnalyticsScreen: View {
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let onSelectTransaction: (TransactionSnapshot) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var colors
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("analytics.showCumulative") private var cumulative = false
    @AppStorage("analytics.dayTimelineAscending") private var timelineAscending = true
    @State private var headerScroll = HeaderScrollState()
    @State private var showPeriodPicker = false
    @State private var period: AnalyticsPeriod = .month
    @State private var type: TransactionType = .expense
    @State private var offset: Int
    @State private var detail: AnalyticsDetail?
    @State private var pending: TransactionSnapshot?
    @State private var monthDate: Date?
    private let monthOnly: Bool

    init(ledgerStore: LedgerStore, preferences: PreferencesStore,
         onSelectTransaction: @escaping (TransactionSnapshot) -> Void, month: Date? = nil,
         initialType: TransactionType = .expense) {
        self.ledgerStore = ledgerStore
        self.preferences = preferences
        self.onSelectTransaction = onSelectTransaction
        monthOnly = month != nil
        _type = State(initialValue: initialType)
        _offset = State(initialValue: month.map { AnalyticsSeries.offset(to: $0, unit: .month, now: Date()) } ?? 0)
    }

    private var hidden: Bool { preferences.privacyBlurEnabled }
    private var tint: Color { type == .expense ? accent : colors.income }
    private var metric: String { type == .expense ? "净支出" : "收入" }

    private func snapshot(_ kind: TransactionType, _ shift: Int, _ now: Date) -> AnalyticsSnapshot {
        LedgerCalculator.computeAnalytics(
            transactions: ledgerStore.transactions, period: period, type: kind,
            periodOffset: shift, customCategories: preferences.customCategories, now: now
        )
    }

    var body: some View {
        let now = Date()
        let data = snapshot(type, offset, now)

        List {
            if !monthOnly {
                Section {
                    Picker("统计周期", selection: Binding(get: { period }, set: {
                        period = $0
                        offset = 0
                    })) {
                        ForEach(AnalyticsPeriod.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                heroSummaryCard(data)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 14, trailing: 16))

            if hidden {
                Section {
                    Label("金额与图表已隐藏", systemImage: "eye.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                }
            } else {
                visualSections(data, now: now)
            }

            if period == .day {
                dayTimelineSection(data.periodTransactions, select: onSelectTransaction)
            } else {
                AnalyticsRanks(
                    data: data,
                    type: type,
                    annual: period == .year,
                    preferences: preferences,
                    show: { detail = AnalyticsDetail(title: $0, records: $1) },
                    select: onSelectTransaction
                )
                .id(type)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .observeBottomBarScroll(for: .analytics)
        .observeHeaderScroll($headerScroll, enterCompact: 126, exitCompact: 78)
        .adaptiveHeader(scrolled: headerScroll.isScrolled) {
            if monthOnly {
                LedgerGlassCircleButton(
                    symbol: "chevron.backward",
                    weight: .semibold,
                    accessibilityLabel: "返回年度统计"
                ) { dismiss() }
            }
            periodMenu(data)
            privacyButton
        }
        .navigationDestination(item: $monthDate) { date in
            AnalyticsScreen(
                ledgerStore: ledgerStore,
                preferences: preferences,
                onSelectTransaction: onSelectTransaction,
                month: date,
                initialType: type
            )
            .toolbar(.hidden, for: .tabBar)
        }
        .sheet(isPresented: $showPeriodPicker) {
            AnalyticsPeriodPickerSheet(
                period: $period,
                offset: $offset,
                monthOnly: monthOnly,
                transactions: ledgerStore.transactions
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $detail, onDismiss: {
            if let pending {
                self.pending = nil
                onSelectTransaction(pending)
            }
        }) { item in
            NavigationStack {
                List {
                    if item.timeline {
                        dayTimelineSection(item.records, showEmptyPickerButton: false) { tx in
                            pending = tx
                            detail = nil
                        }
                    } else {
                        timelineRows(item.records, showDate: true) { tx in
                            pending = tx
                            detail = nil
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { detail = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.selection, trigger: offset)
    }

    private func amount(_ cents: Int64) -> String {
        Formatters.formatYuan(cents: cents, privacyBlur: hidden)
    }

    private func periodMenu(_ data: AnalyticsSnapshot) -> some View {
        let annual = period == .year
        let compactLabel = annual ? "结余" : (type == .expense ? "净支" : "收入")
        let summary = PeriodSummary(label: compactLabel,
                                    cents: annual ? data.incomeCents - data.netExpenseCents : data.totalDisplayCents,
                                    hidden: hidden)
        let title = data.periodTitle
        let short = title.split(separator: "(").last.map { String($0).replacingOccurrences(of: ")", with: "") } ?? title
        return Button {
            showPeriodPicker = true
        } label: {
            PeriodHeading(title: title, shortTitle: short, summary: headerScroll.isCompact ? summary : nil)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { gesture in
            let delta = gesture.translation
            guard abs(delta.width) > abs(delta.height) * 2 else { return }
            offset = min(0, offset + (delta.width < 0 ? 1 : -1))
        })
        .accessibilityHint("轻点打开时间选择器，左右滑动切换相邻周期")
    }

    private var privacyButton: some View {
        LedgerGlassCircleButton(
            symbol: hidden ? "eye.slash" : "eye",
            active: hidden,
            accessibilityLabel: hidden ? "显示金额" : "隐藏金额"
        ) {
            preferences.privacyBlurEnabled.toggle()
            ledgerStore.syncWidgetSnapshot()
        }
    }

    // MARK: - 统一 Hero 总览卡片

    private func heroSummaryCard(_ data: AnalyticsSnapshot) -> some View {
        let balance = data.incomeCents - data.netExpenseCents
        let annual = period == .year
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                if annual {
                    Text("年度结余")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HeroAmountText(cents: balance, privacyBlur: hidden)
                } else {
                    Button {
                        type = type == .expense ? .income : .expense
                    } label: {
                        HStack(spacing: 5) {
                            Text(metric)
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(tint.opacity(0.13), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(type == .expense ? "切换到收入" : "切换到净支出")

                    Button {
                        type = type == .expense ? .income : .expense
                    } label: {
                        HeroAmountText(cents: data.totalDisplayCents, privacyBlur: hidden)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(type == .expense ? "切换到收入" : "切换到净支出")
                }

                if !hidden {
                    let notes = summarySubNotes(data: data, annual: annual)
                    if !notes.isEmpty {
                        Text(notes.joined(separator: " · "))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if annual {
                Divider()
                layout {
                    metricButton("净支出", data.netExpenseCents, .expense)
                    metricButton("收入", data.incomeCents, .income)
                    metricCell("储蓄率", hidden ? "****" : data.savingsRatePercent.map { "\($0)%" } ?? "—", color: .primary)
                }
            } else if period == .month {
                Divider()
                layout {
                    if type == .expense {
                        metricButton("收入", data.incomeCents, .income)
                    } else {
                        metricButton("净支出", data.netExpenseCents, .expense)
                    }
                    metricCell("结余", amount(balance), color: .primary)
                    metricCell("日均", amount(data.averageCents), color: .primary)
                }
            }
        }
    }

    private func summarySubNotes(data: AnalyticsSnapshot, annual: Bool) -> [String] {
        var parts: [String] = []
        if !annual, !data.periodTransactions.isEmpty, let delta = data.comparisonLabel {
            parts.append(delta)
        }
        if type == .expense && data.refundCents > 0 {
            parts.append("已扣退款 \(Formatters.formatCompactYuan(cents: data.refundCents))")
        }
        return parts
    }

    private func metricButton(_ label: String, _ cents: Int64, _ kind: TransactionType) -> some View {
        let isSelected = type == kind
        let valueColor: Color = kind == .income ? colors.income : (isSelected ? tint : .primary)
        return Button {
            type = kind
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(isSelected ? tint : .secondary)
                Text(Formatters.formatCompactYuan(cents: cents, privacyBlur: hidden))
                    .font(.system(.callout, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomLeading) {
                if isSelected {
                    Capsule().fill(tint).frame(width: 22, height: 2.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func metricCell(_ label: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 图表与观察卡片

    @ViewBuilder
    private func visualSections(_ data: AnalyticsSnapshot, now: Date) -> some View {
        switch period {
        case .day:
            let parts = data.categoryBreakdown.filter { $0.netCents > 0 }
            if !parts.isEmpty {
                Section("分类构成") {
                    VStack(alignment: .leading, spacing: 12) {
                        GeometryReader { geo in
                            HStack(spacing: 0) {
                                ForEach(parts) { part in
                                    part.category.color.frame(width: geo.size.width * CGFloat(part.sharePercent))
                                }
                            }
                            .clipShape(Capsule())
                        }
                        .frame(height: 9)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(parts) { part in
                                    Button {
                                        detail = AnalyticsDetail(
                                            title: part.category.name,
                                            records: data.periodTransactions.filter { $0.categoryId == part.id }
                                        )
                                    } label: {
                                        HStack(spacing: 5) {
                                            Circle().fill(part.category.color).frame(width: 8, height: 8)
                                            Text("\(part.category.name) \(Int((part.sharePercent * 100).rounded()))%")
                                                .foregroundStyle(.primary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 4)
                }
            }

        case .week:
            Section("周趋势") {
                if data.periodTransactions.isEmpty {
                    ContentUnavailableView("该周暂无\(metric)记录", systemImage: "chart.bar")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } else {
                    AnalyticsPlot(
                        period: .week,
                        primary: data.buckets,
                        average: data.averageCents,
                        color: tint
                    ) { openDay($0, data) }
                    .id("week-\(offset)-\(type.rawValue)")
                    .padding(.vertical, 4)
                }

                if let peak = data.buckets
                    .filter({ $0.startDate <= now && $0.amountCents > 0 })
                    .max(by: { $0.amountCents < $1.amountCents }) {
                    Button {
                        openDay(peak.startDate, data)
                    } label: {
                        HStack {
                            Text("\(peak.label)\(metric)最高")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(amount(peak.amountCents))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                }
            }

        case .month:
            let days = AnalyticsSeries.month(data, now: now)
            let previous = snapshot(type, offset - 1, now)
            let prior = AnalyticsSeries.month(previous, now: now)
            let missing = AnalyticsSeries.missingExpenseDays(days, now: now)
            let cutoff = min(days.filter { !$0.isFuture }.count, prior.count)
            let change = data.periodTransactions.isEmpty ? nil : AnalyticsSeries.largestChange(current: data, previous: previous, through: cutoff)

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(cumulative ? "累计\(metric)" : "\(metric)日历")
                            .font(.headline)
                        Spacer()
                        Picker("月视图", selection: $cumulative) {
                            Text("日历").tag(false)
                            Text("累计").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 132)
                    }

                    if cumulative && data.periodTransactions.isEmpty && previous.periodTransactions.isEmpty {
                        ContentUnavailableView("连续两个月暂无记录", systemImage: "chart.xyaxis.line")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    } else if cumulative {
                        AnalyticsPlot(
                            period: .month,
                            primary: [],
                            days: days,
                            previous: prior,
                            color: tint
                        ) { openDay($0, data) }
                        .id("month-cum-\(offset)-\(type.rawValue)")
                    } else {
                        AnalyticsCalendar(
                            days: days,
                            color: tint,
                            emptyLabel: type == .expense ? "无支出" : "无收入"
                        ) { openDay($0, data) }
                            .id("month-cal-\(offset)-\(type.rawValue)")
                    }
                }
                .padding(.vertical, 4)

                if let change {
                    let direction = change.delta > 0 ? "多" : "少"
                    Label(
                        "前 \(cutoff) 天，\(change.name)\(metric)比上月同期\(direction) \(amount(abs(change.delta)))",
                        systemImage: "arrow.left.arrow.right"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                if !data.periodTransactions.isEmpty && type == .expense && missing > 0 {
                    Label("自月内首笔支出起，已有 \(missing) 天未记支出（不含今天）", systemImage: "calendar")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

        case .year:
            let other = snapshot(type == .expense ? .income : .expense, offset, now)
            let expense = type == .expense ? data : other
            let income = type == .income ? data : other

            Section("收支趋势") {
                if expense.periodTransactions.isEmpty && income.periodTransactions.isEmpty {
                    ContentUnavailableView("该年暂无收支记录", systemImage: "chart.xyaxis.line")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } else {
                    AnalyticsPlot(
                        period: .year,
                        primary: expense.buckets,
                        secondary: income.buckets,
                        color: colors.expense
                    ) { monthDate = $0 }
                    .id("year-\(offset)-\(type.rawValue)")
                    .padding(.vertical, 4)
                }
            }

            if !(expense.periodTransactions.isEmpty && income.periodTransactions.isEmpty) {
                annualReviewSection(expense, income, now)
            }
        }
    }

    @ViewBuilder
    private func annualReviewSection(_ expense: AnalyticsSnapshot, _ income: AnalyticsSnapshot, _ now: Date) -> some View {
        let active = expense.buckets.indices.filter { i in
            let e = expense.buckets[i]
            let r = income.buckets[i]
            return e.startDate <= now && (e.count > 0 || e.amountCents != 0 || r.count > 0)
        }
        if !active.isEmpty {
            Section("年度回顾") {
                if let high = active.max(by: { expense.buckets[$0].amountCents < expense.buckets[$1].amountCents }),
                   expense.buckets[high].amountCents > 0 {
                    reviewLink("净支出最高", expense.buckets[high], expense.buckets[high].amountCents)
                }
                let balances = income.buckets.indices.map { income.buckets[$0].amountCents - expense.buckets[$0].amountCents }
                if let best = active.max(by: { balances[$0] < balances[$1] }) {
                    reviewLink("有记录月份中结余最高", expense.buckets[best], balances[best])
                }
                LabeledContent("月均净支出", value: amount(expense.averageCents))
                    .font(.subheadline)
                    .monospacedDigit()
                if let tx = expense.topTransactions.first {
                    Button {
                        onSelectTransaction(tx)
                    } label: {
                        HStack {
                            Text("最大单笔支出")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(amount(tx.amountCents))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func reviewLink(_ label: String, _ bucket: TrendBucket, _ cents: Int64) -> some View {
        Button {
            monthDate = bucket.startDate
        } label: {
            HStack {
                Text(label)
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(bucket.label) · \(amount(cents))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)
        }
        .buttonStyle(.plain)
    }

    private func openDay(_ date: Date, _ data: AnalyticsSnapshot) {
        guard date <= Date() else { return }
        let records = data.periodTransactions.filter { Calendar.current.isDate($0.timestamp, inSameDayAs: date) }
        detail = AnalyticsDetail(
            title: Formatters.formatDayHeader(date: date) + " · " + metric,
            records: records,
            timeline: true
        )
    }

    @ViewBuilder
    private func dayTimelineSection(
        _ records: [TransactionSnapshot],
        showEmptyPickerButton: Bool = true,
        select: @escaping (TransactionSnapshot) -> Void
    ) -> some View {
        let sorted = AnalyticsSeries.sortedTimeline(records, ascending: timelineAscending)
        Section {
            if sorted.isEmpty {
                ContentUnavailableView {
                    Label("该日暂无\(metric)记录", systemImage: "clock.badge.questionmark")
                } description: {
                    Text("可以切换其他日期查看消费时间线")
                } actions: {
                    if showEmptyPickerButton {
                        Button("切换日期") {
                            showPeriodPicker = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                DayTimelineCardView(
                    records: sorted,
                    preferences: preferences,
                    privacyBlur: hidden,
                    select: select
                )
                .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
            }
        } header: {
            if !sorted.isEmpty {
                HStack(spacing: 8) {
                    Text("时间线 · \(sorted.count) 笔")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                            timelineAscending.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: timelineAscending ? "arrow.up" : "arrow.down")
                                .font(.system(size: 10.5, weight: .bold))
                            Text(timelineAscending ? "从早到晚" : "从晚到早")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(accent.opacity(0.12), in: Capsule())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: timelineAscending)
                    .accessibilityLabel(timelineAscending ? "当前从早到晚，轻点切换为从晚到早" : "当前从晚到早，轻点切换为从早到晚")
                }
                .textCase(nil)
            }
        }
    }

    @ViewBuilder
    private func timelineRows(_ records: [TransactionSnapshot], showDate: Bool = false,
                              select: @escaping (TransactionSnapshot) -> Void) -> some View {
        if records.isEmpty {
            ContentUnavailableView("暂无\(metric)记录", systemImage: "tray")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            ForEach(records) { tx in
                Button { select(tx) } label: {
                    HStack(spacing: 10) {
                        if !showDate {
                            Circle()
                                .fill(tint)
                                .frame(width: 7, height: 7)
                        }
                        TransactionRowView(
                            tx: tx,
                            category: CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories),
                            privacyBlur: hidden,
                            tagColor: preferences.tagColor(for:),
                            showDate: showDate
                        )
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - 连贯日消费时间轴卡片

private struct DayTimelineCardView: View {
    let records: [TransactionSnapshot]
    let preferences: PreferencesStore
    let privacyBlur: Bool
    let select: (TransactionSnapshot) -> Void

    @Environment(\.financeColors) private var financeColors
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(records.enumerated()), id: \.element.id) { index, tx in
                let category = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories)
                let isFirst = index == 0
                let isLast = index == records.count - 1
                Button {
                    select(tx)
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        Text(Formatters.formatTime(date: tx.timestamp))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)

                        ZStack {
                            VStack(spacing: 0) {
                                (isFirst ? Color.clear : Color(.separator).opacity(0.65))
                                    .frame(width: 1.5)
                                    .frame(maxHeight: .infinity)
                                (isLast ? Color.clear : Color(.separator).opacity(0.65))
                                    .frame(width: 1.5)
                                    .frame(maxHeight: .infinity)
                            }
                            Circle()
                                .fill(category.color.opacity(0.20))
                                .frame(width: 16, height: 16)
                            Circle()
                                .fill(category.color)
                                .frame(width: 9, height: 9)
                                .overlay {
                                    Circle()
                                        .stroke(Color(.secondarySystemGroupedBackground), lineWidth: 1.5)
                                }
                        }
                        .frame(width: 16)
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 0) {
                            timelineContent(tx: tx, category: category)
                                .padding(.vertical, 10)
                            if !isLast {
                                Divider().opacity(0.65)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func amountColor(for tx: TransactionSnapshot) -> Color {
        switch tx.type {
        case .expense: return .primary
        case .income: return financeColors.income
        case .refund: return financeColors.refund
        case .lend, .lendRepay, .borrow, .borrowRepay: return financeColors.loan
        }
    }

    private func signedAmountText(for tx: TransactionSnapshot) -> String {
        if privacyBlur { return "¥****" }
        let prefix: String
        switch tx.cashFlowDirection {
        case .out: prefix = "-"
        case .in: prefix = "+"
        case .internal: prefix = ""
        }
        return "\(prefix)\(Formatters.formatYuan(cents: tx.amountCents))"
    }

    private func contextText(tx: TransactionSnapshot, category: LedgerCategory, primaryTitle: String) -> String {
        var parts: [String] = []
        if primaryTitle != category.name {
            parts.append(category.name)
        }
        if !tx.paymentMethod.isEmpty {
            parts.append(tx.paymentMethod)
        }
        if !tx.fundingSource.isEmpty && tx.fundingSource != tx.paymentMethod {
            parts.append(tx.fundingSource)
        }
        return parts.joined(separator: " · ")
    }

    private func timelineContent(tx: TransactionSnapshot, category: LedgerCategory) -> some View {
        let primaryTitle = tx.displayTitle(categoryName: category.name)
        let color = amountColor(for: tx)
        let subtitle = contextText(tx: tx, category: category, primaryTitle: primaryTitle)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                HStack(spacing: 5) {
                    Text(primaryTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let badge = tx.type.shortBadge {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(color.opacity(0.13), in: Capsule())
                            .foregroundStyle(color)
                            .fixedSize()
                    }
                }

                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 6)
                    Text(signedAmountText(for: tx))
                        .font(.system(.callout, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                }
            }

            if !tx.transactionContent.isEmpty && tx.transactionContent != primaryTitle {
                Text(tx.transactionContent)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }

            HStack(spacing: 5) {
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
                if let first = tx.tags.first {
                    Circle()
                        .fill(preferences.tagColor(for: first))
                        .frame(width: 5, height: 5)
                    Text(first)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if tx.tags.count > 1 {
                        Text("+\(tx.tags.count - 1)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if tx.receiptLocalPath != nil {
                    Image(systemName: "paperclip")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            if typeSize.isAccessibilitySize {
                Text(signedAmountText(for: tx))
                    .font(.system(.callout, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .padding(.top, 2)
            }
        }
    }
}

// MARK: - 统计直达时间选择器（支持日 / 周 / 月 / 年）

private struct AnalyticsPeriodPickerSheet: View {
    @Binding var period: AnalyticsPeriod
    @Binding var offset: Int
    let monthOnly: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme

    @State private var draftPeriod: AnalyticsPeriod
    @State private var visibleYear: Int
    @State private var visibleMonth: Int

    private let now: Date
    private let recordedDayKeys: Set<String>
    private let recordedMonthKeys: Set<String>
    private let yearRecordCounts: [Int: Int]

    init(
        period: Binding<AnalyticsPeriod>,
        offset: Binding<Int>,
        monthOnly: Bool,
        transactions: [TransactionSnapshot]
    ) {
        self._period = period
        self._offset = offset
        self.monthOnly = monthOnly

        let now = Date()
        self.now = now
        let currentPeriod = monthOnly ? .month : period.wrappedValue
        self._draftPeriod = State(initialValue: currentPeriod)

        let anchor = AnalyticsSeries.anchorDate(period: currentPeriod, offset: offset.wrappedValue, now: now)
        let comps = Calendar.current.dateComponents([.year, .month], from: anchor)
        self._visibleYear = State(initialValue: comps.year ?? Calendar.current.component(.year, from: now))
        self._visibleMonth = State(initialValue: comps.month ?? Calendar.current.component(.month, from: now))

        var dayKeys = Set<String>()
        var monthKeys = Set<String>()
        var counts: [Int: Int] = [:]
        let cal = Calendar.current
        for tx in transactions {
            dayKeys.insert(Formatters.formatDateKey(date: tx.timestamp))
            monthKeys.insert(Formatters.formatMonthKey(date: tx.timestamp))
            let y = cal.component(.year, from: tx.timestamp)
            counts[y, default: 0] += 1
        }
        self.recordedDayKeys = dayKeys
        self.recordedMonthKeys = monthKeys
        self.yearRecordCounts = counts
    }

    private var calendar: Calendar {
        var cal = Calendar.current
        cal.firstWeekday = 2
        return cal
    }

    private var nowYear: Int { calendar.component(.year, from: now) }
    private var nowMonth: Int { calendar.component(.month, from: now) }
    private var todayStart: Date { calendar.startOfDay(for: now) }
    private var selectedInk: Color { colorScheme == .dark ? Color.black : Color.white }

    private var selectedAnchor: Date {
        let effectiveOffset = (draftPeriod == period) ? offset : 0
        return AnalyticsSeries.anchorDate(period: draftPeriod, offset: effectiveOffset, now: now, calendar: calendar)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !monthOnly {
                        Picker("统计周期", selection: $draftPeriod) {
                            ForEach(AnalyticsPeriod.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: draftPeriod) { _, next in
                            let anchor = AnalyticsSeries.anchorDate(
                                period: next,
                                offset: next == period ? offset : 0,
                                now: now,
                                calendar: calendar
                            )
                            let comps = calendar.dateComponents([.year, .month], from: anchor)
                            visibleYear = comps.year ?? nowYear
                            visibleMonth = comps.month ?? nowMonth
                        }
                    }

                    quickChipsRow

                    switch draftPeriod {
                    case .day:
                        calendarCard(weekSelection: false)
                    case .week:
                        calendarCard(weekSelection: true)
                    case .month:
                        monthGridCard
                    case .year:
                        yearGridCard
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("选择统计时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("回到本期") {
                        commit(targetPeriod: draftPeriod, targetOffset: 0)
                    }
                    .disabled(draftPeriod == period && offset == 0)
                }
            }
        }
    }

    private func commit(targetPeriod: AnalyticsPeriod, targetOffset: Int) {
        period = monthOnly ? .month : targetPeriod
        offset = min(0, targetOffset)
        dismiss()
    }

    private var quickOptions: [(title: String, offset: Int)] {
        switch draftPeriod {
        case .day: return [("今天", 0), ("昨天", -1), ("前天", -2)]
        case .week: return [("本周", 0), ("上周", -1), ("上上周", -2)]
        case .month: return [("本月", 0), ("上月", -1), ("去年同期", -12)]
        case .year: return [("今年", 0), ("去年", -1), ("前年", -2)]
        }
    }

    private var quickChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickOptions, id: \.title) { item in
                    let isSelected = draftPeriod == period && offset == item.offset
                    Button {
                        commit(targetPeriod: draftPeriod, targetOffset: item.offset)
                    } label: {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? accent : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? accent.opacity(0.14) : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .overlay {
                                if isSelected {
                                    Capsule().strokeBorder(accent.opacity(0.32), lineWidth: 1)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var canStepNextMonth: Bool {
        visibleYear < nowYear || (visibleYear == nowYear && visibleMonth < nowMonth)
    }

    private func stepVisibleMonth(_ delta: Int) {
        guard let cur = calendar.date(from: DateComponents(year: visibleYear, month: visibleMonth, day: 1)),
              let next = calendar.date(byAdding: .month, value: delta, to: cur) else { return }
        let comps = calendar.dateComponents([.year, .month], from: next)
        guard let y = comps.year, let m = comps.month else { return }
        if y > nowYear || (y == nowYear && m > nowMonth) { return }
        visibleYear = y
        visibleMonth = m
    }

    private func monthDates(year: Int, month: Int) -> (leadingBlanks: Int, dates: [Date]) {
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = calendar.range(of: .day, in: .month, for: first) else {
            return (0, [])
        }
        let weekday = calendar.component(.weekday, from: first)
        let blanks = (weekday + 5) % 7
        let dates = range.compactMap { day in
            calendar.date(from: DateComponents(year: year, month: month, day: day))
        }
        return (blanks, dates)
    }

    private func calendarCard(weekSelection: Bool) -> some View {
        let info = monthDates(year: visibleYear, month: visibleMonth)
        let selectedWeekStart = AnalyticsSeries.startOfWeek(for: selectedAnchor, calendar: calendar)
        let todayWeekStart = AnalyticsSeries.startOfWeek(for: todayStart, calendar: calendar)

        return VStack(spacing: 12) {
            HStack {
                Text(Formatters.formatMonthTitle(year: visibleYear, month: visibleMonth))
                    .font(.headline)
                if weekSelection {
                    Text("点任意日期选中整周")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    Button { stepVisibleMonth(-1) } label: {
                        Image(systemName: "chevron.backward")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("上个月")

                    Button { stepVisibleMonth(1) } label: {
                        Image(systemName: "chevron.forward")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .disabled(!canStepNextMonth)
                    .foregroundStyle(canStepNextMonth ? accent : Color.secondary.opacity(0.35))
                    .accessibilityLabel("下个月")
                }
                .foregroundStyle(accent)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: weekSelection ? 0 : 4), count: 7), spacing: 6) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { label in
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                ForEach(0..<info.leadingBlanks, id: \.self) { _ in
                    Color.clear.frame(height: 36)
                }

                ForEach(info.dates, id: \.self) { date in
                    let dayNum = calendar.component(.day, from: date)
                    let dayKey = Formatters.formatDateKey(date: date)
                    let hasRecords = recordedDayKeys.contains(dayKey)
                    let isToday = calendar.isDate(date, inSameDayAs: todayStart)
                    let dateWeekStart = AnalyticsSeries.startOfWeek(for: date, calendar: calendar)
                    let isFuture = weekSelection ? (dateWeekStart > todayWeekStart) : (date > todayStart)

                    let isSelectedDay = !weekSelection && calendar.isDate(date, inSameDayAs: selectedAnchor)
                    let isSelectedWeek = weekSelection && calendar.isDate(dateWeekStart, inSameDayAs: selectedWeekStart)
                    let weekday = (calendar.component(.weekday, from: date) + 5) % 7 // 0=Mon ... 6=Sun
                    let isWeekEdge = isSelectedWeek && (weekday == 0 || weekday == 6)

                    Button {
                        let nextOffset = AnalyticsSeries.offset(to: date, period: draftPeriod, now: now, calendar: calendar)
                        commit(targetPeriod: draftPeriod, targetOffset: nextOffset)
                    } label: {
                        VStack(spacing: 2) {
                            Text("\(dayNum)")
                                .font(.subheadline.weight((isSelectedDay || isWeekEdge || isToday) ? .bold : .medium))
                                .monospacedDigit()
                            Circle()
                                .fill(hasRecords && !isFuture ? ((isSelectedDay || isWeekEdge) ? selectedInk : accent) : Color.clear)
                                .frame(width: 4, height: 4)
                        }
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .foregroundStyle(
                            isFuture
                                ? Color.secondary.opacity(0.35)
                                : ((isSelectedDay || isWeekEdge) ? selectedInk : (isSelectedWeek ? accent : Color.primary))
                        )
                        .background {
                            if isSelectedDay {
                                Circle().fill(accent).frame(width: 36, height: 36)
                            } else if isSelectedWeek {
                                let corners = RectangleCornerRadii(
                                    topLeading: weekday == 0 ? 18 : 0,
                                    bottomLeading: weekday == 0 ? 18 : 0,
                                    bottomTrailing: weekday == 6 ? 18 : 0,
                                    topTrailing: weekday == 6 ? 18 : 0
                                )
                                UnevenRoundedRectangle(cornerRadii: corners)
                                    .fill(isWeekEdge ? accent : accent.opacity(0.15))
                                    .frame(height: 36)
                            } else if isToday {
                                Circle().strokeBorder(accent.opacity(0.6), lineWidth: 1.2).frame(width: 36, height: 36)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isFuture)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var monthGridCard: some View {
        let selectedYear = calendar.component(.year, from: selectedAnchor)
        let selectedMonth = calendar.component(.month, from: selectedAnchor)

        return VStack(spacing: 14) {
            HStack {
                Text("\(String(visibleYear))年")
                    .font(.headline)
                Spacer()
                HStack(spacing: 4) {
                    Button { visibleYear = max(1, visibleYear - 1) } label: {
                        Image(systemName: "chevron.backward")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("上一年")

                    Button { visibleYear = min(nowYear, visibleYear + 1) } label: {
                        Image(systemName: "chevron.forward")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .disabled(visibleYear >= nowYear)
                    .foregroundStyle(visibleYear < nowYear ? accent : Color.secondary.opacity(0.35))
                    .accessibilityLabel("下一年")
                }
                .foregroundStyle(accent)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(1...12, id: \.self) { m in
                    let isFuture = visibleYear > nowYear || (visibleYear == nowYear && m > nowMonth)
                    let isSelected = visibleYear == selectedYear && m == selectedMonth
                    let key = Formatters.formatMonthKey(year: visibleYear, month: m)
                    let hasRecords = recordedMonthKeys.contains(key)

                    Button {
                        if let date = calendar.date(from: DateComponents(year: visibleYear, month: m, day: 1)) {
                            let nextOffset = AnalyticsSeries.offset(to: date, period: .month, now: now, calendar: calendar)
                            commit(targetPeriod: .month, targetOffset: nextOffset)
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Text("\(m)月")
                                .font(.subheadline.weight(isSelected ? .bold : .medium))
                            Circle()
                                .fill(hasRecords && !isFuture ? (isSelected ? selectedInk : accent) : Color.clear)
                                .frame(width: 4, height: 4)
                        }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(isFuture ? Color.secondary.opacity(0.35) : (isSelected ? selectedInk : Color.primary))
                        .background(
                            isSelected ? accent : Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isFuture)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var availableYears: [Int] {
        var years = Set((max(1, nowYear - 3))...nowYear)
        for y in yearRecordCounts.keys where y <= nowYear {
            years.insert(y)
        }
        return years.sorted(by: >)
    }

    private var yearGridCard: some View {
        let selectedYear = calendar.component(.year, from: selectedAnchor)
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(availableYears, id: \.self) { y in
                let isSelected = y == selectedYear
                let count = yearRecordCounts[y] ?? 0
                Button {
                    if let date = calendar.date(from: DateComponents(year: y, month: 1, day: 1)) {
                        let nextOffset = AnalyticsSeries.offset(to: date, period: .year, now: now, calendar: calendar)
                        commit(targetPeriod: .year, targetOffset: nextOffset)
                    }
                } label: {
                    VStack(spacing: 4) {
                        Text("\(String(y))年")
                            .font(.headline.monospacedDigit())
                        Text(count > 0 ? "\(count) 笔记录" : "暂无记录")
                            .font(.caption)
                            .foregroundStyle(isSelected ? selectedInk.opacity(0.85) : Color.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .foregroundStyle(isSelected ? selectedInk : Color.primary)
                    .background(
                        isSelected ? accent : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
