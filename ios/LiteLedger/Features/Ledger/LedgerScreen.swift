import SwiftUI

struct TransactionSearchFilter: Equatable, Sendable {
    var query: String = ""
    var typeFilter: TransactionType? = nil
    var categoryId: String? = nil
    var tagName: String? = nil
    var hasAttachmentOnly: Bool = false
    var minYuan: String = ""
    var maxYuan: String = ""

    var isActive: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        typeFilter != nil ||
        categoryId != nil ||
        tagName != nil ||
        hasAttachmentOnly ||
        !minYuan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !maxYuan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasAdvancedConditions: Bool {
        typeFilter != nil ||
        categoryId != nil ||
        tagName != nil ||
        hasAttachmentOnly ||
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
    let onOpenImportBills: () -> Void
    let onOpenTemplates: () -> Void
    let onOpenLoanRecord: () -> Void
    let onOpenRecurring: () -> Void
    let onOpenBudgetTab: () -> Void
    let onSelectTransaction: (TransactionSnapshot, Bool) -> Void
    let onRequestRefund: (TransactionSnapshot) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var filter = TransactionSearchFilter()
    @FocusState private var searchFocused: Bool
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
        let minCents = LedgerAmountInput.cents(filter.minYuan)
        let maxCents = LedgerAmountInput.cents(filter.maxYuan)

        return base.filter { tx in
            if let typeFilter = filter.typeFilter, tx.type != typeFilter { return false }
            if let catId = filter.categoryId, tx.categoryId != catId { return false }
            if let tagName = filter.tagName, !tx.tags.contains(tagName) { return false }
            if filter.hasAttachmentOnly && tx.receiptLocalPath == nil { return false }
            if let minCents, tx.amountCents < minCents { return false }
            if let maxCents, tx.amountCents > maxCents { return false }
            if !q.isEmpty {
                let catName = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories).name.lowercased()
                let tagsText = tx.tags.joined(separator: " ")
                let hay = "\(tx.merchant) \(tx.merchantNote) \(tx.counterparty) \(tx.paymentMethod) \(catName) \(tagsText)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private var dayGroups: [DayTransactionGroup] {
        LedgerCalculator.groupByDay(transactions: displayedTransactions)
    }

    var body: some View {
        let filteredList = displayedTransactions
        let dayGroups = LedgerCalculator.groupByDay(transactions: filteredList)
        List {
            if !filter.isActive {
                Section {
                    monthHeroCard
                        .listRowBackground(SummaryBackground())
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 14, trailing: 16))
            } else {
                Section {
                    filterSummaryBanner(transactions: filteredList)
                }
            }

            if dayGroups.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(filter.isActive ? "没有匹配的账单" : "本月暂无账单", systemImage: filter.isActive ? "magnifyingglass" : "tray")
                    } description: {
                        Text(filter.isActive ? "试试调整关键词或筛选条件" : "记下第一笔收支，或直接导入微信 / 支付宝账单")
                    } actions: {
                        if filter.isActive {
                            Button("重置筛选") {
                                searchFocused = false
                                filter = TransactionSearchFilter()
                            }
                            .buttonStyle(.bordered)
                        } else {
                            HStack(spacing: 10) {
                                Button(action: onOpenQuickRecord) {
                                    Text("记一笔")
                                }
                                .buttonStyle(.borderedProminent)

                                Button(action: onOpenImportBills) {
                                    Text("导入账单")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
            } else {
                ForEach(dayGroups) { group in
                    Section {
                        ForEach(group.transactions) { tx in
                            let cat = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories)
                            Button {
                                searchFocused = false
                                onSelectTransaction(tx, false)
                            } label: {
                                TransactionRowView(
                                    tx: tx,
                                    category: cat,
                                    privacyBlur: preferences.privacyBlurEnabled,
                                    tagColor: preferences.tagColor(for:)
                                )
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    deleteTransaction(tx)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }

                                if tx.type == .expense || tx.type == .income || tx.type == .refund {
                                    Button {
                                        onSelectTransaction(tx, true)
                                    } label: {
                                        Label("编辑", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                }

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
                        HStack(spacing: 8) {
                            Text(group.headerTitle)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 4)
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        }
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("明细")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $filter.query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索对象、备注、分类或标签")
        .searchFocused($searchFocused)
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button {
                    preferences.privacyBlurEnabled.toggle()
                    ledgerStore.syncWidgetSnapshot()
                } label: {
                    Label(preferences.privacyBlurEnabled ? "显示金额" : "隐藏金额",
                          systemImage: preferences.privacyBlurEnabled ? "eye.slash" : "eye")
                }

                Button {
                    searchFocused = false
                    showFilterSheet = true
                } label: {
                    Label("高级筛选", systemImage: filter.hasAdvancedConditions ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                }
            }
            QuickRecordToolbarMenu(
                onQuickRecord: onOpenQuickRecord,
                onScanReceipt: onOpenScanReceipt,
                onImportBills: onOpenImportBills,
                onOpenTemplates: onOpenTemplates,
                onRecordLoan: onOpenLoanRecord,
                onOpenRecurring: onOpenRecurring
            )
        }
        .sheet(isPresented: $showFilterSheet) {
            LedgerFilterSheet(
                draft: filter,
                customCategories: preferences.customCategories,
                availableTags: preferences.billTags,
                onApply: { filter = $0 }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.warning, trigger: deleteFeedbackTrigger)
    }

    // MARK: - 筛选结果汇总条

    private func filterSummaryBanner(transactions: [TransactionSnapshot]) -> some View {
        let expenseCents = transactions.reduce(Int64(0)) { acc, tx in
            switch tx.type {
            case .expense: return acc + tx.amountCents
            case .refund: return max(0, acc - tx.amountCents)
            default: return acc
            }
        }
        let incomeCents = transactions.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("全部月份 · \(transactions.count) 笔", systemImage: "line.3.horizontal.decrease.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                Spacer()
                Button("重置") {
                    searchFocused = false
                    filter = TransactionSearchFilter()
                }
                .font(.subheadline.weight(.medium))
            }

            if !transactions.isEmpty {
                HStack(spacing: 14) {
                    Text("净支出 \(Formatters.formatCompactYuan(cents: expenseCents, privacyBlur: preferences.privacyBlurEnabled))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(financeColors.expense)
                        .monospacedDigit()
                    if incomeCents > 0 {
                        Text("收入 \(Formatters.formatCompactYuan(cents: incomeCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(financeColors.income)
                            .monospacedDigit()
                    }
                }
            }

            let activeChips = activeFilterBadges
            if !activeChips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(activeChips, id: \.self) { chip in
                            Text(chip)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var activeFilterBadges: [String] {
        var list: [String] = []
        if let type = filter.typeFilter { list.append(type.displayLabel) }
        if let catId = filter.categoryId {
            list.append(CategoryCatalog.byId(catId, custom: preferences.customCategories).name)
        }
        if let tag = filter.tagName { list.append("#\(tag)") }
        if filter.hasAttachmentOnly { list.append("含票据附件") }
        if !filter.minYuan.isEmpty || !filter.maxYuan.isEmpty {
            let minStr = filter.minYuan.isEmpty ? "0" : filter.minYuan
            let maxStr = filter.maxYuan.isEmpty ? "∞" : filter.maxYuan
            list.append("¥\(minStr)–\(maxStr)")
        }
        return list
    }

    // MARK: - 优雅月度总览卡

    private var isViewingCurrentMonth: Bool {
        let comps = Calendar.current.dateComponents([.year, .month], from: Date())
        return comps.year == selectedYear && comps.month == selectedMonth
    }

    private var monthTransactionCount: Int {
        ledgerStore.transactions.reduce(0) { count, tx in
            let matchesMonth = Formatters.formatMonthKey(date: tx.timestamp) == monthKey
            let isIncomeOrExpense = tx.type == .expense || tx.type == .income || tx.type == .refund
            return count + ((matchesMonth && isIncomeOrExpense) ? 1 : 0)
        }
    }

    private var monthHeroCard: some View {
        let summary = self.summary
        let budgetBarColor = budgetColor(for: summary.budgetRatio)
        let isCurrentMonth = isViewingCurrentMonth
        let txCount = monthTransactionCount
        let balanceColor = summary.netBalanceCents >= 0 ? financeColors.income : financeColors.expense
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))

        return VStack(alignment: .leading, spacing: 14) {
            MonthNavigator(year: $selectedYear, month: $selectedMonth)
                .padding(.top, -4)

            // 1. 主视觉：月度净支出
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(isCurrentMonth ? "本月净支出" : "月度净支出")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    if summary.refundCents > 0 {
                        Text("含退款 -\(Formatters.formatCompactYuan(cents: summary.refundCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(financeColors.refundContainer, in: Capsule())
                            .foregroundStyle(financeColors.refund)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if isCurrentMonth && summary.todayExpenseCents > 0 {
                        Text("今日 \(Formatters.formatCompactYuan(cents: summary.todayExpenseCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                            .lineLimit(1)
                    } else if txCount > 0 {
                        Text("\(txCount) 笔")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                    }
                }

                HeroAmountText(
                    cents: summary.netExpenseCents,
                    privacyBlur: preferences.privacyBlurEnabled,
                    wholeFont: .system(size: 36, weight: .bold, design: .rounded),
                    symbolFont: .system(size: 22, weight: .semibold, design: .rounded),
                    fractionFont: .system(size: 20, weight: .semibold, design: .rounded),
                    color: .primary
                )
            }

            // 2. 次级指标双子格：收入 与 收支差额（不代表银行账户余额）
            layout {
                heroSubMetricTile(
                    title: "收入",
                    cents: summary.incomeCents,
                    dotColor: financeColors.income,
                    valueColor: financeColors.income
                )
                heroSubMetricTile(
                    title: "收支差额",
                    cents: summary.netBalanceCents,
                    dotColor: balanceColor,
                    valueColor: balanceColor
                )
            }

            // 3. 内嵌预算进度卡片（轻点直达预算页）
            Button(action: onOpenBudgetTab) {
                VStack(alignment: .leading, spacing: 8) {
                    if let remaining = summary.budgetRemainingCents, summary.totalBudgetLimitCents != nil {
                        HStack(alignment: .center, spacing: 6) {
                            Text(remaining < 0
                                 ? "预算超支 \(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: preferences.privacyBlurEnabled))"
                                 : "剩余预算 \(Formatters.formatCompactYuan(cents: remaining, privacyBlur: preferences.privacyBlurEnabled))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(budgetBarColor)
                                .monospacedDigit()
                                .lineLimit(1)

                            if !preferences.privacyBlurEnabled {
                                Text("\(Int(summary.budgetRatio * 100))%")
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(budgetBarColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(budgetBarColor)
                                    .fixedSize()
                            }

                            Spacer(minLength: 4)

                            if let daily = summary.dailyAvailableCents {
                                Text("日均 \(Formatters.formatCompactYuan(cents: daily, privacyBlur: preferences.privacyBlurEnabled))")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }

                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }

                        BudgetProgressBar(
                            progress: summary.budgetRatio,
                            tint: budgetBarColor,
                            timeMarker: isCurrentMonth ? summary.timeProgressRatio : nil,
                            height: 6.5
                        )
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "gauge.with.dots.needle.33percent")
                                .font(.subheadline)
                                .foregroundStyle(.tint)
                            Text("设置月度预算，掌握消费节奏")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("去设置")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
                        }
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 4. 快捷操作栏
            layout {
                Button(action: onOpenQuickRecord) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                        Text("记一笔")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                }
                .ledgerAction()

                Button(action: onOpenScanReceipt) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.viewfinder")
                        Text("识图")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                }
                .ledgerAction(prominent: false)
            }
            .font(.subheadline.weight(.semibold))
            .controlSize(.regular)
            .groupedLedgerActions()
        }
    }

    private func heroSubMetricTile(
        title: String,
        cents: Int64,
        dotColor: Color,
        valueColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Text(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))
                .font(.system(.headline, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
                }
        )
        .accessibilityElement(children: .combine)
    }

    private func budgetColor(for ratio: Double) -> Color {
        if ratio >= 1.0 { return financeColors.budgetExceeded }
        if ratio >= 0.8 { return financeColors.budgetWarning }
        return financeColors.budgetHealthy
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
    private enum Field: Hashable { case minimum, maximum }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: TransactionSearchFilter
    let customCategories: [CustomCategoryDef]
    let availableTags: [BillTagDef]
    let onApply: (TransactionSearchFilter) -> Void

    init(
        draft: TransactionSearchFilter,
        customCategories: [CustomCategoryDef],
        availableTags: [BillTagDef],
        onApply: @escaping (TransactionSearchFilter) -> Void
    ) {
        _draft = State(initialValue: draft)
        self.customCategories = customCategories
        self.availableTags = availableTags
        self.onApply = onApply
    }

    private var rangeWarning: String? {
        let lower = LedgerAmountInput.cents(draft.minYuan)
        let upper = LedgerAmountInput.cents(draft.maxYuan)
        if (!draft.minYuan.isEmpty && lower == nil) || (!draft.maxYuan.isEmpty && upper == nil) {
            return "请留空或填写大于零的金额，最多两位小数"
        }
        if let lower, let upper, lower > upper { return "最低金额不能超过最高金额" }
        return nil
    }

    private var allFilterCategories: [LedgerCategory] {
        CategoryCatalog.expenseCategories(custom: customCategories) + CategoryCatalog.incomeCategories(custom: customCategories)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("分类与类型") {
                    Picker("类型", selection: $draft.typeFilter) {
                        Text("全部类型").tag(TransactionType?.none)
                        ForEach(TransactionType.allCases) { type in
                            Text(type.displayLabel).tag(TransactionType?.some(type))
                        }
                    }

                    Picker("分类", selection: $draft.categoryId) {
                        Text("全部分类").tag(String?.none)
                        ForEach(allFilterCategories) { cat in
                            Text(cat.name).tag(String?.some(cat.id))
                        }
                    }
                }

                Section("标签与附件") {
                    if !availableTags.isEmpty {
                        Picker("标签", selection: $draft.tagName) {
                            Text("全部标签").tag(String?.none)
                            ForEach(availableTags) { tag in
                                Text("#\(tag.name)").tag(String?.some(tag.name))
                            }
                        }
                    }
                    Toggle("仅显示含票据附件的账单", isOn: $draft.hasAttachmentOnly)
                }

                Section("金额区间（元）") {
                    HStack {
                        TextField("最低金额", text: $draft.minYuan)
                            .focused($field, equals: .minimum)
                            .keyboardType(.decimalPad)
                        Text("至")
                            .foregroundStyle(.secondary)
                        TextField("最高金额", text: $draft.maxYuan)
                            .focused($field, equals: .maximum)
                            .keyboardType(.decimalPad)
                    }
                    if let rangeWarning { InputWarning(rangeWarning) }
                }

                Section {
                    Button("重置筛选") {
                        field = nil
                        draft = TransactionSearchFilter()
                    }
                    .disabled(!draft.isActive)
                } footer: {
                    Text("筛选范围为全部月份。点“应用”后更新明细。")
                }
            }
            .ledgerKeyboard($field, order: [.minimum, .maximum])
            .navigationTitle("筛选账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply(draft)
                        dismiss()
                    }
                    .disabled(rangeWarning != nil)
                }
            }
        }
    }
}
