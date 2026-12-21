import PhotosUI
import SwiftUI
import UIKit

struct ReceiptScanSheet: View {
    private enum Field: Hashable { case amount(String), merchant(String) }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let aiConfigStore: AiConfigStore
    let onOpenAiSettings: () -> Void
    var initialImageData: Data? = nil
    var autoOpenCamera: Bool = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var didHandleInitialInput = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var previewImage: UIImage?
    @State private var previewImageData: Data?
    @State private var showCamera = false

    @State private var isProcessing = false
    @State private var currentStage: RecognitionStage = .localOcr
    @State private var result: BillRecognitionResult?
    @State private var drafts: [RecognizedTransactionDraft] = []
    @State private var keyRequiredNotice: String?
    @State private var errorMessage: String?
    @State private var saveTrigger = false
    @State private var saveFailure: String?

    @State private var amountEdits: [String: String] = [:]

    private var inputOrder: [Field] {
        drafts.flatMap { [Field.amount($0.id), Field.merchant($0.id)] }
    }

    private var orchestrator: RecognitionOrchestrator {
        RecognitionOrchestrator(aiConfigStore: aiConfigStore)
    }

    var body: some View {
        NavigationStack {
            List {
                // 选图 / 拍照 / 示例票据入口
                Section {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 12))
                        : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label("选图", systemImage: "photo.on.rectangle.angled")
                                .frame(maxWidth: .infinity)
                        }
                        .ledgerAction()

                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                showCamera = true
                            } label: {
                                Label("拍照", systemImage: "camera")
                                    .frame(maxWidth: .infinity)
                            }
                            .ledgerAction(prominent: false)
                        }
                    }
                    .controlSize(.large)
                    .groupedLedgerActions()
                    .disabled(isProcessing)
                    .padding(.vertical, 8)
                    .listRowBackground(SummaryBackground())

                    HStack {
                        Image(systemName: "cpu")
                            .foregroundStyle(.secondary)
                        Text("当前模式：\(aiConfigStore.config.recognitionMode.label)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("AI 配置", action: onOpenAiSettings)
                            .font(.caption.weight(.semibold))
                    }
                } header: {
                    Text("选择账单或小票")
                }

                // 预览图
                if let previewImage {
                    Section {
                        Image(uiImage: previewImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 180)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }

                // 识别中进度
                if isProcessing {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(currentStage.rawValue)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                }

                // 提示信息
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                }

                if let keyRequiredNotice {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(keyRequiredNotice, systemImage: "key.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Button("前往配置 API Key", action: onOpenAiSettings)
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                // 识别结果核对区（必须经用户核对后才能写入）
                if let result {
                    Section {
                        HStack {
                            Label(result.source.rawValue, systemImage: "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                            Spacer()
                            if previewImage != nil {
                                Button("用云端 AI 重识") {
                                    if let img = previewImage {
                                        runRecognition(image: img, data: previewImageData, forceCloud: true)
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                .disabled(isProcessing)
                            }
                        }

                        ForEach(result.warnings, id: \.self) { warn in
                            Text("• \(warn)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("识别摘要（核对后才写入账本）")
                    }

                    if drafts.isEmpty {
                        Section {
                            ContentUnavailableView(
                                result.paymentFailedDetected ? "已拦截失败账单" : "未识别到可入账交易",
                                systemImage: result.paymentFailedDetected ? "xmark.shield" : "doc.text.magnifyingglass",
                                description: Text(result.warnings.first ?? "请重新选择清晰的账单截图")
                            )
                        }
                    } else {
                        ForEach($drafts) { $draft in
                            Section {
                                Toggle(isOn: $draft.selectedForSave) {
                                    HStack {
                                        Text(draft.merchant.isEmpty ? "待补充商户" : draft.merchant)
                                            .font(.headline)
                                        if draft.needsReview {
                                            Text("需核对")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(financeColors.budgetWarningContainer, in: Capsule())
                                                .foregroundStyle(financeColors.budgetWarning)
                                        }
                                    }
                                }

                                // 重复账单预警
                                if !draft.duplicateMatches.isEmpty {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(draft.duplicateMatches) { dup in
                                            Label(
                                                "疑似重复：\(dup.matchReasons.joined(separator: "；"))",
                                                systemImage: "exclamationmark.triangle.fill"
                                            )
                                            .font(.caption)
                                            .foregroundStyle(financeColors.budgetWarning)
                                        }
                                        Button("取消勾选避免重复入账") {
                                            draft.selectedForSave = false
                                        }
                                        .font(.caption.weight(.semibold))
                                    }
                                    .padding(.vertical, 2)
                                }

                                amountRow($draft)

                                Picker("类型", selection: $draft.type) {
                                    Text("支出").tag(TransactionType.expense)
                                    Text("收入").tag(TransactionType.income)
                                    Text("退款").tag(TransactionType.refund)
                                }

                                Picker("分类", selection: $draft.categoryId) {
                                    ForEach(CategoryCatalog.forType(draft.type == .income ? .income : .expense, custom: preferences.customCategories)) { cat in
                                        Text(cat.name).tag(cat.id)
                                    }
                                }

                                Picker("支付方式", selection: $draft.paymentMethod) {
                                    Text("不填").tag("")
                                    ForEach((preferences.paymentMethods + [draft.paymentMethod]).filter { !$0.isEmpty }.uniquedNames, id: \.self) { m in
                                        Text(m).tag(m)
                                    }
                                }

                                FundingSourceField(selection: $draft.fundingSource, sources: preferences.fundingSources)
                                TextField("商家", text: $draft.merchant)
                                    .focused($field, equals: .merchant(draft.id))
                                TextField("交易内容", text: $draft.transactionContent)
                                TextField("备注", text: $draft.remark)

                                DatePicker(
                                    "交易时间",
                                    selection: Binding(
                                        get: { draft.transactionDate ?? Date() },
                                        set: { draft.transactionDate = $0 }
                                    ),
                                    displayedComponents: [.date, .hourAndMinute]
                                )
                            }
                        }

                        Section {
                            let selectedCount = drafts.filter { $0.selectedForSave }.count
                            if hasInvalidSelection {
                                InputWarning("勾选的账单中有无效金额，请修改后保存")
                            }
                            Button {
                                saveSelectedDrafts()
                            } label: {
                                Text("保存到明细（\(selectedCount) 笔）")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .ledgerAction()
                            .disabled(isProcessing || selectedCount == 0 || hasInvalidSelection)
                        }
                    }
                } else if !isProcessing {
                    // 内置示例票据
                    Section("内置示例票据（一键离线体验）") {
                        ForEach(ReceiptSamplePreset.presets) { preset in
                            Button {
                                runSamplePreset(preset)
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        Circle()
                                            .fill(Color(argbHexSigned: preset.colorHex).opacity(0.15))
                                            .frame(width: 38, height: 38)
                                        Image(systemName: preset.sfSymbol)
                                            .foregroundStyle(Color(argbHexSigned: preset.colorHex))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(preset.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .ledgerKeyboard($field, order: inputOrder)
            .navigationTitle("账单识图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                guard !didHandleInitialInput else { return }
                didHandleInitialInput = true
                if let initialImageData, let image = UIImage(data: initialImageData) {
                    previewImage = image
                    previewImageData = initialImageData
                    runRecognition(image: image, data: initialImageData, forceCloud: false)
                } else if autoOpenCamera && UIImagePickerController.isSourceTypeAvailable(.camera) {
                    showCamera = true
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        previewImage = image
                        previewImageData = data
                        runRecognition(image: image, data: data, forceCloud: false)
                    }
                }
            }
            .sheet(isPresented: $showCamera) {
                CameraCaptureView { image in
                    previewImage = image
                    let data = image.jpegData(compressionQuality: 0.85)
                    previewImageData = data
                    runRecognition(image: image, data: data, forceCloud: false)
                }
            }
            .alert("有账单未保存", isPresented: Binding(
                get: { saveFailure != nil }, set: { if !$0 { saveFailure = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: { Text(saveFailure ?? "") }
            .sensoryFeedback(.success, trigger: saveTrigger)
        }
    }

    private func amountRow(_ item: Binding<RecognizedTransactionDraft>) -> some View {
        let id = item.wrappedValue.id
        let text = Binding<String>(
            get: { amountEdits[id] ?? Formatters.centsToInputString(item.wrappedValue.amountCents) },
            set: { raw in
                // 保留 12.、12.0 等中间态，避免每敲一个数字就重排光标。
                amountEdits[id] = raw
                item.wrappedValue.amountCents = LedgerAmountInput.cents(raw) ?? 0
            }
        )
        return VStack(alignment: .leading, spacing: 6) {
            LabeledContent("实付金额") {
                TextField("0.00", text: text)
                    .focused($field, equals: .amount(id))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(.body, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .accessibilityLabel("实付金额，元")
            }
            if item.wrappedValue.selectedForSave && item.wrappedValue.amountCents <= 0 {
                InputWarning("请填写有效金额或取消勾选这笔账单")
            }
        }
    }

    private func runRecognition(image: UIImage, data: Data?, forceCloud: Bool) {
        field = nil
        isProcessing = true
        errorMessage = nil
        keyRequiredNotice = nil
        Task {
            do {
                let outcome = try await orchestrator.recognizeImage(
                    image,
                    imageData: data,
                    existingTransactions: ledgerStore.transactions,
                    customCategories: preferences.customCategories,
                    paymentMethods: preferences.paymentMethods,
                    merchantRules: preferences.merchantCategoryRules,
                    forceCloudAi: forceCloud,
                    onStageChanged: { stage in
                        currentStage = stage
                    }
                )
                applyOutcome(outcome)
            } catch {
                errorMessage = error.localizedDescription
            }
            isProcessing = false
        }
    }

    private func runSamplePreset(_ preset: ReceiptSamplePreset) {
        previewImage = nil
        previewImageData = nil
        isProcessing = true
        errorMessage = nil
        keyRequiredNotice = nil
        Task {
            do {
                let outcome = try await orchestrator.recognizeSamplePreset(
                    preset,
                    existingTransactions: ledgerStore.transactions,
                    customCategories: preferences.customCategories,
                    paymentMethods: preferences.paymentMethods,
                    merchantRules: preferences.merchantCategoryRules,
                    onStageChanged: { stage in
                        currentStage = stage
                    }
                )
                applyOutcome(outcome)
            } catch {
                errorMessage = error.localizedDescription
            }
            isProcessing = false
        }
    }

    private func applyOutcome(_ outcome: OrchestratedRecognitionOutcome) {
        field = nil
        amountEdits.removeAll()
        switch outcome {
        case .completed(let res):
            result = res
            drafts = res.transactions
            keyRequiredNotice = nil
        case .cloudKeyRequired(let localRes, _, let reason):
            result = localRes
            drafts = localRes.transactions
            keyRequiredNotice = reason
        }
    }

    private var hasInvalidSelection: Bool {
        drafts.contains { $0.selectedForSave && $0.amountCents <= 0 }
    }

    private func saveSelectedDrafts() {
        guard !isProcessing, !hasInvalidSelection else { return }
        field = nil
        let toSave = drafts.filter { $0.selectedForSave }
        guard !toSave.isEmpty else { return }
        let hash = result?.imageHash ?? ""
        let textFingerprint = result?.textFingerprint ?? ""
        var savedCount = 0
        var savedIDs = Set<String>()
        for draft in toSave {
            let dedupKey = DuplicateBillDetector.buildDedupKey(
                imageHash: hash,
                textFingerprint: textFingerprint,
                platform: draft.paymentPlatform,
                transactionId: draft.transactionId
            )
            if (try? ledgerStore.saveManualTransaction(
                type: draft.type,
                amountCents: draft.amountCents,
                categoryId: draft.categoryId,
                paymentMethod: draft.paymentMethod,
                fundingSource: draft.fundingSource,
                transactionContent: draft.transactionContent,
                merchant: draft.merchant,
                merchantNote: draft.remark,
                timestamp: draft.transactionDate ?? Date(),
                source: .ocr,
                externalDedupKey: dedupKey
            )) != nil {
                savedCount += 1
                savedIDs.insert(draft.id)
            }
        }
        if savedCount < toSave.count {
            for index in drafts.indices where savedIDs.contains(drafts[index].id) {
                drafts[index].selectedForSave = false
            }
            saveFailure = "已保存 \(savedCount) 笔，仍有 \(toSave.count - savedCount) 笔未保存。请检查仍勾选的账单后重试。"
            return
        }
        saveTrigger.toggle()
        ledgerStore.showToast("已写入 \(savedCount) 笔识图账单")
        dismiss()
    }
}

private struct CameraCaptureView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onCapture: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraCaptureView
        init(parent: CameraCaptureView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage {
                parent.onCapture(img)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
