import SwiftUI
import UIKit

struct TransactionDetailSheet: View {
    private enum Field: Hashable { case amount, merchant, note, refund, refundNote }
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
    @State private var merchant: String = ""
    @State private var merchantNote: String = ""
    @State private var timestamp: Date = Date()
    @State private var selectedTags: [String] = []
    @State private var receiptImage: UIImage?
    @State private var receiptChanged: Bool = false

    // 弹窗状态
    @State private var showTagManager: Bool = false
    @State private var showFullReceiptPreview: Bool = false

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

    var body: some View {
        NavigationStack {
            Form {
                if isEditing {
                    editFormSections
                } else {
                    detailSections
                }
            }
            .ledgerKeyboard($field, order: isEditing ? [.amount, .merchant, .note] : [.refund, .refundNote])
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

            DatePicker("时间", selection: $timestamp, displayedComponents: [.date, .hourAndMinute])
        }

        Section("支付对象与备注") {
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
        Section {
            VStack(spacing: 8) {
                CategoryIconBadge(category: cat, size: 52)
                Text(transaction.displayTitle(categoryName: cat.name))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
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
            if !transaction.merchant.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("支付对象")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(transaction.merchant)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            if !transaction.merchantNote.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("备注")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(transaction.merchantNote)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            if isLoanRelated && !transaction.counterparty.isEmpty {
                LabeledContent("借还对象", value: transaction.counterparty)
            }
            if !transaction.tags.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("标签")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TagFlowLayout(spacing: 6) {
                        ForEach(transaction.tags, id: \.self) { tagName in
                            let color = preferences.tagColor(for: tagName)
                            Text(tagName)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(color.opacity(0.14), in: Capsule())
                                .foregroundStyle(color)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }

        if let img = receiptImage {
            Section("票据附件") {
                Button {
                    showFullReceiptPreview = true
                } label: {
                    HStack(spacing: 12) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("查看票据照片")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("轻点可全屏查看原图")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }

        if transaction.type == .expense {
            Section("售后退款") {
                if !linkedRefunds.isEmpty {
                    ForEach(linkedRefunds) { ref in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ref.displayTitle(categoryName: "退款"))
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

    // MARK: - 数据同步

    private func resetEditFields() {
        amountText = Formatters.centsToInputString(transaction.amountCents)
        categoryId = transaction.categoryId
        paymentMethod = transaction.paymentMethod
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
