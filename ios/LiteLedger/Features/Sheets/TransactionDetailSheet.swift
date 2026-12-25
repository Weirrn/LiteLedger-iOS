import SwiftUI
import UIKit

struct TransactionDetailSheet: View {
    private enum Field: Hashable { case amount, merchant, content, note, refund, refundNote }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.financeColors) private var financeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let transaction: TransactionSnapshot
    let initialEditing: Bool
    let initialRefundMode: Bool
    var syncScheduler: SyncScheduler? = nil
    var autoAccountingCoordinator: AutoAccountingCoordinator? = nil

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

    // 编辑辅助交互状态
    @State private var showCategoryPicker: Bool = false
    @State private var showAllCategories: Bool = false
    @State private var rankedCategories: [LedgerCategory] = []
    @State private var confirmDiscardEdit: Bool = false

    // 弹窗状态
    @State private var showTagManager: Bool = false
    @State private var showFullReceiptPreview: Bool = false
    @State private var confirmDelete: Bool = false
    @State private var confirmRemoveVoucher: Bool = false
    @State private var isDownloadingCloudReceipt: Bool = false
    @State private var cloudReceiptError: String? = nil

    private var linkedAutoVoucher: AutoVoucherRecord? {
        autoAccountingCoordinator?.voucherRecord(for: transaction.uid)
    }

    private func voucherRetentionDescription(_ record: AutoVoucherRecord) -> String {
        if record.isPinnedPermanent {
            return "已设为永久保留 · 仅存本机"
        }
        guard let policy = autoAccountingCoordinator?.settings.retentionPolicy else {
            return "交易凭证 · 仅存本机"
        }
        if let expiry = policy.expirationDate(from: record.confirmedAt) {
            return "将于 \(Formatters.formatDateKey(date: expiry)) 到期清理 · 仅存本机"
        }
        return "\(policy.label) · 仅存本机"
    }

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

    private var editingCategory: LedgerCategory {
        CategoryCatalog.byId(categoryId, custom: preferences.customCategories)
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

    /// 详情页合并展示支付渠道与资金来源（方案 1.A）
    private var mergedPaymentDisplay: String? {
        let method = transaction.paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = transaction.fundingSource.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (method.isEmpty, source.isEmpty) {
        case (true, true): return nil
        case (false, true): return method
        case (true, false): return source
        case (false, false):
            return method == source ? method : "\(method) · \(source)"
        }
    }

    /// 详情页展示的商家主名（统一商家名优先）与原名副文案
    private var merchantDisplayInfo: (primary: String, original: String?)? {
        let unified = transaction.merchantName.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = transaction.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = unified.isEmpty ? raw : unified
        guard !primary.isEmpty else { return nil }
        let original = (!raw.isEmpty && raw != primary) ? raw : nil
        return (primary, original)
    }

    private var recentMerchants: [String] {
        Array(
            ledgerStore.transactions
                .prefix(100)
                .map(\.merchantName)
                .filter { !$0.isEmpty }
                .uniquedNames
                .prefix(20)
        )
    }

    private var suggestedSources: [String] {
        let recent = ledgerStore.transactions.lazy
            .filter { $0.paymentMethod == paymentMethod && !$0.fundingSource.isEmpty }
            .prefix(12)
            .map(\.fundingSource)
        return (Array(recent) + preferences.fundingSources).uniquedNames
    }

    private var hasUnsavedChanges: Bool {
        amountText != Formatters.centsToInputString(transaction.amountCents) ||
        categoryId != transaction.categoryId ||
        paymentMethod != transaction.paymentMethod ||
        fundingSource != transaction.fundingSource ||
        transactionContent != transaction.transactionContent ||
        merchant != transaction.merchant ||
        merchantNote != transaction.merchantNote ||
        abs(timestamp.timeIntervalSince(transaction.timestamp)) >= 1 ||
        selectedTags != transaction.tags ||
        receiptChanged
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
            .listSectionSpacing(14)
            .ledgerKeyboard($field, order: isEditing ? [.amount, .merchant, .content, .note] : [.refund, .refundNote])
            .navigationTitle(isEditing ? "编辑账单" : "账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isEditing && hasUnsavedChanges)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isEditing ? "取消" : "关闭") {
                        handleCancelTapped()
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
                            enterEditingMode()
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
                    FullScreenReceiptViewer(
                        image: img,
                        title: linkedAutoVoucher != nil ? "交易凭证" : "票据附件"
                    )
                }
            }
            .confirmationDialog("移除此交易凭证？", isPresented: $confirmRemoveVoucher, titleVisibility: .visible) {
                Button("移除凭证（保留账单）", role: .destructive) {
                    removeLinkedVoucher()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅删除本机关联的截图文件，正式账单与统计数据不受影响。")
            }
            .confirmationDialog("放弃未保存的修改？", isPresented: $confirmDiscardEdit, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) {
                    discardEdit()
                }
                Button("继续编辑", role: .cancel) {}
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
            .sensoryFeedback(.selection, trigger: categoryId) { old, new in
                isEditing && old != new
            }
            .onAppear {
                guard !didPrepare else { return }
                didPrepare = true
                isEditing = initialEditing
                prepareRankedCategories()
                resetEditFields()
                if initialRefundMode && transaction.type == .expense && remainingRefundableCents > 0 {
                    refundAmountText = Formatters.centsToInputString(remainingRefundableCents)
                    showRefundPanel = true
                }
            }
        }
    }

    // MARK: - 编辑模式分区（与查看模式字段顺序 1:1 对齐）

    @ViewBuilder
    private var editFormSections: some View {
        // 1. 金额头卡（联动当前分类徽章与类型语义色）
        Section {
            HStack(spacing: 14) {
                CategoryIconBadge(category: editingCategory, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(transaction.type.displayLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(amountColor)
                    HStack(spacing: 4) {
                        Text("¥")
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(.secondary)
                        TextField("0.00", text: $amountText)
                            .focused($field, equals: .amount)
                            .keyboardType(.decimalPad)
                            .font(.system(.title, design: .rounded).weight(.bold))
                            .monospacedDigit()
                            .accessibilityLabel("金额，元")
                    }
                }
            }
            .padding(.vertical, 4)

            if LedgerAmountInput.cents(amountText) == nil {
                InputWarning("请输入大于零的金额，最多两位小数")
            }
        }

        // 2. 账单信息（严格对齐查看态顺序：商家 → 交易内容 → 分类 → 时间）
        Section("账单信息") {
            HStack(spacing: 10) {
                Image(systemName: "storefront")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                TextField(transaction.type == .income ? "付款方" : "商家", text: $merchant, axis: .vertical)
                    .focused($field, equals: .merchant)
                    .font(.body.weight(.medium))
                    .lineLimit(1...3)
                if !recentMerchants.isEmpty {
                    Menu {
                        ForEach(recentMerchants, id: \.self) { name in
                            Button(name) { merchant = name }
                        }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("最近商家")
                }
            }

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "text.alignleft")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                TextField("交易内容（商品或服务）", text: $transactionContent, axis: .vertical)
                    .focused($field, equals: .content)
                    .lineLimit(1...4)
            }

            if transaction.type == .expense || transaction.type == .income {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        field = nil
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                            showCategoryPicker.toggle()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.grid.2x2")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            Text("分类")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            HStack(spacing: 6) {
                                CategoryIconBadge(category: editingCategory, size: 24)
                                Text(editingCategory.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                            }
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showCategoryPicker ? 180 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(editingCategory.name)
                    .accessibilityHint(showCategoryPicker ? "轻点收起分类列表" : "轻点展开选择分类")

                    if showCategoryPicker {
                        Divider()
                        CategoryIconGridPicker(
                            categories: rankedCategories,
                            selection: $categoryId,
                            showAll: $showAllCategories,
                            onSelect: {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                    showCategoryPicker = false
                                }
                            },
                            onToggleExpand: { field = nil }
                        )
                        .padding(.top, 2)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "calendar")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                DatePicker("时间", selection: $timestamp, displayedComponents: [.date, .hourAndMinute])
            }
        }

        // 3. 支付方式（渠道与资金来源相邻，统一 22pt 左侧图标轴）
        Section("支付方式") {
            HStack(spacing: 10) {
                Image(systemName: "creditcard")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                Picker("支付渠道", selection: $paymentMethod) {
                    Text("不填").tag("")
                    let methods = (!paymentMethod.isEmpty && !preferences.paymentMethods.contains(paymentMethod))
                        ? ([paymentMethod] + preferences.paymentMethods)
                        : preferences.paymentMethods
                    ForEach(methods, id: \.self) { m in
                        Text(m).tag(m)
                    }
                }
            }

            FundingSourceField(
                selection: $fundingSource,
                sources: suggestedSources,
                placeholder: "资金来源（如零钱、信用卡）"
            )
        }

        // 4. 备注与标签
        Section("备注与标签") {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "note.text")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                TextField("补充说明", text: $merchantNote, axis: .vertical)
                    .focused($field, equals: .note)
                    .lineLimit(2...5)
            }

            TagSelectionSectionContent(
                preferences: preferences,
                selectedTags: $selectedTags,
                onOpenManageTags: {
                    field = nil
                    showTagManager = true
                }
            )
        }

        // 5. 票据附件
        Section("票据附件") {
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
                CategoryIconBadge(category: cat, size: 54)

                VStack(spacing: 4) {
                    HeroAmountText(
                        cents: transaction.amountCents,
                        privacyBlur: preferences.privacyBlurEnabled,
                        prefixSign: amountPrefixSign,
                        wholeFont: .system(size: 36, weight: .bold, design: .rounded),
                        symbolFont: .system(size: 22, weight: .semibold, design: .rounded),
                        fractionFont: .system(size: 20, weight: .semibold, design: .rounded),
                        color: amountColor
                    )

                    Text(transaction.displayTitle(categoryName: cat.name))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 8)
                }

                // 类型与记录来源微胶囊（避免下方重复占用“记录来源”行）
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
                    HStack(spacing: 0) {
                        detailMiniSummaryColumn(
                            label: "原消费",
                            cents: transaction.amountCents,
                            color: .secondary
                        )
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 0.5, height: 24)
                            .accessibilityHidden(true)
                        detailMiniSummaryColumn(
                            label: "已退款",
                            cents: refundedCents,
                            color: financeColors.refund
                        )
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 0.5, height: 24)
                            .accessibilityHidden(true)
                        detailMiniSummaryColumn(
                            label: "实付净额",
                            cents: max(0, transaction.amountCents - refundedCents),
                            color: .primary
                        )
                    }
                    .padding(.vertical, 10)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .listRowBackground(SummaryBackground())
        }

        // 2. 结构化核心字段（按查账核对重要度排序：对象/商家 → 交易内容 → 分类 → 时间 → 支付方式）
        Section("账单信息") {
            if isLoanRelated && !transaction.counterparty.isEmpty {
                detailInfoRow(
                    icon: "person.2",
                    title: "借还对象",
                    value: transaction.counterparty,
                    selectable: true
                )
            }

            if let merchantInfo = merchantDisplayInfo {
                detailInfoRow(
                    icon: "storefront",
                    title: transaction.type == .income ? "付款方" : "商家",
                    value: merchantInfo.primary,
                    subtitle: merchantInfo.original.map { "原名：\($0)" },
                    selectable: true
                )
            }

            if !transaction.transactionContent.isEmpty {
                detailInfoRow(
                    icon: "text.alignleft",
                    title: "交易内容",
                    value: transaction.transactionContent,
                    selectable: true
                )
            }

            HStack(spacing: 10) {
                Circle()
                    .fill(cat.color)
                    .frame(width: 9, height: 9)
                    .frame(width: 20, height: 20, alignment: .center)
                Text("分类")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(cat.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .padding(.vertical, 1)

            detailInfoRow(
                icon: "calendar",
                title: "时间",
                value: Formatters.formatFullDateTime(date: transaction.timestamp),
                monospaced: true
            )

            if let paymentSummary = mergedPaymentDisplay {
                detailInfoRow(
                    icon: "creditcard",
                    title: "支付方式",
                    value: paymentSummary
                )
            }
        }

        // 3. 备注与标签（按需独立呈现，保持整齐阅读感）
        if !transaction.merchantNote.isEmpty || !transaction.tags.isEmpty {
            Section("备注与标签") {
                if !transaction.merchantNote.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "note.text")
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

        // 4. 交易凭证 / 票据附件（支持本地查看、双指缩放、单张永久保留、主动移除、保留清理状态与云端按需下载）
        if let img = receiptImage {
            let voucher = linkedAutoVoucher
            Section(voucher != nil ? "交易凭证" : "票据附件") {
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
                            Text(voucher != nil ? "支付截图凭证" : "票据照片")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(voucher.map(voucherRetentionDescription) ?? "轻点全屏查看原图（支持双指缩放）")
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

                if let voucher, let autoCoord = autoAccountingCoordinator {
                    Toggle("永久保留此凭证", isOn: Binding(
                        get: { voucher.isPinnedPermanent },
                        set: { pinned in
                            autoCoord.setVoucherPinnedPermanent(transactionUid: transaction.uid, pinned: pinned)
                        }
                    ))
                    .font(.subheadline)

                    Button(role: .destructive) {
                        confirmRemoveVoucher = true
                    } label: {
                        Label("移除交易凭证", systemImage: "photo.badge.minus")
                            .font(.subheadline)
                    }
                }
            }
        } else if let voucher = linkedAutoVoucher, voucher.status != .active {
            Section("交易凭证") {
                HStack(spacing: 10) {
                    Image(systemName: voucher.status == .cleanedByPolicy ? "checkmark.seal" : "photo.badge.exclamationmark")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voucher.status.label)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(voucherCleanedSubtitle(voucher))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } else if let sha = transaction.receiptSha256, !sha.isEmpty,
                  let scheduler = syncScheduler, scheduler.stateSnapshot.isSyncEnabled {
            Section("票据附件") {
                Button {
                    downloadCloudReceipt(sha256: sha, scheduler: scheduler)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.blue.opacity(0.12))
                                .frame(width: 44, height: 44)
                            if isDownloadingCloudReceipt {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "icloud.and.arrow.down")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.blue)
                            }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(isDownloadingCloudReceipt ? "正在下载云端票据照片..." : "云端票据照片")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("轻点按需下载并缓存至本机")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDownloadingCloudReceipt)

                if let cloudReceiptError {
                    InputWarning(cloudReceiptError)
                }
            }
        }

        // 5. 退款（仅消费显示，按钮文案去噪）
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
                        HStack(spacing: 6) {
                            Text("¥")
                                .font(.system(.headline, design: .rounded).weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("最多 \(Formatters.formatYuan(cents: remainingRefundableCents))", text: $refundAmountText)
                                .focused($field, equals: .refund)
                                .keyboardType(.decimalPad)
                                .font(.system(.body, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                        }
                        if validRefund == nil {
                            InputWarning("退款金额须大于零且不超过可退金额，最多两位小数")
                        }
                        DatePicker("退款日期", selection: $refundDate, displayedComponents: .date)
                        TextField("退款备注", text: $refundNote)
                            .focused($field, equals: .refundNote)
                        HStack(spacing: 12) {
                            Button("取消", role: .cancel) {
                                field = nil
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                    showRefundPanel = false
                                }
                                refundNote = ""
                                refundDate = Date()
                            }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)

                            Button("确认退款") {
                                submitRefund()
                            }
                            .ledgerAction()
                            .disabled(validRefund == nil)
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.vertical, 2)
                    } else {
                        Button {
                            refundAmountText = Formatters.centsToInputString(remainingRefundableCents)
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                showRefundPanel = true
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.uturn.backward.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(financeColors.refund)
                                Text("添加退款")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(financeColors.refund)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Label("已全额退款", systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(financeColors.refund)
                }
            } header: {
                HStack {
                    Text("退款")
                    Spacer()
                    if !linkedRefunds.isEmpty && remainingRefundableCents > 0 && !preferences.privacyBlurEnabled {
                        Text("可退 \(Formatters.formatCompactYuan(cents: remainingRefundableCents))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .textCase(nil)
                    }
                }
            }
        }

        // 6. 删除操作（带确认防误触）
        Section {
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                HStack {
                    Spacer()
                    Label("删除账单", systemImage: "trash")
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
        subtitle: String? = nil,
        selectable: Bool = false,
        monospaced: Bool = false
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
            VStack(alignment: .trailing, spacing: 2) {
                valueText(value, selectable: selectable, monospaced: monospaced)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func valueText(_ value: String, selectable: Bool, monospaced: Bool) -> some View {
        let base = Text(value)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
        if selectable && monospaced {
            base.monospacedDigit().textSelection(.enabled)
        } else if selectable {
            base.textSelection(.enabled)
        } else if monospaced {
            base.monospacedDigit()
        } else {
            base
        }
    }

    private func detailMiniSummaryColumn(label: String, cents: Int64, color: Color) -> some View {
        VStack(spacing: 3) {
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

    // MARK: - 交互与数据同步

    private func prepareRankedCategories() {
        let targetType: TransactionType = transaction.type == .income ? .income : .expense
        let customOrder = targetType == .income ? preferences.incomeCategoryOrder : preferences.expenseCategoryOrder
        rankedCategories = LedgerCalculator.rankCategoriesByFrequency(
            transactions: ledgerStore.transactions,
            type: targetType,
            customCategories: preferences.customCategories,
            customOrderIds: customOrder
        )
    }

    private func enterEditingMode() {
        field = nil
        showCategoryPicker = false
        showAllCategories = false
        prepareRankedCategories()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
            isEditing = true
        }
    }

    private func handleCancelTapped() {
        field = nil
        if isEditing {
            if hasUnsavedChanges {
                confirmDiscardEdit = true
            } else {
                discardEdit()
            }
        } else {
            dismiss()
        }
    }

    private func discardEdit() {
        showCategoryPicker = false
        showAllCategories = false
        if !initialEditing {
            resetEditFields()
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                isEditing = false
            }
        } else {
            dismiss()
        }
    }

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

    private func voucherCleanedSubtitle(_ record: AutoVoucherRecord) -> String {
        switch record.status {
        case .cleanedByPolicy:
            if let cleaned = record.cleanedAt {
                return "已于 \(Formatters.formatDateKey(date: cleaned)) 按保留策略清理，账单及统计数据不受影响。"
            }
            return "已按保留策略清理，账单及统计数据不受影响。"
        case .removedByUser:
            return "该交易凭证已手动移除，账单数据不受影响。"
        case .missingOnDisk:
            return "本机凭证图片文件已失效或被移除，账单数据不受影响。"
        case .active:
            return ""
        }
    }

    private func removeLinkedVoucher() {
        if let autoCoord = autoAccountingCoordinator {
            autoCoord.removeVoucherManually(transactionUid: transaction.uid)
        } else if let path = transaction.receiptLocalPath {
            ReceiptPhotoStore.deleteImage(for: path)
            ledgerStore.detachLocalReceiptPathWithoutSync(uid: transaction.uid)
        }
        receiptImage = nil
        ledgerStore.showToast("已移除交易凭证")
    }

    private func downloadCloudReceipt(sha256: String, scheduler: SyncScheduler) {
        isDownloadingCloudReceipt = true
        cloudReceiptError = nil
        Task {
            do {
                let img = try await scheduler.downloadReceiptOnDemand(transactionUid: transaction.uid, sha256: sha256)
                receiptImage = img
            } catch {
                cloudReceiptError = "下载失败：\(error.localizedDescription)"
            }
            isDownloadingCloudReceipt = false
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
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                showRefundPanel = false
            }
            refundDate = Date()
            refundNote = ""
            ledgerStore.showToast("已添加退款 \(Formatters.formatCompactYuan(cents: cents, privacyBlur: preferences.privacyBlurEnabled))")
        } catch {
            saveError = error.localizedDescription
        }
    }
}
