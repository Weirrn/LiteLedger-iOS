import SwiftUI

struct TransactionSearchFilter: Equatable, Sendable {
    var query: String = ""
    var typeFilter: TransactionType? = nil
    var categoryId: String? = nil
    var minYuan: String = ""
    var maxYuan: String = ""

    var isActive: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        typeFilter != nil ||
        categoryId != nil ||
        !minYuan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !maxYuan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct LedgerScreen: View {
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    @Binding var selectedYear: Int
    @Binding var selectedMonth: Int

    let onOpenQuickRecord: () -> Void
    let onOpenScanReceipt: () -> Void
    let onOpenTemplates: () -> Void
    let onOpenLoanRecord: () -> Void
    let onOpenRecurring: () -> Void
    let onOpenBudgetTab: () -> Void
    let onSelectTransaction: (TransactionSnapshot, Bool) -> Void
    let onRequestRefund: (TransactionSnapshot) -> Void

    @State private var filter = TransactionSearchFilter()
    @State private var showFilterSheet = false
    @State private var deleteFeedbackTrigger = false

    private var monthKey: String {
        Formatters.formatMonthKey(year: selectedYear, month: selectedMonth)
    }

    private var summary: MonthSummaryMetrics {
        LedgerCalculator.computeMonthSummary(
            transactions: ledgerStore.transactions,
            budgets: ledgerStore.budgets,
            year: selectedYear,
            month: selectedMonth
        )
    }

    private var displayedTransactions: [TransactionSnapshot] {
        let base: [TransactionSnapshot]
        if filter.isActive {
            base = ledgerStore.transactions
        } else {
            base = ledgerStore.transactions.filter {
                Formatters.formatMonthKey(date: $0.timestamp) == monthKey
            }
        }
        let q = filter.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let minCents = Formatters.parseYuanToCents(filter.minYuan)
        let maxCents = Formatters.parseYuanToCents(filter.maxYuan)

        return base.filter { tx in
            if let typeFilter = filter.typeFilter, tx.type != typeFilter { return false }
            if let catId = filter.categoryId, tx.categoryId != catId { return false }
            if let minCents, tx.amountCents < minCents { return false }
            if let maxCents, tx.amountCents > maxCents { return false }
            if !q.isEmpty {
                let catName = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories).name.lowercased()
                let hay = "\(tx.merchantNote) \(tx.counterparty) \(tx.paymentMethod) \(catName)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private var dayGroups: [DayTransactionGroup] {
        LedgerCalculator.groupByDay(transactions: displayedTransactions)
    }

    var body: some View {
        List {
            if !filter.isActive {
                Section {
                    monthHeroCard
                }
                .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            } else {
                Section {
                    HStack {
                        Label("已筛选出 \(displayedTransactions.count) 笔记录", systemImage: "line.3.horizontal.decrease.circle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.tint)
                        Spacer()
                        Button("重置筛选") {
                            filter = TransactionSearchFilter()
                        }
                        .font(.subheadline)
                    }
                }
            }

            if dayGroups.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(filter.isActive ? "没有匹配的账单" : "本月暂无账单", systemImage: filter.isActive ? "magnifyingglass" : "tray")
                    } description: {
                        Text(filter.isActive ? "试试调整关键词或筛选条件" : "轻点右上角「+」记一笔，或使用识图与模板快速记账")
                    } actions: {
                        if !filter.isActive {
                            Button("记一笔", action: onOpenQuickRecord)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            } else {
                ForEach(dayGroups) { group in
                    Section {
                        ForEach(group.transactions) { tx in
                            let cat = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories)
                            Button {
                                onSelectTransaction(tx, false)
                            } label: {
                                TransactionRowView(
                                    tx: tx,
                                    category: cat,
                                    privacyBlur: preferences.privacyBlurEnabled
                                )
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    deleteTransaction(tx)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }

                                Button {
                                    onSelectTransaction(tx, true)
                                } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                                .tint(.blue)

                                if tx.type == .expense {
                                    Button {
                                        onRequestRefund(tx)
                                    } label: {
                                        Label("退款", systemImage: "arrow.uturn.backward")
                                    }
                                    .tint(financeColors.refund)
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(group.headerTitle)
                                .font(.footnote.weight(.semibold))
                            Spacer()
                            HStack(spacing: 8) {
                                if group.dayNetExpenseCents != 0 {
                                    Text("支 \(Formatters.formatCompactYuan(cents: group.dayNetExpenseCents, privacyBlur: preferences.privacyBlurEnabled))")
                                        .monospacedDigit()
                                }
                                if group.dayIncomeCents > 0 {
                                    Text("收 \(Formatters.formatCompactYuan(cents: group.dayIncomeCents, privacyBlur: preferences.privacyBlurEnabled))")
                                        .monospacedDigit()
                                        .foregroundStyle(financeColors.income)
                                }
                            }
                            .font(.caption)
                        }
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("明细")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $filter.query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索商户、备注、分类、支付方式")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 12) {
                    Button {
                        preferences.privacyBlurEnabled.toggle()
                        ledgerStore.syncWidgetSnapshot()
                    } label: {
                        Image(systemName: preferences.privacyBlurEnabled ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(preferences.privacyBlurEnabled ? "显示金额" : "隐藏金额")

                    Button {
                        showFilterSheet = true
                    } label: {
                        Image(systemName: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("高级筛选")
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                QuickRecordToolbarMenu(
                    onQuickRecord: onOpenQuickRecord,
                    onScanReceipt: onOpenScanReceipt,
                    onOpenTemplates: onOpenTemplates,
                    onRecordLoan: onOpenLoanRecord,
                    onOpenRecurring: onOpenRecurring
                )
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            LedgerFilterSheet(
                filter: $filter,
                customCategories: preferences.customCategories
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.warning, trigger: deleteFeedbackTrigger)
    }

    private var monthHeroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 月份切换条
            HStack {
                Button { shiftMonth(-1) } label: {
                    Image(systemName: "chevron.left.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Text(Formatters.formatMonthTitle(year: selectedYear, month: selectedMonth))
                    .font(.headline)

                Spacer()

                Button { shiftMonth(1) } label: {
                    Image(systemName: "chevron.right.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // 本月净支出大字
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("本月净支出")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if summary.refundCents > 0 {
                        Text("已抵减退款 \(Formatters.formatCompactYuan(cents: summary.refundCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(financeColors.refundContainer, in: Capsule())
                            .foregroundStyle(financeColors.refund)
                    }
                }

                Text(Formatters.formatYuan(cents: summary.netExpenseCents, privacyBlur: preferences.privacyBlurEnabled))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }

            // 收入与结余
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本月收入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Formatters.formatCompactYuan(cents: summary.incomeCents, privacyBlur: preferences.privacyBlurEnabled))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(financeColors.income)
                }

                Divider().frame(height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text("月度结余")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Formatters.formatCompactYuan(cents: summary.netBalanceCents, privacyBlur: preferences.privacyBlurEnabled))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(summary.netBalanceCents >= 0 ? financeColors.income : financeColors.expense)
                }

                Spacer()

                Button {
                    onOpenScanReceipt()
                } label: {
                    Label("识图", systemImage: "doc.text.viewfinder")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.tint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }

            // 预算进度快捷条
            Button(action: onOpenBudgetTab) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if let remaining = summary.budgetRemainingCents, summary.totalBudgetLimitCents != nil {
                            Text(remaining < 0 ? "预算已超支 \(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: preferences.privacyBlurEnabled))" : "剩余预算 \(Formatters.formatCompactYuan(cents: remaining, privacyBlur: preferences.privacyBlurEnabled))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(budgetBarColor)
                                .monospacedDigit()
                            Spacer()
                            if let daily = summary.dailyAvailableCents {
                                Text("日均可用 \(Formatters.formatCompactYuan(cents: daily, privacyBlur: preferences.privacyBlurEnabled))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        } else {
                            Text("暂未设置本月预算，轻点前往设置")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    if summary.totalBudgetLimitCents != nil {
                        ProgressView(value: min(max(summary.budgetRatio, 0), 1))
                            .tint(budgetBarColor)
                    }
                }
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
    }

    private var budgetBarColor: Color {
        if summary.budgetRatio >= 1.0 { return financeColors.budgetExceeded }
        if summary.budgetRatio >= 0.8 { return financeColors.budgetWarning }
        return financeColors.budgetHealthy
    }

    private func shiftMonth(_ delta: Int) {
        let cal = Calendar.current
        guard let current = cal.date(from: DateComponents(year: selectedYear, month: selectedMonth, day: 1)),
              let next = cal.date(byAdding: .month, value: delta, to: current) else { return }
        let comps = cal.dateComponents([.year, .month], from: next)
        selectedYear = comps.year ?? selectedYear
        selectedMonth = comps.month ?? selectedMonth
    }

    private func deleteTransaction(_ tx: TransactionSnapshot) {
        do {
            try ledgerStore.deleteTransactionSafely(uid: tx.uid, allowUndoToast: true)
            deleteFeedbackTrigger.toggle()
        } catch {
            ledgerStore.showToast(error.localizedDescription)
        }
    }
}

private struct LedgerFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: TransactionSearchFilter
    let customCategories: [CustomCategoryDef]

    private var allFilterCategories: [LedgerCategory] {
        CategoryCatalog.expenseCategories(custom: customCategories) + CategoryCatalog.incomeCategories(custom: customCategories)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("交易类型") {
                    Picker("类型", selection: $filter.typeFilter) {
                        Text("全部类型").tag(TransactionType?.none)
                        ForEach(TransactionType.allCases) { type in
                            Text(type.displayLabel).tag(TransactionType?.some(type))
                        }
                    }
                }

                Section("分类") {
                    Picker("分类", selection: $filter.categoryId) {
                        Text("全部分类").tag(String?.none)
                        ForEach(allFilterCategories) { cat in
                            Text(cat.name).tag(String?.some(cat.id))
                        }
                    }
                }

                Section("金额区间（元）") {
                    HStack {
                        TextField("最低金额", text: $filter.minYuan)
                            .keyboardType(.decimalPad)
                        Text("至")
                            .foregroundStyle(.secondary)
                        TextField("最高金额", text: $filter.maxYuan)
                            .keyboardType(.decimalPad)
                    }
                }

                Section {
                    Button("清空全部筛选条件", role: .destructive) {
                        filter = TransactionSearchFilter()
                        dismiss()
                    }
                }
            }
            .navigationTitle("筛选账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
