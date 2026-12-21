import SwiftUI
import UIKit

struct TransactionDetailSheet: View {
    private enum Field: Hashable { case amount, merchant, content, note, refund, refundNote }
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

    // 编辑字段
    @State private var amountText: String = ""
    @State private var categoryId: String = ""
    @State private var paymentMethod: String = ""
    @State private var fundingSource = ""
    @State private var transactionContent = ""
    @State private var merchant: String = ""
    @State private var merchantNote: String = ""
    @State private var timestamp: Date = Date()
    @State private var selectedTags: [String] = []
    @State private var receiptImage: UIImage?
    @State private var receiptChanged: Bool = false

    // 弹窗状态
    @State private var showTagManager: Bool = false
    @State private var showFullReceiptPreview: Bool = false
    @State private var confirmDelete: Bool = false

    // 退款面板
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

    private var isLoanRelated: Bool {
        switch transaction.type {
        case .lend, .lendRepay, .borrow, .borrowRepay:
            return true
        case .expense, .income, .refund:
            return false
        }
    }

    private var amountColor: Color {
        switch transaction.type {
        case .expense: return financeColors.expense
        case .income: return financeColors.income
        case .refund: return financeColors.refund
        case .lend, .lendRepay, .borrow, .borrowRepay: return financeColors.loan
        }
    }

    private var amountPrefixSign: String {
        switch transaction.cashFlowDirection {
        case .out: return "-"
        case .in: return "+"
        case .internal: return ""
        }
    }

    private var totalRefundedCents: Int64 {
        linkedRefunds.reduce(Int64(0)) { $0 + $1.amountCents }
    }

    var body: some View {
        NavigationStack {
            Form {
                if isEditing {
                    editFormSections
                } else {
                    detailSections
                }
            }
            .ledgerKeyboard($field, order: isEditing ? [.amount, .merchant, .content, .note] : [.refund, .refundNote])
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
            .sheet(isPresented: $showTagManager) {
                TagManagementSheet(preferences: preferences)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showFullReceiptPreview) {
                if let img = receiptImage {
                    FullScreenReceiptViewer(image: img)
                }
            }
            .confirmationDialog("确定删除这条账单？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除账单", role: .destructive) {
                    do {
                        try ledgerStore.deleteTransactionSafely(uid: transaction.uid, allowUndoToast: true)
                        dismiss()
                    } catch {
                        saveError = error.localizedDescription
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后可在页面底部提示中点击撤销恢复。")
            }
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

    // MARK: - 编辑模式分区（每个字段均有清晰标题）

    @ViewBuilder
    private var editFormSections: some View {
        Section("金额（元）") {
            HStack(spacing: 6) {
                Text("¥")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundStyle(.secondary)
                TextField("0.00", text: $amountText)
                    .focused($field, equals: .amount)
                    .keyboardType(.decimalPad)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .monospacedDigit()
            }
            .padding(.vertical, 4)

            if LedgerAmountInput.cents(amountText) == nil {
                InputWarning("请输入大于零的金额，最多两位小数")
            }
        }

        Section("分类与支付") {
            if transaction.type == .expense || transaction.type == .income {
                Picker("分类", selection: $categoryId) {
                    ForEach(editableCategories) { cat in
                        Text(cat.name).tag(cat.id)
                    }
                }
            }

            Picker("支付方式", selection: $paymentMethod) {
                Text("不填").tag("")
                let methods = (!paymentMethod.isEmpty && !preferences.paymentMethods.contains(paymentMethod))
                    ? ([paymentMethod] + preferences.paymentMethods)
                    : preferences.paymentMethods
                ForEach(methods, id: \.self) { m in
                    Text(m).tag(m)
                }
            }

            FundingSourceField(selection: $fundingSource, sources: preferences.fundingSources)
            DatePicker("时间", selection: $timestamp, displayedComponents: [.date, .hourAndMinute])
        }

        Section("交易信息") {
            VStack(alignment: .leading, spacing: 6) {
                Text("商家（可选）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("商户或收付款方", text: $merchant, axis: .vertical)
                    .focused($field, equals: .merchant)
                    .lineLimit(1...3)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("交易内容").font(.caption).foregroundStyle(.secondary)
                TextField("商品或服务", text: $transactionContent, axis: .vertical)
                    .focused($field, equals: .content)
                    .lineLimit(1...4)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("备注（可选）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("补充说明", text: $merchantNote, axis: .vertical)
                    .focused($field, equals: .note)
                    .lineLimit(2...5)
            }
            .padding(.vertical, 2)
        }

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
            Text("标签")
        }

        Section("票据附件（可选）") {
            ReceiptAttachmentSectionContent(
                receiptImage: Binding(
                    get: { receiptImage },
                    set: { newImg in
                        receiptImage = newImg
                        receiptChanged = true
                    }
                ),
                onRemove: {
                    receiptImage = nil
                    receiptChanged = true
                }
            )
        }
    }

    // MARK: - 查看模式分区

    @ViewBuilder
    private var detailSections: some View {
        let cat = CategoryCatalog.byId(transaction.categoryId, custom: preferences.customCategories)
        let refundedCents = totalRefundedCents

        // 1. 顶部交易凭证头卡
        Section {
            VStack(spacing: 12) {
                CategoryIconBadge(category: cat, size: 56)

                VStack(spacing: 4) {
                    HeroAmountText(
                        cents: transaction.amountCents,
                        privacyBlur: preferences.privacyBlurEnabled,
                        prefixSign: amountPrefixSign,
                        wholeFont: .system(size: 34, weight: .bold, design: .rounded),
                        symbolFont: .system(size: 21, weight: .semibold, design: .rounded),
                        fractionFont: .system(size: 19, weight: .semibold, design: .rounded),
                        color: amountColor
                    )

                    Text(transaction.displayTitle(categoryName: cat.name))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 8)
                }

                // 类型与来源微胶囊
                HStack(spacing: 8) {
                    Text(transaction.type.displayLabel)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(amountColor.opacity(0.13), in: Capsule())
                        .foregroundStyle(amountColor)

                    HStack(spacing: 4) {
                        Image(systemName: transaction.source.sfSymbol)
                            .font(.system(size: 10, weight: .semibold))
                        Text(transaction.source.displayLabel)
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(.secondary)
                }

                // 若该支出有关联退款，展示原消费 / 已退 / 实付净额
                if transaction.type == .expense && refundedCents > 0 {
                    Divider()
                        .padding(.top, 2)

                    HStack(spacing: 0) {
                        detailMiniSummaryColumn(
                            label: "原消费",
                            cents: transaction.amountCents,
                            color: .secondary
                        )
                        detailMiniSummaryColumn(
                            label: "已退款",
                            cents: refundedCents,
                            color: financeColors.refund
                        )
                        detailMiniSummaryColumn(
                            label: "实付净额",
                            cents: max(0, transaction.amountCents - refundedCents),
                            color: .primary
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowBackground(SummaryBackground())
        }

        // 2. 结构化核心字段
        Section("账单信息") {
            HStack(spacing: 10) {
                Circle()
                    .fill(cat.color)
                    .frame(width: 9, height: 9)
                    .frame(width: 20, alignment: .center)
                Text("分类")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(cat.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }

            detailInfoRow(
                icon: "calendar",
                title: "时间",
                value: Formatters.formatFullDateTime(date: transaction.timestamp)
            )

            if !transaction.paymentMethod.isEmpty {
                detailInfoRow(
                    icon: "creditcard",
                    title: "支付方式",
                    value: transaction.paymentMethod
                )
            }

            if !transaction.fundingSource.isEmpty {
                detailInfoRow(icon: "wallet.bifold", title: "资金来源", value: transaction.fundingSource)
            }
            if transaction.merchantName != transaction.merchant {
                detailInfoRow(icon: "storefront", title: "统一商家", value: transaction.merchantName)
            }
            if !transaction.transactionContent.isEmpty {
                detailInfoRow(icon: "text.alignleft", title: "交易内容", value: transaction.transactionContent, selectable: true)
            }
            if !transaction.merchant.isEmpty {
                detailInfoRow(
                    icon: "storefront",
                    title: "商家",
                    value: transaction.merchant,
                    selectable: true
                )
            }

            detailInfoRow(
                icon: transaction.source.sfSymbol,
                title: "记录来源",
                value: transaction.source.displayLabel
            )

            if isLoanRelated && !transaction.counterparty.isEmpty {
                detailInfoRow(
                    icon: "person.2",
                    title: "借还对象",
                    value: transaction.counterparty
                )
            }
        }

        // 3. 备注与标签（按需独立呈现，保持整齐阅读感）
        if !transaction.merchantNote.isEmpty || !transaction.tags.isEmpty {
            Section("备注与标签") {
                if !transaction.merchantNote.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "text.alignleft")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("备注")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Text(transaction.merchantNote)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                }

                if !transaction.tags.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "tag")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("标签")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        TagFlowLayout(spacing: 8) {
                            ForEach(transaction.tags, id: \.self) { tagName in
                                TagChipView(
                                    name: tagName,
                                    color: preferences.tagColor(for: tagName),
                                    compact: false
                                )
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }

        // 4. 票据附件
        if let img = receiptImage {
            Section("票据附件") {
                Button {
                    showFullReceiptPreview = true
                } label: {
                    HStack(spacing: 14) {
                        ZStack(alignment: .bottomTrailing) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 84, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                }
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(.black.opacity(0.52), in: Circle())
                                .padding(4)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("票据照片")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("轻点全屏查看原图")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }

        // 5. 售后退款（仅消费显示）
        if transaction.type == .expense {
            Section {
                if !linkedRefunds.isEmpty {
                    ForEach(linkedRefunds) { ref in
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.body)
                                .foregroundStyle(financeColors.refund)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ref.displayTitle(categoryName: "退款"))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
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
                    Label("该笔消费已全额退款", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(financeColors.refund)
                }
            } header: {
                Text("售后退款")
            }
        }

        // 6. 删除操作（带确认防误触）
        Section {
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                HStack {
                    Spacer()
                    Label("删除该账单", systemImage: "trash")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
            }
        }
    }

    private func detailInfoRow(
        icon: String,
        title: String,
        value: String,
        selectable: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20, alignment: .center)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 12)
            if selectable {
                Text(value)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                Text(value)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 1)
    }

    private func detailMiniSummaryColumn(label: String, cents: Int64, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 数据同步

    private func resetEditFields() {
        amountText = Formatters.centsToInputString(transaction.amountCents)
        categoryId = transaction.categoryId
        paymentMethod = transaction.paymentMethod
        fundingSource = transaction.fundingSource
        transactionContent = transaction.transactionContent
        merchant = transaction.merchant
        merchantNote = transaction.merchantNote
        timestamp = transaction.timestamp
        selectedTags = transaction.tags
        receiptImage = ReceiptPhotoStore.loadImage(for: transaction.receiptLocalPath)
        receiptChanged = false
    }

    private func saveEdit() {
        guard let cents = LedgerAmountInput.cents(amountText) else { return }
        field = nil

        var finalReceiptPath = transaction.receiptLocalPath
        if receiptChanged {
            if let newImg = receiptImage {
                if let saved = ReceiptPhotoStore.saveImage(newImg) {
                    ReceiptPhotoStore.deleteImage(for: transaction.receiptLocalPath)
                    finalReceiptPath = saved
                }
            } else {
                ReceiptPhotoStore.deleteImage(for: transaction.receiptLocalPath)
                finalReceiptPath = nil
            }
        }

        do {
            try ledgerStore.updateTransaction(
                uid: transaction.uid,
                amountCents: cents,
                categoryId: categoryId,
                timestamp: timestamp,
                paymentMethod: paymentMethod,
                fundingSource: fundingSource,
                transactionContent: transactionContent,
                merchant: merchant,
                merchantNote: merchantNote,
                tags: selectedTags,
                receiptLocalPath: finalReceiptPath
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
