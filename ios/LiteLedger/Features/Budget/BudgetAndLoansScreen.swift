import SwiftUI

enum BudgetSubTab: Int, CaseIterable, Identifiable {
    case budget = 0
    case loans = 1

    var id: Int { rawValue }
    var title: String { self == .budget ? "月度预算" : "借还往来" }
}

struct BudgetAndLoansScreen: View {
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    @Binding var subTab: BudgetSubTab
    @Binding var selectedYear: Int
    @Binding var selectedMonth: Int
    let onOpenNewLoan: () -> Void
    let onOpenQuickRecord: () -> Void

    @State private var editingBudgetItem: CategoryBudgetProgress?
    @State private var repayingLoan: LoanSnapshot?
    @State private var showCopyCategoryBudgetsDialog = false

    private var monthKey: String {
        Formatters.formatMonthKey(year: selectedYear, month: selectedMonth)
    }

    private var isViewingCurrentMonth: Bool {
        let comps = Calendar.current.dateComponents([.year, .month], from: Date())
        return comps.year == selectedYear && comps.month == selectedMonth
    }

    private var monthSummary: MonthSummaryMetrics {
        LedgerCalculator.computeMonthSummary(
            transactions: ledgerStore.transactions,
            budgets: ledgerStore.budgets,
            year: selectedYear,
            month: selectedMonth
        )
    }

    private var prevMonthBudgets: [BudgetSnapshot] {
        ledgerStore.previousMonthBudgets(targetYear: selectedYear, targetMonth: selectedMonth)
    }

    private var prevMonthCategoryBudgets: [BudgetSnapshot] {
        prevMonthBudgets.filter { $0.categoryId != nil }
    }

    private var progressItems: [CategoryBudgetProgress] {
        LedgerCalculator.computeBudgetProgressForMonth(
            transactions: ledgerStore.transactions,
            budgets: ledgerStore.budgets,
            year: selectedYear,
            month: selectedMonth,
            customCategories: preferences.customCategories
        )
    }

    private var insights: OfflineBudgetInsights {
        LedgerCalculator.computeOfflineBudgetInsights(
            transactions: ledgerStore.transactions,
            budgets: ledgerStore.budgets,
            year: selectedYear,
            month: selectedMonth,
            customCategories: preferences.customCategories
        )
    }

    private var loanSummary: LoanSummaryMetrics {
        LedgerCalculator.computeLoanSummary(loans: ledgerStore.loans)
    }

    var body: some View {
        List {
            Section {
                Picker("视图模式", selection: $subTab) {
                    ForEach(BudgetSubTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            if subTab == .budget {
                budgetSections
            } else {
                loanSections
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(subTab == .budget ? "预算" : "借还")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if subTab == .budget {
                    Button(action: onOpenQuickRecord) {
                        Label("记一笔", systemImage: "plus")
                    }
                } else {
                    Button(action: onOpenNewLoan) {
                        Label("记借还", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(item: $editingBudgetItem) { item in
            let isTotal = item.categoryId == nil
            let prevLimit = ledgerStore.previousMonthBudgetLimit(
                targetYear: selectedYear,
                targetMonth: selectedMonth,
                categoryId: item.categoryId
            )
            let prevSpent = ledgerStore.previousMonthNetSpent(
                targetYear: selectedYear,
                targetMonth: selectedMonth,
                categoryId: item.categoryId
            )
            BudgetEditSheet(
                title: item.title,
                isTotal: isTotal,
                currentSpentCents: item.netSpentCents,
                currentLimitCents: item.limitCents,
                previousMonthLimitCents: prevLimit,
                previousMonthSpentCents: prevSpent,
                previousMonthAllCount: isTotal ? prevMonthBudgets.count : 0,
                onSave: { newCents in
                    ledgerStore.upsertBudget(monthKey: monthKey, categoryId: item.categoryId, monthlyLimitCents: newCents)
                    ledgerStore.showToast(newCents > 0 ? "已更新「\(item.title)」预算" : "已清除「\(item.title)」预算")
                },
                onCopyAllPreviousMonth: isTotal ? {
                    let count = ledgerStore.copyBudgetsFromPreviousMonth(targetYear: selectedYear, targetMonth: selectedMonth)
                    ledgerStore.showToast(count > 0 ? "已沿用上月 \(count) 项预算配置" : "上月未设置预算")
                } : nil
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog("沿用上月分类预算", isPresented: $showCopyCategoryBudgetsDialog, titleVisibility: .visible) {
            let currentConfiguredIds = Set(progressItems.dropFirst().filter(\.isConfigured).compactMap(\.categoryId))
            let missingCount = prevMonthCategoryBudgets.filter { item in
                guard let cid = item.categoryId else { return false }
                return !currentConfiguredIds.contains(cid)
            }.count

            if missingCount > 0 {
                Button("仅补全未设分类（\(missingCount) 项）") {
                    let count = ledgerStore.copyCategoryBudgetsFromPreviousMonth(
                        targetYear: selectedYear,
                        targetMonth: selectedMonth,
                        overwriteExisting: false
                    )
                    ledgerStore.showToast(count > 0 ? "已补全 \(count) 项分类预算" : "暂无可补全的分类预算")
                }
            }

            Button("全部替换为上月配置（\(prevMonthCategoryBudgets.count) 项）", role: .destructive) {
                let count = ledgerStore.copyCategoryBudgetsFromPreviousMonth(
                    targetYear: selectedYear,
                    targetMonth: selectedMonth,
                    overwriteExisting: true
                )
                ledgerStore.showToast(count > 0 ? "已沿用上月 \(count) 项分类预算" : "本月分类预算已与上月一致")
            }

            Button("取消", role: .cancel) {}
        } message: {
            Text("你可以仅补全尚未设置的分类，或全部替换为上月的分类预算。")
        }
        .sheet(item: $repayingLoan) { loan in
            LoanRepaymentSheet(
                loan: loan,
                paymentMethods: preferences.paymentMethods,
                onSubmit: { amountCents, payMethod, note, date in
                    try ledgerStore.recordLoanRepayment(
                        loanUid: loan.uid,
                        repayCents: amountCents,
                        timestamp: date,
                        paymentMethod: payMethod,
                        note: note
                    )
                    ledgerStore.showToast(loan.direction == .lend ? "已记录收回借款" : "已记录归还借款")
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - 预算区域

    @ViewBuilder
    private var budgetSections: some View {
        let insights = self.insights
        let summary = self.monthSummary
        let progressItems = self.progressItems
        let totalItem = progressItems.first
        let categoryItems = Array(progressItems.dropFirst())
        let configuredCategories = categoryItems
            .filter(\.isConfigured)
            .sorted { lhs, rhs in
                if lhs.ratio != rhs.ratio { return lhs.ratio > rhs.ratio }
                return lhs.netSpentCents > rhs.netSpentCents
            }
        let unconfiguredCategories = categoryItems
            .filter { !$0.isConfigured }
            .sorted { lhs, rhs in
                if (lhs.netSpentCents > 0) != (rhs.netSpentCents > 0) {
                    return lhs.netSpentCents > 0
                }
                if lhs.netSpentCents != rhs.netSpentCents {
                    return lhs.netSpentCents > rhs.netSpentCents
                }
                return false
            }

        let prevCatBudgets = prevMonthCategoryBudgets
        let prevCatLimitMap: [String: Int64] = Dictionary(
            uniqueKeysWithValues: prevCatBudgets.compactMap { item in
                guard let cid = item.categoryId else { return nil }
                return (cid, item.monthlyLimitCents)
            }
        )
        let currentCatLimitMap: [String: Int64] = Dictionary(
            uniqueKeysWithValues: categoryItems.compactMap { item in
                guard let cid = item.categoryId, item.isConfigured else { return nil }
                return (cid, item.limitCents)
            }
        )
        let hasCategoryDiffWithPrev = prevCatBudgets.contains { item in
            guard let cid = item.categoryId else { return false }
            return currentCatLimitMap[cid] != item.monthlyLimitCents
        }

        // 1. 合二为一的「月度总预算主卡」
        if let totalItem {
            Section {
                totalBudgetHeroCard(
                    totalItem: totalItem,
                    summary: summary,
                    insights: insights,
                    hasPreviousMonthBudgets: !prevMonthBudgets.isEmpty
                )
            }
            .listRowBackground(SummaryBackground())
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 14, trailing: 16))
        }

        // 2. 已设分类预算（按使用率优先展示，Header 右侧按需提供「沿用上月」）
        Section {
            if configuredCategories.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("暂未设置分类预算，轻点下方分类可单独设定限额")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if !prevCatBudgets.isEmpty {
                        Button {
                            let count = ledgerStore.copyCategoryBudgetsFromPreviousMonth(
                                targetYear: selectedYear,
                                targetMonth: selectedMonth,
                                overwriteExisting: false
                            )
                            ledgerStore.showToast(count > 0 ? "已沿用上月 \(count) 项分类预算" : "上月未设置分类预算")
                        } label: {
                            Label("一键沿用上月 \(prevCatBudgets.count) 项分类预算", systemImage: "doc.on.doc")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 6)
            } else {
                ForEach(configuredCategories) { item in
                    configuredCategoryRow(item: item)
                }
            }
        } header: {
            HStack {
                Text(configuredCategories.isEmpty ? "分类预算" : "分类预算 · \(configuredCategories.count) 项")
                Spacer()
                if !prevCatBudgets.isEmpty && hasCategoryDiffWithPrev && !configuredCategories.isEmpty {
                    Button {
                        showCopyCategoryBudgetsDialog = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                                .font(.caption2)
                            Text("沿用上月")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .textCase(nil)
                }
            }
        }

        // 3. 未设预算分类（全部平铺展示，有消费优先，去掉冗余“未设置”上下堆叠）
        if !unconfiguredCategories.isEmpty {
            Section {
                ForEach(unconfiguredCategories) { item in
                    unconfiguredCategoryRow(
                        item: item,
                        prevMonthLimit: item.categoryId.flatMap { prevCatLimitMap[$0] }
                    )
                }
            } header: {
                Text("未设预算 · \(unconfiguredCategories.count)")
            }
        }
    }

    private func totalBudgetHeroCard(
        totalItem: CategoryBudgetProgress,
        summary: MonthSummaryMetrics,
        insights: OfflineBudgetInsights,
        hasPreviousMonthBudgets: Bool
    ) -> some View {
        let barColor: Color = totalItem.isExceeded
            ? financeColors.budgetExceeded
            : (totalItem.isWarning ? financeColors.budgetWarning : financeColors.budgetHealthy)
        let statusColor: Color = insights.isProjectedOverspend
            ? financeColors.budgetExceeded
            : (insights.isPaceWarning ? financeColors.budgetWarning : financeColors.budgetHealthy)
        let isCurrentMonth = isViewingCurrentMonth

        return VStack(alignment: .leading, spacing: 14) {
            MonthNavigator(year: $selectedYear, month: $selectedMonth)
                .padding(.top, -4)

            if totalItem.isConfigured {
                let remaining = totalItem.limitCents - totalItem.netSpentCents

                Button {
                    editingBudgetItem = totalItem
                } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        // 状态胶囊 + 轻巧编辑提示
                        HStack(spacing: 8) {
                            HStack(spacing: 5) {
                                Image(systemName: insights.isPaceWarning ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                    .font(.caption)
                                Text(insights.paceStatusTitle)
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(statusColor.opacity(0.13), in: Capsule())
                            .foregroundStyle(statusColor)

                            Spacer(minLength: 4)

                            HStack(spacing: 3) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.caption2.weight(.semibold))
                                Text("调整")
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.11), in: Capsule())
                            .foregroundStyle(.tint)
                        }

                        // 核心数字：剩余预算 / 已超支 + 已用百分比
                        HStack(alignment: .lastTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(remaining >= 0 ? "本月剩余预算" : "本月已超支")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                HeroAmountText(
                                    cents: abs(remaining),
                                    privacyBlur: preferences.privacyBlurEnabled,
                                    wholeFont: .system(size: 34, weight: .bold, design: .rounded),
                                    symbolFont: .system(size: 21, weight: .semibold, design: .rounded),
                                    fractionFont: .system(size: 19, weight: .semibold, design: .rounded),
                                    color: barColor
                                )
                            }

                            Spacer(minLength: 8)

                            if !preferences.privacyBlurEnabled {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("已用")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text("\(Int(totalItem.ratio * 100))%")
                                        .font(.system(.title3, design: .rounded).weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(barColor)
                                }
                            }
                        }

                        // 带时间刻度的圆润进度条
                        BudgetProgressBar(
                            progress: totalItem.ratio,
                            tint: barColor,
                            timeMarker: isCurrentMonth ? summary.timeProgressRatio : nil,
                            height: 8
                        )
                        .accessibilityLabel("月度总预算使用率")
                        .accessibilityValue("\(Int(totalItem.ratio * 100))%")

                        // 三列核心数字格：月度限额 / 当前已花 / 月末预计
                        HStack(spacing: 0) {
                            budgetMetricCell(
                                title: "月度限额",
                                cents: totalItem.limitCents,
                                color: .primary
                            )
                            Divider().frame(height: 28)
                            budgetMetricCell(
                                title: "当前已花",
                                cents: totalItem.netSpentCents,
                                color: .primary
                            )
                            Divider().frame(height: 28)
                            budgetMetricCell(
                                title: "月末预计",
                                cents: insights.projectedMonthEndCents,
                                color: insights.isProjectedOverspend ? financeColors.budgetExceeded : .primary
                            )
                        }
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
                                }
                        )

                        // 底部精简辅助洞察行
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preferences.privacyBlurEnabled ? "已隐藏预算金额" : insights.paceSummaryText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            if let mom = insights.samePeriodLastMonthDeltaPercent,
                               let momText = LedgerCalculator.formatDeltaLabel(delta: mom, isSamePeriod: true) {
                                HStack(spacing: 6) {
                                    if let daily = summary.dailyAvailableCents {
                                        Text("日均可用 \(Formatters.formatCompactYuan(cents: daily, privacyBlur: preferences.privacyBlurEnabled))")
                                            .monospacedDigit()
                                        Text("·")
                                    }
                                    Text(momText)
                                }
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.tertiary)
                            } else if let daily = summary.dailyAvailableCents {
                                Text("日均可用 \(Formatters.formatCompactYuan(cents: daily, privacyBlur: preferences.privacyBlurEnabled))")
                                    .font(.caption2.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                // 未设置月度总预算时的精致空态引导（仅此时才在主页按需提供「沿用上月」）
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 0) {
                        budgetMetricCell(
                            title: "当前已花",
                            cents: totalItem.netSpentCents,
                            color: .primary
                        )
                        Divider().frame(height: 28)
                        budgetMetricCell(
                            title: "月末预计",
                            cents: insights.projectedMonthEndCents,
                            color: .primary
                        )
                    }
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
                            }
                    )

                    Text("设定本月总预算，自动跟踪日均可用额度与月末超支风险。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Button {
                            editingBudgetItem = totalItem
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3")
                                Text("设置总预算")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                        }
                        .ledgerAction()

                        if hasPreviousMonthBudgets {
                            Button {
                                let count = ledgerStore.copyBudgetsFromPreviousMonth(targetYear: selectedYear, targetMonth: selectedMonth)
                                ledgerStore.showToast(count > 0 ? "已沿用上月 \(count) 项预算配置" : "上月未设置预算")
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.doc")
                                    Text("沿用上月")
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                            }
                            .ledgerAction(prominent: false)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .groupedLedgerActions()
                }
            }
        }
    }

    private func budgetMetricCell(title: String, cents: Int64, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    private func configuredCategoryRow(item: CategoryBudgetProgress) -> some View {
        let barColor: Color = item.isExceeded
            ? financeColors.budgetExceeded
            : (item.isWarning ? financeColors.budgetWarning : financeColors.budgetHealthy)
        let remaining = item.limitCents - item.netSpentCents

        return Button {
            editingBudgetItem = item
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    if let catId = item.categoryId {
                        CategoryIconBadge(
                            category: CategoryCatalog.byId(catId, custom: preferences.customCategories),
                            size: 36
                        )
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if item.refundCents > 0 {
                            Text("含退款 -\(Formatters.formatCompactYuan(cents: item.refundCents, privacyBlur: preferences.privacyBlurEnabled))")
                                .font(.caption2)
                                .foregroundStyle(financeColors.refund)
                        }
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 6) {
                        Text(remaining >= 0
                             ? "余 \(Formatters.formatCompactYuan(cents: remaining, privacyBlur: preferences.privacyBlurEnabled))"
                             : "超 \(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(barColor)

                        if !preferences.privacyBlurEnabled {
                            Text("\(Int(item.ratio * 100))%")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(barColor.opacity(0.13), in: Capsule())
                                .foregroundStyle(barColor)
                        }
                    }
                }

                BudgetProgressBar(
                    progress: item.ratio,
                    tint: barColor,
                    height: 6.5
                )
                .accessibilityLabel("\(item.title)预算使用率")
                .accessibilityValue("\(Int(item.ratio * 100))%")

                HStack {
                    Text("已花 \(Formatters.formatCompactYuan(cents: item.netSpentCents, privacyBlur: preferences.privacyBlurEnabled))")
                    Spacer()
                    Text("限额 \(Formatters.formatCompactYuan(cents: item.limitCents, privacyBlur: preferences.privacyBlurEnabled))")
                }
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func unconfiguredCategoryRow(
        item: CategoryBudgetProgress,
        prevMonthLimit: Int64?
    ) -> some View {
        Button {
            editingBudgetItem = item
        } label: {
            HStack(spacing: 10) {
                if let catId = item.categoryId {
                    CategoryIconBadge(
                        category: CategoryCatalog.byId(catId, custom: preferences.customCategories),
                        size: 34
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)

                    if let prevLimit = prevMonthLimit {
                        Text("上月预算 \(Formatters.formatCompactYuan(cents: prevLimit, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    } else if item.refundCents > 0 {
                        Text("含退款 -\(Formatters.formatCompactYuan(cents: item.refundCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption2)
                            .foregroundStyle(financeColors.refund)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if item.netSpentCents > 0 {
                        Text("已花 \(Formatters.formatCompactYuan(cents: item.netSpentCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Text("设置")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                }
                .fixedSize()
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 借还区域

    @ViewBuilder
    private var loanSections: some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("待收总额（\(loanSummary.openReceivableCount) 笔）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Formatters.formatYuan(cents: loanSummary.totalReceivableCents, privacyBlur: preferences.privacyBlurEnabled))
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(financeColors.income)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("待还总额（\(loanSummary.openPayableCount) 笔）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Formatters.formatYuan(cents: loanSummary.totalPayableCents, privacyBlur: preferences.privacyBlurEnabled))
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(financeColors.expense)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .listRowBackground(SummaryBackground())
        } footer: {
            Text("借出/垫付、收回与借入/归还均独立记账，不计入日常消费统计，也不占用月度预算。")
        }

        if ledgerStore.loans.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("暂无借还记录", systemImage: "arrow.left.arrow.right.circle")
                } description: {
                    Text("记录借给朋友、垫付聚餐或向他人借款，支持分笔核销追踪")
                } actions: {
                    Button("新增借还记录", action: onOpenNewLoan)
                        .ledgerAction()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        } else {
            ForEach(ledgerStore.loans) { loan in
                let reps = ledgerStore.repayments(for: loan.uid)
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(loan.counterparty)
                                .font(.headline)
                            Text(loan.direction == .lend ? "待收回" : "待归还")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(financeColors.loanContainer, in: Capsule())
                                .foregroundStyle(financeColors.loan)
                            if loan.status == .settled {
                                Text("已结清")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(financeColors.incomeContainer, in: Capsule())
                                    .foregroundStyle(financeColors.income)
                            }
                            Spacer()
                            Text(Formatters.formatYuan(cents: loan.remainingCents, privacyBlur: preferences.privacyBlurEnabled))
                                .font(.system(.headline, design: .rounded).weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(loan.status == .settled ? .secondary : (loan.direction == .lend ? financeColors.income : financeColors.expense))
                        }

                        HStack {
                            Text("原金额 \(Formatters.formatCompactYuan(cents: loan.principalCents, privacyBlur: preferences.privacyBlurEnabled))")
                            if !loan.note.isEmpty {
                                Text("·")
                                Text(loan.note)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                        if loan.status == .open {
                            Button {
                                repayingLoan = loan
                            } label: {
                                Label(loan.direction == .lend ? "记录对方还款" : "记录我归还", systemImage: "checkmark.circle")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 4)

                    if !reps.isEmpty {
                        ForEach(reps) { rep in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rep.merchantNote.isEmpty ? rep.type.displayLabel : rep.merchantNote)
                                        .font(.subheadline)
                                    Text(Formatters.formatDateKey(date: rep.timestamp))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Formatters.formatYuan(cents: rep.amountCents, privacyBlur: preferences.privacyBlurEnabled))
                                    .font(.system(.subheadline, design: .rounded).weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(financeColors.loan)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    try? ledgerStore.deleteTransactionSafely(uid: rep.uid, allowUndoToast: true)
                                } label: {
                                    Label("撤销", systemImage: "arrow.uturn.backward")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

}

private struct BudgetEditSheet: View {
    private enum Field: Hashable { case amount }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let title: String
    let isTotal: Bool
    let currentSpentCents: Int64
    let currentLimitCents: Int64
    let previousMonthLimitCents: Int64?
    let previousMonthSpentCents: Int64
    let previousMonthAllCount: Int
    let onSave: (Int64) -> Void
    let onCopyAllPreviousMonth: (() -> Void)?

    @State private var amountText: String = ""
    @State private var confirmRemoval = false
    @State private var confirmCopyAll = false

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
                        TextField("输入金额，例如 4500", text: $amountText)
                            .focused($field, equals: .amount)
                            .keyboardType(.decimalPad)
                            .font(.system(.title2, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)

                    if enteredCents == nil && (!amountText.isEmpty || currentLimitCents > 0) {
                        InputWarning("请输入大于零的限额，最多两位小数")
                    }
                } header: {
                    Text("月度限额（元）")
                } footer: {
                    HStack(spacing: 6) {
                        Text("本月已花 \(Formatters.formatCompactYuan(cents: currentSpentCents))")
                        if previousMonthSpentCents > 0 {
                            Text("·")
                            Text("上月支出 \(Formatters.formatCompactYuan(cents: previousMonthSpentCents))")
                        }
                    }
                    .monospacedDigit()
                }

                if previousMonthLimitCents != nil || previousMonthSpentCents > 0 {
                    Section("快捷参考") {
                        if let prevLimit = previousMonthLimitCents {
                            Button {
                                field = nil
                                amountText = Formatters.centsToInputString(prevLimit)
                            } label: {
                                HStack {
                                    Label("沿用上月预算", systemImage: "arrow.uturn.backward.circle.fill")
                                        .foregroundStyle(.tint)
                                    Spacer()
                                    Text(Formatters.formatCompactYuan(cents: prevLimit))
                                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                    if enteredCents == prevLimit {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }

                        if previousMonthSpentCents > 0 {
                            Button {
                                field = nil
                                amountText = Formatters.centsToInputString(previousMonthSpentCents)
                            } label: {
                                HStack {
                                    Label("参考上月支出", systemImage: "clock.arrow.circlepath")
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(Formatters.formatCompactYuan(cents: previousMonthSpentCents))
                                        .font(.system(.subheadline, design: .rounded).weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    if enteredCents == previousMonthSpentCents {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    }
                }

                if isTotal, previousMonthAllCount > 0, let onCopyAllPreviousMonth {
                    Section {
                        Button {
                            field = nil
                            if currentLimitCents > 0 {
                                confirmCopyAll = true
                            } else {
                                onCopyAllPreviousMonth()
                                dismiss()
                            }
                        } label: {
                            Label("一键沿用上月全部预算（共 \(previousMonthAllCount) 项）", systemImage: "doc.on.doc")
                        }
                    } footer: {
                        Text("将同步上月的月度总预算及各项分类预算配置。")
                    }
                }

                if currentLimitCents > 0 {
                    Section {
                        Button("清除该项预算", role: .destructive) {
                            field = nil
                            confirmRemoval = true
                        }
                    }
                }
            }
            .ledgerKeyboard($field)
            .navigationTitle("设置「\(title)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let cents = enteredCents else { return }
                        onSave(cents)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(enteredCents == nil)
                }
            }
            .confirmationDialog("清除「\(title)」的预算？", isPresented: $confirmRemoval, titleVisibility: .visible) {
                Button("清除预算", role: .destructive) {
                    onSave(0)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("沿用上月全部预算？", isPresented: $confirmCopyAll, titleVisibility: .visible) {
                Button("覆盖为上月 \(previousMonthAllCount) 项预算", role: .destructive) {
                    onCopyAllPreviousMonth?()
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将使用上月的总预算及分类预算覆盖本月对应项目。")
            }
            .onAppear {
                amountText = Formatters.centsToInputString(currentLimitCents)
            }
        }
    }
}

private struct LoanRepaymentSheet: View {
    private enum Field: Hashable { case amount, note }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let loan: LoanSnapshot
    let paymentMethods: [String]
    let onSubmit: (Int64, String, String, Date) throws -> Void

    @State private var submitError: String?

    private var validAmount: Int64? {
        guard let cents = LedgerAmountInput.cents(amountText), cents <= loan.remainingCents else { return nil }
        return cents
    }

    @State private var amountText: String = ""
    @State private var paymentMethod: String = ""
    @State private var note: String = ""
    @State private var date: Date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section("剩余未结：\(Formatters.formatYuan(cents: loan.remainingCents))") {
                    TextField("本次金额（元）", text: $amountText)
                        .focused($field, equals: .amount)
                        .keyboardType(.decimalPad)
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .monospacedDigit()

                    if !amountText.isEmpty && validAmount == nil {
                        InputWarning("请输入大于零且不超过剩余未结的金额，最多两位小数")
                    }
                    if let submitError { InputWarning(submitError) }

                    Button("填入全部剩余金额") {
                        field = nil
                        amountText = Formatters.centsToInputString(loan.remainingCents)
                    }
                    .font(.subheadline)
                }

                Section("详情") {
                    Picker("支付方式", selection: $paymentMethod) {
                        Text("未选择").tag("")
                        ForEach(paymentMethods, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    DatePicker("日期", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    TextField("备注（可选）", text: $note)
                        .focused($field, equals: .note)
                }
            }
            .ledgerKeyboard($field, order: [.amount, .note])
            .navigationTitle(loan.direction == .lend ? "记录收回 · \(loan.counterparty)" : "记录归还 · \(loan.counterparty)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        guard let cents = validAmount else { return }
                        field = nil
                        do {
                            try onSubmit(cents, paymentMethod, note, date)
                            dismiss()
                        } catch {
                            submitError = error.localizedDescription
                        }
                    }
                    .disabled(validAmount == nil)
                }
            }
            .onChange(of: amountText) { _, _ in submitError = nil }
            .onAppear {
                amountText = Formatters.centsToInputString(loan.remainingCents)
                paymentMethod = loan.paymentMethod.isEmpty ? (paymentMethods.first ?? "") : loan.paymentMethod
            }
        }
    }
}
