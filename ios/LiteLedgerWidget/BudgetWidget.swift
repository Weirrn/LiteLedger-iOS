import SwiftUI
import WidgetKit

struct BudgetWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetBudgetSnapshot
}

struct BudgetWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> BudgetWidgetEntry {
        BudgetWidgetEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (BudgetWidgetEntry) -> Void) {
        let snap = WidgetSnapshotStore.load() ?? .placeholder
        completion(BudgetWidgetEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BudgetWidgetEntry>) -> Void) {
        let snap = WidgetSnapshotStore.load() ?? .placeholder
        let entry = BudgetWidgetEntry(date: Date(), snapshot: snap)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct BudgetWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BudgetWidgetEntry

    private var snap: WidgetBudgetSnapshot { entry.snapshot }

    private var titleLabel: String {
        guard let remaining = snap.budgetRemainingCents, snap.totalBudgetLimitCents != nil else {
            return "\(snap.month)月未设置预算"
        }
        return remaining < 0 ? "\(snap.month)月预算已超支" : "\(snap.month)月剩余预算"
    }

    private var heroAmount: String {
        guard let remaining = snap.budgetRemainingCents, snap.totalBudgetLimitCents != nil else {
            return "去设置"
        }
        if remaining < 0 {
            return "-\(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: snap.privacyBlurEnabled))"
        }
        return Formatters.formatCompactYuan(cents: remaining, privacyBlur: snap.privacyBlurEnabled)
    }

    private var statusColor: Color {
        guard let remaining = snap.budgetRemainingCents, snap.totalBudgetLimitCents != nil else {
            return .secondary
        }
        if remaining < 0 || snap.budgetRatio >= 1.0 { return .red }
        if snap.budgetRatio >= 0.8 { return .orange }
        return Color(red: 0.0, green: 0.424, blue: 0.298)
    }

    var body: some View {
        Group {
            if family == .accessoryRectangular {
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleLabel)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                    Text(heroAmount)
                        .font(.system(.headline, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("今日 \(Formatters.formatCompactYuan(cents: snap.todayExpenseCents, privacyBlur: snap.privacyBlurEnabled))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(titleLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if family != .systemSmall {
                            Link(destination: URL(string: "liteledger://record")!) {
                                Label("记一笔", systemImage: "plus")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(statusColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(statusColor)
                            }
                        }
                    }

                    Text(heroAmount)
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(statusColor)
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)

                    if snap.totalBudgetLimitCents != nil {
                        ProgressView(value: min(max(snap.budgetRatio, 0), 1))
                            .tint(statusColor)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 10) {
                        Text("今日 \(Formatters.formatCompactYuan(cents: snap.todayExpenseCents, privacyBlur: snap.privacyBlurEnabled))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        if family != .systemSmall, let daily = snap.dailyAvailableCents {
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text("日均可用 \(Formatters.formatCompactYuan(cents: daily, privacyBlur: snap.privacyBlurEnabled))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .lineLimit(1)
                }
            }
        }
        .widgetURL(URL(string: "liteledger://budget"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

@main
struct LiteLedgerWidgetBundle: WidgetBundle {
    var body: some Widget {
        BudgetWidget()
    }
}

struct BudgetWidget: Widget {
    let kind = "LiteLedgerBudgetWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BudgetWidgetProvider()) { entry in
            BudgetWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("月度预算")
        .description("实时查看本月剩余预算、今日消费与日均可用额度。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}
