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

    // MARK: - 紧凑型月度总览卡

    private var monthHeroCard: some View {
        let summary = self.summary
        let budgetBarColor = budgetColor(for: summary.budgetRatio)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))

        return VStack(alignment: .leading, spacing: 10) {
            MonthNavigator(year: $selectedYear, month: $selectedMonth)

            // 主指标：月度净支出
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("月度净支出")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if summary.refundCents > 0 {
                        Text("已抵减退款 \(Formatters.formatCompactYuan(cents: summary.refundCents, privacyBlur: preferences.privacyBlurEnabled))")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(financeColors.refundContainer, in: Capsule())
                            .foregroundStyle(financeColors.refund)
                            .lineLimit(1)
                    }
                }

                Text(Formatters.formatYuan(cents: summary.netExpenseCents, privacyBlur: preferences.privacyBlurEnabled))
                    .ledgerAmount()
                    .foregroundStyle(.primary)
            }

            // 次级指标：收入与收支差额。差额不代表银行账户余额。
            layout {
                compactMetric("收入", cents: summary.incomeCents, color: financeColors.income)
                compactMetric("收支差额", cents: summary.netBalanceCents,
                              color: summary.netBalanceCents >= 0 ? financeColors.income : financeColors.expense)
            }

            Divider()

            // 预算快捷条（紧凑排布，保留舒适点击区域）
            Button(action: onOpenBudgetTab) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if let remaining = summary.budgetRemainingCents, summary.totalBudgetLimitCents != nil {
                            Text(remaining < 0
                                 ? "预算已超支 \(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: preferences.privacyBlurEnabled))"
                                 : "剩余预算 \(Formatters.formatCompactYuan(cents: remaining, privacyBlur: preferences.privacyBlurEnabled))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(budgetBarColor)
                                .monospacedDigit()
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let daily = summary.dailyAvailableCents {
                                Text("日均可用 \(Formatters.formatCompactYuan(cents: daily, privacyBlur: preferences.privacyBlurEnabled))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        } else {
                            Text("设置月度预算")
                                .font(.caption.weight(.medium))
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
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 快捷操作栏（清晰居中图标 + 文字）
            layout {
                Button(action: onOpenQuickRecord) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                        Text("记一笔")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .ledgerAction()

                Button(action: onOpenScanReceipt) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.viewfinder")
                        Text("识图")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .ledgerAction(prominent: false)
            }
            .font(.subheadline.weight(.semibold))
            .controlSize(.regular)
            .groupedLedgerActions()
        }
    }

    private func compactMetric(_ title: String, cents: Int64, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
