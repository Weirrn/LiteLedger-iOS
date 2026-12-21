import SwiftUI

// MARK: - 自定义分类管理

struct CustomCategoryManagementSheet: View {
    private enum Field: Hashable { case name, emoji }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let preferences: PreferencesStore

    @State private var name = ""
    @State private var txType: TransactionType = .expense
    @State private var selectedIconKey = "category"
    @State private var customEmoji = ""
    @State private var selectedColorHex: Int64 = CategoryColorCatalog.hexOptions.first ?? 0xFF006D5B

    var body: some View {
        NavigationStack {
            List {
                Section("新建自定义分类") {
                    TextField("分类名称（如：宠物、咖啡）", text: $name)
                        .focused($field, equals: .name)

                    Picker("类型", selection: $txType) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                    }
                    .pickerStyle(.segmented)

                    TextField("自定义 Emoji（留空则用下方图标）", text: $customEmoji)
                        .focused($field, equals: .emoji)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(CategoryIconCatalog.quickEmojis, id: \.self) { emoji in
                                Button {
                                    field = nil
                                    customEmoji = emoji
                                } label: {
                                    Text(emoji)
                                        .font(.title3)
                                        .padding(6)
                                        .background(customEmoji == emoji ? Color.accentColor.opacity(0.2) : Color.clear, in: Circle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(CategoryIconCatalog.options) { opt in
                                let isSel = customEmoji.isEmpty && selectedIconKey == opt.key
                                Button {
                                    customEmoji = ""
                                    field = nil
                                    selectedIconKey = opt.key
                                } label: {
                                    Image(systemName: opt.sfSymbol)
                                        .frame(width: 34, height: 34)
                                        .background(isSel ? Color(argbHexSigned: selectedColorHex).opacity(0.2) : Color(.secondarySystemGroupedBackground), in: Circle())
                                        .foregroundStyle(isSel ? Color(argbHexSigned: selectedColorHex) : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(CategoryColorCatalog.hexOptions, id: \.self) { hex in
                                Button {
                                    field = nil
                                    selectedColorHex = hex
                                } label: {
                                    Circle()
                                        .fill(Color(argbHexSigned: hex))
                                        .frame(width: 26, height: 26)
                                        .overlay {
                                            if selectedColorHex == hex {
                                                Image(systemName: "checkmark")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button("添加分类") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanName.isEmpty else { return }
                        let iconKey = customEmoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? selectedIconKey
                            : CategoryIconCatalog.encodeCustomSymbolKey(customEmoji)
                        let def = CustomCategoryDef(
                            id: "custom_\(UUID().uuidString.prefix(8))",
                            name: cleanName,
                            type: txType.rawValue,
                            iconKey: iconKey,
                            colorHex: selectedColorHex
                        )
                        field = nil
                        preferences.addOrUpdateCustomCategory(def)
                        name = ""
                        customEmoji = ""
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("已添加的自定义分类") {
                    if preferences.customCategories.isEmpty {
                        Text("暂无自定义分类")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(preferences.customCategories) { def in
                            let cat = def.toLedgerCategory()
                            HStack(spacing: 10) {
                                CategoryIconBadge(category: cat, size: 34)
                                Text(cat.name)
                                Spacer()
                                Text(cat.type == .income ? "收入" : "支出")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            let items = offsets.map { preferences.customCategories[$0] }
                            for item in items {
                                preferences.deleteCustomCategory(id: item.id)
                            }
                        }
                    }
                }
            }
            .ledgerKeyboard($field, order: [.name, .emoji])
            .navigationTitle("自定义分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 支付方式管理

struct PaymentMethodManagementSheet: View {
    private enum Field: Hashable { case method }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let preferences: PreferencesStore
    @State private var newMethod = ""
    @State private var editingSources = false

    private var names: [String] {
        editingSources ? preferences.fundingSources : preferences.paymentMethods
    }

    private func update(_ values: [String]) {
        if editingSources {
            preferences.fundingSources = values.uniquedNames
        } else {
            preferences.savePaymentMethods(values)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("管理项目", selection: $editingSources) {
                    Text("支付方式").tag(false)
                    Text("资金来源").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .onChange(of: editingSources) { newMethod = "" }

                Section {
                    HStack {
                        TextField(editingSources ? "如招商银行储蓄卡" : "如京东支付", text: $newMethod)
                            .focused($field, equals: .method)
                        let clean = newMethod.trimmingCharacters(in: .whitespacesAndNewlines)
                        Button("添加") {
                            update(names + [clean])
                            field = nil
                            newMethod = ""
                        }
                        .disabled(clean.isEmpty || names.contains(clean))
                    }
                }
                Section(editingSources ? "常用资金来源" : "常用支付方式") {
                    ForEach(names, id: \.self) { name in
                        Label(name, systemImage: editingSources ? "wallet.bifold" : "creditcard")
                            .deleteDisabled(!editingSources && names.count == 1)
                    }
                    .onDelete { offsets in
                        var updated = names
                        updated.remove(atOffsets: offsets)
                        update(updated)
                    }
                    .onMove { from, to in
                        var updated = names
                        updated.move(fromOffsets: from, toOffset: to)
                        update(updated)
                    }
                }
            }
            .ledgerKeyboard($field)
            .navigationTitle("支付设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 账单标签管理（设置页与记账/编辑快捷入口共用）

struct TagManagementSheet: View {
    private enum Field: Hashable { case tagName }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let preferences: PreferencesStore

    @State private var editingTagId: String?
    @State private var tagName: String = ""
    @State private var selectedColorHex: Int64 = CategoryColorCatalog.hexOptions.first ?? 0xFF2563EB

    var body: some View {
        NavigationStack {
            List {
                Section(editingTagId == nil ? "新建标签" : "编辑标签") {
                    TextField("标签名称（如：可报销、出差、聚餐）", text: $tagName)
                        .focused($field, equals: .tagName)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(CategoryColorCatalog.hexOptions, id: \.self) { hex in
                                Button {
                                    field = nil
                                    selectedColorHex = hex
                                } label: {
                                    Circle()
                                        .fill(Color(argbHexSigned: hex))
                                        .frame(width: 26, height: 26)
                                        .overlay {
                                            if selectedColorHex == hex {
                                                Image(systemName: "checkmark")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    HStack(spacing: 12) {
                        Button(editingTagId == nil ? "添加标签" : "保存修改") {
                            let clean = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            let id = editingTagId ?? "tag_\(UUID().uuidString.prefix(8))"
                            preferences.addOrUpdateBillTag(
                                BillTagDef(id: id, name: clean, colorHex: selectedColorHex)
                            )
                            resetEditor()
                        }
                        .disabled(tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if editingTagId != nil {
                            Button("取消编辑", role: .cancel) {
                                resetEditor()
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("已有标签（点击编辑，左滑删除）") {
                    if preferences.billTags.isEmpty {
                        Text("暂无标签，请在上方添加")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(preferences.billTags) { tag in
                            Button {
                                editingTagId = tag.id
                                tagName = tag.name
                                selectedColorHex = tag.colorHex
                                field = .tagName
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(tag.color)
                                        .frame(width: 12, height: 12)
                                    Text(tag.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if editingTagId == tag.id {
                                        Text("编辑中")
                                            .font(.caption)
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            let items = offsets.map { preferences.billTags[$0] }
                            for item in items {
                                if editingTagId == item.id {
                                    resetEditor()
                                }
                                preferences.deleteBillTag(id: item.id)
                            }
                        }
                    }
                }
            }
            .ledgerKeyboard($field)
            .navigationTitle("标签管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func resetEditor() {
        field = nil
        editingTagId = nil
        tagName = ""
    }
}

// MARK: - 高频模板快记 Sheet

struct QuickTemplatesSheet: View {
    private enum Field: Hashable { case title, amount }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore

    @State private var title = ""
    @State private var amountText = ""
    @State private var categoryId = "food_takeout"
    @State private var paymentMethod = ""

    var body: some View {
        NavigationStack {
            List {
                Section("轻点模板一键记账") {
                    ForEach(preferences.quickTemplates) { tpl in
                        Button {
                            do {
                                try ledgerStore.saveManualTransaction(
                                    type: .expense,
                                    amountCents: tpl.defaultAmountCents,
                                    categoryId: tpl.categoryId,
                                    paymentMethod: tpl.defaultPaymentMethod,
                                    transactionContent: tpl.title,
                                    merchantNote: "",
                                    timestamp: Date(),
                                    source: .template
                                )
                                ledgerStore.showToast("已通过模板记账：\(tpl.title) \(Formatters.formatCompactYuan(cents: tpl.defaultAmountCents, privacyBlur: preferences.privacyBlurEnabled))")
                                dismiss()
                            } catch {
                                ledgerStore.showToast(error.localizedDescription)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                CategoryIconBadge(
                                    category: CategoryCatalog.byId(tpl.categoryId, custom: preferences.customCategories),
                                    size: 36
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tpl.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(tpl.defaultPaymentMethod)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Formatters.formatCompactYuan(cents: tpl.defaultAmountCents, privacyBlur: preferences.privacyBlurEnabled))
                                    .font(.system(.body, design: .rounded).weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.tint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        var updated = preferences.quickTemplates
                        updated.remove(atOffsets: offsets)
                        preferences.quickTemplates = updated
                    }
                }

                Section("新增常用模板") {
                    TextField("模板名称（如：早餐）", text: $title)
                        .focused($field, equals: .title)
                    TextField("默认金额（元）", text: $amountText)
                        .focused($field, equals: .amount)
                        .keyboardType(.decimalPad)
                    if !amountText.isEmpty && LedgerAmountInput.cents(amountText) == nil {
                        InputWarning("请输入大于零的金额，最多两位小数")
                    }
                    Picker("分类", selection: $categoryId) {
                        ForEach(CategoryCatalog.expenseCategories(custom: preferences.customCategories)) { cat in
                            Text(cat.name).tag(cat.id)
                        }
                    }
                    Picker("支付方式", selection: $paymentMethod) {
                        Text("不填").tag("")
                        ForEach(preferences.paymentMethods, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    Button("添加模板") {
                        guard let cents = LedgerAmountInput.cents(amountText) else { return }
                        let cat = CategoryCatalog.byId(categoryId, custom: preferences.customCategories)
                        let item = QuickTemplateDef(
                            id: "tpl_\(UUID().uuidString.prefix(8))",
                            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            defaultAmountCents: cents,
                            categoryId: categoryId,
                            defaultPaymentMethod: paymentMethod,
                            iconKey: cat.iconKey,
                            colorHex: cat.colorHex
                        )
                        field = nil
                        preferences.quickTemplates.append(item)
                        title = ""
                        amountText = ""
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || LedgerAmountInput.cents(amountText) == nil)
                }
            }
            .ledgerKeyboard($field, order: [.title, .amount])
            .navigationTitle("高频模板快记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 周期固定账单管理 Sheet

struct RecurringBillsSheet: View {
    private enum Field: Hashable { case title, amount }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore

    @State private var title = ""
    @State private var amountText = ""
    @State private var categoryId = "housing"
    @State private var paymentMethod = ""
    @State private var dayOfMonth = 5

    var body: some View {
        NavigationStack {
            List {
                Section("周期规则列表") {
                    if ledgerStore.recurringRules.isEmpty {
                        Text("暂无周期固定账单（如房租、宽带、会员等）")
                            .foregroundStyle(.secondary)
                    } else {
                        let currentMonth = Formatters.formatMonthKey(date: Date())
                        ForEach(ledgerStore.recurringRules) { rule in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(rule.title)
                                        .font(.headline)
                                    Spacer()
                                    Text(Formatters.formatCompactYuan(cents: rule.amountCents, privacyBlur: preferences.privacyBlurEnabled))
                                        .font(.system(.body, design: .rounded).weight(.semibold))
                                        .monospacedDigit()
                                }
                                HStack {
                                    Text("每月 \(rule.dayOfMonth) 日 · \(CategoryCatalog.byId(rule.categoryId, custom: preferences.customCategories).name)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if rule.lastPostedMonth == currentMonth {
                                        Text("本月已入账")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.green)
                                    } else {
                                        Button("立即入账") {
                                            do {
                                                try ledgerStore.postRecurringRule(uid: rule.uid)
                                                ledgerStore.showToast("已入账：\(rule.title)")
                                            } catch {
                                                ledgerStore.showToast(error.localizedDescription)
                                            }
                                        }
                                        .font(.caption.weight(.semibold))
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    ledgerStore.deleteRecurringRule(uid: rule.uid)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                Section("新增周期账单") {
                    TextField("名称（如：月租房租）", text: $title)
                        .focused($field, equals: .title)
                    TextField("金额（元）", text: $amountText)
                        .focused($field, equals: .amount)
                        .keyboardType(.decimalPad)
                    if !amountText.isEmpty && LedgerAmountInput.cents(amountText) == nil {
                        InputWarning("请输入大于零的金额，最多两位小数")
                    }
                    Picker("分类", selection: $categoryId) {
                        ForEach(CategoryCatalog.expenseCategories(custom: preferences.customCategories)) { cat in
                            Text(cat.name).tag(cat.id)
                        }
                    }
                    Picker("支付方式", selection: $paymentMethod) {
                        Text("不填").tag("")
                        ForEach(preferences.paymentMethods, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    Stepper("每月 \(dayOfMonth) 日入账", value: $dayOfMonth, in: 1...28)

                    Button("保存周期规则") {
                        guard let cents = LedgerAmountInput.cents(amountText) else { return }
                        do {
                            field = nil
                            try ledgerStore.upsertRecurringRule(
                                title: title,
                                amountCents: cents,
                                categoryId: categoryId,
                                paymentMethod: paymentMethod,
                                dayOfMonth: dayOfMonth
                            )
                            title = ""
                            amountText = ""
                            ledgerStore.showToast("已新增周期账单")
                        } catch {
                            ledgerStore.showToast(error.localizedDescription)
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || LedgerAmountInput.cents(amountText) == nil)
                }
            }
            .ledgerKeyboard($field, order: [.title, .amount])
            .navigationTitle("周期账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct MerchantAliasesView: View {
    let store: LedgerStore
    let preferences: PreferencesStore
    @State private var original = ""
    @State private var unified = ""

    private var key: String { original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var name: String { unified.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("原始商家名", text: $original)
                    Menu {
                        ForEach(store.transactions.prefix(300).map(\.merchant).filter { !$0.isEmpty }.uniquedNames.prefix(50), id: \.self) { value in
                            Button(value) { original = value }
                        }
                    } label: {
                        Label("最近商家", systemImage: "clock.arrow.circlepath").labelStyle(.iconOnly)
                    }
                }
                TextField("统一名称，如瑞幸咖啡", text: $unified)
                Button(preferences.merchantAliases[key] == nil ? "添加别名" : "更新别名") {
                    preferences.merchantAliases[key] = name
                    store.refreshAll()
                    original = ""
                    unified = ""
                }
                .disabled(key.isEmpty || name.isEmpty || key == name.lowercased())
            } footer: {
                Text("按完整名称匹配，忽略英文大小写。明细和排行使用统一名称，账单保留原名。")
            }
            Section("已设置") {
                let keys = preferences.merchantAliases.keys.sorted()
                ForEach(keys, id: \.self) { alias in
                    Button {
                        original = alias
                        unified = preferences.merchantAliases[alias] ?? ""
                    } label: {
                        LabeledContent(alias, value: preferences.merchantAliases[alias] ?? "")
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    for index in offsets { preferences.merchantAliases.removeValue(forKey: keys[index]) }
                    store.refreshAll()
                }
            }
        }
        .navigationTitle("商家别名")
    }
}
