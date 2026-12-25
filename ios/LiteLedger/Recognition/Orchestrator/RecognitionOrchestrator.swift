import Foundation
import UIKit

enum OrchestratedRecognitionOutcome: Sendable {
    case completed(BillRecognitionResult)
    case cloudKeyRequired(localResult: BillRecognitionResult, activeProvider: AiProviderType, reason: String)
}

/// 统一账单识别编排器（相册截图 / 拍照 / 快捷指令 OCR 文本 / 剪贴板文本 均复用此管线）：
/// 本地 OCR 或文本清洗 -> 规则解析 + 3 级本地智能分类 -> 按需脱敏调用云端 AI -> 自动降级 -> 重复账单检测
@MainActor
final class RecognitionOrchestrator {
    private let aiConfigStore: AiConfigStore
    private var resultCache: [String: BillRecognitionResult] = [:]

    init(aiConfigStore: AiConfigStore) {
        self.aiConfigStore = aiConfigStore
    }

    /// 统一 CaptureInput 入口（供快捷记账、剪贴板导入、相册与拍照统一调用）
    func recognize(
        input: CaptureInput,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        merchantRules: [MerchantCategoryRule] = [],
        forceCloudAi: Bool = false,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> OrchestratedRecognitionOutcome {
        switch input {
        case .image(let data, let entrySource, let requestId):
            guard let image = UIImage(data: data) else {
                throw AiProviderError.invalidEndpoint("无法读取图片内容，请重新选择或拍摄。")
            }
            let hash = VisionOcrEngine.computeImageHash(data: data)
            return try await recognizeCore(
                imageHash: hash,
                entrySource: entrySource,
                platformHint: nil,
                requestId: requestId,
                allowVisionUpload: true,
                runLocalOcr: { try await VisionOcrEngine.recognize(image: image) },
                encodeImageDataUrl: { VisionOcrEngine.encodeImageDataUrl(image: image) },
                existingTransactions: existingTransactions,
                customCategories: customCategories,
                paymentMethods: paymentMethods,
                merchantRules: merchantRules,
                forceCloudAi: forceCloudAi,
                onStageChanged: onStageChanged
            )

        case .text(let rawText, let entrySource, let platformHint, let requestId, let wasTruncated):
            let normalized = TextNormalizer.normalize(rawText: rawText)
            var doc = normalized.document
            if doc.fullText.isEmpty && !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                doc = OcrDocument(fullText: rawText)
            }
            let outcome = try await recognizeCore(
                imageHash: "",
                entrySource: entrySource,
                platformHint: platformHint,
                requestId: requestId,
                allowVisionUpload: false,
                runLocalOcr: { doc },
                encodeImageDataUrl: { nil },
                existingTransactions: existingTransactions,
                customCategories: customCategories,
                paymentMethods: paymentMethods,
                merchantRules: merchantRules,
                forceCloudAi: forceCloudAi,
                onStageChanged: onStageChanged
            )
            if wasTruncated {
                return appendTruncationNotice(to: outcome)
            }
            return outcome

        case .clipboardPrompt:
            let emptyResult = BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: ["请点击下方「粘贴并识别」按钮导入剪贴板中的支付文字。"],
                source: .shortcutLocal,
                imageHash: "",
                rawOcrText: "",
                reliabilityScore: 0,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: false,
                maskedFields: [],
                fromCache: false,
                textFingerprint: "",
                paymentPlatform: .unknown,
                statusHint: .unknown,
                entrySource: .clipboard
            )
            return .completed(emptyResult)
        }
    }

    func recognizeImage(
        _ image: UIImage,
        imageData: Data?,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        merchantRules: [MerchantCategoryRule] = [],
        forceCloudAi: Bool = false,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> OrchestratedRecognitionOutcome {
        let hash = imageData.map { VisionOcrEngine.computeImageHash(data: $0) } ?? UUID().uuidString
        return try await recognizeCore(
            imageHash: hash,
            entrySource: .photoLibrary,
            platformHint: nil,
            requestId: nil,
            allowVisionUpload: true,
            runLocalOcr: { try await VisionOcrEngine.recognize(image: image) },
            encodeImageDataUrl: { VisionOcrEngine.encodeImageDataUrl(image: image) },
            existingTransactions: existingTransactions,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            merchantRules: merchantRules,
            forceCloudAi: forceCloudAi,
            onStageChanged: onStageChanged
        )
    }

    func recognizeSamplePreset(
        _ preset: ReceiptSamplePreset,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        merchantRules: [MerchantCategoryRule] = [],
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> OrchestratedRecognitionOutcome {
        let doc = OcrDocument(fullText: preset.sampleOcrText)
        return try await recognizeCore(
            imageHash: "sample_\(preset.id)",
            entrySource: .testSample,
            platformHint: nil,
            requestId: nil,
            allowVisionUpload: false,
            runLocalOcr: { doc },
            encodeImageDataUrl: { nil },
            existingTransactions: existingTransactions,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            merchantRules: merchantRules,
            forceCloudAi: false,
            onStageChanged: onStageChanged
        )
    }

    /// 自动记账专用入口：接收后台已完成的 Apple Vision OcrDocument（零阻塞主线程），
    /// 默认纯本地解析；仅在用户显式启用云端 AI 且本地不完整时，仅发送脱敏 OCR 文本（不上传完整支付截图）
    func recognizePreparedOcrDocument(
        _ ocrDoc: OcrDocument,
        imageHash: String,
        fallbackCaptureDate: Date?,
        fallbackTimeSource: TransactionTimeSource,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        merchantRules: [MerchantCategoryRule] = [],
        allowCloudAi: Bool = true,
        forceCloudAi: Bool = false,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void = { _ in }
    ) async throws -> OrchestratedRecognitionOutcome {
        let outcome = try await recognizeCore(
            imageHash: imageHash,
            entrySource: .autoFolder,
            platformHint: nil,
            requestId: nil,
            allowVisionUpload: false,
            allowCloudAi: allowCloudAi,
            fallbackCaptureDate: fallbackCaptureDate,
            fallbackTimeSource: fallbackTimeSource,
            runLocalOcr: { ocrDoc },
            encodeImageDataUrl: { nil },
            existingTransactions: existingTransactions,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            merchantRules: merchantRules,
            forceCloudAi: forceCloudAi,
            onStageChanged: onStageChanged
        )
        return outcome
    }

    private func recognizeCore(
        imageHash: String,
        entrySource: CaptureEntrySource,
        platformHint: PaymentPlatform?,
        requestId: String?,
        allowVisionUpload: Bool,
        allowCloudAi: Bool = true,
        fallbackCaptureDate: Date? = nil,
        fallbackTimeSource: TransactionTimeSource = .fallbackCurrentTime,
        runLocalOcr: () async throws -> OcrDocument,
        encodeImageDataUrl: () -> String?,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        merchantRules: [MerchantCategoryRule],
        forceCloudAi: Bool,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> OrchestratedRecognitionOutcome {
        let config = aiConfigStore.config
        let effectiveMode: RecognitionMode = forceCloudAi ? .cloudAI : (allowCloudAi ? config.recognitionMode : .offlineOnly)
        let endpoint = config.currentEndpoint()

        // Step 1: 免费本地 Apple Vision 中文 OCR 或直接接收快捷指令文本
        if allowVisionUpload {
            onStageChanged(.localOcr)
        }
        let ocrDoc = try await runLocalOcr()
        let textFingerprint = TextNormalizer.computeTextFingerprint(ocrDoc.fullText)
        let cacheIdentity = !imageHash.isEmpty ? "img:\(imageHash)" : "txt:\(textFingerprint)"
        let rulesSignature = "\(merchantRules.count)_\(merchantRules.first?.updatedAt.timeIntervalSince1970 ?? 0)"
        let cacheKey = "\(cacheIdentity)|\(effectiveMode.rawValue)|\(config.cloudAiEnabled)|\(config.activeProvider.rawValue)|\(endpoint.modelId)|\(forceCloudAi)|\(rulesSignature)"

        if !forceCloudAi, !cacheIdentity.hasSuffix(":"), let cached = resultCache[cacheKey] {
            var refreshed = attachDuplicates(to: cached, requestId: requestId, existing: existingTransactions)
            refreshed.fromCache = true
            return .completed(refreshed)
        }

        // Step 2: 本地规则解析 + 1~3 级智能分类
        onStageChanged(.localParsing)
        let localResult = BillParser.parse(
            document: ocrDoc,
            imageHash: imageHash,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            merchantRules: merchantRules,
            existingTransactions: existingTransactions,
            platformHint: platformHint,
            entrySource: entrySource,
            fallbackCaptureDate: fallbackCaptureDate,
            fallbackTimeSource: fallbackTimeSource
        )

        // Step 3: 纯离线模式严禁联网
        if effectiveMode == .offlineOnly {
            let withDupes = attachDuplicates(to: localResult, requestId: requestId, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        }

        // Step 4: 可靠度门控（本地已可靠或已明确拦截失败/待支付时不联网）
        let shouldCallCloud: Bool = forceCloudAi || effectiveMode == .cloudAI || (effectiveMode == .smart && !isLocalReliable(localResult))
        if !shouldCallCloud {
            let withDupes = attachDuplicates(to: localResult, requestId: requestId, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        }

        // Step 5: 检查云端授权与 API Key
        let apiKey = aiConfigStore.apiKey(for: config.activeProvider)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cloudAuthorized = config.cloudAiEnabled || forceCloudAi
        if !forceCloudAi && (!cloudAuthorized || apiKey.isEmpty) {
            let withDupes = attachDuplicates(to: localResult, requestId: requestId, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        }

        if apiKey.isEmpty {
            let withDupes = attachDuplicates(to: localResult, requestId: requestId, existing: existingTransactions)
            return .cloudKeyRequired(
                localResult: withDupes,
                activeProvider: config.activeProvider,
                reason: "当前服务商（\(config.activeProvider.displayName)）尚未配置 API Key，已先为您展示免费本地识别结果。"
            )
        }

        // Step 6: 调用云端 AI（优先脱敏文本，快捷指令纯文本通道绝不发图；失败自动回退本地）
        do {
            let aiResult = try await invokeCloudAi(
                config: config,
                endpoint: endpoint,
                apiKey: apiKey,
                imageHash: imageHash,
                textFingerprint: textFingerprint,
                paymentPlatform: localResult.paymentPlatform,
                entrySource: entrySource,
                ocrDoc: ocrDoc,
                allowVisionUpload: allowVisionUpload,
                encodeImageDataUrl: encodeImageDataUrl,
                customCategories: customCategories,
                paymentMethods: paymentMethods,
                merchantRules: merchantRules,
                existingTransactions: existingTransactions,
                forceVision: allowVisionUpload && forceCloudAi && (!config.preferOcrTextForAi || ocrDoc.fullText.count < 30),
                onStageChanged: onStageChanged
            )
            if let usage = aiResult.tokenUsage {
                aiConfigStore.recordTokenUsage(usage)
            }
            var adjustedAi = aiResult
            if let fallbackCaptureDate {
                adjustedAi.transactions = adjustedAi.transactions.map { draft in
                    var d = draft
                    if d.uncertainFields.contains("transactionTime") || d.transactionDate == nil {
                        d.transactionDate = fallbackCaptureDate
                        d.timeSource = fallbackTimeSource
                    }
                    return d
                }
            }
            let withDupes = attachDuplicates(to: adjustedAi, requestId: requestId, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        } catch {
            if config.autoFallbackToLocal || !forceCloudAi {
                var fallback = localResult
                fallback.source = .localFallback
                fallback.fallbackReason = error.localizedDescription
                fallback.warnings = ["云端 AI 暂不可用，已自动回退本地识别。"] + fallback.warnings
                let withDupes = attachDuplicates(to: fallback, requestId: requestId, existing: existingTransactions)
                return .completed(withDupes)
            } else {
                throw error
            }
        }
    }

    private func invokeCloudAi(
        config: AiRecognitionConfig,
        endpoint: ProviderEndpointConfig,
        apiKey: String,
        imageHash: String,
        textFingerprint: String,
        paymentPlatform: PaymentPlatform,
        entrySource: CaptureEntrySource,
        ocrDoc: OcrDocument,
        allowVisionUpload: Bool,
        encodeImageDataUrl: () -> String?,
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        merchantRules: [MerchantCategoryRule],
        existingTransactions: [TransactionSnapshot],
        forceVision: Bool,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> BillRecognitionResult {
        let maskResult = PrivacyMasker.maskForCloudTextAnalysis(ocrDoc.fullText)
        let hasRichText = ocrDoc.fullText.count >= 20 && ocrDoc.lines.count >= 2

        let textContext = OpenAICompatibleClient.RequestContext(
            provider: config.activeProvider,
            endpoint: endpoint,
            apiKey: apiKey,
            imageHash: imageHash,
            rawOcrText: ocrDoc.fullText,
            maskedOcrText: maskResult.sanitizedText,
            maskedFields: maskResult.maskedFields,
            imageDataUrl: nil,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            merchantRules: merchantRules,
            existingTransactions: existingTransactions,
            paymentPlatform: paymentPlatform,
            entrySource: entrySource,
            textFingerprint: textFingerprint
        )

        // 纯文本通道（快捷指令/剪贴板）或用户优先脱敏文本时，仅发送脱敏文本
        if !allowVisionUpload || (config.preferOcrTextForAi && hasRichText && !forceVision && !maskResult.mayAffectRecognition) {
            onStageChanged(.cloudAiText)
            let textResult = try await OpenAICompatibleClient.recognize(context: textContext)
            if !allowVisionUpload || (textResult.isBill && !textResult.hasNeedsReview) {
                return textResult
            }
            if !config.cloudImageConsentAccepted {
                var copy = textResult
                copy.warnings.append("仅上传了脱敏文本（未开启原图上传授权），请人工核对。")
                return copy
            }
        }

        if !config.cloudImageConsentAccepted {
            if !ocrDoc.fullText.isEmpty {
                onStageChanged(.cloudAiText)
                return try await OpenAICompatibleClient.recognize(context: textContext)
            }
            throw AiProviderError.invalidEndpoint("图片未提取到文字且尚未开启原图上传授权，请在 AI 设置中开启或手动记账。")
        }

        onStageChanged(.cloudAiVision)
        guard let dataUrl = encodeImageDataUrl() else {
            throw AiProviderError.invalidEndpoint("无法编码当前图片。")
        }
        return try await OpenAICompatibleClient.recognize(
            context: .init(
                provider: config.activeProvider,
                endpoint: endpoint,
                apiKey: apiKey,
                imageHash: imageHash,
                rawOcrText: ocrDoc.fullText,
                maskedOcrText: maskResult.sanitizedText,
                maskedFields: maskResult.maskedFields,
                imageDataUrl: dataUrl,
                customCategories: customCategories,
                paymentMethods: paymentMethods,
                merchantRules: merchantRules,
                existingTransactions: existingTransactions,
                paymentPlatform: paymentPlatform,
                entrySource: entrySource,
                textFingerprint: textFingerprint
            )
        )
    }

    private func isLocalReliable(_ result: BillRecognitionResult) -> Bool {
        if result.paymentFailedDetected || result.statusHint.isBlocking { return true }
        guard result.isBill, !result.transactions.isEmpty, result.reliabilityScore >= 0.72 else { return false }
        return result.transactions.allSatisfy {
            $0.amountCents > 0
                && !$0.merchant.isEmpty
                && !$0.uncertainFields.contains("amount")
                && !$0.uncertainFields.contains("merchant")
                && !$0.uncertainFields.contains("type")
        }
    }

    private func attachDuplicates(
        to result: BillRecognitionResult,
        requestId: String?,
        existing: [TransactionSnapshot]
    ) -> BillRecognitionResult {
        guard !result.transactions.isEmpty && !existing.isEmpty else { return result }
        var copy = result
        copy.transactions = result.transactions.map { draft in
            var d = draft
            d.duplicateMatches = DuplicateBillDetector.detectDuplicates(
                draft: draft,
                imageHash: result.imageHash,
                textFingerprint: result.textFingerprint,
                requestId: requestId,
                existingTransactions: existing
            )
            return d
        }
        return copy
    }

    private func appendTruncationNotice(to outcome: OrchestratedRecognitionOutcome) -> OrchestratedRecognitionOutcome {
        let notice = "传入文本超过上限，已自动截断至 \(CaptureRouter.maxUrlTextLength) 字符进行识别。"
        switch outcome {
        case .completed(var res):
            if !res.warnings.contains(notice) { res.warnings.insert(notice, at: 0) }
            return .completed(res)
        case .cloudKeyRequired(var localRes, let provider, let reason):
            if !localRes.warnings.contains(notice) { localRes.warnings.insert(notice, at: 0) }
            return .cloudKeyRequired(localResult: localRes, activeProvider: provider, reason: reason)
        }
    }

    private func cache(_ result: BillRecognitionResult, forKey key: String) {
        if resultCache.count >= 24, let first = resultCache.keys.first {
            resultCache.removeValue(forKey: first)
        }
        resultCache[key] = result
    }
}
