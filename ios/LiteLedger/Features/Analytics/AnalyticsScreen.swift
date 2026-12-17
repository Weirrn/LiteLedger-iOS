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

    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var colors
    @Environment(\.dynamicTypeSize) private var size
    @AppStorage("analytics.showCumulative") private var cumulative = false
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PeriodNavigator(title: data.periodTitle, atPresent: offset == 0, canAdvance: offset < 0,
                                step: { offset = min(0, offset + $0) }, reset: { offset = 0 })
                if !monthOnly {
                    Picker("统计周期", selection: Binding(get: { period }, set: {
                        period = $0
                        offset = 0
                    })) {
                        ForEach(AnalyticsPeriod.allCases) { item in Text(item.label).tag(item) }
                    }.pickerStyle(.segmented)
                }
                summary(data)
                if hidden {
                    Label("金额与图表已隐藏", systemImage: "eye.slash").foregroundStyle(.secondary)
                } else {
                    visual(data, now: now).id("\(period.rawValue)-\(offset)-\(type.rawValue)")
                }
                if period == .day {
                    timeline(data.periodTransactions, select: onSelectTransaction)
                } else {
                    Divider()
                    AnalyticsRanks(data: data, type: type, annual: period == .year, preferences: preferences,
                                   show: { detail = AnalyticsDetail(title: $0, records: $1) },
                                   select: onSelectTransaction)
                        .id(type)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .navigationTitle(monthOnly ? "月统计" : "统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { preferences.privacyBlurEnabled.toggle() } label: {
                    Label(hidden ? "显示金额" : "隐藏金额", systemImage: hidden ? "eye.slash" : "eye")
                }
            }
        }
        .navigationDestination(item: $monthDate) { date in
            AnalyticsScreen(ledgerStore: ledgerStore, preferences: preferences,
                            onSelectTransaction: onSelectTransaction, month: date, initialType: type)
        }
        .sheet(item: $detail, onDismiss: {
            if let pending {
                self.pending = nil
                onSelectTransaction(pending)
            }
        }) { item in
            NavigationStack {
                ScrollView {
                    timeline(item.records, showDate: !item.timeline) { tx in
                        pending = tx
                        detail = nil
                    }.padding()
                }
                .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { detail = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func amount(_ cents: Int64) -> String {
        Formatters.formatYuan(cents: cents, privacyBlur: hidden)
    }

    private func summary(_ data: AnalyticsSnapshot) -> some View {
        let balance = data.incomeCents - data.netExpenseCents
        let annual = period == .year
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                             : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return VStack(alignment: .leading, spacing: 10) {
            if annual {
                Text("年度结余").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button { type = type == .expense ? .income : .expense } label: {
                    HStack {
                        Text(metric).font(.subheadline.weight(.semibold))
                        Image(systemName: "arrow.left.arrow.right").font(.caption)
                    }.frame(minHeight: 36)
                }.accessibilityHint(type == .expense ? "切换到收入" : "切换到净支出")
            }
            if annual {
                Text(amount(balance)).ledgerAmount()
            } else {
                Button { type = type == .expense ? .income : .expense } label: {
                    Text(amount(data.totalDisplayCents)).ledgerAmount()
                }.buttonStyle(.plain)
                .accessibilityHint(type == .expense ? "切换到收入" : "切换到净支出")
            }
            if !hidden, !annual, !data.periodTransactions.isEmpty, let delta = data.comparisonLabel {
                Text(delta).font(.subheadline).foregroundStyle(.secondary)
            }
            if annual {
                layout {
                    metricButton("净支出", data.netExpenseCents, .expense)
                    metricButton("收入", data.incomeCents, .income)
                    item("储蓄率", hidden ? "****" : data.savingsRatePercent.map { "\($0)%" } ?? "—")
                }
            } else if period == .month {
                layout {
                    if type == .expense {
                        metricButton("收入", data.incomeCents, .income)
                    } else {
                        metricButton("净支出", data.netExpenseCents, .expense)
                    }
                    item("结余", amount(balance))
                    item("日均", amount(data.averageCents))
                }
            }
            if type == .expense && !hidden && data.refundCents > 0 {
                Text("支出 \(amount(data.grossExpenseCents))，已扣除退款 \(amount(data.refundCents))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func metricButton(_ label: String, _ cents: Int64, _ kind: TransactionType) -> some View {
        Button { type = kind } label: {
            item(label, amount(cents))
                .foregroundStyle(type == kind ? tint : Color.primary)
                .overlay(alignment: .bottomLeading) {
                    if type == kind { Capsule().fill(tint).frame(width: 24, height: 3) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(type == kind ? .isSelected : [])
    }

    private func item(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.65)
        }
        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func visual(_ data: AnalyticsSnapshot, now: Date) -> some View {
        switch period {
        case .day:
            let parts = data.categoryBreakdown.filter { $0.netCents > 0 }
            if !parts.isEmpty {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(parts) { part in
                            part.category.color.frame(width: geo.size.width * CGFloat(part.sharePercent))
                        }
                    }.clipShape(Capsule())
                }.frame(height: 9)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(parts) { part in
                            Button {
                                detail = AnalyticsDetail(title: part.category.name, records: data.periodTransactions.filter {
                                    $0.categoryId == part.id
                                })
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(part.category.color).frame(width: 8, height: 8)
                                    Text("\(part.category.name) \(Int((part.sharePercent * 100).rounded()))%")
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }.font(.caption)
            }
        case .week:
            if data.periodTransactions.isEmpty {
                ContentUnavailableView("该周暂无\(metric)记录", systemImage: "chart.bar")
            } else {
                AnalyticsPlot(period: .week, primary: data.buckets, average: data.averageCents, color: tint) {
                    openDay($0, data)
                }
            }
            if let peak = data.buckets.filter({ $0.startDate <= now && $0.amountCents > 0 })
                .max(by: { $0.amountCents < $1.amountCents }) {
                Button { openDay(peak.startDate, data) } label: {
                    LabeledContent("\(peak.label)\(metric)最高", value: amount(peak.amountCents))
                }.buttonStyle(.plain)
            }
        case .month:
            let days = AnalyticsSeries.month(data, now: now)
            HStack {
                Text(cumulative ? "累计\(metric)" : "\(metric)日历").font(.headline)
                Spacer()
                Picker("月视图", selection: $cumulative) {
                    Text("日历").tag(false)
                    Text("累计").tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 135)
            }
            let previous = snapshot(type, offset - 1, now)
            let prior = AnalyticsSeries.month(previous, now: now)
            if cumulative && data.periodTransactions.isEmpty && previous.periodTransactions.isEmpty {
                ContentUnavailableView("连续两个月暂无记录", systemImage: "chart.xyaxis.line")
            } else if cumulative {
                AnalyticsPlot(period: .month, primary: [], days: days, previous: prior,
                              color: tint) { openDay($0, data) }
            } else {
                AnalyticsCalendar(days: days, color: tint) { openDay($0, data) }
            }
            if !data.periodTransactions.isEmpty {
                let missing = AnalyticsSeries.missingExpenseDays(days, now: now)
                let cutoff = min(days.filter { !$0.isFuture }.count, prior.count)
                if let change = AnalyticsSeries.largestChange(current: data, previous: previous, through: cutoff) {
                    let direction = change.delta > 0 ? "多" : "少"
                    Label("前 \(cutoff) 天，\(change.name)\(metric)比上月同期\(direction) \(amount(abs(change.delta)))",
                          systemImage: "arrow.left.arrow.right")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if type == .expense && missing > 0 {
                    Label("自月内首笔支出起，已有 \(missing) 天未记支出（不含今天）", systemImage: "calendar")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .year:
            let other = snapshot(type == .expense ? .income : .expense, offset, now)
            let expense = type == .expense ? data : other
            let income = type == .income ? data : other
            if expense.periodTransactions.isEmpty && income.periodTransactions.isEmpty {
                ContentUnavailableView("该年暂无收支记录", systemImage: "chart.xyaxis.line")
            } else {
                Text("收支趋势").font(.headline)
                AnalyticsPlot(period: .year, primary: expense.buckets, secondary: income.buckets,
                              color: colors.expense) { monthDate = $0 }
                annualReview(expense, income, now)
            }
        }
    }

    @ViewBuilder
    private func annualReview(_ expense: AnalyticsSnapshot, _ income: AnalyticsSnapshot, _ now: Date) -> some View {
        let active = expense.buckets.indices.filter { i in
            let e = expense.buckets[i]
            let r = income.buckets[i]
            return e.startDate <= now && (e.count > 0 || e.amountCents != 0 || r.count > 0)
        }
        if !active.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("年度回顾").font(.headline)
                if let high = active.max(by: { expense.buckets[$0].amountCents < expense.buckets[$1].amountCents }),
                   expense.buckets[high].amountCents > 0 {
                    reviewLink("净支出最高", expense.buckets[high], expense.buckets[high].amountCents)
                }
                let balances = income.buckets.indices.map { income.buckets[$0].amountCents - expense.buckets[$0].amountCents }
                if let best = active.max(by: { balances[$0] < balances[$1] }) {
                    reviewLink("有记录月份中结余最高", expense.buckets[best], balances[best])
                }
                LabeledContent("月均净支出", value: amount(expense.averageCents))
                if let tx = expense.topTransactions.first {
                    Button { onSelectTransaction(tx) } label: {
                        LabeledContent("最大单笔支出", value: amount(tx.amountCents))
                    }.buttonStyle(.plain)
                }
            }.font(.subheadline)
        }
    }

    private func reviewLink(_ label: String, _ bucket: TrendBucket, _ cents: Int64) -> some View {
        Button { monthDate = bucket.startDate } label: {
            LabeledContent(label, value: "\(bucket.label) · \(amount(cents))")
        }.buttonStyle(.plain)
    }

    private func openDay(_ date: Date, _ data: AnalyticsSnapshot) {
        guard date <= Date() else { return }
        let records = data.periodTransactions.filter { Calendar.current.isDate($0.timestamp, inSameDayAs: date) }
        detail = AnalyticsDetail(title: Formatters.formatDayHeader(date: date) + " · " + metric,
                                 records: records, timeline: true)
    }

    private func timeline(_ records: [TransactionSnapshot], showDate: Bool = false,
                          select: @escaping (TransactionSnapshot) -> Void) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if records.isEmpty {
                ContentUnavailableView("暂无\(metric)记录", systemImage: "tray")
            } else {
                let total = records.reduce(Int64.zero) { $0 + ($1.type == .refund ? -$1.amountCents : $1.amountCents) }
                LabeledContent("\(records.count) 条记录", value: amount(total)).font(.subheadline).padding(.bottom, 10)
                ForEach(records) { tx in
                    Button { select(tx) } label: {
                        HStack(spacing: 12) {
                            if !showDate {
                                Rectangle().fill(.quaternary).frame(width: 2)
                                    .overlay { Circle().fill(tint).frame(width: 8, height: 8) }
                            }
                            TransactionRowView(tx: tx, category: CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories),
                                               privacyBlur: hidden, tagColor: preferences.tagColor(for:), showDate: showDate)
                                .padding(.vertical, 9)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}
