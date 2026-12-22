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
    @AppStorage("analytics.showCumulative") private var cumulative = false
    @State private var headerScroll = HeaderScrollState()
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
        .sheet(item: $detail, onDismiss: {
            if let pending {
                self.pending = nil
                onSelectTransaction(pending)
            }
        }) { item in
            NavigationStack {
                List {
                    timelineRows(item.records, showDate: !item.timeline) { tx in
                        pending = tx
                        detail = nil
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
        return Menu {
            Section(title) {
                Button("上一\(period.label)", systemImage: "chevron.backward") { offset -= 1 }
                Button("下一\(period.label)", systemImage: "chevron.forward") { offset += 1 }
                    .disabled(offset >= 0)
                Button("回到当前周期", systemImage: "arrow.uturn.backward") { offset = 0 }
                    .disabled(offset == 0)
            }
            if !monthOnly {
                Picker("统计周期", selection: Binding(get: { period }, set: {
                    period = $0
                    offset = 0
                })) {
                    ForEach(AnalyticsPeriod.allCases) { item in Text(item.label).tag(item) }
                }
            }
            Picker("分析维度", selection: $type) {
                Text("净支出").tag(TransactionType.expense)
                Text("收入").tag(TransactionType.income)
            }
        } label: {
            PeriodHeading(title: title, shortTitle: short, summary: headerScroll.isCompact ? summary : nil)
        }
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { gesture in
            let delta = gesture.translation
            guard abs(delta.width) > abs(delta.height) * 2 else { return }
            offset = min(0, offset + (delta.width < 0 ? 1 : -1))
        })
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
                        AnalyticsCalendar(days: days, color: tint) { openDay($0, data) }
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
    private func dayTimelineSection(_ records: [TransactionSnapshot], select: @escaping (TransactionSnapshot) -> Void) -> some View {
        let total = records.reduce(Int64.zero) { $0 + ($1.type == .refund ? -$1.amountCents : $1.amountCents) }
        Section {
            timelineRows(records, showDate: false, select: select)
        } header: {
            if !records.isEmpty {
                HStack {
                    Text("\(records.count) 条记录")
                    Spacer()
                    Text(amount(total)).monospacedDigit()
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
