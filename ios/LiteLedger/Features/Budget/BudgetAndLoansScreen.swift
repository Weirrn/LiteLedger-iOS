import SwiftUI

enum BudgetSubTab {
    case budget, loans
}

struct BudgetAndLoansScreen: View {
    @Environment(\.financeColors) private var financeColors
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    @Binding var subTab: BudgetSubTab
    @Binding var selectedYear: Int
    @Binding var selectedMonth: Int
    let onOpenNewLoan: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var headerScroll = HeaderScrollState()
    @State private var showAllCategories = false
    @State private var showForecast = false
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
        let totals = monthSummary
        List {
            budgetSections(totals)
            Section {
                loanEntryCardRow
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .observeBottomBarScroll(for: .budget)
        .observeHeaderScroll($headerScroll, enterCompact: 108, exitCompact: 66)
        .adaptiveHeader(scrolled: headerScroll.isScrolled) {
            MonthNavigator(
                year: $selectedYear,
                month: $selectedMonth,
                summary: headerScroll.isCompact ? budgetHeading(totals) : nil
            )
            LedgerGlassCircleButton(
                symbol: preferences.privacyBlurEnabled ? "eye.slash" : "eye",
                active: preferences.privacyBlurEnabled,
                accessibilityLabel: preferences.privacyBlurEnabled ? "显示金额" : "隐藏金额"
            ) {
                preferences.privacyBlurEnabled.toggle()
                ledgerStore.syncWidgetSnapshot()
            }
        }
        .onChange(of: monthKey) {
            showAllCategories = false
            showForecast = false
        }
        .navigationDestination(isPresented: Binding(
            get: { subTab == .loans },
            set: { subTab = $0 ? .loans : .budget }
        )) {
            List { loanSections }
                .listStyle(.insetGrouped)
                .observeBottomBarScroll(for: .budget)
                .toolbar(.hidden, for: .tabBar)
                .toolbar(.visible, for: .navigationBar)
                .navigationTitle("借还往来")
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
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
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
    }

    // MARK: - 预算区域

    private func budgetHeading(_ totals: MonthSummaryMetrics) -> PeriodSummary {
        let hidden = preferences.privacyBlurEnabled
        guard let remaining = totals.budgetRemainingCents else {
            return PeriodSummary(label: "净支", cents: totals.netExpenseCents, hidden: hidden)
        }
        if hidden {
            return PeriodSummary(label: "剩余", cents: abs(remaining), hidden: true)
        }
        if remaining < 0 {
            return PeriodSummary(label: "超支", cents: abs(remaining), hidden: false, isAlert: true)
        }
        if remaining == 0 {
            return PeriodSummary(label: "用完", cents: 0, hidden: false)
        }
        return PeriodSummary(label: "剩余", cents: remaining, hidden: false)
    }

    @ViewBuilder
    private func budgetSections(_ summary: MonthSummaryMetrics) -> some View {
        let insights = self.insights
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

        // 1. 与首页明细卡同源的「月度总预算主卡」
        if let totalItem {
            Section {
                totalBudgetHeroCard(
                    totalItem: totalItem,
                    summary: summary,
                    insights: insights,
                    hasPreviousMonthBudgets: !prevMonthBudgets.isEmpty
                )
            }
            .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .listRowBackground(SummaryBackground())
        }

        if !configuredCategories.isEmpty || hasCategoryDiffWithPrev {
            let allocatedTotalCents = configuredCategories.reduce(Int64(0)) { $0 + $1.limitCents }
            Section {
                ForEach(configuredCategories) { item in
                    configuredCategoryRow(item: item)
                }
                if hasCategoryDiffWithPrev {
                    Button("沿用上月分类预算", systemImage: "doc.on.doc") {
                        showCopyCategoryBudgetsDialog = true
                    }
                    .font(.subheadline.weight(.medium))
                }
            } header: {
                HStack(spacing: 6) {
                    Text("分类预算")
                    Spacer(minLength: 8)
                    if !configuredCategories.isEmpty {
                        Text("共 \(configuredCategories.count) 项 · 合计 \(Formatters.formatCompactYuan(cents: allocatedTotalCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .textCase(nil)
            }
        }

        if !unconfiguredCategories.isEmpty {
            let suggestions = Array(unconfiguredCategories.filter { $0.netSpentCents > 0 }.prefix(3))
            Section {
                ForEach(showAllCategories ? unconfiguredCategories : suggestions) { item in
                    unconfiguredCategoryRow(
                        item: item,
                        prevMonthLimit: item.categoryId.flatMap { prevCatLimitMap[$0] }
                    )
                }
                if suggestions.count < unconfiguredCategories.count {
                    Button {
                        showAllCategories.toggle()
                    } label: {
                        if showAllCategories {
                            Label("收起分类", systemImage: "chevron.up")
                        } else {
                            Label("查看全部未设限分类（\(unconfiguredCategories.count)）", systemImage: "chevron.down")
                        }
                    }
                    .font(.subheadline)
                }
            } header: {
                Text("添加分类预算")
            }
        }
    }

    private func totalBudgetHeroCard(
        totalItem: CategoryBudgetProgress,
        summary: MonthSummaryMetrics,
        insights: OfflineBudgetInsights,
        hasPreviousMonthBudgets: Bool
    ) -> some View {
        let remaining = totalItem.limitCents - totalItem.netSpentCents
        let hidden = preferences.privacyBlurEnabled
        let barColor = remaining < 0 ? financeColors.budgetExceeded :
            (totalItem.isWarning || remaining == 0 ? financeColors.budgetWarning : financeColors.budgetHealthy)
        let dotColor: Color = hidden ? accent : barColor

        return VStack(alignment: .leading, spacing: 14) {
            if totalItem.isConfigured {
                // 第一层：状态标识 + 主角大金额 + 轻量节奏微胶囊
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 6) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(heroBudgetTitle(remaining: remaining, hidden: hidden))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button {
                            editingBudgetItem = totalItem
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("调整")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("调整月度总预算")
                    }

                    HeroAmountText(
                        cents: abs(remaining),
                        privacyBlur: hidden,
                        wholeFont: .system(size: 36, weight: .bold, design: .rounded),
                        symbolFont: .system(size: 22, weight: .semibold, design: .rounded),
                        fractionFont: .system(size: 20, weight: .semibold, design: .rounded),
                        color: !hidden && remaining < 0 ? financeColors.budgetExceeded : .primary
                    )
                    .contentTransition(.numericText())
                    .animation(reduceMotion || hidden ? nil : .snappy, value: monthKey)

                    if !hidden {
                        if isViewingCurrentMonth, remaining > 0, let daily = summary.dailyAvailableCents {
                            budgetStatusPill(
                                symbol: "calendar",
                                text: "日均可用 \(Formatters.formatCompactYuan(cents: daily)) · 剩 \(summary.daysRemainingIncludingToday) 天",
                                tint: barColor
                            )
                        } else if remaining < 0 {
                            let overPct = max(1, Int((totalItem.ratio - 1.0) * 100))
                            budgetStatusPill(
                                symbol: "exclamationmark.circle.fill",
                                text: "已超出总预算 \(overPct)%",
                                tint: financeColors.budgetExceeded
                            )
                        } else if remaining == 0 {
                            budgetStatusPill(
                                symbol: "checkmark.circle.fill",
                                text: "已恰好触达月度限额",
                                tint: financeColors.budgetWarning
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // 第二层：进度条与刻度说明 + 克制收纳的净支出/总预算底槽
                if !hidden {
                    VStack(spacing: 7) {
                        BudgetProgressBar(
                            progress: totalItem.ratio,
                            tint: barColor,
                            timeMarker: isViewingCurrentMonth ? summary.timeProgressRatio : nil,
                            height: 7.5
                        )
                        HStack(spacing: 8) {
                            Text("已用 \(Int(totalItem.ratio * 100))%")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(barColor)
                            Spacer()
                            if isViewingCurrentMonth {
                                HStack(spacing: 4) {
                                    Capsule()
                                        .fill(Color(.label).opacity(0.42))
                                        .frame(width: 2, height: 9)
                                        .accessibilityHidden(true)
                                    Text("时间进度 \(Int(summary.timeProgressRatio * 100))%")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .monospacedDigit()
                    }
                }

                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 10) {
                            budgetMetricCell(
                                title: "净支出",
                                cents: totalItem.netSpentCents,
                                footnote: (!hidden && totalItem.refundCents > 0) ? "已抵退款 \(Formatters.formatCompactYuan(cents: totalItem.refundCents))" : nil
                            )
                            Divider().opacity(0.6)
                            budgetMetricCell(title: "月度总预算", cents: totalItem.limitCents)
                        }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            budgetMetricCell(
                                title: "净支出",
                                cents: totalItem.netSpentCents,
                                footnote: (!hidden && totalItem.refundCents > 0) ? "已抵退款 \(Formatters.formatCompactYuan(cents: totalItem.refundCents))" : nil
                            )
                            Rectangle()
                                .fill(Color.primary.opacity(0.08))
                                .frame(width: 0.5, height: 28)
                                .padding(.horizontal, 12)
                                .padding(.top, 4)
                                .accessibilityHidden(true)
                            budgetMetricCell(title: "月度总预算", cents: totalItem.limitCents)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                // 第三层：直出结论的月底预测条
                if isViewingCurrentMonth && !hidden {
                    forecastDetails(insights)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .center, spacing: 6) {
                            Circle()
                                .fill(accent)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(isViewingCurrentMonth ? "本月净支出" : "\(selectedMonth)月净支出")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        HeroAmountText(
                            cents: totalItem.netSpentCents,
                            privacyBlur: hidden,
                            wholeFont: .system(size: 36, weight: .bold, design: .rounded),
                            symbolFont: .system(size: 22, weight: .semibold, design: .rounded),
                            fractionFont: .system(size: 20, weight: .semibold, design: .rounded)
                        )
                        Text("设置月度总预算，实时追踪日均可用与消费节奏")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }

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

    private func heroBudgetTitle(remaining: Int64, hidden: Bool) -> String {
        let prefix = isViewingCurrentMonth ? "本月" : "\(selectedMonth)月"
        if hidden { return "\(prefix)剩余预算" }
        if remaining < 0 { return "\(prefix)已超支" }
        if remaining == 0 { return "\(prefix)预算已用完" }
        return "\(prefix)剩余预算"
    }

    private func budgetStatusPill(symbol: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4.5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8.5)
        .padding(.vertical, 4)
        .background(tint.opacity(0.11), in: Capsule())
        .padding(.top, 2)
    }

    private func forecastDetails(_ insights: OfflineBudgetInsights) -> some View {
        let isProjectedOver = (insights.projectedDeltaVsBudgetCents ?? 0) > 0
        let headline: String = {
            if let delta = insights.projectedDeltaVsBudgetCents, delta > 0 {
                return "按当前节奏，月底预计超支 \(Formatters.formatCompactYuan(cents: delta))"
            }
            if insights.projectedMonthEndCents == 0 {
                return "本月尚未产生支出，记账后自动生成节奏预测"
            }
            return "按当前节奏，月底预计支出 \(Formatters.formatCompactYuan(cents: insights.projectedMonthEndCents))"
        }()

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    showForecast.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.22)) {
                        showForecast.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isProjectedOver ? "exclamationmark.triangle.fill" : "chart.line.uptrend.xyaxis")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isProjectedOver ? financeColors.budgetWarning : .secondary)
                    Text(headline)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(isProjectedOver ? financeColors.budgetWarning : .secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showForecast ? 180 : 0))
                }
                .padding(.top, 2)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showForecast {
                VStack(alignment: .leading, spacing: 5) {
                    Text("按本月截至今天的日均净支出推算，预计月底支出 \(Formatters.formatCompactYuan(cents: insights.projectedMonthEndCents))。")
                    if let delta = insights.samePeriodLastMonthDeltaPercent,
                       let label = LedgerCalculator.formatDeltaLabel(delta: delta, isSamePeriod: true) {
                        Text(label)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .transition(.opacity)
            }
        }
    }

    private func budgetMetricCell(title: String, cents: Int64, footnote: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let footnote {
                Text(footnote)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(financeColors.refund)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func configuredCategoryRow(item: CategoryBudgetProgress) -> some View {
        let hidden = preferences.privacyBlurEnabled
        let isExceeded = item.netSpentCents > item.limitCents
        let isTight = item.isWarning || item.netSpentCents == item.limitCents
        let barColor: Color = isExceeded
            ? financeColors.budgetExceeded
            : (isTight ? financeColors.budgetWarning : financeColors.budgetHealthy)
        let remaining = item.limitCents - item.netSpentCents
        let remainingTextColor: Color = {
            if hidden { return .primary }
            if isExceeded { return financeColors.budgetExceeded }
            if isTight { return financeColors.budgetWarning }
            return .primary
        }()

        return Button {
            editingBudgetItem = item
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 11) {
                    if let catId = item.categoryId {
                        CategoryIconBadge(
                            category: CategoryCatalog.byId(catId, custom: preferences.customCategories),
                            size: 38
                        )
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if item.refundCents > 0 && !hidden {
                            Text("含退款 -\(Formatters.formatCompactYuan(cents: item.refundCents))")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(financeColors.refund)
                        }
                    }

                    if !typeSize.isAccessibilitySize {
                        Spacer(minLength: 6)
                        categoryStatusSummary(item: item, remaining: remaining, barColor: barColor, textColor: remainingTextColor, hidden: hidden)
                    }
                }

                if typeSize.isAccessibilitySize {
                    categoryStatusSummary(item: item, remaining: remaining, barColor: barColor, textColor: remainingTextColor, hidden: hidden)
                }

                if !hidden {
                    BudgetProgressBar(progress: item.ratio, tint: barColor, height: 6)
                        .accessibilityLabel("\(item.title)预算使用率")
                        .accessibilityValue("\(Int(item.ratio * 100))%")
                }

                HStack {
                    Text("已花 \(Formatters.formatCompactYuan(cents: item.netSpentCents, privacyBlur: hidden))")
                    Spacer()
                    Text("限额 \(Formatters.formatCompactYuan(cents: item.limitCents, privacyBlur: hidden))")
                }
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func categoryStatusSummary(
        item: CategoryBudgetProgress,
        remaining: Int64,
        barColor: Color,
        textColor: Color,
        hidden: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Text(remaining >= 0 || hidden
                 ? "剩 \(Formatters.formatCompactYuan(cents: remaining, privacyBlur: hidden))"
                 : "超 \(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: hidden))")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(textColor)
                .lineLimit(1)

            if !hidden {
                Text("\(Int(item.ratio * 100))%")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(barColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(barColor.opacity(0.12), in: Capsule())
            }
        }
        .layoutPriority(1)
    }

    private func unconfiguredCategoryRow(
        item: CategoryBudgetProgress,
        prevMonthLimit: Int64?
    ) -> some View {
        let hidden = preferences.privacyBlurEnabled
        return Button {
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
                        Text("上月预算 \(Formatters.formatCompactYuan(cents: prevLimit, privacyBlur: hidden))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    } else if item.refundCents > 0 && !hidden {
                        Text("含退款 -\(Formatters.formatCompactYuan(cents: item.refundCents))")
                            .font(.caption2)
                            .foregroundStyle(financeColors.refund)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if item.netSpentCents > 0 {
                        Text("已花 \(Formatters.formatCompactYuan(cents: item.netSpentCents, privacyBlur: hidden))")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Text("设预算")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent.opacity(0.10), in: Capsule())
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var loanEntryCardRow: some View {
        let summary = loanSummary
        let hidden = preferences.privacyBlurEnabled
        let openTotalCount = summary.openReceivableCount + summary.openPayableCount
        let subtitle: String = {
            if openTotalCount == 0 {
                return "暂无待结清往来"
            }
            var parts: [String] = []
            if summary.openReceivableCount > 0 {
                parts.append("待收 \(Formatters.formatCompactYuan(cents: summary.totalReceivableCents, privacyBlur: hidden))")
            }
            if summary.openPayableCount > 0 {
                parts.append("待还 \(Formatters.formatCompactYuan(cents: summary.totalPayableCents, privacyBlur: hidden))")
            }
            return parts.joined(separator: " · ")
        }()

        return Button {
            subTab = .loans
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .fill(financeColors.loan.opacity(0.14))
                        .frame(width: 36, height: 36)
                        .overlay {
                            Circle()
                                .strokeBorder(financeColors.loan.opacity(0.22), lineWidth: 0.5)
                        }
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(financeColors.loan)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text("借还往来")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if openTotalCount > 0 {
                    Text("\(openTotalCount) 笔")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(financeColors.loan)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(financeColors.loan.opacity(0.12), in: Capsule())
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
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
                        ForEach((paymentMethods + [paymentMethod]).filter { !$0.isEmpty }.uniquedNames, id: \.self) { m in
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
