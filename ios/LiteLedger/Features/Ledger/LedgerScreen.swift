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
    @Environment(\.ledgerAccent) private var accent

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    @Binding var selectedYear: Int
    @Binding var selectedMonth: Int

    let onOpenImportBills: () -> Void
    let onOpenTemplates: () -> Void
    let onOpenLoanRecord: () -> Void
    let onOpenRecurring: () -> Void
    let onOpenBudgetTab: () -> Void
    var onOpenTrash: () -> Void = {}
    let onCopyTransaction: (TransactionSnapshot) -> Void
    let onSelectTransaction: (TransactionSnapshot, Bool) -> Void
    let onRequestRefund: (TransactionSnapshot) -> Void
    var autoAccountingCoordinator: AutoAccountingCoordinator? = nil
    var onOpenAutoAccountingBatch: () -> Void = {}
    var onOpenAutoAccountingSettings: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.bottomBarController) private var bottomBarController
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var filter = TransactionSearchFilter()
    @State private var searching = false
    @State private var headerScroll = HeaderScrollState()
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                let hay = "\(tx.merchant) \(tx.merchantName) \(tx.transactionContent) \(tx.fundingSource) \(tx.merchantNote) \(tx.counterparty) \(tx.paymentMethod) \(catName) \(tagsText)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    var body: some View {
        let totals = summary
        let filteredList = displayedTransactions
        let dayGroups = LedgerCalculator.groupByDay(transactions: filteredList)
        List {
            if !filter.isActive {
                Section {
                    monthHeroCard(totals)
                }
                .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                .listRowBackground(SummaryBackground())

                if let autoCoord = autoAccountingCoordinator,
                   (autoCoord.showProgressBanner && autoCoord.progress.isActive)
                    || !autoCoord.pendingTasks.isEmpty
                    || (autoCoord.settings.isEnabled && autoCoord.authorizationStatus.needsAttention) {
                    Section {
                        AutoAccountingLedgerBanner(
                            coordinator: autoCoord,
                            preferences: preferences,
                            onOpenBatchConfirm: onOpenAutoAccountingBatch,
                            onOpenAutoAccountingSettings: onOpenAutoAccountingSettings
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                }

                if !ledgerStore.pendingRecurringItems.isEmpty {
                    Section {
                        pendingRecurringBanner(ledgerStore.pendingRecurringItems)
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                }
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
        .observeBottomBarScroll(for: .ledger)
        .observeHeaderScroll($headerScroll, enterCompact: 120, exitCompact: 72)
        .onChange(of: searchFocused) { _, focused in
            bottomBarController?.isHiddenForKeyboard = focused
        }
        .onDisappear {
            bottomBarController?.isHiddenForKeyboard = false
        }
        .scrollDismissesKeyboard(.immediately)
        .adaptiveHeader(scrolled: headerScroll.isScrolled, hideQuickEntry: searching) {
            filterButton
            if searching {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("搜索账单", text: $filter.query)
                        .font(.subheadline)
                        .accessibilityHint("搜索商家、交易内容、资金来源等")
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { searchFocused = false }
                        .task {
                            await Task.yield()
                            if !Task.isCancelled { searchFocused = true }
                        }
                    if !filter.query.isEmpty {
                        Button { filter.query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: LedgerBarLayout.controlVisual)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, filter.query.isEmpty ? 12 : 4)
                .frame(maxWidth: .infinity, minHeight: LedgerBarLayout.controlVisual, maxHeight: LedgerBarLayout.controlVisual)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .ledgerGlassSurface(shape: Capsule(), opaque: opaque, interactive: false)
                .transition(.opacity)

                LedgerGlassCircleButton(symbol: "xmark", weight: .semibold, accessibilityLabel: "退出搜索") {
                    searchFocused = false
                    filter.query = ""
                    searching = false
                }
            } else {
                if filter.isActive {
                    Button {
                        showFilterSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text("全部月份")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: LedgerBarLayout.hitHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    MonthNavigator(
                        year: $selectedYear,
                        month: $selectedMonth,
                        summary: headerScroll.isCompact
                            ? PeriodSummary(label: "净支", cents: totals.netExpenseCents, hidden: preferences.privacyBlurEnabled)
                            : nil
                    )
                }
                LedgerGlassCapsuleGroup {
                    Button { searching = true } label: {
                        LedgerGlassBarIcon(symbol: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索账单")
                    QuickRecordToolbarMenu(
                        onImportBills: onOpenImportBills,
                        onOpenTemplates: onOpenTemplates,
                        onRecordLoan: onOpenLoanRecord,
                        onOpenRecurring: onOpenRecurring,
                        hidden: preferences.privacyBlurEnabled,
                        togglePrivacy: togglePrivacy,
                        pendingRecurringCount: ledgerStore.pendingRecurringItems.count,
                        trashCount: ledgerStore.trashedTransactions.count,
                        onOpenTrash: onOpenTrash
                    )
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: searching)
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

    private var filterButton: some View {
        let active = filter.hasAdvancedConditions
        return Button {
            searchFocused = false
            showFilterSheet = true
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .symbolRenderingMode(.monochrome)
                .font(.system(size: 16.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? accent : Color(.label))
                .frame(width: LedgerBarLayout.controlVisual, height: LedgerBarLayout.controlVisual)
                .ledgerGlassSurface(shape: Circle(), opaque: opaque, interactive: true, tint: active ? accent : nil)
                .overlay(alignment: .topTrailing) {
                    if active {
                        Circle()
                            .fill(accent)
                            .frame(width: 6.5, height: 6.5)
                            .offset(x: -5.5, y: 5.5)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: LedgerBarLayout.controlVisual, height: LedgerBarLayout.hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("高级筛选")
        .accessibilityValue(active ? "已启用" : "未启用")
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

    // MARK: - 到期待确认周期账单轻提示横幅

    private func pendingRecurringBanner(_ items: [PendingRecurringSnapshot]) -> some View {
        let totalCents = items.reduce(Int64(0)) { $0 + $1.amountCents }
        let hidden = preferences.privacyBlurEnabled
        let headline: String = {
            if items.count == 1, let only = items.first {
                return "周期账单「\(only.title)」待确认"
            }
            return "\(items.count) 笔周期账单待确认"
        }()

        return Button(action: onOpenRecurring) {
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .fill(financeColors.budgetWarning.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(financeColors.budgetWarning)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("预计支出 \(Formatters.formatCompactYuan(cents: totalCents, privacyBlur: hidden)) · 核对金额后再计入明细")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text("去确认")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(accent.opacity(0.11), in: Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 优雅月度总览卡

    private var isViewingCurrentMonth: Bool {
        let comps = Calendar.current.dateComponents([.year, .month], from: Date())
        return comps.year == selectedYear && comps.month == selectedMonth
    }

    private var heroTitleText: String {
        isViewingCurrentMonth ? "本月净支出" : "\(selectedMonth)月净支出"
    }

    private func togglePrivacy() {
        preferences.privacyBlurEnabled.toggle()
        ledgerStore.syncWidgetSnapshot()
    }

    private var privacyButton: some View {
        let hidden = preferences.privacyBlurEnabled
        return Button(action: togglePrivacy) {
            Image(systemName: hidden ? "eye.slash" : "eye")
                .symbolRenderingMode(.monochrome)
                .font(.system(size: 14.5, weight: hidden ? .semibold : .medium))
                .foregroundStyle(hidden ? accent : Color.secondary)
                .frame(width: 32, height: 32)
                .background(
                    (hidden ? accent.opacity(0.12) : Color.primary.opacity(0.055)),
                    in: Circle()
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
    }

    private func monthHeroCard(_ summary: MonthSummaryMetrics) -> some View {
        let hidden = preferences.privacyBlurEnabled
        let balancePrefix = (!hidden && summary.netBalanceCents > 0) ? "+" : ""
        let balanceColor: Color = (!hidden && summary.netBalanceCents < 0) ? financeColors.expense : .primary

        return VStack(alignment: .leading, spacing: 14) {
            // 第一层：明确的主指标标识 + 主角大金额 + 轻量化退款脚注
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(heroTitleText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    privacyButton
                }

                HeroAmountText(
                    cents: summary.netExpenseCents,
                    privacyBlur: hidden,
                    wholeFont: .system(size: 36, weight: .bold, design: .rounded),
                    symbolFont: .system(size: 22, weight: .semibold, design: .rounded),
                    fractionFont: .system(size: 20, weight: .semibold, design: .rounded)
                )
                .contentTransition(.numericText())
                .animation(reduceMotion || hidden ? nil : .snappy, value: monthKey)

                if summary.refundCents > 0 && !hidden {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("已抵扣退款 \(Formatters.formatCompactYuan(cents: summary.refundCents))")
                            .font(.caption2.weight(.medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(financeColors.refund)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(financeColors.refund.opacity(0.11), in: Capsule())
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 第二层：克制收纳的收支对照底槽
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        monthMetric("收入", value: Formatters.formatCompactYuan(cents: summary.incomeCents, privacyBlur: hidden), color: financeColors.income)
                        Divider().opacity(0.6)
                        monthMetric("收支差额", value: "\(balancePrefix)\(Formatters.formatCompactYuan(cents: summary.netBalanceCents, privacyBlur: hidden))", color: balanceColor)
                    }
                } else {
                    HStack(spacing: 0) {
                        monthMetric("收入", value: Formatters.formatCompactYuan(cents: summary.incomeCents, privacyBlur: hidden), color: financeColors.income)
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 0.5, height: 26)
                            .padding(.horizontal, 12)
                            .accessibilityHidden(true)
                        monthMetric("收支差额", value: "\(balancePrefix)\(Formatters.formatCompactYuan(cents: summary.netBalanceCents, privacyBlur: hidden))", color: balanceColor)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            // 第三层：紧凑预算状态栏
            Button(action: onOpenBudgetTab) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        if let remaining = summary.budgetRemainingCents {
                            let isExceeded = remaining < 0 && !hidden
                            Text(isExceeded ? "预算超支" : "剩余预算")
                                .font(.footnote)
                                .foregroundStyle(isExceeded ? financeColors.budgetExceeded : .secondary)
                            Text(Formatters.formatCompactYuan(cents: abs(remaining), privacyBlur: hidden))
                                .font(.system(.footnote, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(isExceeded ? financeColors.budgetExceeded : .primary)
                            Spacer(minLength: 4)
                            if !hidden {
                                Text("已用 \(Int(summary.budgetRatio * 100))%")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Image(systemName: "chart.pie")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                            Text(isViewingCurrentMonth ? "设置本月预算" : "设置\(selectedMonth)月预算")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.tint)
                            Spacer()
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    if summary.budgetRemainingCents != nil && !hidden {
                        BudgetProgressBar(progress: summary.budgetRatio, tint: budgetColor(for: summary.budgetRatio), height: 5.5)
                    }
                }
                .padding(.top, 2)
                .frame(minHeight: summary.budgetRemainingCents != nil ? 38 : 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func monthMetric(_ title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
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
        if case .removeBatch(let snapshots) = ledgerStore.toastMessage?.undo,
           snapshots.contains(where: { $0.uid == tx.uid }) {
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
