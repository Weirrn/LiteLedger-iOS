import SwiftUI

/// 快捷记账紧凑型确认面板（原生 Bottom Sheet，严格遵循「自动识别、人工确认」）
struct QuickCaptureConfirmSheet: View {
    private enum Field: Hashable {
        case amount
        case merchant
        case content
        case remark
    }

    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors
    @Environment(\.dynamicTypeSize) private var typeSize

    let coordinator: CaptureCoordinator
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let aiConfigStore: AiConfigStore
    let onEditMore: (RecognizedTransactionDraft, String?, Bool) -> Void
    let onOpenManualEntry: () -> Void
    let onOpenAiSettings: () -> Void

    @State private var hydratedSessionId: UUID?
    @State private var draft: RecognizedTransactionDraft?
    @State private var initialDraftSnapshot: EditableBaseline?
    @State private var amountText: String = ""
    @State private var rememberMerchantRule: Bool = false
    @State private var userDidChangeCategory: Bool = false
    @State private var allowDuplicateOverride: Bool = false

    @State private var showCategoryPicker: Bool = false
    @State private var showDatePicker: Bool = false
    @State private var showAiSettings: Bool = false
    @State private var inspectingExistingTransaction: TransactionSnapshot?
    @State private var confirmDiscardAlert: Bool = false
    @State private var commitErrorMessage: String?
    @State private var saveSuccessTrigger: Bool = false

    private struct EditableBaseline: Equatable {
        let amountCents: Int64
        let type: TransactionType
        let merchant: String
        let categoryId: String
        let paymentMethod: String
        let fundingSource: String
        let transactionContent: String
        let tags: [String]
        let remark: String
        let transactionDate: Date?
    }

    private var session: CaptureSession? {
        coordinator.activeSession
    }

    private var isAwaitingClipboard: Bool {
        if case .clipboardPrompt = session?.input {
            return draft == nil && session?.isProcessing == false && session?.result == nil
        }
        return false
    }

    private var hasUserEdits: Bool {
        guard let draft, let baseline = initialDraftSnapshot else { return false }
        let current = EditableBaseline(
            amountCents: LedgerAmountInput.cents(amountText) ?? draft.amountCents,
            type: draft.type,
            merchant: draft.merchant.trimmingCharacters(in: .whitespacesAndNewlines),
            categoryId: draft.categoryId,
            paymentMethod: draft.paymentMethod,
            fundingSource: draft.fundingSource,
            transactionContent: draft.transactionContent,
            tags: draft.tags,
            remark: draft.remark.trimmingCharacters(in: .whitespacesAndNewlines),
            transactionDate: draft.transactionDate
        )
        return current != baseline
    }

    private var currentAmountCents: Int64 {
        LedgerAmountInput.cents(amountText) ?? 0
    }

    private var hasConfirmedDuplicate: Bool {
        draft?.duplicateMatches.contains(where: { $0.isHighConfidenceDuplicate }) == true
    }

    private var canConfirmSave: Bool {
        guard let draft, session?.isProcessing == false, !coordinator.isSaving else { return false }
        guard currentAmountCents > 0 else { return false }
        if hasConfirmedDuplicate && !allowDuplicateOverride {
            return false
        }
        return draft.amountCents >= 0
    }

    private var sourceSubtitle: String {
        if let draft {
            if draft.paymentPlatform != .unknown {
                return draft.paymentPlatform.displayName
            }
            return draft.entrySource.shortLabel
        }
        if let platform = session?.result?.paymentPlatform, platform != .unknown {
            return platform.displayName
        }
        return session?.input.entrySource.shortLabel ?? "快捷记账"
    }

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    if session.isProcessing {
                        processingView(stage: session.stage)
                    } else if isAwaitingClipboard {
                        clipboardImportView
                    } else if let draft {
                        confirmContentView(draft: draft, result: session.result)
                    } else {
                        blockedOrEmptyView(session: session)
                    }
                } else {
                    ContentUnavailableView(
                        "暂无待确认账单",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("可通过轻点背面快捷指令或剪贴板导入支付页面。")
                    )
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        requestCancel()
                    }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("确认记账")
                            .font(.headline)
                        Text(sourceSubtitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let draft, session?.isProcessing == false {
                    bottomActionBar(draft: draft)
                }
            }
            .ledgerKeyboard($focusedField, order: [.amount, .merchant, .content, .remark])
            .interactiveDismissDisabled(hasUserEdits)
            .confirmationDialog("放弃本次修改？", isPresented: $confirmDiscardAlert, titleVisibility: .visible) {
                Button("放弃并关闭", role: .destructive) {
                    coordinator.cancelAndCleanup()
                    dismiss()
                }
                Button("继续核对", role: .cancel) {}
            } message: {
                Text("关闭后不会生成账单，也不会保存商户分类规则。")
            }
            .alert("未能保存账单", isPresented: Binding(
                get: { commitErrorMessage != nil },
                set: { if !$0 { commitErrorMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(commitErrorMessage ?? "")
            }
            .sheet(isPresented: $showCategoryPicker) {
                if let currentDraft = draft {
                    QuickCaptureCategoryPickerSheet(
                        type: currentDraft.type,
                        selectedCategoryId: currentDraft.categoryId,
                        ledgerStore: ledgerStore,
                        preferences: preferences
                    ) { selected in
                        updateDraftCategory(selected)
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            .sheet(isPresented: $showDatePicker) {
                if let currentDraft = draft {
                    QuickCaptureDatePickerSheet(
                        date: Binding(
                            get: { currentDraft.transactionDate ?? Date() },
                            set: { newDate in
                                draft?.transactionDate = newDate
                                draft?.uncertainFields.removeAll { $0 == "transactionTime" }
                            }
                        )
                    )
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
                }
            }
            .sheet(item: $inspectingExistingTransaction) { existing in
                TransactionDetailSheet(
                    ledgerStore: ledgerStore,
                    preferences: preferences,
                    transaction: existing,
                    initialEditing: false,
                    initialRefundMode: false
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showAiSettings) {
                AiSettingsSheet(aiConfigStore: aiConfigStore)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sensoryFeedback(.success, trigger: saveSuccessTrigger)
            .onAppear {
                syncFromActiveSessionIfNeeded()
            }
            .onChange(of: coordinator.activeSession?.id) { _, _ in
                syncFromActiveSessionIfNeeded()
            }
            .onChange(of: coordinator.activeSession?.isProcessing) { _, isProcessing in
                if isProcessing == false {
                    syncFromActiveSessionIfNeeded(force: true)
                }
            }
        }
    }

    // MARK: - 主体确认内容

    @ViewBuilder
    private func confirmContentView(draft currentDraft: RecognizedTransactionDraft, result: BillRecognitionResult?) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                // 新快捷记账排队提示（并发保护：不覆盖当前编辑）
                if coordinator.queuedInput != nil {
                    queuedCaptureNoticeBanner
                }

                // 重复账单预警卡片
                if !currentDraft.duplicateMatches.isEmpty {
                    duplicateAlertCard(matches: currentDraft.duplicateMatches)
                }

                // 不确定字段或特殊交易提示（仅必要时显示，不展示技术参数/置信度）
                if let notice = buildReviewNotice(for: currentDraft, result: result) {
                    reviewWarningBanner(text: notice)
                }

                // 1. 金额与商户主卡片
                heroAmountAndMerchantCard(draft: currentDraft)

                // 2. 分类与属性紧凑卡片
                classificationAndMetaCard(draft: currentDraft)

                // 3. 可选备注
                remarkCard(draft: currentDraft)

                // 4. 轻量云端 Key 提示（非阻断）
                if let keyNotice = session?.keyRequiredNotice {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.secondary)
                        Text(keyNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("AI 设置") {
                            focusedField = nil
                            showAiSettings = true
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 18)
        }
    }

    private func heroAmountAndMerchantCard(draft currentDraft: RecognizedTransactionDraft) -> some View {
        let amountUncertain = currentDraft.uncertainFields.contains("amount") || currentAmountCents <= 0
        let merchantUncertain = currentDraft.uncertainFields.contains("merchant") || currentDraft.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 14) {
            // 交易类型颜色与金额输入
            VStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(amountPrefix(for: currentDraft.type))
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .foregroundStyle(amountColor(for: currentDraft.type).opacity(0.75))

                    TextField("0.00", text: $amountText)
                        .focused($focusedField, equals: .amount)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.center)
                        .ledgerAmount()
                        .foregroundStyle(amountUncertain ? financeColors.budgetWarning : amountColor(for: currentDraft.type))
                        .frame(minWidth: 100, maxWidth: 240)
                        .accessibilityLabel("实际交易金额，元")
                        .onChange(of: amountText) { _, newValue in
                            if let cents = LedgerAmountInput.cents(newValue) {
                                draft?.amountCents = cents
                                draft?.uncertainFields.removeAll { $0 == "amount" }
                            } else {
                                draft?.amountCents = 0
                            }
                        }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture {
                    focusedField = .amount
                }

                if currentDraft.originalAmountCents > currentDraft.amountCents && currentDraft.discountCents > 0 {
                    Text("原价 \(Formatters.formatYuan(cents: currentDraft.originalAmountCents)) · 已优惠 \(Formatters.formatYuan(cents: currentDraft.discountCents))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }

                if amountText.isEmpty || LedgerAmountInput.cents(amountText) == nil {
                    InputWarning("请点击金额输入大于 0 的有效金额")
                } else if amountUncertain {
                    Text("请核对实际支付金额")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(financeColors.budgetWarning)
                }
            }

            Divider()

            // 商户名称行
            HStack(spacing: 10) {
                Image(systemName: "storefront")
                    .font(.subheadline)
                    .foregroundStyle(merchantUncertain ? financeColors.budgetWarning : .secondary)
                    .frame(width: 22)

                TextField(
                    merchantUncertain ? "请补充商户或交易对象" : "商户名称",
                    text: Binding(
                        get: { draft?.merchant ?? "" },
                        set: { newValue in
                            draft?.merchant = newValue
                            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                draft?.uncertainFields.removeAll { $0 == "merchant" }
                            }
                        }
                    )
                )
                .focused($focusedField, equals: .merchant)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)

                if merchantUncertain {
                    Text("待补充")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(financeColors.budgetWarningContainer, in: Capsule())
                        .foregroundStyle(financeColors.budgetWarning)
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "text.alignleft").foregroundStyle(.secondary).frame(width: 22)
                TextField("交易内容", text: Binding(
                    get: { draft?.transactionContent ?? "" },
                    set: { draft?.transactionContent = $0 }
                ), axis: .vertical)
                .focused($focusedField, equals: .content)
                .font(.subheadline)
                .lineLimit(1...3)
            }
        }
        .padding(16)
        .background {
            SummaryBackground()
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func classificationAndMetaCard(draft currentDraft: RecognizedTransactionDraft) -> some View {
        let category = CategoryCatalog.byId(currentDraft.categoryId, custom: preferences.customCategories)
        let typeUncertain = currentDraft.uncertainFields.contains("type")
        let timeUncertain = currentDraft.uncertainFields.contains("transactionTime")

        return VStack(spacing: 12) {
            // 推荐分类行（可点击打开分类选择器）
            if currentDraft.type != .lend && currentDraft.type != .borrow {
                Button {
                    focusedField = nil
                    showCategoryPicker = true
                } label: {
                    HStack(spacing: 12) {
                        CategoryIconBadge(category: category, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("分类")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Text(category.name)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if currentDraft.categoryMatchSource == .userRule {
                                    Text("已记住")
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(accent.opacity(0.12), in: Capsule())
                                        .foregroundStyle(accent)
                                }
                            }
                        }
                        Spacer()
                        Text("修改")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
            }

            // 交易类型 / 支付方式 / 交易时间 胶囊行
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 8))

            layout {
                // 交易类型
                Menu {
                    Picker("交易类型", selection: Binding(
                        get: { draft?.type ?? .expense },
                        set: { newType in
                            updateDraftType(newType)
                        }
                    )) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("商家退款").tag(TransactionType.refund)
                        Text("借出/垫付").tag(TransactionType.lend)
                        Text("向人借入").tag(TransactionType.borrow)
                    }
                } label: {
                    metaChip(
                        icon: "arrow.left.arrow.right",
                        text: currentDraft.type.displayLabel,
                        isWarning: typeUncertain
                    )
                }

                // 支付方式
                Menu {
                    Picker("支付方式", selection: Binding(
                        get: { draft?.paymentMethod ?? "" },
                        set: { draft?.paymentMethod = $0 }
                    )) {
                        Text("不填").tag("")
                        ForEach((preferences.paymentMethods + [currentDraft.paymentMethod]).filter { !$0.isEmpty }.uniquedNames, id: \.self) { method in
                            Text(method).tag(method)
                        }
                    }
                } label: {
                    metaChip(
                        icon: "creditcard",
                        text: currentDraft.paymentMethod.isEmpty ? "支付方式" : currentDraft.paymentMethod,
                        isWarning: false
                    )
                }

                // 交易时间
                Button {
                    focusedField = nil
                    showDatePicker = true
                } label: {
                    metaChip(
                        icon: "clock",
                        text: formatCompactTime(currentDraft.transactionDate ?? Date()),
                        isWarning: timeUncertain
                    )
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            FundingSourceField(selection: Binding(
                get: { draft?.fundingSource ?? "" },
                set: { draft?.fundingSource = $0 }
            ), sources: preferences.fundingSources)
            .font(.subheadline)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func metaChip(icon: String, text: String, isWarning: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
            Text(text)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 36)
        .background(
            isWarning ? financeColors.budgetWarningContainer : Color(.tertiarySystemGroupedBackground),
            in: Capsule()
        )
        .foregroundStyle(isWarning ? financeColors.budgetWarning : .primary)
    }

    private func remarkCard(draft currentDraft: RecognizedTransactionDraft) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "note.text")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)

            TextField(
                "添加备注（可选）",
                text: Binding(
                    get: { draft?.remark ?? "" },
                    set: { draft?.remark = $0 }
                )
            )
            .focused($focusedField, equals: .remark)
            .font(.subheadline)

            if currentDraft.type != .lend && currentDraft.type != .borrow && !preferences.billTags.isEmpty {
                Menu {
                    ForEach(preferences.billTags, id: \.name) { tag in
                        Toggle(tag.name, isOn: Binding(
                            get: { draft?.tags.contains(tag.name) == true },
                            set: { selected in
                                draft?.tags.removeAll { $0 == tag.name }
                                if selected { draft?.tags.append(tag.name) }
                            }
                        ))
                    }
                } label: {
                    Label(currentDraft.tags.isEmpty ? "标签" : "\(currentDraft.tags.count) 个标签", systemImage: "tag")
                        .font(.subheadline)
                        .fixedSize()
                }
                .menuActionDismissBehavior(.disabled)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 重复预警与提示卡片

    private func duplicateAlertCard(matches: [DuplicateMatchInfo]) -> some View {
        let primary = matches[0]
        let isConfirmed = primary.isHighConfidenceDuplicate
        let existing = primary.existingTransaction
        let existingCat = CategoryCatalog.byId(existing.categoryId, custom: preferences.customCategories)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: isConfirmed ? "exclamationmark.shield.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(isConfirmed ? financeColors.budgetExceeded : financeColors.budgetWarning)
                Text(isConfirmed ? "该笔交易似乎已记录" : "检测到疑似重复账单")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isConfirmed ? financeColors.budgetExceeded : financeColors.budgetWarning)
                Spacer()
            }

            Text(primary.matchReasons.joined(separator: "；"))
                .font(.caption)
                .foregroundStyle(.secondary)

            // 原账单摘要
            HStack(spacing: 10) {
                CategoryIconBadge(category: existingCat, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(existing.displayTitle(categoryName: existingCat.name))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("\(Formatters.formatShortDateTime(date: existing.timestamp)) · \(existing.paymentMethod.isEmpty ? existingCat.name : existing.paymentMethod)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Formatters.formatYuan(cents: existing.amountCents, privacyBlur: preferences.privacyBlurEnabled))
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
            }
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Button("查看原账单") {
                    focusedField = nil
                    inspectingExistingTransaction = existing
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)

                if isConfirmed {
                    Button(allowDuplicateOverride ? "已允许仍记一笔" : "仍然记账") {
                        allowDuplicateOverride.toggle()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(allowDuplicateOverride ? accent : .orange)
                }

                Spacer()

                Button("取消") {
                    coordinator.cancelAndCleanup()
                    dismiss()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(
            isConfirmed ? financeColors.budgetExceededContainer.opacity(0.65) : financeColors.budgetWarningContainer.opacity(0.75),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private func reviewWarningBanner(text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(financeColors.budgetWarning)
                .font(.subheadline)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(financeColors.budgetWarningContainer.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var queuedCaptureNoticeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.full.fill")
                .foregroundStyle(accent)
            Text("收到新的快捷记账请求，当前内容已保留")
                .font(.caption.weight(.medium))
            Spacer()
            Button("查看新账单") {
                focusedField = nil
                coordinator.acceptQueuedInput(
                    ledgerStore: ledgerStore,
                    preferences: preferences,
                    aiConfigStore: aiConfigStore
                )
            }
            .font(.caption.weight(.semibold))
            Button {
                coordinator.dismissQueuedInput()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 底部单手操作区

    private func bottomActionBar(draft currentDraft: RecognizedTransactionDraft) -> some View {
        let canRememberMerchant = !currentDraft.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (currentDraft.type == .expense || currentDraft.type == .income)

        return VStack(spacing: 10) {
            if canRememberMerchant {
                Toggle(isOn: $rememberMerchantRule) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("记住该商户的分类")
                            .font(.subheadline.weight(.medium))
                        if userDidChangeCategory {
                            Text("下次遇到「\(currentDraft.merchant)」自动归类为「\(CategoryCatalog.byId(currentDraft.categoryId, custom: preferences.customCategories).name)」")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .toggleStyle(.switch)
                .tint(accent)
            }

            Button {
                performConfirmSave()
            } label: {
                HStack(spacing: 8) {
                    if coordinator.isSaving {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(confirmButtonTitle)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .ledgerAction(prominent: true)
            .controlSize(.large)
            .disabled(!canConfirmSave)

            Button {
                focusedField = nil
                let dedupKey = coordinator.currentSessionDedupKey(for: currentDraft)
                var exportDraft = currentDraft
                exportDraft.amountCents = currentAmountCents > 0 ? currentAmountCents : currentDraft.amountCents
                onEditMore(exportDraft, dedupKey, rememberMerchantRule)
            } label: {
                Text("编辑更多信息")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 34)
            }
            .buttonStyle(.plain)
            .disabled(coordinator.isSaving)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var confirmButtonTitle: String {
        if coordinator.isSaving { return "正在记账…" }
        if hasConfirmedDuplicate && !allowDuplicateOverride {
            return "已检测到重复（请先查看或点上方仍然记账）"
        }
        return "确认记账"
    }

    // MARK: - 剪贴板导入态 / 加载态 / 异常拦截态

    private func processingView(stage: RecognitionStage) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text(stage.rawValue)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var clipboardImportView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 42))
                .foregroundStyle(accent)

            VStack(spacing: 6) {
                Text("从剪贴板导入支付文字")
                    .font(.headline)
                Text("点击下方按钮读取快捷指令复制的支付结果文字，轻记仅在本地解析并在你确认后入账。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            if let error = session?.errorMessage {
                InputWarning(error)
                    .padding(.horizontal, 24)
            }

            PasteButton(payloadType: String.self) { strings in
                let joined = strings.joined(separator: "\n")
                Task { @MainActor in
                    coordinator.submitPastedText(
                        joined,
                        ledgerStore: ledgerStore,
                        preferences: preferences,
                        aiConfigStore: aiConfigStore
                    )
                }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(accent)

            Button("改用手动记账") {
                coordinator.cancelAndCleanup()
                onOpenManualEntry()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)

            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func blockedOrEmptyView(session: CaptureSession) -> some View {
        let isBlocked = session.result?.paymentFailedDetected == true || session.result?.statusHint.isBlocking == true
        let title: String = {
            if session.result?.statusHint == .pendingPayment { return "订单尚未支付" }
            if isBlocked { return "已拦截未完成交易" }
            if session.errorMessage != nil { return "识别暂不可用" }
            return "未识别到有效账单"
        }()
        let descriptionText = session.errorMessage
            ?? session.result?.warnings.first
            ?? "当前页面未包含可确认的交易信息，你可以手动记账或重新粘贴支付文字。"

        return VStack(spacing: 18) {
            Spacer()
            ContentUnavailableView(
                title,
                systemImage: isBlocked ? "xmark.shield" : "doc.text.magnifyingglass",
                description: Text(descriptionText)
            )

            VStack(spacing: 10) {
                Button {
                    coordinator.cancelAndCleanup()
                    onOpenManualEntry()
                } label: {
                    Text("手动记一笔")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .ledgerAction(prominent: true)
                .controlSize(.large)

                PasteButton(payloadType: String.self) { strings in
                    let joined = strings.joined(separator: "\n")
                    coordinator.submitPastedText(
                        joined,
                        ledgerStore: ledgerStore,
                        preferences: preferences,
                        aiConfigStore: aiConfigStore
                    )
                }
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
            }
            .padding(.horizontal, 28)

            Spacer()
        }
    }

    // MARK: - 交互逻辑

    private func syncFromActiveSessionIfNeeded(force: Bool = false) {
        guard let session else { return }
        if !force && hydratedSessionId == session.id { return }
        hydratedSessionId = session.id
        allowDuplicateOverride = false
        userDidChangeCategory = false
        rememberMerchantRule = false

        if let initial = session.primaryDraft {
            draft = initial
            amountText = Formatters.centsToInputString(initial.amountCents)
            initialDraftSnapshot = EditableBaseline(
                amountCents: initial.amountCents,
                type: initial.type,
                merchant: initial.merchant.trimmingCharacters(in: .whitespacesAndNewlines),
                categoryId: initial.categoryId,
                paymentMethod: initial.paymentMethod,
                fundingSource: initial.fundingSource,
                transactionContent: initial.transactionContent,
                tags: initial.tags,
                remark: initial.remark.trimmingCharacters(in: .whitespacesAndNewlines),
                transactionDate: initial.transactionDate
            )
        } else {
            draft = nil
            amountText = ""
            initialDraftSnapshot = nil
        }
    }

    private func updateDraftCategory(_ category: LedgerCategory) {
        guard var current = draft else { return }
        let changed = current.categoryId != category.id
        current.categoryId = category.id
        current.categoryName = category.name
        current.uncertainFields.removeAll { $0 == "category" }
        draft = current
        if changed {
            userDidChangeCategory = true
            // 用户手动调整商户分类时默认提供便捷勾选提示（仍由用户最终确认保存）
            if !current.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               (current.type == .expense || current.type == .income) {
                rememberMerchantRule = true
            }
        }
    }

    private func updateDraftType(_ newType: TransactionType) {
        guard var current = draft else { return }
        current.type = newType
        current.uncertainFields.removeAll { $0 == "type" }
        if newType == .lend || newType == .borrow {
            current.categoryId = "loan"
            current.categoryName = "借还"
        } else {
            let available = CategoryCatalog.forType(newType == .income ? .income : .expense, custom: preferences.customCategories)
            if !available.contains(where: { $0.id == current.categoryId }) {
                let matched = MerchantCategoryMatcher.resolve(
                    type: newType,
                    merchant: current.merchant,
                    contextText: "\(current.transactionContent) \(current.remark)",
                    userRules: preferences.merchantCategoryRules,
                    existingTransactions: ledgerStore.transactions,
                    customCategories: preferences.customCategories
                )
                current.categoryId = matched.categoryId
                current.categoryName = matched.categoryName
            }
        }
        draft = current
    }

    private func requestCancel() {
        focusedField = nil
        if hasUserEdits {
            confirmDiscardAlert = true
        } else {
            coordinator.cancelAndCleanup()
            dismiss()
        }
    }

    private func performConfirmSave() {
        guard var current = draft else { return }
        focusedField = nil
        current.amountCents = currentAmountCents
        let outcome = coordinator.confirmAndSave(
            draft: current,
            rememberMerchantCategory: rememberMerchantRule,
            allowDuplicateOverride: allowDuplicateOverride,
            ledgerStore: ledgerStore,
            preferences: preferences
        )
        switch outcome {
        case .saved:
            saveSuccessTrigger.toggle()
            dismiss()
        case .ignoredBecauseAlreadySaving:
            break
        case .validationFailed(let msg):
            commitErrorMessage = msg
        case .duplicateBlocked(let match):
            var updated = current
            if !updated.duplicateMatches.contains(where: { $0.id == match.id }) {
                updated.duplicateMatches.insert(match, at: 0)
            }
            draft = updated
        case .storageFailed(let msg):
            commitErrorMessage = msg
        }
    }

    private func buildReviewNotice(for draft: RecognizedTransactionDraft, result: BillRecognitionResult?) -> String? {
        if let special = draft.specialScenarioNotice, !special.isEmpty {
            return special
        }
        if let fallbackWarning = result?.warnings.first, result?.source == .localFallback {
            return fallbackWarning
        }
        if draft.uncertainFields.contains("merchant") {
            return "未能自动识别商户名称，建议补充后再确认。"
        }
        if draft.uncertainFields.contains("transactionTime") {
            return "未识别到精确交易时间，已默认填入当前时间。"
        }
        return nil
    }

    private func amountColor(for type: TransactionType) -> Color {
        switch type {
        case .expense: return .primary
        case .income: return financeColors.income
        case .refund: return financeColors.refund
        case .lend, .lendRepay, .borrow, .borrowRepay: return financeColors.loan
        }
    }

    private func amountPrefix(for type: TransactionType) -> String {
        switch type {
        case .income, .refund, .lendRepay, .borrow: return "+¥"
        case .expense, .lend, .borrowRepay: return "¥"
        }
    }

    private func formatCompactTime(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return "今天 \(Formatters.formatTime(date: date))"
        }
        return Formatters.formatShortDateTime(date: date)
    }
}

// MARK: - 紧凑分类选择器（复用现有分类体系与高频排序）

private struct QuickCaptureCategoryPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    let type: TransactionType
    let selectedCategoryId: String
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let onSelect: (LedgerCategory) -> Void

    private var categories: [LedgerCategory] {
        let targetType: TransactionType = type == .income ? .income : .expense
        let customOrder = targetType == .income ? preferences.incomeCategoryOrder : preferences.expenseCategoryOrder
        return LedgerCalculator.rankCategoriesByFrequency(
            transactions: ledgerStore.transactions,
            type: targetType,
            customCategories: preferences.customCategories,
            customOrderIds: customOrder
        )
    }

    private var columnsCount: Int {
        if typeSize.isAccessibilitySize { return 2 }
        return typeSize >= .xLarge ? 3 : 4
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columnsCount),
                    spacing: 14
                ) {
                    ForEach(categories) { cat in
                        let isSelected = cat.id == selectedCategoryId
                        Button {
                            onSelect(cat)
                            dismiss()
                        } label: {
                            VStack(spacing: 6) {
                                CategoryIconBadge(category: cat, size: 42)
                                    .overlay(alignment: .bottomTrailing) {
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(Color(.systemBackground), Color.accentColor)
                                                .font(.body)
                                        }
                                    }
                                Text(cat.name)
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .navigationTitle("选择分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 紧凑时间选择器

private struct QuickCaptureDatePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var date: Date

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                DatePicker(
                    "交易时间",
                    selection: $date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .datePickerStyle(.wheel)
                .labelsHidden()

                Button("完成") {
                    dismiss()
                }
                .ledgerAction()
                .padding(.horizontal)
            }
            .padding(.vertical)
            .navigationTitle("交易时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
