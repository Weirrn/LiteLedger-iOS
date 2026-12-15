import Foundation
import UIKit

enum OrchestratedRecognitionOutcome: Sendable {
    case completed(BillRecognitionResult)
    case cloudKeyRequired(localResult: BillRecognitionResult, activeProvider: AiProviderType, reason: String)
}

/// 识图编排器：Apple Vision 本地 OCR -> 规则解析 -> 按需脱敏调用云端 AI -> 自动降级 -> 重复账单检测
@MainActor
final class RecognitionOrchestrator {
    private let aiConfigStore: AiConfigStore
    private var resultCache: [String: BillRecognitionResult] = [:]

    init(aiConfigStore: AiConfigStore) {
        self.aiConfigStore = aiConfigStore
    }

    func recognizeImage(
        _ image: UIImage,
        imageData: Data?,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        forceCloudAi: Bool = false,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> OrchestratedRecognitionOutcome {
        let hash = imageData.map { VisionOcrEngine.computeImageHash(data: $0) } ?? UUID().uuidString
        return try await recognize(
            imageHash: hash,
            runLocalOcr: { try await VisionOcrEngine.recognize(image: image) },
            encodeImageDataUrl: { VisionOcrEngine.encodeImageDataUrl(image: image) },
            existingTransactions: existingTransactions,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            forceCloudAi: forceCloudAi,
            onStageChanged: onStageChanged
        )
    }

    func recognizeSamplePreset(
        _ preset: ReceiptSamplePreset,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> OrchestratedRecognitionOutcome {
        let doc = OcrDocument(fullText: preset.sampleOcrText)
        return try await recognize(
            imageHash: "sample_\(preset.id)",
            runLocalOcr: { doc },
            encodeImageDataUrl: { nil },
            existingTransactions: existingTransactions,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            forceCloudAi: false,
            onStageChanged: onStageChanged
        )
    }

    func recognize(
        imageHash: String,
        runLocalOcr: () async throws -> OcrDocument,
        encodeImageDataUrl: () -> String?,
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        forceCloudAi: Bool = false,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> OrchestratedRecognitionOutcome {
        let config = aiConfigStore.config
        let effectiveMode: RecognitionMode = forceCloudAi ? .cloudAI : config.recognitionMode
        let endpoint = config.currentEndpoint()
        let cacheKey = "\(imageHash)|\(effectiveMode.rawValue)|\(config.cloudAiEnabled)|\(config.activeProvider.rawValue)|\(endpoint.modelId)|\(forceCloudAi)"

        if !forceCloudAi, let cached = resultCache[cacheKey] {
            var refreshed = attachDuplicates(to: cached, existing: existingTransactions)
            refreshed.fromCache = true
            return .completed(refreshed)
        }

        // Step 1: 免费本地 Apple Vision 中文 OCR
        onStageChanged(.localOcr)
        let ocrDoc = try await runLocalOcr()

        // Step 2: 本地规则解析
        onStageChanged(.localParsing)
        let localResult = BillParser.parse(
            document: ocrDoc,
            imageHash: imageHash,
            customCategories: customCategories,
            paymentMethods: paymentMethods
        )

        // Step 3: 纯离线模式严禁联网
        if effectiveMode == .offlineOnly {
            let withDupes = attachDuplicates(to: localResult, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        }

        // Step 4: 可靠度门控
        let shouldCallCloud: Bool = forceCloudAi || effectiveMode == .cloudAI || (effectiveMode == .smart && !isLocalReliable(localResult))
        if !shouldCallCloud {
            let withDupes = attachDuplicates(to: localResult, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        }

        // Step 5: 检查云端配置与 API Key
        let apiKey = aiConfigStore.apiKey(for: config.activeProvider)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cloudAuthorized = config.cloudAiEnabled || forceCloudAi
        if !forceCloudAi && effectiveMode == .smart && (!cloudAuthorized || apiKey.isEmpty) {
            let withDupes = attachDuplicates(to: localResult, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        }

        if apiKey.isEmpty {
            let withDupes = attachDuplicates(to: localResult, existing: existingTransactions)
            return .cloudKeyRequired(
                localResult: withDupes,
                activeProvider: config.activeProvider,
                reason: "当前服务商（\(config.activeProvider.displayName)）尚未配置 API Key，已先为您展示免费本地识别结果。"
            )
        }

        // Step 6: 调用云端 AI（优先脱敏文本，必要且已授权时发原图）
        do {
            let aiResult = try await invokeCloudAi(
                config: config,
                endpoint: endpoint,
                apiKey: apiKey,
                imageHash: imageHash,
                ocrDoc: ocrDoc,
                encodeImageDataUrl: encodeImageDataUrl,
                customCategories: customCategories,
                paymentMethods: paymentMethods,
                forceVision: forceCloudAi && (!config.preferOcrTextForAi || ocrDoc.fullText.count < 30),
                onStageChanged: onStageChanged
            )
            if let usage = aiResult.tokenUsage {
                aiConfigStore.recordTokenUsage(usage)
            }
            let withDupes = attachDuplicates(to: aiResult, existing: existingTransactions)
            cache(withDupes, forKey: cacheKey)
            return .completed(withDupes)
        } catch {
            if config.autoFallbackToLocal {
                var fallback = localResult
                fallback.source = .localFallback
                fallback.fallbackReason = error.localizedDescription
                fallback.warnings = ["已自动回退本地识别：\(error.localizedDescription)"] + fallback.warnings
                let withDupes = attachDuplicates(to: fallback, existing: existingTransactions)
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
        ocrDoc: OcrDocument,
        encodeImageDataUrl: () -> String?,
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        forceVision: Bool,
        onStageChanged: @escaping @MainActor (RecognitionStage) -> Void
    ) async throws -> BillRecognitionResult {
        let maskResult = PrivacyMasker.maskForCloudTextAnalysis(ocrDoc.fullText)
        let hasRichText = ocrDoc.fullText.count >= 24 && ocrDoc.lines.count >= 3

        if config.preferOcrTextForAi && hasRichText && !forceVision && !maskResult.mayAffectRecognition {
            onStageChanged(.cloudAiText)
            let textResult = try await OpenAICompatibleClient.recognize(
                context: .init(
                    provider: config.activeProvider,
                    endpoint: endpoint,
                    apiKey: apiKey,
                    imageHash: imageHash,
                    rawOcrText: ocrDoc.fullText,
                    maskedOcrText: maskResult.sanitizedText,
                    maskedFields: maskResult.maskedFields,
                    imageDataUrl: nil,
                    customCategories: customCategories,
                    paymentMethods: paymentMethods
                )
            )
            if textResult.isBill && !textResult.hasNeedsReview {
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
                return try await OpenAICompatibleClient.recognize(
                    context: .init(
                        provider: config.activeProvider,
                        endpoint: endpoint,
                        apiKey: apiKey,
                        imageHash: imageHash,
                        rawOcrText: ocrDoc.fullText,
                        maskedOcrText: maskResult.sanitizedText,
                        maskedFields: maskResult.maskedFields,
                        imageDataUrl: nil,
                        customCategories: customCategories,
                        paymentMethods: paymentMethods
                    )
                )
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
                paymentMethods: paymentMethods
            )
        )
    }

    private func isLocalReliable(_ result: BillRecognitionResult) -> Bool {
        if result.paymentFailedDetected { return true }
        guard result.isBill, !result.transactions.isEmpty, result.reliabilityScore >= 0.72 else { return false }
        return result.transactions.allSatisfy {
            $0.amountCents > 0 && !$0.merchant.isEmpty && !$0.uncertainFields.contains("amount") && !$0.uncertainFields.contains("merchant")
        }
    }

    private func attachDuplicates(to result: BillRecognitionResult, existing: [TransactionSnapshot]) -> BillRecognitionResult {
        guard !result.transactions.isEmpty && !existing.isEmpty else { return result }
        var copy = result
        copy.transactions = result.transactions.map { draft in
            var d = draft
            d.duplicateMatches = DuplicateBillDetector.detectDuplicates(
                draft: draft,
                imageHash: result.imageHash,
                existingTransactions: existing
            )
            return d
        }
        return copy
    }

    private func cache(_ result: BillRecognitionResult, forKey key: String) {
        if resultCache.count >= 24, let first = resultCache.keys.first {
            resultCache.removeValue(forKey: first)
        }
        resultCache[key] = result
    }
}
