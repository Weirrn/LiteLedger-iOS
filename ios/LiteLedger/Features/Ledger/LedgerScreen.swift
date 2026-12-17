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
    let onCopyTransaction: (TransactionSnapshot) -> Void
    let onSelectTransaction: (TransactionSnapshot, Bool) -> Void
    let onRequestRefund: (TransactionSnapshot) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var filter = TransactionSearchFilter()
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var compactActions = false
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

    var body: some View {
        let filteredList = displayedTransactions
        let dayGroups = LedgerCalculator.groupByDay(transactions: filteredList)
        List {
            if !filter.isActive {
                Section {
                    monthHeroCard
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
                            Button("导入账单", action: onOpenImportBills)
                                .buttonStyle(.bordered)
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
                            .listRowBackground(rowBackground(for: tx))
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                transactionActions(tx)
                            }
                            .contextMenu {
                                if tx.type == .expense || tx.type == .income {
                                    Button("再记一笔", systemImage: "doc.on.doc") {
                                        onCopyTransaction(tx)
                                    }
                                }
                                transactionActions(tx)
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
        .listSectionSpacing(14)
        .onScrollGeometryChange(for: Int.self) { geometry in
            Int(max(0, geometry.contentOffset.y + geometry.contentInsets.top) / 60)
        } action: { old, new in
            compactActions = new > old && new >= 2
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !searchFocused {
                recordActions
            }
        }
        .navigationTitle("明细")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $filter.query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索对象、备注、分类或标签")
        .searchFocused($searchFocused)
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                if filter.isActive { privacyButton }
                Button {
                    searchFocused = false
                    showFilterSheet = true
                } label: {
                    Label("高级筛选", systemImage: filter.hasAdvancedConditions ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                }
            }
            QuickRecordToolbarMenu(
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

    private var privacyButton: some View {
        Button {
            preferences.privacyBlurEnabled.toggle()
            ledgerStore.syncWidgetSnapshot()
        } label: {
            Label(preferences.privacyBlurEnabled ? "显示金额" : "隐藏金额",
                  systemImage: preferences.privacyBlurEnabled ? "eye.slash" : "eye")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .frame(minWidth: 44, minHeight: 44)
    }

    private var recordActions: some View {
        HStack(spacing: 8) {
            Button(action: onOpenQuickRecord) {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    if !compactActions { Text("记一笔") }
                }
                .frame(minWidth: 22, minHeight: 30)
            }
            .ledgerAction()
            .accessibilityLabel("记一笔")
            .contextMenu {
                Button("模板快记", systemImage: "bolt.fill", action: onOpenTemplates)
                Button("记借还", systemImage: "arrow.left.arrow.right", action: onOpenLoanRecord)
                Button("识图", systemImage: "doc.viewfinder", action: onOpenScanReceipt)
            }
            if !compactActions {
                Button(action: onOpenScanReceipt) {
                    Label("识图", systemImage: "doc.viewfinder")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 22, minHeight: 30)
                }
                .ledgerAction(prominent: false)
            }
        }
        .font(.headline)
        .controlSize(.large)
        .groupedLedgerActions()
        .padding(.vertical, 6)
        .animation(reduceMotion ? nil : .snappy, value: compactActions)
    }

    private var monthHeroCard: some View {
        let summary = self.summary
        let hidden = preferences.privacyBlurEnabled
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                MonthNavigator(year: $selectedYear, month: $selectedMonth)
                Spacer()
                privacyButton
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(isViewingCurrentMonth ? "本月净支出" : "月度净支出")
                    if summary.refundCents > 0 && !hidden {
                        Text("已扣退款 \(Formatters.formatCompactYuan(cents: summary.refundCents))")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                HeroAmountText(cents: summary.netExpenseCents, privacyBlur: hidden)
                    .contentTransition(.numericText())
                    .animation(reduceMotion || hidden ? nil : .snappy, value: monthKey)
            }
            layout {
                monthMetric("收入", cents: summary.incomeCents, color: financeColors.income)
                monthMetric("收支差额", cents: summary.netBalanceCents, color: .primary)
            }
            Divider()
            Button(action: onOpenBudgetTab) {
                VStack(spacing: 7) {
                    HStack {
                        if let remaining = summary.budgetRemainingCents {
                            let label = remaining < 0 && !hidden ? "预算超支" : "剩余预算"
                            Text("\(label) \(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: hidden))")
                            Spacer()
                            if !hidden {
                                Text("已用 \(Int(summary.budgetRatio * 100))%")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("设置月度预算").foregroundStyle(.tint)
                            Spacer()
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    if summary.budgetRemainingCents != nil && !hidden {
                        BudgetProgressBar(progress: summary.budgetRatio, tint: budgetColor(for: summary.budgetRatio), height: 6)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func monthMetric(_ title: String, cents: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func budgetColor(for ratio: Double) -> Color {
        if ratio > 1.0 { return financeColors.budgetExceeded }
        if ratio >= 0.8 { return financeColors.budgetWarning }
        return financeColors.budgetHealthy
    }

    private func rowBackground(for tx: TransactionSnapshot) -> Color {
        if case .remove(let snapshot) = ledgerStore.toastMessage?.undo, snapshot.uid == tx.uid {
            return Color.accentColor.opacity(0.12)
        }
        return Color(.secondarySystemGroupedBackground)
    }

    @ViewBuilder
    private func transactionActions(_ tx: TransactionSnapshot) -> some View {
        Button(role: .destructive) {
            deleteTransaction(tx)
        } label: {
            Label("删除", systemImage: "trash")
        }
        if tx.type == .expense || tx.type == .income || tx.type == .refund {
            Button("编辑", systemImage: "pencil") { onSelectTransaction(tx, true) }
                .tint(.blue)
        }
        if tx.type == .expense {
            Button("退款", systemImage: "arrow.uturn.backward") { onRequestRefund(tx) }
                .tint(financeColors.refund)
        }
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
