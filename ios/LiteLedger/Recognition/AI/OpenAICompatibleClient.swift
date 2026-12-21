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
        let merchantRules: [MerchantCategoryRule]
        let existingTransactions: [TransactionSnapshot]
        let paymentPlatform: PaymentPlatform
        let entrySource: CaptureEntrySource
        let textFingerprint: String

        init(
            provider: AiProviderType,
            endpoint: ProviderEndpointConfig,
            apiKey: String,
            imageHash: String,
            rawOcrText: String,
            maskedOcrText: String,
            maskedFields: [String],
            imageDataUrl: String?,
            customCategories: [CustomCategoryDef],
            paymentMethods: [String],
            merchantRules: [MerchantCategoryRule] = [],
            existingTransactions: [TransactionSnapshot] = [],
            paymentPlatform: PaymentPlatform = .unknown,
            entrySource: CaptureEntrySource = .photoLibrary,
            textFingerprint: String = ""
        ) {
            self.provider = provider
            self.endpoint = endpoint
            self.apiKey = apiKey
            self.imageHash = imageHash
            self.rawOcrText = rawOcrText
            self.maskedOcrText = maskedOcrText
            self.maskedFields = maskedFields
            self.imageDataUrl = imageDataUrl
            self.customCategories = customCategories
            self.paymentMethods = paymentMethods
            self.merchantRules = merchantRules
            self.existingTransactions = existingTransactions
            self.paymentPlatform = paymentPlatform
            self.entrySource = entrySource
            self.textFingerprint = textFingerprint
        }
    }

    /// 精确十进制金额解码（同时兼容 JSON 数字与字符串，避免 Double 精度误差）
    private struct FlexibleDecimalValue: Decodable {
        let cents: Int64

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self) {
                self.cents = Formatters.parseYuanToCents(str) ?? 0
            } else if let dec = try? container.decode(Decimal.self), !dec.isNaN, dec > 0 {
                var multiplied = dec * 100
                var rounded = Decimal()
                NSDecimalRound(&rounded, &multiplied, 0, .plain)
                self.cents = max(0, NSDecimalNumber(decimal: rounded).int64Value)
            } else {
                self.cents = 0
            }
        }
    }

    private struct AiRootResponse: Decodable {
        let isBill: Bool?
        let warnings: [String]?
        let transactions: [AiTxItem]?
    }

    private struct AiTxItem: Decodable {
        let amount: FlexibleDecimalValue?
        let currency: String?
        let type: String?
        let merchant: String?
        let category: String?
        let subCategory: String?
        let paymentMethod: String?
        let fundingSource: String?
        let transactionContent: String?
        let transactionTime: String?
        let originalAmount: FlexibleDecimalValue?
        let discountAmount: FlexibleDecimalValue?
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
            let amountCents = item.amount?.cents ?? 0
            let origCents = item.originalAmount?.cents ?? 0
            let discCents = item.discountAmount?.cents ?? 0
            let merchant = item.merchant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let remark = item.remark?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            // 用户显式商户分类规则（第一级）始终优先于 AI 推荐
            let userRule = MerchantCategoryMatcher.matchUserRuleOnly(
                type: txType,
                merchant: merchant,
                userRules: context.merchantRules,
                customCategories: context.customCategories
            )
            let resolvedCategoryId: String
            let resolvedCategoryName: String
            let matchSource: CategoryMatchSource
            if let userRule {
                resolvedCategoryId = userRule.categoryId
                resolvedCategoryName = userRule.categoryName
                matchSource = .userRule
            } else {
                let aiCat = CategoryClassifier.resolveExistingCategory(
                    type: txType,
                    aiCategory: item.category,
                    aiSubCategory: item.subCategory,
                    merchant: merchant,
                    remark: item.transactionContent ?? remark,
                    customCategories: context.customCategories
                )
                resolvedCategoryId = aiCat.categoryId
                resolvedCategoryName = aiCat.categoryName
                matchSource = .cloudAi
            }

            let date = item.transactionTime.flatMap { BillParser.extractDate(rawText: $0) }
            let rawMethod = item.paymentMethod ?? ""
            let pay = BillParser.normalizePaymentMethod(
                rawText: rawMethod, platform: context.paymentPlatform, available: context.paymentMethods
            )
            let funding = item.fundingSource.map(BillParser.cleanSource) ?? BillParser.extractFundingSource(rawMethod)
            let rawDraft = RecognizedTransactionDraft(
                amountCents: amountCents,
                currency: item.currency ?? "CNY",
                type: txType,
                merchant: merchant,
                categoryId: resolvedCategoryId,
                categoryName: resolvedCategoryName,
                subCategory: item.subCategory,
                paymentMethod: pay,
                fundingSource: funding,
                transactionContent: item.transactionContent ?? "",
                transactionDate: date ?? Date(),
                originalAmountCents: origCents,
                discountCents: discCents,
                remark: remark,
                counterparty: item.counterparty ?? "",
                transactionId: item.transactionId,
                confidence: item.confidence ?? 0.88,
                needsReview: item.needsReview ?? false,
                uncertainFields: item.uncertainFields ?? [],
                paymentPlatform: context.paymentPlatform,
                statusHint: txType == .refund ? .refunded : .succeeded,
                categoryMatchSource: matchSource,
                entrySource: context.entrySource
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
            fromCache: false,
            textFingerprint: context.textFingerprint,
            paymentPlatform: context.paymentPlatform,
            statusHint: isBill ? .succeeded : .unknown,
            entrySource: context.entrySource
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
}
