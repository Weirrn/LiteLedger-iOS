import PhotosUI
import SwiftUI
import UIKit

struct ReceiptScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let aiConfigStore: AiConfigStore
    let onOpenAiSettings: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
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

                                HStack {
                                    Text("实付金额")
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    TextField("0.00", text: Binding(
                                        get: { Formatters.centsToInputString(draft.amountCents) },
                                        set: { draft.amountCents = Formatters.parseYuanToCents($0) ?? 0 }
                                    ))
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .font(.system(.body, design: .rounded).weight(.bold))
                                    .monospacedDigit()
                                }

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
                                    ForEach(preferences.paymentMethods, id: \.self) { m in
                                        Text(m).tag(m)
                                    }
                                }

                                TextField("商户 / 备注", text: $draft.merchant)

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
                            let selectedCount = drafts.filter { $0.selectedForSave && $0.amountCents > 0 }.count
                            Button {
                                saveSelectedDrafts()
                            } label: {
                                Text("保存到明细（\(selectedCount) 笔）")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .ledgerAction()
                            .disabled(selectedCount == 0)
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
            .navigationTitle("账单识图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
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
            .sensoryFeedback(.success, trigger: saveTrigger)
        }
    }

    private func runRecognition(image: UIImage, data: Data?, forceCloud: Bool) {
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

    private func saveSelectedDrafts() {
        let toSave = drafts.filter { $0.selectedForSave && $0.amountCents > 0 }
        guard !toSave.isEmpty else { return }
        let hash = result?.imageHash ?? ""
        var savedCount = 0
        for draft in toSave {
            let dedupKey = DuplicateBillDetector.buildDedupKey(imageHash: hash, transactionId: draft.transactionId)
            if (try? ledgerStore.saveManualTransaction(
                type: draft.type,
                amountCents: draft.amountCents,
                categoryId: draft.categoryId,
                paymentMethod: draft.paymentMethod,
                merchantNote: draft.merchant.isEmpty ? draft.remark : draft.merchant,
                timestamp: draft.transactionDate ?? Date(),
                source: .ocr,
                externalDedupKey: dedupKey
            )) != nil {
                savedCount += 1
            }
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
