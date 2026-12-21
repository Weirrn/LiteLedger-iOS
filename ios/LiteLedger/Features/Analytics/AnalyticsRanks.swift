import Charts
import SwiftUI

struct AnalyticsRanks: View {
    let data: AnalyticsSnapshot
    let type: TransactionType
    let annual: Bool
    let preferences: PreferencesStore
    let show: (String, [TransactionSnapshot]) -> Void
    let select: (TransactionSnapshot) -> Void

    private enum Mode: Hashable { case categories, merchants, payments, largest }
    @State private var mode = Mode.categories
    private var hidden: Bool { preferences.privacyBlurEnabled }

    var body: some View {
        Section {
            if !hidden {
                Picker("分析方式", selection: $mode) {
                    Text("分类").tag(Mode.categories)
                    Text("商家").tag(Mode.merchants)
                    Text("支付").tag(Mode.payments)
                    Text("大额").tag(Mode.largest)
                }
                .pickerStyle(.segmented)
                .padding(.vertical, 2)
            }

            switch hidden ? Mode.categories : mode {
            case .categories: categories
            case .merchants: merchants
            case .payments: payments
            case .largest: largest
            }
        } header: {
            Text(sectionTitle)
        }
    }

    private var sectionTitle: String {
        switch hidden ? Mode.categories : mode {
        case .categories: return "分类排行"
        case .merchants: return "商家排行"
        case .payments: return "按支付方式与资金来源汇总"
        case .largest: return "大额流水"
        }
    }

    @ViewBuilder private var categories: some View {
        let positive = data.categoryBreakdown.filter { $0.netCents > 0 }
        let items = hidden ? data.categoryBreakdown.sorted { $0.category.name < $1.category.name } : data.categoryBreakdown

        if items.isEmpty {
            Text("该周期暂无分类记录")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }

        if annual && !hidden && !positive.isEmpty {
            Chart(positive) { part in
                SectorMark(
                    angle: .value("金额", Double(part.netCents) / 100),
                    innerRadius: .ratio(0.72),
                    angularInset: 1.5
                )
                .cornerRadius(3)
                .foregroundStyle(part.category.color)
                .accessibilityLabel(part.category.name)
            }
            .frame(height: 166)
            .overlay {
                Text(type == .expense ? "支出构成" : "收入构成")
                    .font(.subheadline.weight(.medium))
            }
            .padding(.vertical, 4)
        }

        if !hidden && items.contains(where: { $0.netCents < 0 }) {
            Text("占比仅按净额为正的分类计算")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        ForEach(items) { part in
            Button {
                show(part.category.name, data.periodTransactions.filter { $0.categoryId == part.id })
            } label: {
                HStack(spacing: 12) {
                    CategoryIconBadge(category: part.category, size: 34)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(part.category.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            if !hidden && part.netCents > 0 {
                                Text(part.sharePercent, format: .percent.precision(.fractionLength(1)))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !hidden && !annual && part.netCents > 0 {
                            BudgetProgressBar(progress: part.sharePercent, tint: part.category.color, height: 5)
                        }
                        if !hidden && part.refundCents > 0 {
                            Text("含退款 \(Formatters.formatCompactYuan(cents: part.refundCents))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Formatters.formatYuan(cents: part.netCents, privacyBlur: hidden))
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        Text("\(part.count) 笔")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @State private var bySource = false

    private var payments: some View {
        let records = data.periodTransactions.filter { $0.type == type }
        let groups = Dictionary(grouping: records) { bySource ? $0.fundingSource : $0.paymentMethod }
        let totals = groups.mapValues { $0.reduce(Int64.zero) { $0 + $1.amountCents } }
        return Group {
            Picker("汇总维度", selection: $bySource) {
                Text("支付方式").tag(false)
                Text("资金来源").tag(true)
            }
            if type == .expense {
                Text("按支出金额排序，未扣除退款").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(totals.keys.sorted { totals[$0, default: 0] > totals[$1, default: 0] }, id: \.self) { key in
                let name = key.isEmpty ? "未填写" : key
                Button {
                    show(name, groups[key] ?? [])
                } label: {
                    LabeledContent(name) {
                        Text(Formatters.formatYuan(cents: totals[key, default: 0]))
                            .monospacedDigit().foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var merchants: some View {
        if data.topMerchants.isEmpty {
            Text("该周期暂无商户记录")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if type == .expense {
            Text("按支出金额排序，未扣除退款")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        ForEach(data.topMerchants) { merchant in
            Button {
                show(merchant.merchantName, data.periodTransactions.filter {
                    $0.type == type && $0.merchantName == merchant.merchantName
                })
            } label: {
                HStack(spacing: 10) {
                    CategoryIconBadge(
                        category: CategoryCatalog.byId(merchant.primaryCategoryId, custom: preferences.customCategories),
                        size: 32
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(merchant.merchantName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("\(merchant.count) 笔")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Formatters.formatYuan(cents: merchant.totalCents))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var largest: some View {
        if data.topTransactions.isEmpty {
            Text("该周期暂无记录")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }

        ForEach(data.topTransactions) { tx in
            Button { select(tx) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if data.anomalousTransactions.contains(where: { $0.uid == tx.uid }) {
                        Label("高于平时单笔支出", systemImage: "arrow.up.right")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    TransactionRowView(
                        tx: tx,
                        category: CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories),
                        privacyBlur: hidden,
                        tagColor: preferences.tagColor(for:),
                        showDate: true
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
