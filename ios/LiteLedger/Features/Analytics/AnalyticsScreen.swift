import Charts
import SwiftUI

struct AnalyticsScreen: View {
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let onSelectTransaction: (TransactionSnapshot) -> Void

    @State private var period: AnalyticsPeriod = .month
    @State private var txType: TransactionType = .expense
    @State private var offset: Int = 0

    private var snapshot: AnalyticsSnapshot {
        LedgerCalculator.computeAnalytics(
            transactions: ledgerStore.transactions,
            period: period,
            type: txType,
            periodOffset: offset,
            customCategories: preferences.customCategories
        )
    }

    private var accentSemanticColor: Color {
        txType == .expense ? financeColors.expense : financeColors.income
    }

    var body: some View {
        List {
            // 控制条：周期 + 收支切换 + 翻页
            Section {
                Picker("统计周期", selection: $period) {
                    ForEach(AnalyticsPeriod.allCases) { p in
                        Text(p.label).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: period) { _, _ in offset = 0 }

                HStack {
                    Picker("收支口径", selection: $txType) {
                        Text("净支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 160)

                    Spacer()

                    HStack(spacing: 12) {
                        Button { offset -= 1 } label: {
                            Image(systemName: "chevron.left.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        Text(snapshot.periodTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        Button { offset += 1 } label: {
                            Image(systemName: "chevron.right.circle.fill")
                                .foregroundStyle(offset >= 0 ? Color.secondary.opacity(0.3) : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(offset >= 0)
                    }
                }
            }

            // 概览指标卡片
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Formatters.formatYuan(cents: snapshot.totalDisplayCents, privacyBlur: preferences.privacyBlurEnabled))
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(accentSemanticColor)

                        Spacer()

                        if let deltaText = snapshot.comparisonLabel {
                            Text(deltaText)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        }
                    }

                    HStack(spacing: 16) {
                        metricItem(title: snapshot.averageLabel, value: Formatters.formatCompactYuan(cents: snapshot.averageCents, privacyBlur: preferences.privacyBlurEnabled))
                        metricItem(title: "笔数", value: "\(snapshot.transactionCount) 笔")
                        metricItem(title: "最高分类", value: snapshot.topCategoryName)
                        if let rate = snapshot.savingsRatePercent {
                            metricItem(title: "储蓄率", value: "\(rate)%")
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            // 趋势图（Swift Charts）
            Section(snapshot.isLineChartPreferred ? "年度月度趋势" : "趋势分布") {
                if snapshot.buckets.allSatisfy({ $0.amountCents == 0 }) {
                    ContentUnavailableView("该周期暂无趋势数据", systemImage: "chart.bar")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                } else {
                    Chart(snapshot.buckets) { bucket in
                        let yuan = Double(bucket.amountCents) / 100.0
                        if snapshot.isLineChartPreferred {
                            AreaMark(
                                x: .value("时段", bucket.label),
                                y: .value("金额", yuan)
                            )
                            .foregroundStyle(accentSemanticColor.opacity(0.16))
                            .interpolationMethod(.catmullRom)

                            LineMark(
                                x: .value("时段", bucket.label),
                                y: .value("金额", yuan)
                            )
                            .foregroundStyle(accentSemanticColor)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))
                            .interpolationMethod(.catmullRom)

                            PointMark(
                                x: .value("时段", bucket.label),
                                y: .value("金额", yuan)
                            )
                            .foregroundStyle(accentSemanticColor)
                        } else {
                            BarMark(
                                x: .value("时段", bucket.label),
                                y: .value("金额", yuan)
                            )
                            .foregroundStyle(accentSemanticColor.gradient)
                            .cornerRadius(6)
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading)
                    }
                    .frame(height: 190)
                    .padding(.vertical, 6)
                }
            }

            // 分类构成环形图 + 排行榜
            Section("分类构成") {
                let positiveBreakdown = snapshot.categoryBreakdown.filter { $0.netCents > 0 }
                if positiveBreakdown.isEmpty {
                    Text("该周期暂无分类记录")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Chart(positiveBreakdown) { item in
                        SectorMark(
                            angle: .value("金额", Double(item.netCents) / 100.0),
                            innerRadius: .ratio(0.62),
                            angularInset: 1.5
                        )
                        .cornerRadius(4)
                        .foregroundStyle(item.category.color)
                    }
                    .frame(height: 180)
                    .padding(.vertical, 8)

                    ForEach(snapshot.categoryBreakdown) { item in
                        HStack(spacing: 10) {
                            CategoryIconBadge(category: item.category, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.category.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(item.count) 笔")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if item.refundCents > 0 {
                                    Text("含退款 -\(Formatters.formatCompactYuan(cents: item.refundCents, privacyBlur: preferences.privacyBlurEnabled))")
                                        .font(.caption2)
                                        .foregroundStyle(financeColors.refund)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Formatters.formatYuan(cents: item.netCents, privacyBlur: preferences.privacyBlurEnabled))
                                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                    .monospacedDigit()
                                Text(String(format: "%.1f%%", item.sharePercent * 100))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }

            // 异常大额提醒
            if !snapshot.anomalousTransactions.isEmpty {
                Section("异常大额关注") {
                    ForEach(snapshot.anomalousTransactions) { tx in
                        let cat = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories)
                        Button { onSelectTransaction(tx) } label: {
                            TransactionRowView(tx: tx, category: cat, privacyBlur: preferences.privacyBlurEnabled)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 高频商户
            if !snapshot.topMerchants.isEmpty {
                Section("消费商户 Top 5") {
                    ForEach(snapshot.topMerchants) { m in
                        HStack {
                            CategoryIconBadge(category: CategoryCatalog.byId(m.primaryCategoryId, custom: preferences.customCategories), size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.merchantName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text("共 \(m.count) 笔")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Formatters.formatYuan(cents: m.totalCents, privacyBlur: preferences.privacyBlurEnabled))
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                }
            }

            // 大额 Top 3
            if !snapshot.topTransactions.isEmpty {
                Section(txType == .expense ? "单笔大额支出 Top 3" : "单笔大额收入 Top 3") {
                    ForEach(snapshot.topTransactions) { tx in
                        let cat = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories)
                        Button { onSelectTransaction(tx) } label: {
                            TransactionRowView(tx: tx, category: cat, privacyBlur: preferences.privacyBlurEnabled)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("统计")
        .navigationBarTitleDisplayMode(.large)
    }

    private func metricItem(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}
