import SwiftUI

struct TransactionDetailSheet: View {
    private enum Field: Hashable { case amount, note, person, refund, refundNote }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let transaction: TransactionSnapshot
    let initialEditing: Bool
    let initialRefundMode: Bool

    @State private var didPrepare = false
    @State private var saveError: String?
    @State private var isEditing: Bool = false
    @State private var amountText: String = ""
    @State private var categoryId: String = ""
    @State private var paymentMethod: String = ""
    @State private var merchantNote: String = ""
    @State private var counterparty: String = ""
    @State private var timestamp: Date = Date()

    @State private var showRefundPanel: Bool = false
    @State private var refundAmountText: String = ""
    @State private var refundNote: String = ""
    @State private var refundDate: Date = Date()

    private var linkedRefunds: [TransactionSnapshot] {
        ledgerStore.refunds(for: transaction.uid)
    }

    private var remainingRefundableCents: Int64 {
        let refunded = linkedRefunds.reduce(Int64(0)) { $0 + $1.amountCents }
        return max(0, transaction.amountCents - refunded)
    }

    private var validRefund: Int64? {
        guard let cents = LedgerAmountInput.cents(refundAmountText), cents <= remainingRefundableCents else { return nil }
        return cents
    }

    private var editableCategories: [LedgerCategory] {
        CategoryCatalog.forType(transaction.type == .income ? .income : .expense, custom: preferences.customCategories)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isEditing {
                    Section("编辑账单") {
                        TextField("金额（元）", text: $amountText)
                            .focused($field, equals: .amount)
                            .keyboardType(.decimalPad)
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .monospacedDigit()

                        if LedgerAmountInput.cents(amountText) == nil {
                            InputWarning("请输入大于零的金额，最多两位小数")
                        }

                        if transaction.type == .expense || transaction.type == .income {
                            Picker("分类", selection: $categoryId) {
                                ForEach(editableCategories) { cat in
                                    Text(cat.name).tag(cat.id)
                                }
                            }
                        }

                        Picker("支付方式", selection: $paymentMethod) {
                            Text("不填").tag("")
                            ForEach(preferences.paymentMethods, id: \.self) { m in
                                Text(m).tag(m)
                            }
                        }

                        DatePicker("时间", selection: $timestamp, displayedComponents: [.date, .hourAndMinute])
                        TextField("商户 / 备注", text: $merchantNote)
                            .focused($field, equals: .note)
                        TextField("往来对象（可选）", text: $counterparty)
                            .focused($field, equals: .person)
                    }
                } else {
                    let cat = CategoryCatalog.byId(transaction.categoryId, custom: preferences.customCategories)
                    Section {
                        VStack(spacing: 8) {
                            CategoryIconBadge(category: cat, size: 52)
                            Text(transaction.merchantNote.isEmpty ? cat.name : transaction.merchantNote)
                                .font(.headline)
                            Text(Formatters.formatYuan(cents: transaction.amountCents, privacyBlur: preferences.privacyBlurEnabled))
                                .ledgerAmount()
                            Text("\(transaction.type.displayLabel) · \(transaction.source.displayLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .listRowBackground(SummaryBackground())
                    }

                    Section("账单信息") {
                        LabeledContent("分类", value: cat.name)
                        LabeledContent("时间", value: "\(Formatters.formatDateKey(date: transaction.timestamp)) \(Formatters.formatTime(date: transaction.timestamp))")
                        if !transaction.paymentMethod.isEmpty {
                            LabeledContent("支付方式", value: transaction.paymentMethod)
                        }
                        if !transaction.counterparty.isEmpty {
                            LabeledContent("往来对象", value: transaction.counterparty)
                        }
                    }

                    if transaction.type == .expense {
                        Section("售后退款") {
                            if !linkedRefunds.isEmpty {
                                ForEach(linkedRefunds) { ref in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ref.merchantNote)
                                                .font(.subheadline)
                                            Text(Formatters.formatDateKey(date: ref.timestamp))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("+\(Formatters.formatYuan(cents: ref.amountCents, privacyBlur: preferences.privacyBlurEnabled))")
                                            .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(financeColors.refund)
                                    }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            try? ledgerStore.deleteTransactionSafely(uid: ref.uid, allowUndoToast: true)
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                                }
                            }

                            if remainingRefundableCents > 0 {
                                if showRefundPanel {
                                    TextField("退款金额（最多 \(Formatters.formatYuan(cents: remainingRefundableCents))）", text: $refundAmountText)
                                        .focused($field, equals: .refund)
                                        .keyboardType(.decimalPad)
                                    if validRefund == nil {
                                        InputWarning("退款金额须大于零且不超过可退金额，最多两位小数")
                                    }
                                    DatePicker("退款日期", selection: $refundDate, displayedComponents: .date)
                                    TextField("退款备注（可选）", text: $refundNote)
                                        .focused($field, equals: .refundNote)
                                    Button("确认添加退款") {
                                        submitRefund()
                                    }
                                    .ledgerAction()
                                    .disabled(validRefund == nil)
                                    Button("取消退款", role: .cancel) {
                                        field = nil
                                        showRefundPanel = false
                                        refundNote = ""
                                        refundDate = Date()
                                    }
                                } else {
                                    Button {
                                        refundAmountText = Formatters.centsToInputString(remainingRefundableCents)
                                        showRefundPanel = true
                                    } label: {
                                        Label("添加退款（抵减净支出并释放预算）", systemImage: "arrow.uturn.backward.circle")
                                    }
                                }
                            } else {
                                Text("该笔消费已全额退款")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Section {
                        Button("删除该账单", role: .destructive) {
                            do {
                                try ledgerStore.deleteTransactionSafely(uid: transaction.uid, allowUndoToast: true)
                                dismiss()
                            } catch {
                                saveError = error.localizedDescription
                            }
                        }
                    }
                }
            }
            .ledgerKeyboard($field, order: isEditing ? [.amount, .note, .person] : [.refund, .refundNote])
            .navigationTitle(isEditing ? "编辑账单" : "账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isEditing ? "取消" : "关闭") {
                        if isEditing && !initialEditing {
                            field = nil
                            resetEditFields()
                            isEditing = false
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isEditing {
                        Button("保存") {
                            saveEdit()
                        }
                        .fontWeight(.semibold)
                        .disabled(LedgerAmountInput.cents(amountText) == nil)
                    } else if transaction.type == .expense || transaction.type == .income || transaction.type == .refund {
                        Button("编辑") {
                            field = nil
                            isEditing = true
                        }
                    }
                }
            }
            .alert("操作未完成", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: { Text(saveError ?? "") }
            .onAppear {
                guard !didPrepare else { return }
                didPrepare = true
                isEditing = initialEditing
                resetEditFields()
                if initialRefundMode && transaction.type == .expense && remainingRefundableCents > 0 {
                    refundAmountText = Formatters.centsToInputString(remainingRefundableCents)
                    showRefundPanel = true
                }
            }
        }
    }

    private func resetEditFields() {
        amountText = Formatters.centsToInputString(transaction.amountCents)
        categoryId = transaction.categoryId
        paymentMethod = transaction.paymentMethod
        merchantNote = transaction.merchantNote
        counterparty = transaction.counterparty
        timestamp = transaction.timestamp
    }

    private func saveEdit() {
        guard let cents = LedgerAmountInput.cents(amountText) else { return }
        field = nil
        do {
            try ledgerStore.updateTransaction(
                uid: transaction.uid,
                amountCents: cents,
                categoryId: categoryId,
                timestamp: timestamp,
                paymentMethod: paymentMethod,
                merchantNote: merchantNote,
                counterparty: counterparty
            )
            ledgerStore.showToast("已更新账单")
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func submitRefund() {
        guard let cents = validRefund else { return }
        field = nil
        do {
            _ = try ledgerStore.recordRefund(
                parentExpenseUid: transaction.uid,
                refundCents: cents,
                timestamp: refundDate,
                note: refundNote
            )
            showRefundPanel = false
            refundDate = Date()
            refundNote = ""
            ledgerStore.showToast("已添加退款 \(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))")
        } catch {
            saveError = error.localizedDescription
        }
    }
}
