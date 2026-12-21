import SwiftUI
import UIKit

enum RecordEntryMode: Int {
    case manual, loan
}

struct RecordEntrySheet: View {
    private enum Field: Hashable { case amount, merchant, content, note, advance, advancePerson, loanPerson }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let initialMode: RecordEntryMode
    let copy: TransactionSnapshot?
    let defaultDate: Date
    var prefillDraft: RecognizedTransactionDraft? = nil
    var prefillDedupKey: String? = nil
    var rememberMerchantCategoryOnSave: Bool = false

    private enum EntryKind { case expense, income, loan }

    @State private var kind: EntryKind = .expense
    @State private var showAllCategories = false
    @State private var showDetails = false
    @State private var showTags = false
    @State private var showDate = false

    private var txType: TransactionType { kind == .income ? .income : .expense }
    @State private var amountText: String = ""
    @State private var categoryId: String = "food_takeout"
    @State private var paymentMethod = ""
    @State private var fundingSource = ""
    @State private var transactionContent = ""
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
    private func prepareCategories(preferredID: String? = nil) {
        let customOrder = txType == .income ? preferences.incomeCategoryOrder : preferences.expenseCategoryOrder
        rankedCategories = LedgerCalculator.rankCategoriesByFrequency(
            transactions: ledgerStore.transactions,
            type: txType,
            customCategories: preferences.customCategories,
            customOrderIds: customOrder
        )
        let last = txType == .income ? preferences.lastIncomeCategoryId : preferences.lastExpenseCategoryId
        let preferred = preferredID ?? last
        categoryId = rankedCategories.first(where: { $0.id == preferred })?.id ?? rankedCategories.first?.id ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("记账类型", selection: $kind) {
                        Text("支出").tag(EntryKind.expense)
                        Text("收入").tag(EntryKind.income)
                        Text("借还").tag(EntryKind.loan)
                    }
                    .pickerStyle(.segmented)
                    if kind == .loan {
                        Picker("借还方向", selection: $loanDirection) {
                            ForEach(LoanDirection.allCases) { d in
                                Text(d.displayLabel).tag(d)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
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
                    if !amountText.isEmpty && LedgerAmountInput.cents(amountText) == nil {
                        InputWarning("请输入大于零的金额，最多两位小数")
                    }
                    if kind != .loan {
                        HStack(spacing: 10) {
                            Image(systemName: "storefront").foregroundStyle(.secondary).frame(width: 22)
                            TextField(kind == .income ? "付款方" : "商家", text: $merchant)
                                .focused($field, equals: .merchant)
                                .font(.body.weight(.medium))
                            Menu {
                                ForEach(ledgerStore.transactions.prefix(100).map(\.merchantName).filter { !$0.isEmpty }.uniquedNames.prefix(20), id: \.self) { name in
                                    Button(name) { merchant = name }
                                }
                            } label: {
                                Image(systemName: "clock.arrow.circlepath").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("最近商家")
                        }
                        HStack(spacing: 10) {
                            Image(systemName: "text.alignleft").foregroundStyle(.secondary).frame(width: 22)
                            TextField("交易内容", text: $transactionContent, axis: .vertical)
                                .focused($field, equals: .content)
                                .lineLimit(1...3)
                        }
                        categoryGrid
                    }
                    shortcuts
                    FundingSourceField(selection: $fundingSource, sources: suggestedSources)
                        .font(.subheadline)
                    HStack(spacing: 10) {
                        Image(systemName: "note.text").foregroundStyle(.secondary).frame(width: 22)
                        TextField("添加备注", text: $merchantNote, axis: .vertical)
                            .focused($field, equals: .note)
                            .lineLimit(1...3)
                    }
                }

                if kind == .loan {
                    Section("借还对象与期限") {
                        TextField("对方姓名/称呼（必填）", text: $loanCounterparty)
                            .focused($field, equals: .loanPerson)
                        Toggle("设置预计归还日期", isOn: $hasDueDate)
                        if hasDueDate {
                            DatePicker("预计日期", selection: $loanDueDate, displayedComponents: .date)
                        }
                    }
                } else {
                    if showTags {
                        Section("标签") {
                            TagSelectionSectionContent(
                                preferences: preferences,
                                selectedTags: $selectedTags,
                                onOpenManageTags: { showTagManager = true }
                            )
                        }
                    }
                    extraDetails
                }
            }
            .listSectionSpacing(12)
            .onChange(of: kind) { _, new in
                if field != .amount { field = nil }
                showAllCategories = false
                if new != .loan && rankedCategories.first?.type != txType {
                    prepareCategories()
                }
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
            .navigationTitle(kind != .loan ? "记一笔" : "记借还")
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
                prepareInitialState()
            }
            .sensoryFeedback(.success, trigger: saveSuccessTrigger)
        }
    }

    private func prepareInitialState() {
        guard !didPrepare else { return }
        didPrepare = true
        timestamp = defaultDate
        paymentMethod = preferences.paymentMethods.first ?? ""
        if let draft = prefillDraft {
            if draft.type == .lend || draft.type == .borrow {
                kind = .loan
                loanDirection = draft.type == .borrow ? .borrow : .lend
                loanCounterparty = draft.counterparty.isEmpty ? draft.merchant : draft.counterparty
            } else {
                kind = draft.type == .income ? .income : .expense
            }
            amountText = Formatters.centsToInputString(draft.amountCents)
            merchant = draft.merchant
            selectedTags = draft.tags
            showTags = !draft.tags.isEmpty
            merchantNote = draft.remark
            timestamp = draft.transactionDate ?? defaultDate
            paymentMethod = draft.paymentMethod
            fundingSource = draft.fundingSource
            transactionContent = draft.transactionContent
            prepareCategories(preferredID: draft.categoryId)
        } else if let copy {
            kind = copy.type == .income ? .income : .expense
            amountText = Formatters.centsToInputString(copy.amountCents)
            merchant = copy.merchant
            merchantNote = copy.merchantNote
            selectedTags = copy.tags
            showTags = !copy.tags.isEmpty
            paymentMethod = copy.paymentMethod
            fundingSource = copy.fundingSource
            transactionContent = copy.transactionContent
            prepareCategories(preferredID: copy.categoryId)
        } else {
            kind = initialMode == .loan ? .loan : .expense
            prepareCategories(preferredID: nil)
        }
        if prefillDraft == nil {
            field = .amount
        }
    }

    private var categoryColumns: Int {
        if typeSize.isAccessibilitySize { return 2 }
        return typeSize >= .xLarge ? 4 : 5
    }

    private var visibleCategories: [LedgerCategory] {
        let capacity = categoryColumns * 2
        guard !showAllCategories, rankedCategories.count > capacity else { return rankedCategories }
        var visible = Array(rankedCategories.prefix(capacity - 1))
        if !visible.contains(where: { $0.id == categoryId }),
           let selected = rankedCategories.first(where: { $0.id == categoryId }) {
            visible[visible.count - 1] = selected
        }
        return visible
    }

    private var categoryGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: categoryColumns), spacing: 8) {
            ForEach(visibleCategories) { cat in
                let isSelected = categoryId == cat.id
                Button {
                    categoryId = cat.id
                } label: {
                    VStack(spacing: 5) {
                        CategoryIconBadge(category: cat, size: 34)
                            .overlay(alignment: .bottomTrailing) {
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(Color(.systemBackground), Color.accentColor)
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
                    .padding(.vertical, 1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            if rankedCategories.count > categoryColumns * 2 {
                Button {
                    field = nil
                    showAllCategories.toggle()
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: showAllCategories ? "chevron.up" : "ellipsis")
                            .frame(width: 34, height: 34)
                            .background(Color(.quaternarySystemFill), in: Circle())
                        Text(showAllCategories ? "收起" : "更多")
                            .font(.caption)
                    }
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var suggestedSources: [String] {
        let recent = ledgerStore.transactions.lazy
            .filter { $0.paymentMethod == paymentMethod && !$0.fundingSource.isEmpty }
            .prefix(12)
            .map(\.fundingSource)
        return (Array(recent) + preferences.fundingSources).uniquedNames
    }

    private var shortcuts: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Menu {
                Picker("支付方式", selection: $paymentMethod) {
                    Text("不填").tag("")
                    ForEach((preferences.paymentMethods + [paymentMethod]).filter { !$0.isEmpty }.uniquedNames, id: \.self) { method in
                        Text(method).tag(method)
                    }
                }
            } label: {
                Label(paymentMethod.isEmpty ? "支付方式" : paymentMethod, systemImage: "creditcard")
                    .lineLimit(1)
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("支付方式，\(paymentMethod.isEmpty ? "不填" : paymentMethod)")
            Button {
                field = nil
                showDate = true
            } label: {
                Label(Calendar.current.isDateInToday(timestamp) ? "今天" : timestamp.formatted(.dateTime.month().day()), systemImage: "calendar")
                    .frame(minHeight: 44)
            }
            .accessibilityValue(timestamp.formatted())
            .popover(isPresented: $showDate) {
                VStack(spacing: 16) {
                    DatePicker("交易时间", selection: $timestamp, displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                    Button("完成") { showDate = false }
                        .ledgerAction()
                }
                .padding()
                .presentationDetents([.medium, .large])
            }
            if kind != .loan {
                Button {
                    field = nil
                    showTags.toggle()
                } label: {
                    Label(selectedTags.isEmpty ? "标签" : "标签 \(selectedTags.count)", systemImage: showTags ? "tag.fill" : "tag")
                        .frame(minHeight: 44)
                }
            }
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detailSummary: String {
        var parts: [String] = []
        if splittingExpense { parts.insert("含垫付", at: 0) }
        if receiptImage != nil { parts.append("已附票据") }
        if parts.isEmpty { return txType == .expense ? "垫付、票据" : "票据" }
        return parts.joined(separator: " · ")
    }

    private var extraDetails: some View {
        Section {
            DisclosureGroup(isExpanded: $showDetails) {
                if txType == .expense {
                    Toggle("替他人垫付", isOn: $enableAdvance)
                    if enableAdvance {
                        TextField("垫付金额（元）", text: $advanceAmountText)
                            .focused($field, equals: .advance)
                            .keyboardType(.decimalPad)
                        if let advanceWarning { InputWarning(advanceWarning) }
                        TextField("垫付对象", text: $advanceCounterparty)
                            .focused($field, equals: .advancePerson)
                        Text("垫付部分记入待收款，日常支出和预算只计算自己承担的部分。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                ReceiptAttachmentSectionContent(
                    receiptImage: $receiptImage,
                    onRemove: { receiptImage = nil }
                )
            } label: {
                HStack {
                    Text("更多详情")
                    Spacer()
                    Text(detailSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .onChange(of: showDetails) { field = nil }
            if !showDetails, let advanceWarning {
                InputWarning("请展开更多详情，\(advanceWarning)")
            }
        }
    }

    private var hasDraft: Bool {
        [amountText, merchant, transactionContent, fundingSource, merchantNote, advanceAmountText, advanceCounterparty, loanCounterparty]
            .contains { !$0.isEmpty } || !selectedTags.isEmpty || receiptImage != nil
    }

    private var splittingExpense: Bool {
        kind != .loan && txType == .expense && enableAdvance
    }

    private var inputOrder: [Field] {
        if kind == .loan { return [.amount, .note, .loanPerson] }
        var order: [Field] = [.amount, .merchant, .content, .note]
        if showDetails && splittingExpense { order += [.advance, .advancePerson] }
        return order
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
        return kind != .loan || !loanCounterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveRecord() {
        guard canSave, let cents = LedgerAmountInput.cents(amountText) else { return }
        field = nil
        do {
            if kind == .loan {
                _ = try ledgerStore.createLoan(
                    direction: loanDirection,
                    counterparty: loanCounterparty,
                    amountCents: cents,
                    createdAt: timestamp,
                    dueAt: hasDueDate ? loanDueDate : nil,
                    note: merchantNote,
                    paymentMethod: paymentMethod,
                    fundingSource: fundingSource,
                    transactionContent: transactionContent
                )
                ledgerStore.showToast("已记录\(loanDirection.displayLabel)")
            } else {
                let advCents = splittingExpense ? (LedgerAmountInput.cents(advanceAmountText) ?? 0) : 0
                let savedReceiptPath = receiptImage.flatMap { ReceiptPhotoStore.saveImage($0) }
                let resolvedType: TransactionType = (prefillDraft?.type == .refund && kind == .expense) ? .refund : txType
                let recordSource: TransactionSource = prefillDraft != nil ? .ocr : .manual
                let uid = try ledgerStore.saveManualTransaction(
                    type: resolvedType,
                    amountCents: cents,
                    advanceCents: advCents,
                    advanceCounterparty: splittingExpense ? advanceCounterparty : "",
                    categoryId: categoryId,
                    paymentMethod: paymentMethod,
                    fundingSource: fundingSource,
                    transactionContent: transactionContent,
                    merchant: merchant,
                    merchantNote: merchantNote,
                    timestamp: timestamp,
                    source: recordSource,
                    receiptLocalPath: savedReceiptPath,
                    externalDedupKey: prefillDedupKey,
                    tags: selectedTags
                )
                if rememberMerchantCategoryOnSave,
                   !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   (resolvedType == .expense || resolvedType == .income) {
                    preferences.upsertMerchantCategoryRule(
                        merchant: merchant,
                        type: resolvedType,
                        categoryId: categoryId
                    )
                }
                let catName = CategoryCatalog.byId(categoryId, custom: preferences.customCategories).name
                let message = prefillDraft != nil
                    ? "已记录 \(Formatters.formatYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled)) · \(catName)"
                    : "已保存\(resolvedType.displayLabel) \(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))"
                if !splittingExpense, let saved = ledgerStore.transactions.first(where: { $0.uid == uid }) {
                    ledgerStore.showToast(message, undo: .remove(saved))
                } else {
                    ledgerStore.showToast(message)
                }
            }
            saveSuccessTrigger.toggle()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
