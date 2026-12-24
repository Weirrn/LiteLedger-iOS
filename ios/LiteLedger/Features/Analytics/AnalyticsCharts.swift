import Charts
import SwiftUI

struct AnalyticsCalendar: View {
    let days: [AnalyticsDay]
    let color: Color
    var emptyLabel: String = "无记录"
    let open: (Date) -> Void
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.financeColors) private var colors

    private var showInlineAmount: Bool {
        !size.isAccessibilitySize && size < .xxLarge
    }

    private var zeroFillColor: Color {
        Color(.tertiarySystemFill).opacity(colorScheme == .dark ? 0.55 : 0.48)
    }

    private func fillOpacity(for level: Int) -> Double {
        let palette: [Double] = colorScheme == .dark
            ? [0, 0.13, 0.24, 0.37, 0.52, 0.88]
            : [0, 0.11, 0.23, 0.40, 0.60, 0.92]
        return palette[min(max(level, 0), 5)]
    }

    private func cellBackground(for day: AnalyticsDay, level: Int, today: Bool) -> Color {
        if day.isFuture { return .clear }
        if level > 0 {
            let tint = day.cents < 0 ? colors.refund : color
            return tint.opacity(fillOpacity(for: level))
        }
        if today {
            return color.opacity(colorScheme == .dark ? 0.11 : 0.06)
        }
        return zeroFillColor
    }

    private func dayNumberColor(for day: AnalyticsDay, level: Int, today: Bool) -> Color {
        if day.isFuture { return Color.secondary.opacity(0.38) }
        if level == 5 {
            return colorScheme == .dark ? Color.black.opacity(0.90) : .white
        }
        if today && level <= 1 {
            return color
        }
        if !day.hasRecords {
            return Color.primary.opacity(0.62)
        }
        return .primary
    }

    private func amountTextColor(for day: AnalyticsDay, level: Int) -> Color {
        if level == 5 {
            return colorScheme == .dark ? Color.black.opacity(0.76) : Color.white.opacity(0.92)
        }
        if day.cents == 0 {
            return .secondary
        }
        return Color.primary.opacity(0.80)
    }

    private func accessibilityText(for day: AnalyticsDay, today: Bool) -> String {
        let prefix = today ? "\(day.id)日，今天" : "\(day.id)日"
        if day.isFuture { return "\(day.id)日，未来" }
        if !day.hasRecords { return "\(prefix)，\(emptyLabel)" }
        if day.cents == 0 { return "\(prefix)，净额 ¥0，有收支抵消记录" }
        return "\(prefix)，\(Formatters.formatCompactYuan(cents: day.cents))"
    }

    var body: some View {
        let scale = AnalyticsHeatmapScale(days: days)
        let weekday = Calendar.current.component(.weekday, from: days.first?.date ?? Date())
        let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
        let hasRefundDay = days.contains { !$0.isFuture && $0.cents < 0 }
        let hasEmptyDay = days.contains { !$0.isFuture && !$0.hasRecords }

        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { index, label in
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(index >= 5 ? color.opacity(0.82) : Color.secondary)
                        .padding(.bottom, 2)
                }
                ForEach(0..<((weekday + 5) % 7), id: \.self) { _ in Color.clear.frame(height: 1) }
                ForEach(days) { day in
                    let level = scale.level(for: day)
                    let today = Calendar.current.isDateInToday(day.date)
                    let amountLabel = Formatters.formatCalendarAmount(cents: day.cents)
                    Button { open(day.date) } label: {
                        VStack(spacing: 2) {
                            Text("\(day.id)")
                                .font(.subheadline.weight(today || level == 5 ? .semibold : .regular))
                                .foregroundStyle(dayNumberColor(for: day, level: level, today: today))
                            if showInlineAmount && !day.isFuture {
                                if day.hasRecords {
                                    Text(amountLabel)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(amountTextColor(for: day, level: level))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                        .padding(.horizontal, 2)
                                } else if today {
                                    Text("今")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(color)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: showInlineAmount ? 44 : 40)
                        .background(
                            cellBackground(for: day, level: level, today: today),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay {
                            if today {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        level == 5
                                            ? (colorScheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.65))
                                            : color.opacity(0.85),
                                        lineWidth: 1.5
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(day.isFuture)
                    .accessibilityLabel(accessibilityText(for: day, today: today))
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text("少")
                    ForEach(1...5, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(color.opacity(fillOpacity(for: level)))
                            .frame(width: 12, height: 9)
                    }
                    Text("多")
                }
                Spacer(minLength: 4)
                if hasEmptyDay {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(zeroFillColor)
                            .frame(width: 10, height: 9)
                        Text(emptyLabel)
                    }
                }
                if hasRefundDay {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(colors.refund.opacity(fillOpacity(for: 4)))
                            .frame(width: 10, height: 9)
                        Text("净退款")
                    }
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

struct AnalyticsPlot: View {
    let period: AnalyticsPeriod
    let primary: [TrendBucket]
    var secondary: [TrendBucket] = []
    var days: [AnalyticsDay] = []
    var previous: [AnalyticsDay] = []
    var average: Int64 = 0
    let color: Color
    let open: (Date) -> Void

    @Environment(\.financeColors) private var colors
    @State private var selection: Double?

    private var count: Int { period == .month ? days.count : primary.count }
    private var selected: Int? {
        guard let selection else { return nil }
        let index = Int(selection.rounded()) - 1
        return (0..<count).contains(index) && date(index) <= Date() ? index : nil
    }

    private func date(_ index: Int) -> Date {
        period == .month ? days[index].date : primary[index].startDate
    }

    private var axis: [Int] {
        switch period {
        case .week: return Array(1...7)
        case .year: return [1, 3, 5, 7, 9, 11, 12]
        default: return [1, 5, 10, 15, 20, 25, count]
        }
    }

    private var firstLabel: String { period == .year ? "净支出" : "本期" }
    private var secondLabel: String { period == .year ? "收入" : "上月" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if period == .week {
                Text("日均 \(Formatters.formatYuan(cents: average)) · 虚线").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 16) {
                    Label(firstLabel, systemImage: "minus").foregroundStyle(color)
                    Label(secondLabel, systemImage: "minus").foregroundStyle(period == .year ? colors.income : Color.secondary)
                }.font(.caption.weight(.medium))
            }
            plot
                .chartLegend(.hidden)
                .chartXScale(domain: 0.5...(Double(max(count, 1)) + 0.5))
                .chartXAxis {
                    AxisMarks(values: axis.map { Double($0) }) { value in
                        AxisValueLabel {
                            if let x = value.as(Double.self) {
                                let index = Int(x) - 1
                                let future = (0..<count).contains(index) && date(index) > Date()
                                Text(axisLabel(Int(x))).foregroundStyle(Color.secondary.opacity(future ? 0.4 : 1))
                            }
                        }
                    }
                }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        if let frame = proxy.plotFrame {
                            let rect = geo[frame]
                            Rectangle().fill(.clear).contentShape(Rectangle())
                                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                                    guard rect.contains(tap.location),
                                          let x: Double = proxy.value(atX: tap.location.x - rect.minX) else { return }
                                    let i = Int(x.rounded()) - 1
                                    if (0..<count).contains(i), date(i) <= Date() { open(date(i)) }
                                })
                                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { drag in
                                    guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                                    selection = proxy.value(atX: drag.location.x - rect.minX, as: Double.self)
                                })
                        }
                    }
                }
                .frame(height: 178)
                .accessibilityActions {
                    ForEach(0..<count, id: \.self) { i in
                        if date(i) <= Date() {
                            Button(readout(i)) { open(date(i)) }
                        }
                    }
                }
            if let index = selected {
                Button { open(date(index)) } label: {
                    HStack {
                        Text(readout(index)).monospacedDigit()
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.frame(minHeight: 44)
                }.font(.subheadline)
            } else {
                Text("滑动查看金额，轻点\(period == .year ? "月份" : "日期")查账")
                    .font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
            }
        }
    }

    private func axisLabel(_ x: Int) -> String {
        if period == .week, primary.indices.contains(x - 1) { return primary[x - 1].label }
        return "\(x)" + (period == .year ? "月" : "日")
    }

    private func readout(_ i: Int) -> String {
        if period == .month {
            let current = Formatters.formatCompactYuan(cents: days[i].cumulative)
            let prior = previous.indices.contains(i) ? " · 上月 " + Formatters.formatCompactYuan(cents: previous[i].cumulative) : ""
            return "\(i + 1)日累计 \(current)" + prior
        }
        let amount = Formatters.formatCompactYuan(cents: primary[i].amountCents)
        if period == .year {
            return "\(i + 1)月 支 \(amount) · 收 " + Formatters.formatCompactYuan(cents: secondary[i].amountCents)
        }
        return primary[i].label + " " + amount
    }

    private var plot: some View {
        Chart {
            if period == .week {
                ForEach(primary.indices, id: \.self) { i in
                    if primary[i].startDate <= Date() {
                        BarMark(x: .value("日期", Double(i + 1)), y: .value("元", Double(primary[i].amountCents) / 100))
                            .foregroundStyle(color.opacity(selected == nil || selected == i ? 0.9 : 0.26))
                            .cornerRadius(5)
                    }
                }
                RuleMark(y: .value("日均", Double(average) / 100))
                    .foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            } else if period == .year {
                ForEach(primary.indices, id: \.self) { i in
                    if primary[i].startDate <= Date() {
                        point(i + 1, primary[i].amountCents, firstLabel, color)
                        point(i + 1, secondary[i].amountCents, secondLabel, colors.income)
                    }
                }
            } else {
                ForEach(previous.prefix(count)) { day in
                    point(day.id, day.cumulative, secondLabel, .secondary)
                }
                ForEach(days) { day in
                    if !day.isFuture { point(day.id, day.cumulative, firstLabel, color) }
                }
            }
            if let selected {
                RuleMark(x: .value("选中", Double(selected + 1))).foregroundStyle(Color.secondary.opacity(0.45))
            }
        }
    }

    @ChartContentBuilder
    private func point(_ x: Int, _ cents: Int64, _ name: String, _ tint: Color) -> some ChartContent {
        LineMark(x: .value("日期", Double(x)), y: .value("元", Double(cents) / 100),
                 series: .value("系列", name))
            .foregroundStyle(tint)
            .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: name == secondLabel ? [5, 3] : []))
        if period == .year || selected == x - 1 || x == 1 {
            PointMark(x: .value("日期", Double(x)), y: .value("元", Double(cents) / 100))
                .foregroundStyle(tint).symbolSize(19)
        }
    }
}
