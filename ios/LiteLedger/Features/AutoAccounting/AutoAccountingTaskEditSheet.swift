import SwiftUI
import UIKit

/// 批量确认中的单笔待入账编辑面板（复用现有分类网格、资金来源、标签与双指缩放原图查看器）
struct AutoAccountingTaskEditSheet: View {
    private enum Field: Hashable { case amount, merchant, content, remark }
    @FocusState private var focusedField: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let task: AutoAccountingTask
    let coordinator: AutoAccountingCoordinator
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let aiConfigStore: AiConfigStore
    let onInspectExisting: (TransactionSnapshot) -> Void
    let onOpenAiSettings: () -> Void

    @State private var amountText: String = ""
    @State private var txType: TransactionType = .expense
    @State private var merchant: String = ""
    @State private var transactionContent: String = ""
    @State private var categoryId: String = "other"
    @State private var paymentMethod: String = ""
    @State private var fundingSource: String = ""
    @State private var transactionDate: Date = Date()
    @State private var remark: String = ""
    @State private var selectedTags: [String] = []
    @State private var rememberMerchantRule: Bool = false

    @State private var showCategoryPicker: Bool = false
    @State private var showAllCategories: Bool = false
    @State private var rankedCategories: [LedgerCategory] = []
    @State private var showTagManager: Bool = false
    @State private var showFullScreenshot: Bool = false
    @State private var isRetrying: Bool = false
    @State private var didPrepare: Bool = false

    private var previewImage: UIImage? {
        coordinator.loadTaskPreviewImage(for: task)
    }

    private var currentCategory: LedgerCategory {
        CategoryCatalog.byId(categoryId, custom: preferences.customCategories)
    }

    private var recentMerchants: [String] {
        Array(
            ledgerStore.transactions
                .prefix(80)
                .map(\.merchantName)
                .filter { !$0.isEmpty }
                .uniquedNames
                .prefix(16)
        )
    }

    private var suggestedSources: [String] {
        let recent = ledgerStore.transactions.lazy
            .filter { $0.paymentMethod == paymentMethod && !$0.fundingSource.isEmpty }
            .prefix(10)
            .map(\.fundingSource)
        return (Array(recent) + preferences.fundingSources).uniquedNames
    }

    private var canUseCloudAiRetry: Bool {
        let cfg = aiConfigStore.config
        return cfg.recognitionMode != .offlineOnly
            && cfg.cloudAiEnabled
            && aiConfigStore.hasApiKey(for: cfg.activeProvider)
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. 原始截图快捷预览
                if let img = previewImage {
                    Section("原始支付截图") {
                        Button {
                            focusedField = nil
                            showFullScreenshot = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 60, height: 76)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(task.sourceFileName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !task.recognitionSourceLabel.isEmpty {
                                        Text("来源：\(task.recognitionSourceLabel)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("轻点查看高清原图（支持双指缩放）")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(accent)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 2. 疑似重复提示
                if !task.duplicateAlerts.isEmpty {
                    Section("疑似重复提醒") {
                        ForEach(task.duplicateAlerts) { alert in
                            VStack(alignment: .leading, spacing: 6) {
                                Label(
                                    "\(alert.sourceKind.badgeLabel)：\(alert.reasons.joined(separator: "；"))",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(financeColors.budgetWarning)

                                if let uid = alert.relatedTransactionUid,
                                   let existing = coordinator.findExistingTransaction(uid: uid) {
                                    Button("查看已有账单详情") {
                                        focusedField = nil
                                        onInspectExisting(existing)
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                        }
                    }
                }

                // 3. 金额与类型
                Section("交易金额与类型") {
                    Picker("类型", selection: $txType) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("退款").tag(TransactionType.refund)
                        Text("借出").tag(TransactionType.lend)
                        Text("借入").tag(TransactionType.borrow)
                    }
                    .onChange(of: txType) { _, _ in
                        prepareRankedCategories()
                    }

                    HStack(spacing: 6) {
                        Text("¥")
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(.secondary)
                        TextField("0.00", text: $amountText)
                            .focused($focusedField, equals: .amount)
                            .keyboardType(.decimalPad)
                            .font(.system(.title, design: .rounded).weight(.bold))
                            .monospacedDigit()
                    }

                    if LedgerAmountInput.cents(amountText) == nil {
                        InputWarning("请输入大于零的有效金额，最多两位小数")
                    }
                }

                // 4. 账单信息
                Section("账单信息") {
                    HStack(spacing: 10) {
                        Image(systemName: "storefront")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        TextField(txType == .income ? "付款方" : "商家名称", text: $merchant)
                            .focused($focusedField, equals: .merchant)
                        if !recentMerchants.isEmpty {
                            Menu {
                                ForEach(recentMerchants, id: \.self) { name in
                                    Button(name) { merchant = name }
                                }
                            } label: {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "text.alignleft")
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                        TextField("交易内容（商品或服务）", text: $transactionContent, axis: .vertical)
                            .focused($focusedField, equals: .content)
                            .lineLimit(1...3)
                    }

                    if txType == .expense || txType == .income || txType == .refund {
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                focusedField = nil
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                    showCategoryPicker.toggle()
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "square.grid.2x2")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22)
                                    Text("分类")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    HStack(spacing: 6) {
                                        CategoryIconBadge(category: currentCategory, size: 24)
                                        Text(currentCategory.name)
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

                            if showCategoryPicker {
                                Divider()
                                CategoryIconGridPicker(
                                    categories: rankedCategories,
                                    selection: $categoryId,
                                    showAll: $showAllCategories,
                                    onSelect: {
                                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                            showCategoryPicker = false
                                        }
                                    }
                                )
                            }
                        }

                        if !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (txType == .expense || txType == .income) {
                            Toggle("记住该商家的默认分类", isOn: $rememberMerchantRule)
                                .font(.subheadline)
                        }
                    }

                    DatePicker("交易时间", selection: $transactionDate, displayedComponents: [.date, .hourAndMinute])

                    if let timeHint = task.draft?.timeSource.displayHint {
                        Label(timeHint, systemImage: "clock.badge.exclamationmark")
                            .font(.caption)
                            .foregroundStyle(financeColors.budgetWarning)
                    }
                }

                // 5. 支付方式与备注标签
                Section("支付方式与备注") {
                    Picker("支付渠道", selection: $paymentMethod) {
                        Text("不填").tag("")
                        let methods = (!paymentMethod.isEmpty && !preferences.paymentMethods.contains(paymentMethod))
                            ? ([paymentMethod] + preferences.paymentMethods)
                            : preferences.paymentMethods
                        ForEach(methods, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }

                    FundingSourceField(
                        selection: $fundingSource,
                        sources: suggestedSources,
                        placeholder: "资金来源（如零钱、储蓄卡）"
                    )

                    TextField("补充备注", text: $remark, axis: .vertical)
                        .focused($focusedField, equals: .remark)
                        .lineLimit(1...4)

                    TagSelectionSectionContent(
                        preferences: preferences,
                        selectedTags: $selectedTags,
                        onOpenManageTags: {
                            focusedField = nil
                            showTagManager = true
                        }
                    )
                }

                // 6. 重试与忽略
                Section("识别操作") {
                    Button {
                        runRetry(forceCloudAi: false)
                    } label: {
                        HStack {
                            Label("重新本地识别", systemImage: "arrow.clockwise")
                            Spacer()
                            if isRetrying { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isRetrying)

                    if canUseCloudAiRetry {
                        Button {
                            runRetry(forceCloudAi: true)
                        } label: {
                            Label("使用云端 AI 重新解析（脱敏文本）", systemImage: "sparkles")
                        }
                        .disabled(isRetrying)
                    }

                    Button(role: .destructive) {
                        coordinator.ignoreTask(id: task.id)
                        dismiss()
                    } label: {
                        Label("忽略此截图（不入账）", systemImage: "trash")
                    }
                }
            }
            .ledgerKeyboard($focusedField, order: [.amount, .merchant, .content, .remark])
            .navigationTitle("编辑待入账记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        saveChanges()
                    }
                    .fontWeight(.semibold)
                    .disabled(LedgerAmountInput.cents(amountText) == nil)
                }
            }
            .sheet(isPresented: $showFullScreenshot) {
                if let img = previewImage {
                    FullScreenReceiptViewer(image: img, title: "原始支付截图")
                }
            }
            .sheet(isPresented: $showTagManager) {
                TagManagementSheet(preferences: preferences)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .onAppear {
                guard !didPrepare else { return }
                didPrepare = true
                hydrateFields(from: task)
                prepareRankedCategories()
            }
        }
    }

    private func hydrateFields(from currentTask: AutoAccountingTask) {
        if let d = currentTask.draft {
            amountText = Formatters.centsToInputString(d.amountCents)
            txType = d.type
            merchant = d.merchant
            transactionContent = d.transactionContent
            categoryId = d.categoryId
            paymentMethod = d.paymentMethod
            fundingSource = d.fundingSource
            transactionDate = d.transactionDate
            remark = d.remark
            selectedTags = d.tags
            rememberMerchantRule = d.rememberMerchantRule
        } else {
            amountText = ""
            txType = .expense
            merchant = ""
            transactionContent = ""
            categoryId = preferences.lastExpenseCategoryId
            paymentMethod = ""
            fundingSource = ""
            transactionDate = currentTask.capturedAt ?? Date()
            remark = ""
            selectedTags = []
            rememberMerchantRule = false
        }
    }

    private func prepareRankedCategories() {
        let effective: TransactionType = txType == .income ? .income : .expense
        let order = effective == .income ? preferences.incomeCategoryOrder : preferences.expenseCategoryOrder
        rankedCategories = LedgerCalculator.rankCategoriesByFrequency(
            transactions: ledgerStore.transactions,
            type: effective,
            customCategories: preferences.customCategories,
            customOrderIds: order
        )
        if !rankedCategories.contains(where: { $0.id == categoryId }),
           let first = rankedCategories.first {
            categoryId = first.id
        }
    }

    private func saveChanges() {
        guard let cents = LedgerAmountInput.cents(amountText) else { return }
        let cat = CategoryCatalog.byId(categoryId, custom: preferences.customCategories)
        let base = task.draft
        var updated = PersistedRecognizedDraft(
            from: RecognizedTransactionDraft(
                id: task.id,
                amountCents: cents,
                type: txType,
                merchant: merchant.trimmingCharacters(in: .whitespacesAndNewlines),
                categoryId: cat.id,
                categoryName: cat.name,
                subCategory: base?.subCategory,
                paymentMethod: paymentMethod,
                fundingSource: fundingSource,
                transactionContent: transactionContent.trimmingCharacters(in: .whitespacesAndNewlines),
                tags: selectedTags,
                transactionDate: transactionDate,
                originalAmountCents: base?.originalAmountCents ?? 0,
                discountCents: base?.discountCents ?? 0,
                remark: remark.trimmingCharacters(in: .whitespacesAndNewlines),
                counterparty: base?.counterparty ?? "",
                confidence: max(base?.confidence ?? 0.9, 0.9),
                needsReview: false,
                uncertainFields: [],
                paymentPlatform: base?.paymentPlatform ?? .unknown,
                statusHint: .succeeded,
                categoryMatchSource: base?.categoryMatchSource ?? .localKeyword,
                entrySource: .autoFolder,
                timeSource: .ocrExtracted,
                specialScenarioNotice: nil
            ),
            textFingerprint: base?.textFingerprint ?? "",
            fallbackDate: transactionDate
        )
        updated.transactionIdHash = base?.transactionIdHash
        updated.rememberMerchantRule = rememberMerchantRule

        coordinator.updateTaskDraft(id: task.id, draft: updated)
        dismiss()
    }

    private func runRetry(forceCloudAi: Bool) {
        isRetrying = true
        Task {
            await coordinator.retryRecognition(taskId: task.id, forceCloudAi: forceCloudAi)
            if let refreshed = coordinator.taskStore.task(byId: task.id) {
                hydrateFields(from: refreshed)
                prepareRankedCategories()
            }
            isRetrying = false
        }
    }
}
