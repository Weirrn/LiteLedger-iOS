import Foundation

/// OpenAI 兼容多模态客户端（统一支持火山方舟、阿里云百炼与自定义 OpenAI 兼容服务）
enum OpenAICompatibleClient {

    struct RequestContext: Sendable {
        let provider: AiProviderType
        let endpoint: ProviderEndpointConfig
        let apiKey: String
        let imageHash: String
        let rawOcrText: String
        let maskedOcrText: String
        let maskedFields: [String]
        let imageDataUrl: String?
        let customCategories: [CustomCategoryDef]
        let paymentMethods: [String]
    }

    private struct AiRootResponse: Decodable {
        let isBill: Bool?
        let warnings: [String]?
        let transactions: [AiTxItem]?
    }

    private struct AiTxItem: Decodable {
        let amount: Double?
        let currency: String?
        let type: String?
        let merchant: String?
        let category: String?
        let subCategory: String?
        let paymentMethod: String?
        let transactionTime: String?
        let originalAmount: Double?
        let discountAmount: Double?
        let remark: String?
        let counterparty: String?
        let transactionId: String?
        let confidence: Double?
        let needsReview: Bool?
        let uncertainFields: [String]?
    }

    private enum UserMessageContent: Sendable {
        case text(String)
        case vision(prompt: String, imageDataUrl: String)

        func toJsonValue() -> Any {
            switch self {
            case .text(let text):
                return text
            case .vision(let prompt, let imageDataUrl):
                return [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": imageDataUrl]]
                ]
            }
        }
    }

    static func recognize(context: RequestContext) async throws -> BillRecognitionResult {
        let systemPrompt = BillPromptBuilder.buildSystemPrompt(
            customCategories: context.customCategories,
            paymentMethods: context.paymentMethods
        )
        let isVision = context.imageDataUrl != nil
        let userContent: UserMessageContent
        if let dataUrl = context.imageDataUrl {
            userContent = .vision(
                prompt: BillPromptBuilder.buildVisionUserPrompt(maskedOcrHint: context.maskedOcrText),
                imageDataUrl: dataUrl
            )
        } else {
            userContent = .text(BillPromptBuilder.buildOcrTextUserPrompt(maskedOcrText: context.maskedOcrText))
        }

        let (contentText, tokenUsage) = try await performChatCompletion(
            provider: context.provider,
            endpoint: context.endpoint,
            apiKey: context.apiKey,
            systemPrompt: systemPrompt,
            userContent: userContent
        )

        let cleanedJson = extractJsonObject(from: contentText)
        guard let jsonData = cleanedJson.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(AiRootResponse.self, from: jsonData) else {
            throw AiProviderError.invalidResponse("AI 返回内容无法解析为合法账单 JSON。")
        }

        let isBill = parsed.isBill ?? false
        let drafts: [RecognizedTransactionDraft] = (parsed.transactions ?? []).map { item in
            let txType = mapAiType(item.type)
            let amountCents = doubleToCents(item.amount)
            let origCents = doubleToCents(item.originalAmount)
            let discCents = doubleToCents(item.discountAmount)
            let merchant = item.merchant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let remark = item.remark?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cat = CategoryClassifier.resolveExistingCategory(
                type: txType,
                aiCategory: item.category,
                aiSubCategory: item.subCategory,
                merchant: merchant,
                remark: remark,
                customCategories: context.customCategories
            )
            let date = item.transactionTime.flatMap { BillParser.extractDate(rawText: $0) }
            let pay = item.paymentMethod.map { BillParser.normalizePaymentMethod(rawText: $0, available: context.paymentMethods) } ?? ""
            let rawDraft = RecognizedTransactionDraft(
                amountCents: amountCents,
                currency: item.currency ?? "CNY",
                type: txType,
                merchant: merchant,
                categoryId: cat.categoryId,
                categoryName: cat.categoryName,
                subCategory: item.subCategory,
                paymentMethod: pay.isEmpty ? (item.paymentMethod ?? "") : pay,
                transactionDate: date ?? Date(),
                originalAmountCents: origCents,
                discountCents: discCents,
                remark: remark.isEmpty ? merchant : remark,
                counterparty: item.counterparty ?? "",
                transactionId: item.transactionId,
                confidence: item.confidence ?? 0.88,
                needsReview: item.needsReview ?? false,
                uncertainFields: item.uncertainFields ?? []
            )
            return RecognitionValidator.validateAndNormalize(draft: rawDraft, customCategories: context.customCategories)
        }

        let score = RecognitionValidator.computeReliabilityScore(drafts: drafts, isBill: isBill)
        return BillRecognitionResult(
            isBill: isBill,
            transactions: drafts,
            warnings: parsed.warnings ?? [],
            source: isVision ? .cloudAiVision : .cloudAiText,
            imageHash: context.imageHash,
            rawOcrText: context.rawOcrText,
            reliabilityScore: score,
            fallbackReason: nil,
            tokenUsage: tokenUsage,
            paymentFailedDetected: false,
            maskedFields: context.maskedFields,
            fromCache: false
        )
    }

    static func testConnection(
        provider: AiProviderType,
        endpoint: ProviderEndpointConfig,
        apiKey: String
    ) async -> AiConnectionTestResult {
        let start = Date()
        do {
            let (_, usage) = try await performChatCompletion(
                provider: provider,
                endpoint: endpoint,
                apiKey: apiKey,
                systemPrompt: "你是连通性测试助手，请仅回复 JSON: {\"ok\":true}",
                userContent: .text("ping")
            )
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return AiConnectionTestResult(
                success: true,
                message: "连接成功（\(provider.displayName) · \(endpoint.modelId)），耗时 \(ms)ms",
                latencyMs: ms,
                tokenUsage: usage
            )
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return AiConnectionTestResult(
                success: false,
                message: error.localizedDescription,
                latencyMs: ms,
                tokenUsage: nil
            )
        }
    }

    private static func performChatCompletion(
        provider: AiProviderType,
        endpoint: ProviderEndpointConfig,
        apiKey: String,
        systemPrompt: String,
        userContent: UserMessageContent
    ) async throws -> (String, TokenUsageInfo?) {
        let base = endpoint.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty, !endpoint.modelId.isEmpty else {
            throw AiProviderError.invalidEndpoint("请先填写完整的 Base URL 和模型 ID。")
        }
        let urlString = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: urlString) else {
            throw AiProviderError.invalidEndpoint("无效的接口地址：\(urlString)")
        }

        var body: [String: Any] = [
            "model": endpoint.modelId,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent.toJsonValue()]
            ]
        ]

        if provider == .volcengineArk && endpoint.disableThinking {
            body["thinking"] = ["type": "disabled"]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(min(max(endpoint.timeoutSeconds, 10), 120))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw AiProviderError.networkError("网络请求失败：\(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw AiProviderError.invalidResponse("未收到有效 HTTP 响应。")
        }

        if http.statusCode == 401 || http.statusCode == 403 {
            throw AiProviderError.authError("API Key 鉴权失败（HTTP \(http.statusCode)），请检查密钥是否正确。")
        }
        guard (200..<300).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            throw AiProviderError.httpError(http.statusCode, String(errText))
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw AiProviderError.invalidResponse("AI 响应中缺少 choices.message.content。")
        }

        var usageInfo: TokenUsageInfo?
        if let usage = root["usage"] as? [String: Any] {
            let p = usage["prompt_tokens"] as? Int ?? 0
            let c = usage["completion_tokens"] as? Int ?? 0
            usageInfo = TokenUsageInfo(promptTokens: p, completionTokens: c)
        }

        return (content, usageInfo)
    }

    private static func extractJsonObject(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    private static func mapAiType(_ raw: String?) -> TransactionType {
        switch raw?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "income": return .income
        case "refund": return .refund
        case "lend": return .lend
        case "borrow": return .borrow
        case "lend_repay": return .lendRepay
        case "borrow_repay": return .borrowRepay
        default: return .expense
        }
    }

    private static func doubleToCents(_ value: Double?) -> Int64 {
        guard let value, value > 0, value.isFinite else { return 0 }
        return Int64((value * 100.0).rounded())
    }
}
