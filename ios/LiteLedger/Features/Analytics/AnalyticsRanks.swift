import Charts
import SwiftUI

struct AnalyticsRanks: View {
    let data: AnalyticsSnapshot
    let type: TransactionType
    let annual: Bool
    let preferences: PreferencesStore
    let show: (String, [TransactionSnapshot]) -> Void
    let select: (TransactionSnapshot) -> Void

    private enum Mode: Hashable { case categories, merchants, largest }
    @State private var mode = Mode.categories
    private var hidden: Bool { preferences.privacyBlurEnabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !hidden {
                Picker("分析方式", selection: $mode) {
                    Text("分类").tag(Mode.categories)
                    Text("商户").tag(Mode.merchants)
                    Text("大额").tag(Mode.largest)
                }.pickerStyle(.segmented)
            }
            switch hidden ? Mode.categories : mode {
            case .categories: categories
            case .merchants: merchants
            case .largest: largest
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var categories: some View {
        let positive = data.categoryBreakdown.filter { $0.netCents > 0 }
        let items = hidden ? data.categoryBreakdown.sorted { $0.category.name < $1.category.name } : data.categoryBreakdown
        if items.isEmpty {
            Text("该周期暂无分类记录").foregroundStyle(.secondary)
        }
        if annual && !hidden && !positive.isEmpty {
            Chart(positive) { part in
                SectorMark(angle: .value("金额", Double(part.netCents) / 100),
                           innerRadius: .ratio(0.72), angularInset: 1.5)
                    .cornerRadius(3).foregroundStyle(part.category.color)
                    .accessibilityLabel(part.category.name)
            }
            .frame(height: 166)
            .overlay { Text(type == .expense ? "支出构成" : "收入构成").font(.subheadline.weight(.medium)) }
        }
        if !hidden && items.contains(where: { $0.netCents < 0 }) {
            Text("占比仅按净额为正的分类计算").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(items) { part in
            Button {
                show(part.category.name, data.periodTransactions.filter { $0.categoryId == part.id })
            } label: {
                HStack(spacing: 12) {
                    CategoryIconBadge(category: part.category, size: 34)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(part.category.name).font(.subheadline.weight(.medium))
                            if !hidden && part.netCents > 0 {
                                Text(part.sharePercent, format: .percent.precision(.fractionLength(1)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !hidden && !annual && part.netCents > 0 {
                            ProgressView(value: part.sharePercent).tint(part.category.color)
                        }
                        if !hidden && part.refundCents > 0 {
                            Text("含退款 \(Formatters.formatCompactYuan(cents: part.refundCents))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(Formatters.formatYuan(cents: part.netCents, privacyBlur: hidden))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text("\(part.count) 笔").font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
        }
    }

    @ViewBuilder private var merchants: some View {
        if data.topMerchants.isEmpty {
            Text("该周期暂无商户记录").foregroundStyle(.secondary)
        } else if type == .expense {
            Text("按支出金额排序，未扣除退款").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(data.topMerchants) { merchant in
            Button {
                show(merchant.merchantName, data.periodTransactions.filter {
                    $0.type == type && $0.merchantNote.trimmingCharacters(in: .whitespacesAndNewlines) == merchant.merchantName
                })
            } label: {
                HStack {
                    CategoryIconBadge(category: CategoryCatalog.byId(merchant.primaryCategoryId, custom: preferences.customCategories), size: 32)
                    Text(merchant.merchantName)
                    Text("\(merchant.count) 笔").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(Formatters.formatYuan(cents: merchant.totalCents)).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
            }
        }
    }

    @ViewBuilder private var largest: some View {
        if data.topTransactions.isEmpty { Text("该周期暂无记录").foregroundStyle(.secondary) }
        ForEach(data.topTransactions) { tx in
            Button { select(tx) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    if data.anomalousTransactions.contains(where: { $0.uid == tx.uid }) {
                        Label("高于平时单笔支出", systemImage: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                    }
                    TransactionRowView(tx: tx, category: CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories),
                                       privacyBlur: hidden, tagColor: preferences.tagColor(for:), showDate: true)
                }
            }
        }
    }
}
