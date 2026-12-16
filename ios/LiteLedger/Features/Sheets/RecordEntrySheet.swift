import SwiftUI
import UIKit

enum RecordEntryMode: Int, CaseIterable, Identifiable {
    case manual = 0
    case loan = 1

    var id: Int { rawValue }
    var title: String { self == .manual ? "记收支" : "记借还" }
}

struct RecordEntrySheet: View {
    private enum Field: Hashable { case amount, merchant, note, advance, advancePerson, loanPerson }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let initialMode: RecordEntryMode
    let defaultDate: Date

    @State private var entryMode: RecordEntryMode = .manual
    @State private var txType: TransactionType = .expense
    @State private var amountText: String = ""
    @State private var categoryId: String = "food_takeout"
    @State private var paymentMethod: String = "零钱"
    @State private var merchant: String = ""
    @State private var merchantNote: String = ""
    @State private var selectedTags: [String] = []
    @State private var receiptImage: UIImage?
    @State private var showTagManager: Bool = false
    @State private var timestamp: Date = Date()

    // 支出 + 帮人垫付拆分
    @State private var enableAdvance: Bool = false
    @State private var advanceAmountText: String = ""
    @State private var advanceCounterparty: String = ""

    // 独立借还模式
    @State private var loanDirection: LoanDirection = .lend
    @State private var loanCounterparty: String = ""
    @State private var hasDueDate: Bool = false
    @State private var loanDueDate: Date = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()

    @State private var saveSuccessTrigger = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var didPrepare = false
    @State private var confirmDiscard = false
    @State private var saveError: String?

    @State private var rankedCategories: [LedgerCategory] = []

    // 切换收支类型时才需要重新统计分类频率，避免每次按键都遍历整个账本。
    private func prepareCategories() {
        let customOrder = txType == .income ? preferences.incomeCategoryOrder : preferences.expenseCategoryOrder
        rankedCategories = LedgerCalculator.rankCategoriesByFrequency(
            transactions: ledgerStore.transactions,
            type: txType,
            customCategories: preferences.customCategories,
            customOrderIds: customOrder
        )
        let last = txType == .income ? preferences.lastIncomeCategoryId : preferences.lastExpenseCategoryId
        categoryId = rankedCategories.first(where: { $0.id == last })?.id ?? rankedCategories.first?.id ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("记账模式", selection: $entryMode) {
                        ForEach(RecordEntryMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)

                    if entryMode == .manual {
                        Picker("收支类型", selection: $txType) {
                            Text("支出").tag(TransactionType.expense)
                            Text("收入").tag(TransactionType.income)
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Picker("借还方向", selection: $loanDirection) {
                            ForEach(LoanDirection.allCases) { d in
                                Text(d.displayLabel).tag(d)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section {
                    HStack(spacing: 6) {
                        Text("¥")
                            .font(.system(.title, design: .rounded).weight(.bold))
                            .foregroundStyle(.secondary)
                        TextField("0.00", text: $amountText)
                            .focused($field, equals: .amount)
                            .keyboardType(.decimalPad)
                            .ledgerAmount()
                            .accessibilityLabel("金额，元")
                    }
                    .padding(.vertical, 12)
                    .listRowBackground(SummaryBackground())
                    if !amountText.isEmpty && LedgerAmountInput.cents(amountText) == nil {
                        InputWarning("请输入大于零的金额，最多两位小数")
                    }
                    if entryMode == .manual {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("支付对象（可选）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("商户或收付款方", text: $merchant, axis: .vertical)
                                .focused($field, equals: .merchant)
                                .lineLimit(1...3)
                        }
                        .padding(.vertical, 2)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("备注（可选）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("补充说明", text: $merchantNote, axis: .vertical)
                                .focused($field, equals: .note)
                                .lineLimit(2...4)
                        }
                        .padding(.vertical, 2)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("备注（可选）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("补充说明", text: $merchantNote, axis: .vertical)
                                .focused($field, equals: .note)
                                .lineLimit(2...4)
                        }
                        .padding(.vertical, 2)
                    }
                }

                if entryMode == .manual {
                    Section("选择分类") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 12) {
                            ForEach(rankedCategories) { cat in
                                let isSelected = categoryId == cat.id
                                Button {
                                    field = nil
                                    categoryId = cat.id
                                } label: {
                                    VStack(spacing: 5) {
                                        CategoryIconBadge(category: cat, size: 40)
                                            .overlay(alignment: .bottomTrailing) {
                                                if isSelected {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .symbolRenderingMode(.palette)
                                                        .foregroundStyle(Color(.systemBackground), Color.primary)
                                                        .font(.body)
                                                        .accessibilityHidden(true)
                                                }
                                            }
                                        Text(cat.name)
                                            .font(.caption.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? .primary : .secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.center)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if txType == .expense {
                        Section {
                            Toggle("其中包含替他人垫付", isOn: $enableAdvance)
                            if enableAdvance {
                                TextField("垫付金额（元）", text: $advanceAmountText)
                                    .focused($field, equals: .advance)
                                    .keyboardType(.decimalPad)
                                if let advanceWarning { InputWarning(advanceWarning) }
                                TextField("垫付对象（如：小王）", text: $advanceCounterparty)
                                    .focused($field, equals: .advancePerson)
                            }
                        } footer: {
                            if enableAdvance {
                                Text("垫付部分将自动生成待收借还台账，不计入您的日常消费与预算。")
                            }
                        }
                    }
                } else {
                    Section("借还对象与期限") {
                        TextField("对方姓名/称呼（必填）", text: $loanCounterparty)
                            .focused($field, equals: .loanPerson)
                        Toggle("设置预计归还日期", isOn: $hasDueDate)
                        if hasDueDate {
                            DatePicker("预计日期", selection: $loanDueDate, displayedComponents: .date)
                        }
                    }
                }

                if entryMode == .manual {
                    Section {
                        TagSelectionSectionContent(
                            preferences: preferences,
                            selectedTags: $selectedTags,
                            onOpenManageTags: {
                                field = nil
                                showTagManager = true
                            }
                        )
                    } header: {
                        HStack {
                            Text("标签（可选）")
                            Spacer()
                            Button("管理标签") {
                                field = nil
                                showTagManager = true
                            }
                            .font(.caption.weight(.semibold))
                            .textCase(nil)
                        }
                    }

                    Section("票据附件（可选）") {
                        ReceiptAttachmentSectionContent(
                            receiptImage: $receiptImage,
                            onRemove: { receiptImage = nil }
                        )
                    }
                }

                Section("详情") {
                    Picker("支付方式", selection: $paymentMethod) {
                        Text("不填").tag("")
                        ForEach(preferences.paymentMethods, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    DatePicker("时间", selection: $timestamp, displayedComponents: [.date, .hourAndMinute])
                }
            }
            .onChange(of: entryMode) { _, _ in
                if field != .amount { field = nil }
            }
            .onChange(of: txType) { _, _ in
                field = nil
                prepareCategories()
            }
            .onChange(of: enableAdvance) { _, enabled in
                field = enabled ? .advance : nil
            }
            .interactiveDismissDisabled(hasDraft)
            .confirmationDialog("放弃本次记账？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("放弃输入", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
            .alert("未能保存", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: { Text(saveError ?? "") }
            .sheet(isPresented: $showTagManager) {
                TagManagementSheet(preferences: preferences)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sensoryFeedback(.selection, trigger: categoryId) { old, new in
                old != new && !amountText.isEmpty
            }
            .ledgerKeyboard($field, order: inputOrder)
            .navigationTitle(entryMode == .manual ? "记一笔" : "记借还")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasDraft {
                            field = nil
                            confirmDiscard = true
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveRecord()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                guard !didPrepare else { return }
                didPrepare = true
                entryMode = initialMode
                timestamp = defaultDate
                prepareCategories()
                paymentMethod = preferences.paymentMethods.first ?? "零钱"
                field = .amount
            }
            .sensoryFeedback(.success, trigger: saveSuccessTrigger)
        }
    }

    private var hasDraft: Bool {
        [amountText, merchant, merchantNote, advanceAmountText, advanceCounterparty, loanCounterparty]
            .contains { !$0.isEmpty } || !selectedTags.isEmpty || receiptImage != nil
    }

    private var splittingExpense: Bool {
        entryMode == .manual && txType == .expense && enableAdvance
    }

    private var inputOrder: [Field] {
        if entryMode == .loan { return [.amount, .note, .loanPerson] }
        if splittingExpense { return [.amount, .merchant, .note, .advance, .advancePerson] }
        return [.amount, .merchant, .note]
    }

    private var advanceWarning: String? {
        guard splittingExpense else { return nil }
        guard let advance = LedgerAmountInput.cents(advanceAmountText) else {
            return "请输入有效垫付金额，最多两位小数"
        }
        if let amount = LedgerAmountInput.cents(amountText), advance > amount {
            return "垫付金额不能超过本次支出"
        }
        return nil
    }

    private var canSave: Bool {
        guard LedgerAmountInput.cents(amountText) != nil, advanceWarning == nil else { return false }
        return entryMode != .loan || !loanCounterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveRecord() {
        guard canSave, let cents = LedgerAmountInput.cents(amountText) else { return }
        field = nil
        do {
            if entryMode == .loan {
                _ = try ledgerStore.createLoan(
                    direction: loanDirection,
                    counterparty: loanCounterparty,
                    amountCents: cents,
                    createdAt: timestamp,
                    dueAt: hasDueDate ? loanDueDate : nil,
                    note: merchantNote,
                    paymentMethod: paymentMethod
                )
                ledgerStore.showToast("已记录\(loanDirection.displayLabel)")
            } else {
                let advCents = splittingExpense ? (LedgerAmountInput.cents(advanceAmountText) ?? 0) : 0
                let savedReceiptPath = receiptImage.flatMap { ReceiptPhotoStore.saveImage($0) }
                _ = try ledgerStore.saveManualTransaction(
                    type: txType,
                    amountCents: cents,
                    advanceCents: advCents,
                    advanceCounterparty: advanceCounterparty,
                    categoryId: categoryId,
                    paymentMethod: paymentMethod,
                    merchant: merchant,
                    merchantNote: merchantNote,
                    timestamp: timestamp,
                    source: .manual,
                    receiptLocalPath: savedReceiptPath,
                    tags: selectedTags
                )
                ledgerStore.showToast("已保存\(txType.displayLabel) \(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))")
            }
            saveSuccessTrigger.toggle()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
