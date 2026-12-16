import SwiftUI

enum RecordEntryMode: Int, CaseIterable, Identifiable {
    case manual = 0
    case loan = 1

    var id: Int { rawValue }
    var title: String { self == .manual ? "记收支" : "记借还" }
}

struct RecordEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let initialMode: RecordEntryMode
    let defaultDate: Date

    @State private var entryMode: RecordEntryMode = .manual
    @State private var txType: TransactionType = .expense
    @State private var amountText: String = ""
    @State private var categoryId: String = "food_takeout"
    @State private var paymentMethod: String = "零钱"
    @State private var merchantNote: String = ""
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
    @FocusState private var isAmountFocused: Bool

    private var rankedCategories: [LedgerCategory] {
        let customOrder = txType == .income ? preferences.incomeCategoryOrder : preferences.expenseCategoryOrder
        return LedgerCalculator.rankCategoriesByFrequency(
            transactions: ledgerStore.transactions,
            type: txType,
            customCategories: preferences.customCategories,
            customOrderIds: customOrder
        )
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
                        .onChange(of: txType) { _, newType in
                            categoryId = newType == .income ? preferences.lastIncomeCategoryId : preferences.lastExpenseCategoryId
                        }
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
                            .keyboardType(.decimalPad)
                            .ledgerAmount()
                            .accessibilityLabel("金额，元")
                            .focused($isAmountFocused)
                    }
                    .padding(.vertical, 12)
                    .listRowBackground(SummaryBackground())
                }

                if entryMode == .manual {
                    Section("选择分类") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 12) {
                            ForEach(rankedCategories) { cat in
                                let isSelected = categoryId == cat.id
                                Button {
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
                                    .keyboardType(.decimalPad)
                                TextField("垫付对象（如：小王）", text: $advanceCounterparty)
                            }
                        } footer: {
                            if enableAdvance {
                                Text("垫付部分将自动生成待收借还台账，不计入您的日常消费与预算。")
                            }
                        }
                    }
                } else {
                    Section("往来对象与期限") {
                        TextField("对方姓名/称呼（必填）", text: $loanCounterparty)
                        Toggle("设置预计归还日期", isOn: $hasDueDate)
                        if hasDueDate {
                            DatePicker("预计日期", selection: $loanDueDate, displayedComponents: .date)
                        }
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
                    TextField("商户或备注（可选）", text: $merchantNote)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .sensoryFeedback(.selection, trigger: categoryId) { old, new in
                old != new && !amountText.isEmpty
            }
            .navigationTitle(entryMode == .manual ? "记一笔" : "记借还")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveRecord()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { isAmountFocused = false }
                }
            }
            .onAppear {
                entryMode = initialMode
                timestamp = defaultDate
                categoryId = preferences.lastExpenseCategoryId
                paymentMethod = preferences.paymentMethods.first ?? "零钱"
                isAmountFocused = true
            }
            .sensoryFeedback(.success, trigger: saveSuccessTrigger)
        }
    }

    private var canSave: Bool {
        guard Formatters.parseYuanToCents(amountText) != nil else { return false }
        if entryMode == .loan {
            return !loanCounterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    private func saveRecord() {
        guard let cents = Formatters.parseYuanToCents(amountText) else { return }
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
                let advCents = enableAdvance ? (Formatters.parseYuanToCents(advanceAmountText) ?? 0) : 0
                _ = try ledgerStore.saveManualTransaction(
                    type: txType,
                    amountCents: cents,
                    advanceCents: advCents,
                    advanceCounterparty: advanceCounterparty,
                    categoryId: categoryId,
                    paymentMethod: paymentMethod,
                    merchantNote: merchantNote,
                    timestamp: timestamp,
                    source: .manual
                )
                ledgerStore.showToast("已保存\(txType.displayLabel) \(Formatters.formatCompactYuan(cents: cents))")
            }
            saveSuccessTrigger.toggle()
            dismiss()
        } catch {
            ledgerStore.showToast(error.localizedDescription)
        }
    }
}
