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

    private var monthKey: String {
        Formatters.formatMonthKey(year: selectedYear, month: selectedMonth)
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
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                } else {
                    Button(action: onOpenNewLoan) {
                        Label("记借还", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(item: $editingBudgetItem) { item in
            BudgetEditSheet(
                title: item.title,
                currentLimitCents: item.limitCents,
                onSave: { newCents in
                    ledgerStore.upsertBudget(monthKey: monthKey, categoryId: item.categoryId, monthlyLimitCents: newCents)
                    ledgerStore.showToast(newCents > 0 ? "已更新「\(item.title)」预算" : "已清除「\(item.title)」预算")
                }
            )
            .presentationDetents([.height(290)])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $repayingLoan) { loan in
            LoanRepaymentSheet(
                loan: loan,
                paymentMethods: preferences.paymentMethods,
                onSubmit: { amountCents, payMethod, note, date in
                    do {
                        try ledgerStore.recordLoanRepayment(
                            loanUid: loan.uid,
                            repayCents: amountCents,
                            timestamp: date,
                            paymentMethod: payMethod,
                            note: note
                        )
                        ledgerStore.showToast(loan.direction == .lend ? "已记录收回借款" : "已记录归还借款")
                    } catch {
                        ledgerStore.showToast(error.localizedDescription)
                    }
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - 预算区域

    @ViewBuilder
    private var budgetSections: some View {
        Section {
            HStack {
                Button { shiftMonth(-1) } label: {
                    Image(systemName: "chevron.left.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
                Text(Formatters.formatMonthTitle(year: selectedYear, month: selectedMonth))
                    .font(.headline)
                Spacer()
                Button { shiftMonth(1) } label: {
                    Image(systemName: "chevron.right.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: insights.isPaceWarning ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(insights.isProjectedOverspend ? financeColors.budgetExceeded : (insights.isPaceWarning ? financeColors.budgetWarning : financeColors.budgetHealthy))
                    Text(insights.paceStatusTitle)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let mom = insights.samePeriodLastMonthDeltaPercent {
                        Text(LedgerCalculator.formatDeltaLabel(delta: mom, isSamePeriod: true) ?? "")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(insights.paceSummaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

            Button {
                let count = ledgerStore.copyBudgetsFromPreviousMonth(targetYear: selectedYear, targetMonth: selectedMonth)
                ledgerStore.showToast(count > 0 ? "已复制上月 \(count) 项预算配置" : "上月未设置预算")
            } label: {
                Label("一键沿用上月预算", systemImage: "doc.on.doc")
                    .font(.subheadline)
            }
        }

        if let totalItem = progressItems.first {
            Section("月度总预算") {
                budgetRow(item: totalItem, isTotal: true)
            }
        }

        Section("分类预算（轻点设置限额）") {
            ForEach(Array(progressItems.dropFirst())) { item in
                budgetRow(item: item, isTotal: false)
            }
        }
    }

    private func budgetRow(item: CategoryBudgetProgress, isTotal: Bool) -> some View {
        let barColor: Color = item.isExceeded ? financeColors.budgetExceeded : (item.isWarning ? financeColors.budgetWarning : financeColors.budgetHealthy)

        return Button {
            editingBudgetItem = item
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if let catId = item.categoryId {
                        CategoryIconBadge(category: CategoryCatalog.byId(catId, custom: preferences.customCategories), size: 32)
                    } else {
                        Image(systemName: "chart.pie.fill")
                            .font(.title3)
                            .foregroundStyle(barColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(isTotal ? .headline : .body.weight(.medium))
                            .foregroundStyle(.primary)
                        if item.refundCents > 0 {
                            Text("含退款抵减 \(Formatters.formatCompactYuan(cents: item.refundCents, privacyBlur: preferences.privacyBlurEnabled))")
                                .font(.caption2)
                                .foregroundStyle(financeColors.refund)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        if item.isConfigured {
                            let rem = item.limitCents - item.netSpentCents
                            Text(rem >= 0 ? "余 \(Formatters.formatCompactYuan(cents: rem, privacyBlur: preferences.privacyBlurEnabled))" : "超 \(Formatters.formatCompactYuan(cents: abs(rem), privacyBlur: preferences.privacyBlurEnabled))")
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(barColor)
                            Text("\(Formatters.formatCompactYuan(cents: item.netSpentCents, privacyBlur: preferences.privacyBlurEnabled)) / \(Formatters.formatCompactYuan(cents: item.limitCents, privacyBlur: preferences.privacyBlurEnabled))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        } else {
                            Text("未设置")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if item.netSpentCents > 0 {
                                Text("已花 \(Formatters.formatCompactYuan(cents: item.netSpentCents, privacyBlur: preferences.privacyBlurEnabled))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }

                if item.isConfigured {
                    ProgressView(value: min(max(item.ratio, 0), 1))
                        .tint(barColor)
                }
            }
            .padding(.vertical, 3)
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
            .padding(.vertical, 4)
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
                        .buttonStyle(.borderedProminent)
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

    private func shiftMonth(_ delta: Int) {
        let cal = Calendar.current
        guard let current = cal.date(from: DateComponents(year: selectedYear, month: selectedMonth, day: 1)),
              let next = cal.date(byAdding: .month, value: delta, to: current) else { return }
        let comps = cal.dateComponents([.year, .month], from: next)
        selectedYear = comps.year ?? selectedYear
        selectedMonth = comps.month ?? selectedMonth
    }
}

private struct BudgetEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let currentLimitCents: Int64
    let onSave: (Int64) -> Void

    @State private var amountText: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("月度限额（元）") {
                    TextField("输入金额，例如 4500", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                }
                if currentLimitCents > 0 {
                    Section {
                        Button("清除该项预算", role: .destructive) {
                            onSave(0)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("设置「\(title)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cents = Formatters.parseYuanToCents(amountText) ?? 0
                        onSave(cents)
                        dismiss()
                    }
                }
            }
            .onAppear {
                amountText = Formatters.centsToInputString(currentLimitCents)
            }
        }
    }
}

private struct LoanRepaymentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let loan: LoanSnapshot
    let paymentMethods: [String]
    let onSubmit: (Int64, String, String, Date) -> Void

    @State private var amountText: String = ""
    @State private var paymentMethod: String = ""
    @State private var note: String = ""
    @State private var date: Date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section("剩余未结：\(Formatters.formatYuan(cents: loan.remainingCents))") {
                    TextField("本次金额（元）", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .monospacedDigit()

                    Button("填入全部剩余金额") {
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
                }
            }
            .navigationTitle(loan.direction == .lend ? "记录收回 · \(loan.counterparty)" : "记录归还 · \(loan.counterparty)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        if let cents = Formatters.parseYuanToCents(amountText) {
                            onSubmit(cents, paymentMethod, note, date)
                            dismiss()
                        }
                    }
                    .disabled(Formatters.parseYuanToCents(amountText) == nil)
                }
            }
            .onAppear {
                amountText = Formatters.centsToInputString(loan.remainingCents)
                paymentMethod = loan.paymentMethod.isEmpty ? (paymentMethods.first ?? "") : loan.paymentMethod
            }
        }
    }
}
