import SwiftUI

enum LoanFilterMode: String, CaseIterable, Identifiable {
    case open = "待结清"
    case receivable = "待收回"
    case payable = "待归还"
    case settled = "已结清"

    var id: String { rawValue }
}

enum LoanViewMode: String, CaseIterable, Identifiable {
    case byRecord = "按笔"
    case byPerson = "按人"

    var id: String { rawValue }
}

/// 借还往来核心内容区（嵌入预算 Tab 的「借还」平面，与明细/预算/订阅页共享三层视觉家族）
struct LoansDashboardSections: View {
    @Environment(\.financeColors) private var financeColors
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    @Binding var filterMode: LoanFilterMode
    @Binding var viewMode: LoanViewMode
    @Binding var expandedRepaymentLoanIds: Set<String>
    @Binding var expandedPersonKeys: Set<String>

    let onOpenNewLoan: () -> Void
    let onRepayLoan: (LoanSnapshot) -> Void
    let onQuickSettleLoan: (LoanSnapshot) -> Void
    let onEditLoan: (LoanSnapshot) -> Void
    let onDeleteLoan: (LoanSnapshot) -> Void

    private var now: Date { Date() }

    private var metrics: LoanDashboardMetrics {
        LoanDashboardCalculator.computeDashboardMetrics(loans: ledgerStore.loans, now: now)
    }

    private var filteredLoans: [LoanSnapshot] {
        let base: [LoanSnapshot] = switch filterMode {
        case .open:
            ledgerStore.loans.filter { $0.status == .open }
        case .receivable:
            ledgerStore.loans.filter { $0.status == .open && $0.direction == .lend }
        case .payable:
            ledgerStore.loans.filter { $0.status == .open && $0.direction == .borrow }
        case .settled:
            ledgerStore.loans.filter { $0.status == .settled }
        }
        return LoanDashboardCalculator.sortLoansForDisplay(base, now: now)
    }

    private var counterpartyGroups: [LoanCounterpartyGroup] {
        LoanDashboardCalculator.groupByCounterparty(loans: filteredLoans, now: now)
    }

    var body: some View {
        let summary = metrics

        // 1. 三层 Hero 总览卡（净往来主角 + 逾期/到期微胶囊 + 待收/待还双列极浅底槽）
        Section {
            loanHeroCard(summary)
        } footer: {
            Text("借出/垫付、收回与借入/归还独立记账，不计入日常消费统计，也不占用月度预算。")
        }
        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        .listRowBackground(SummaryBackground())

        // 2. 空台账引导 或 筛选条 + 按笔/按人列表
        if ledgerStore.loans.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("暂无借还记录", systemImage: "arrow.left.arrow.right.circle")
                } description: {
                    Text("记录借给朋友、聚餐垫付或向他人借款，支持分笔核销、一键结清与按人汇总对账。")
                } actions: {
                    Button("新增借还记录", action: onOpenNewLoan)
                        .ledgerAction()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
        } else {
            Section {
                filterAndViewBar(summary)
            }
            .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
            .listRowBackground(Color.clear)

            if filteredLoans.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(emptyFilterTitle, systemImage: filterMode == .settled ? "checkmark.seal" : "checkmark.circle")
                    } description: {
                        Text(emptyFilterDescription)
                    } actions: {
                        if filterMode != .open && summary.openTotalCount > 0 {
                            Button("查看待结清") { filterMode = .open }
                                .buttonStyle(.bordered)
                        } else if filterMode == .open && summary.settledCount > 0 {
                            Button("查看已结清（\(summary.settledCount)）") { filterMode = .settled }
                                .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
            } else if viewMode == .byRecord {
                ForEach(filteredLoans) { loan in
                    loanRecordSection(loan)
                }
            } else {
                ForEach(counterpartyGroups) { group in
                    counterpartyGroupSection(group)
                }
            }
        }
    }

    // MARK: - 顶部三层 Hero 总览卡

    private func loanHeroCard(_ summary: LoanDashboardMetrics) -> some View {
        let hidden = preferences.privacyBlurEnabled
        let heroDotColor: Color = {
            if hidden { return accent }
            if summary.netBalanceCents > 0 { return financeColors.income }
            if summary.netBalanceCents < 0 { return financeColors.expense }
            return financeColors.loan
        }()
        let heroTitle: String = {
            if hidden { return "净往来余额" }
            if summary.netBalanceCents > 0 { return "净待收" }
            if summary.netBalanceCents < 0 { return "净待还" }
            return summary.openTotalCount > 0 ? "收支往来平衡" : "往来已结清"
        }()
        let heroAmountColor: Color = {
            if hidden { return .primary }
            if summary.netBalanceCents > 0 { return financeColors.income }
            if summary.netBalanceCents < 0 { return financeColors.expense }
            return .primary
        }()

        return VStack(alignment: .leading, spacing: 14) {
            // 第一层：净往来焦点 + 快捷记借还胶囊 + 逾期/到期提醒微胶囊
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(heroDotColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(heroTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(action: onOpenNewLoan) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                            Text("记借还")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(financeColors.loan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(financeColors.loan.opacity(0.11), in: Capsule())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                HeroAmountText(
                    cents: abs(summary.netBalanceCents),
                    privacyBlur: hidden,
                    wholeFont: .system(size: 36, weight: .bold, design: .rounded),
                    symbolFont: .system(size: 22, weight: .semibold, design: .rounded),
                    fractionFont: .system(size: 20, weight: .semibold, design: .rounded),
                    color: heroAmountColor
                )

                if !hidden {
                    if summary.overdueCount > 0 {
                        let extra = summary.dueSoonCount > 0 ? " · \(summary.dueSoonCount) 笔即将到期" : ""
                        heroStatusPill(
                            symbol: "exclamationmark.circle.fill",
                            text: "\(summary.overdueCount) 笔已逾期\(extra)",
                            tint: financeColors.budgetExceeded
                        )
                    } else if summary.dueSoonCount > 0 {
                        heroStatusPill(
                            symbol: "clock.badge.exclamationmark",
                            text: "\(summary.dueSoonCount) 笔 3 天内到期",
                            tint: financeColors.budgetWarning
                        )
                    } else if summary.openTotalCount > 0 {
                        heroStatusPill(
                            symbol: "checkmark.circle.fill",
                            text: "当前共 \(summary.openTotalCount) 笔待结清往来",
                            tint: financeColors.loan
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 第二层：极浅圆角双列底槽（待收总额 / 待还总额）
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        heroMetricCell(
                            title: "待收总额（\(summary.openReceivableCount) 笔）",
                            value: Formatters.formatCompactYuan(cents: summary.totalReceivableCents, privacyBlur: hidden),
                            color: hidden ? .primary : financeColors.income
                        )
                        Divider().opacity(0.6)
                        heroMetricCell(
                            title: "待还总额（\(summary.openPayableCount) 笔）",
                            value: Formatters.formatCompactYuan(cents: summary.totalPayableCents, privacyBlur: hidden),
                            color: hidden ? .primary : financeColors.expense
                        )
                    }
                } else {
                    HStack(spacing: 0) {
                        heroMetricCell(
                            title: "待收总额（\(summary.openReceivableCount) 笔）",
                            value: Formatters.formatCompactYuan(cents: summary.totalReceivableCents, privacyBlur: hidden),
                            color: hidden ? .primary : financeColors.income
                        )
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 0.5, height: 26)
                            .padding(.horizontal, 12)
                            .accessibilityHidden(true)
                        heroMetricCell(
                            title: "待还总额（\(summary.openPayableCount) 笔）",
                            value: Formatters.formatCompactYuan(cents: summary.totalPayableCents, privacyBlur: hidden),
                            color: hidden ? .primary : financeColors.expense
                        )
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func heroStatusPill(symbol: String, text: String, tint: Color) -> some View {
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

    private func heroMetricCell(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 筛选胶囊与按笔/按人切换条

    private func filterAndViewBar(_ summary: LoanDashboardMetrics) -> some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(LoanFilterMode.allCases) { mode in
                        let selected = filterMode == mode
                        let count = filterCount(for: mode, summary: summary)
                        Button {
                            if reduceMotion {
                                filterMode = mode
                            } else {
                                withAnimation(.snappy(duration: 0.2)) {
                                    filterMode = mode
                                }
                            }
                        } label: {
                            HStack(spacing: 3.5) {
                                Text(mode.rawValue)
                                if count > 0 {
                                    Text("\(count)")
                                        .monospacedDigit()
                                        .opacity(selected ? 0.9 : 0.7)
                                }
                            }
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                selected ? accent.opacity(0.14) : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? accent : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 按笔 / 按人紧凑切换器
            HStack(spacing: 2) {
                ForEach(LoanViewMode.allCases) { mode in
                    let active = viewMode == mode
                    Button {
                        if reduceMotion {
                            viewMode = mode
                        } else {
                            withAnimation(.snappy(duration: 0.2)) {
                                viewMode = mode
                            }
                        }
                    } label: {
                        Text(mode.rawValue)
                            .font(.caption2.weight(active ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(active ? Color(.systemBackground) : Color.clear, in: Capsule())
                            .foregroundStyle(active ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
    }

    private func filterCount(for mode: LoanFilterMode, summary: LoanDashboardMetrics) -> Int {
        switch mode {
        case .open: return summary.openTotalCount
        case .receivable: return summary.openReceivableCount
        case .payable: return summary.openPayableCount
        case .settled: return summary.settledCount
        }
    }

    private var emptyFilterTitle: String {
        switch filterMode {
        case .open: return "所有往来均已结清"
        case .receivable: return "暂无待收回款项"
        case .payable: return "暂无待归还款项"
        case .settled: return "暂无已结清记录"
        }
    }

    private var emptyFilterDescription: String {
        switch filterMode {
        case .open: return "当前没有未结清的借款或垫付记录。"
        case .receivable: return "目前没有人欠你待收回的款项。"
        case .payable: return "目前没有需要归还他人的借款。"
        case .settled: return "全额核销后的借还记录会归档显示在这里。"
        }
    }

    // MARK: - 按笔卡片

    private func loanRecordSection(_ loan: LoanSnapshot) -> some View {
        let reps = ledgerStore.repayments(for: loan.uid)
        let isExpanded = expandedRepaymentLoanIds.contains(loan.uid)

        return Section {
            loanCardBody(loan: loan, repayments: reps, compactHeader: false)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if reps.isEmpty {
                        Button(role: .destructive) {
                            onDeleteLoan(loan)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                    Button {
                        onEditLoan(loan)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    .tint(.blue)
                }

            if !reps.isEmpty {
                repaymentHistoryRows(loan: loan, repayments: reps, isExpanded: isExpanded)
            }
        }
    }

    private func loanCardBody(
        loan: LoanSnapshot,
        repayments: [TransactionSnapshot],
        compactHeader: Bool
    ) -> some View {
        let hidden = preferences.privacyBlurEnabled
        let isOpen = loan.status == .open
        let directionTint: Color = loan.direction == .lend ? financeColors.income : financeColors.expense
        let activeTint: Color = isOpen ? directionTint : .secondary
        let urgency = LoanDashboardCalculator.dueUrgency(for: loan, now: now)
        let dueText = LoanDashboardCalculator.dueBadgeText(for: urgency, dueAt: loan.dueAt)
        let repaid = LoanDashboardCalculator.repaidCents(for: loan)
        let ratio = LoanDashboardCalculator.repaidRatio(for: loan)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 11) {
                if !compactHeader {
                    counterpartyAvatar(name: loan.counterparty, tint: activeTint, isSettled: !isOpen)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if !compactHeader {
                            Text(loan.counterparty)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }

                        if isOpen {
                            Text(loan.direction == .lend ? "借出" : "借入")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(directionTint.opacity(0.12), in: Capsule())
                                .foregroundStyle(directionTint)
                            if loan.linkedExpenseUid != nil {
                                Text("垫付")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(financeColors.loan.opacity(0.12), in: Capsule())
                                    .foregroundStyle(financeColors.loan)
                            }
                        } else {
                            Text(loan.direction == .lend ? "借出 · 已结清" : "借入 · 已结清")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 1.5)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(formatShortDate(loan.createdAt))
                        if !loan.note.isEmpty {
                            Text("·")
                            Text(loan.note)
                        } else if !loan.paymentMethod.isEmpty {
                            Text("·")
                            Text(loan.paymentMethod)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(Formatters.formatCompactYuan(
                        cents: isOpen ? loan.remainingCents : loan.principalCents,
                        privacyBlur: hidden
                    ))
                    .font(.system(.callout, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(hidden ? .primary : activeTint)

                    if let dueText, isOpen {
                        let dueColor: Color = {
                            if urgency.isOverdue { return financeColors.budgetExceeded }
                            if urgency.isDueSoonOrToday { return financeColors.budgetWarning }
                            return .secondary
                        }()
                        Text(dueText)
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(dueColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(dueColor.opacity(urgency.isOverdue || urgency.isDueSoonOrToday ? 0.12 : 0.07), in: Capsule())
                    } else if isOpen && repaid > 0 {
                        Text("原额 \(Formatters.formatCompactYuan(cents: loan.principalCents, privacyBlur: hidden))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            // 还款进度条（已还部分金额或未结清时清晰呈现）
            if isOpen && !hidden {
                VStack(spacing: 5) {
                    BudgetProgressBar(progress: ratio, tint: directionTint, height: 5.5)
                    HStack {
                        let verb = loan.direction == .lend ? "已收回" : "已归还"
                        Text("\(verb) \(Formatters.formatCompactYuan(cents: repaid)) · \(Int((ratio * 100).rounded()))%")
                        Spacer()
                        Text("原金额 \(Formatters.formatCompactYuan(cents: loan.principalCents))")
                    }
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }

            // 轻量操作条（未结清态：记一笔还款 + 一键结清 + 编辑/删除菜单）
            if isOpen {
                HStack(spacing: 8) {
                    Button {
                        onRepayLoan(loan)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                                .font(.caption)
                            Text(loan.direction == .lend ? "记对方还款" : "记我归还")
                                .font(.caption.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7.5)
                        .background(directionTint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .foregroundStyle(directionTint)
                    }
                    .buttonStyle(.plain)

                    Button {
                        onQuickSettleLoan(loan)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.caption)
                            Text("一键结清")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7.5)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button("编辑往来信息", systemImage: "pencil") {
                            onEditLoan(loan)
                        }
                        if repayments.isEmpty {
                            Button("删除该记录", systemImage: "trash", role: .destructive) {
                                onDeleteLoan(loan)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 30)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func repaymentHistoryRows(
        loan: LoanSnapshot,
        repayments: [TransactionSnapshot],
        isExpanded: Bool
    ) -> some View {
        let totalRepaid = repayments.reduce(Int64(0)) { $0 + $1.amountCents }
        let hidden = preferences.privacyBlurEnabled

        Button {
            let toggle = {
                if isExpanded {
                    expandedRepaymentLoanIds.remove(loan.uid)
                } else {
                    expandedRepaymentLoanIds.insert(loan.uid)
                }
            }
            if reduceMotion { toggle() } else { withAnimation(.snappy(duration: 0.2), toggle) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("已核销 \(repayments.count) 笔（共 \(Formatters.formatCompactYuan(cents: totalRepaid, privacyBlur: hidden))）")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if isExpanded {
            ForEach(repayments) { rep in
                HStack(spacing: 10) {
                    Circle()
                        .fill(financeColors.loan.opacity(0.45))
                        .frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rep.merchantNote.isEmpty ? rep.type.displayLabel : rep.merchantNote)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                        HStack(spacing: 5) {
                            Text(Formatters.formatDateKey(date: rep.timestamp))
                            if !rep.paymentMethod.isEmpty {
                                Text("·")
                                Text(rep.paymentMethod)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Formatters.formatCompactYuan(cents: rep.amountCents, privacyBlur: hidden))
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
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

    // MARK: - 按人轧差汇总卡片

    private func counterpartyGroupSection(_ group: LoanCounterpartyGroup) -> some View {
        let hidden = preferences.privacyBlurEnabled
        let expanded = expandedPersonKeys.contains(group.key)
        let netColor: Color = {
            if hidden { return .primary }
            if group.netCents > 0 { return financeColors.income }
            if group.netCents < 0 { return financeColors.expense }
            return .secondary
        }()
        let netHeadline: String = {
            if group.openCount == 0 { return "已全部结清" }
            if group.netCents > 0 { return "净欠你 \(Formatters.formatCompactYuan(cents: group.netCents, privacyBlur: hidden))" }
            if group.netCents < 0 { return "你净欠 \(Formatters.formatCompactYuan(cents: abs(group.netCents), privacyBlur: hidden))" }
            return "双方往来已抵消"
        }()

        return Section {
            Button {
                let toggle = {
                    if expanded {
                        expandedPersonKeys.remove(group.key)
                    } else {
                        expandedPersonKeys.insert(group.key)
                    }
                }
                if reduceMotion { toggle() } else { withAnimation(.snappy(duration: 0.22), toggle) }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 11) {
                        counterpartyAvatar(
                            name: group.counterparty,
                            tint: group.openCount == 0 ? .secondary : (group.netCents >= 0 ? financeColors.income : financeColors.expense),
                            isSettled: group.openCount == 0
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(group.counterparty)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if group.overdueCount > 0 {
                                    Text("\(group.overdueCount) 笔逾期")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(financeColors.budgetExceeded.opacity(0.12), in: Capsule())
                                        .foregroundStyle(financeColors.budgetExceeded)
                                }
                            }
                            Text(group.openCount > 0 ? "\(group.openCount) 笔未结清" : "\(group.settledCount) 笔已结清")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 6)

                        VStack(alignment: .trailing, spacing: 3) {
                            Text(netHeadline)
                                .font(.system(.subheadline, design: .rounded).weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(netColor)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                    }

                    if group.receivableCents > 0 && group.payableCents > 0 {
                        HStack(spacing: 10) {
                            Text("待收 \(Formatters.formatCompactYuan(cents: group.receivableCents, privacyBlur: hidden))")
                                .foregroundStyle(hidden ? .secondary : financeColors.income)
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text("待还 \(Formatters.formatCompactYuan(cents: group.payableCents, privacyBlur: hidden))")
                                .foregroundStyle(hidden ? .secondary : financeColors.expense)
                        }
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                ForEach(group.loans) { loan in
                    let reps = ledgerStore.repayments(for: loan.uid)
                    loanCardBody(loan: loan, repayments: reps, compactHeader: true)
                }
            }
        }
    }

    // MARK: - 辅助视觉组件

    private func counterpartyAvatar(name: String, tint: Color, isSettled: Bool) -> some View {
        let initial = LoanDashboardCalculator.avatarInitial(for: name)
        return ZStack {
            Circle()
                .fill(isSettled ? Color.primary.opacity(0.065) : tint.opacity(0.14))
                .frame(width: 38, height: 38)
                .overlay {
                    Circle()
                        .strokeBorder(isSettled ? Color.primary.opacity(0.08) : tint.opacity(0.24), lineWidth: 0.5)
                }
            Text(initial)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(isSettled ? .secondary : tint)
        }
        .accessibilityHidden(true)
    }

    private func formatShortDate(_ date: Date) -> String {
        let cal = Calendar.current
        let y = cal.component(.year, from: date)
        let m = cal.component(.month, from: date)
        let d = cal.component(.day, from: date)
        let curYear = cal.component(.year, from: now)
        return y == curYear ? "\(m)月\(d)日" : "\(y)/\(m)/\(d)"
    }
}

// MARK: - 编辑借还信息 Sheet（称呼 / 约定还款日 / 备注 / 删除）

struct LoanEditMetadataSheet: View {
    private enum Field: Hashable { case counterparty, note }
    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss

    let loan: LoanSnapshot
    let canDelete: Bool
    let onSave: (String, Date?, String) throws -> Void
    let onDelete: () -> Void

    @State private var counterparty: String = ""
    @State private var hasDueDate: Bool = false
    @State private var dueDate: Date = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
    @State private var note: String = ""
    @State private var errorMessage: String?
    @State private var showDeleteConfirm: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("对象与备注") {
                    HStack(spacing: 10) {
                        Image(systemName: "person")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        TextField("对方姓名或称呼", text: $counterparty)
                            .focused($focusedField, equals: .counterparty)
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "note.text")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        TextField("备注（如：聚餐垫付、借款事由）", text: $note)
                            .focused($focusedField, equals: .note)
                    }
                }

                Section {
                    Toggle("设置约定还款日", isOn: $hasDueDate)
                    if hasDueDate {
                        DatePicker("约定日期", selection: $dueDate, displayedComponents: [.date])
                    }
                } header: {
                    Text("期限提醒")
                } footer: {
                    Text("设置约定还款日后，将在借还列表与顶部总览卡自动展示到期倒计时与逾期预警。")
                }

                if let errorMessage {
                    Section {
                        InputWarning(errorMessage)
                    }
                }

                if canDelete {
                    Section {
                        Button("删除该借还记录", role: .destructive) {
                            showDeleteConfirm = true
                        }
                        .frame(maxWidth: .infinity)
                    } footer: {
                        Text("仅无归还核销记录的借还支持直接删除，原借还流水将同步移入回收站。")
                    }
                }
            }
            .ledgerKeyboard($focusedField, order: [.counterparty, .note])
            .navigationTitle("编辑借还信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        focusedField = nil
                        errorMessage = nil
                        do {
                            try onSave(counterparty, hasDueDate ? dueDate : nil, note)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(counterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("删除「\(loan.counterparty)」的借还记录？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除并移入回收站", role: .destructive) {
                    dismiss()
                    onDelete()
                }
                Button("取消", role: .cancel) {}
            }
            .onAppear {
                counterparty = loan.counterparty
                if let due = loan.dueAt {
                    hasDueDate = true
                    dueDate = due
                }
                note = loan.note
            }
        }
    }
}

// MARK: - 精修分笔还款 Sheet

struct LoanRepaymentSheet: View {
    private enum Field: Hashable { case amount, note }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors

    let loan: LoanSnapshot
    let paymentMethods: [String]
    let onSubmit: (Int64, String, String, Date) throws -> Void

    @State private var submitError: String?
    @State private var amountText: String = ""
    @State private var paymentMethod: String = ""
    @State private var note: String = ""
    @State private var date: Date = Date()

    private var validAmount: Int64? {
        guard let cents = LedgerAmountInput.cents(amountText), cents <= loan.remainingCents else { return nil }
        return cents
    }

    var body: some View {
        let tint: Color = loan.direction == .lend ? financeColors.income : financeColors.expense
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 6) {
                        Text("¥")
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        TextField("输入本次金额", text: $amountText)
                            .focused($field, equals: .amount)
                            .keyboardType(.decimalPad)
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                    }
                    .padding(.vertical, 4)

                    if !amountText.isEmpty && validAmount == nil {
                        InputWarning("请输入大于零且不超过剩余未结的金额，最多两位小数")
                    }
                    if let submitError { InputWarning(submitError) }

                    HStack {
                        Text("当前剩余未结 \(Formatters.formatYuan(cents: loan.remainingCents))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer()
                        Button("填入全额尾款") {
                            field = nil
                            amountText = Formatters.centsToInputString(loan.remainingCents)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                    }
                } header: {
                    Text(loan.direction == .lend ? "收回金额" : "归还金额")
                }

                Section("详情") {
                    Picker("支付方式", selection: $paymentMethod) {
                        Text("未选择").tag("")
                        ForEach((paymentMethods + [paymentMethod]).filter { !$0.isEmpty }.uniquedNames, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    DatePicker("日期", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    TextField("备注", text: $note)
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
                    .fontWeight(.semibold)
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
