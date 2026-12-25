import Foundation

/// 本地中文账单规则解析引擎（统一支持微信/支付宝支付成功页、账单详情、纸质小票、快捷指令 OCR 文本与多笔账单长截图）
enum BillParser {
    private static let failureKeywords = [
        "支付失败", "交易失败", "扣款失败", "交易关闭", "订单已取消", "付款失败", "已撤销", "支付异常", "扣款未成功"
    ]

    private static let pendingPaymentKeywords = [
        "待支付", "待付款", "未支付", "等待付款", "等待买家付款", "请完成支付", "去支付", "确认付款", "立即支付"
    ]

    private static let actualPayKeywords = [
        "实际支付", "实付金额", "实付款", "实付合计", "实付", "付款金额", "支付金额",
        "已支付", "交易金额", "收款金额", "退款金额", "消费金额", "转账金额", "还款金额",
        "合计", "总计", "应付金额"
    ]

    private static let originalAmountKeywords = [
        "商品金额", "商品原价", "原价", "商品总额", "订单金额", "消费总额"
    ]

    private static let discountKeywords = [
        "优惠金额", "会员立减", "立减优惠", "优惠券", "代金券", "立减", "满减", "红包", "优惠", "折扣", "抵扣"
    ]

    private static let ignoreAmountKeywords = [
        "余额", "可用额度", "剩余额度", "账户余额", "零钱余额", "积分", "会员卡号", "卡号", "尾号",
        "单号", "订单号", "订单编号", "商户单号", "交易单号",
        "手机号", "电话", "原价", "商品金额", "商品总额", "立减", "立省", "优惠", "优惠券",
        "代金券", "满减", "折扣", "红包", "抵扣", "补贴", "手续费", "返现"
    ]

    private static let refundKeywords = [
        "退款成功", "已退款", "退款金额", "商家退款", "退货退款", "原路退回", "退款到账", "已全额退款", "部分退款"
    ]

    private static let incomeKeywords = [
        "工资", "代发工资", "收款成功", "已收款", "已存入零钱", "转账收款", "收到转账",
        "收款到账", "二维码收款", "奖金", "收益到账", "分红到账", "已收钱"
    ]

    private static let outgoingTransferKeywords = [
        "转账给", "向对方转账", "已转账", "发起转账", "付款给"
    ]

    private static let transferGeneralKeywords = [
        "微信转账", "支付宝转账", "好友转账", "转账成功", "转账时间", "转账说明"
    ]

    private static let creditRepaymentKeywords = [
        "信用卡还款", "花呗还款", "白条还款", "账单还款", "还款成功", "还信用卡"
    ]

    private static let loanHintKeywords = [
        "借款", "借给", "还钱", "归还借款", "还你", "aa收款", "代付"
    ]

    private static let billContextKeywords = [
        "微信支付", "支付宝", "支付成功", "付款成功", "交易成功", "消费成功", "扣款成功", "动账通知",
        "账单详情", "收款成功", "退款成功",
        "实付", "实付款", "实际支付", "付款方式", "支付方式", "支付时间", "交易时间", "创建时间",
        "收款商户", "收款方", "商户名称", "商户全称", "交易单号", "商户单号", "订单号", "订单编号",
        "零钱", "零钱通", "余额宝", "花呗", "信用卡", "储蓄卡", "小票", "合计", "总计", "原价", "立减",
        "微信转账", "支付宝转账", "电子行程单", "账单凭证", "消费金额", "转账金额", "退款金额",
        "云闪付", "apple pay", "工商银行", "招商银行", "建设银行", "农业银行", "中国银行",
        "交通银行", "邮储银行", "平安银行", "中信银行", "浦发银行", "兴业银行", "光大银行", "民生银行"
    ]

    static func parse(
        document: OcrDocument,
        imageHash: String = "",
        customCategories: [CustomCategoryDef] = [],
        paymentMethods: [String] = PaymentMethodDefaults.all,
        merchantRules: [MerchantCategoryRule] = [],
        existingTransactions: [TransactionSnapshot] = [],
        platformHint: PaymentPlatform? = nil,
        entrySource: CaptureEntrySource = .photoLibrary,
        now: Date = Date(),
        fallbackCaptureDate: Date? = nil,
        fallbackTimeSource: TransactionTimeSource = .fallbackCurrentTime
    ) -> BillRecognitionResult {
        let normalized = TextNormalizer.normalize(document: document)
        let rawText = normalized.cleanedText
        let fingerprint = normalized.fingerprint
        let detectedPlatform = detectPaymentPlatform(rawText: rawText, hint: platformHint)
        let recognitionSource: RecognitionSource = (entrySource == .shortcutUrl || entrySource == .clipboard || entrySource == .appIntent || entrySource == .testSample)
            ? .shortcutLocal
            : .localOcr

        guard !rawText.isEmpty else {
            return BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: ["未识别到清晰文字，请重新截取支付结果页或手动输入。"],
                source: recognitionSource,
                imageHash: imageHash,
                rawOcrText: "",
                reliabilityScore: 0,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: false,
                maskedFields: [],
                fromCache: false,
                textFingerprint: "",
                paymentPlatform: detectedPlatform,
                statusHint: .unknown,
                entrySource: entrySource
            )
        }

        // 1. 支付失败 / 交易关闭拦截
        if failureKeywords.contains(where: { rawText.contains($0) }) {
            return BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: ["检测到该页面显示「支付失败 / 交易关闭」，已自动拦截，避免误记账。"],
                source: recognitionSource,
                imageHash: imageHash,
                rawOcrText: rawText,
                reliabilityScore: 0.95,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: true,
                maskedFields: [],
                fromCache: false,
                textFingerprint: fingerprint,
                paymentPlatform: detectedPlatform,
                statusHint: .failedOrClosed,
                entrySource: entrySource
            )
        }

        // 2. 待支付 / 未付款拦截（前提是未出现明确的已支付/支付成功信号）
        let hasSucceededSignal = rawText.contains("支付成功") || rawText.contains("付款成功")
            || rawText.contains("交易成功") || rawText.contains("消费成功") || rawText.contains("扣款成功")
            || rawText.contains("退款成功") || rawText.contains("收款成功")
        if !hasSucceededSignal && pendingPaymentKeywords.contains(where: { rawText.contains($0) }) {
            return BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: ["检测到该页面为「待支付 / 尚未付款」，已自动拦截，完成支付后再记账。"],
                source: recognitionSource,
                imageHash: imageHash,
                rawOcrText: rawText,
                reliabilityScore: 0.92,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: true,
                maskedFields: [],
                fromCache: false,
                textFingerprint: fingerprint,
                paymentPlatform: detectedPlatform,
                statusHint: .pendingPayment,
                entrySource: entrySource
            )
        }

        let ocrLines = normalized.document.lines
        // 若存在 Vision 坐标信息，将同一水平行的「左侧标签 + 右侧数值」合并成更准确的键值对供商户/时间/方式提取
        let layoutMergedOcrLines = mergeHorizontalRowPairs(
            ocrLines,
            imageWidth: normalized.document.imageWidth,
            imageHeight: normalized.document.imageHeight
        )
        let lines = layoutMergedOcrLines.map(\.text)
        let mergedRawText = lines.joined(separator: "\n")

        // 3. 检测是否为多笔账单列表（微信/支付宝/银行明细长截图）
        let multiDrafts = tryParseMultiBillList(
            lines: lines,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            merchantRules: merchantRules,
            existingTransactions: existingTransactions,
            platform: detectedPlatform,
            entrySource: entrySource,
            now: now
        )
        if multiDrafts.count >= 2 {
            let validated = multiDrafts.map { RecognitionValidator.validateAndNormalize(draft: $0, customCategories: customCategories) }
            let score = RecognitionValidator.computeReliabilityScore(drafts: validated, isBill: true)
            return BillRecognitionResult(
                isBill: true,
                transactions: validated,
                warnings: ["检测到多笔账单列表，已提取 \(validated.count) 笔交易，请核对后保存。"],
                source: recognitionSource,
                imageHash: imageHash,
                rawOcrText: rawText,
                reliabilityScore: score,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: false,
                maskedFields: [],
                fromCache: false,
                textFingerprint: fingerprint,
                paymentPlatform: detectedPlatform,
                statusHint: .succeeded,
                entrySource: entrySource
            )
        }

        // 4. 非有效支付/交易页面拦截
        let hasBillContext = hasValidBillContext(rawText: mergedRawText, platform: detectedPlatform)
        let amountOutcome = extractAmounts(
            lines: lines,
            ocrLines: ocrLines,
            imageWidth: normalized.document.imageWidth,
            imageHeight: normalized.document.imageHeight,
            rawText: mergedRawText
        )
        guard hasBillContext, amountOutcome.actual > 0 else {
            let warning = hasBillContext
                ? "未能从页面定位有效实付金额，可手动记账或尝试云端 AI 识别。"
                : "当前内容不像有效的支付结果或账单页面，未生成候选账单。"
            return BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: [warning],
                source: recognitionSource,
                imageHash: imageHash,
                rawOcrText: rawText,
                reliabilityScore: 0.12,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: false,
                maskedFields: [],
                fromCache: false,
                textFingerprint: fingerprint,
                paymentPlatform: detectedPlatform,
                statusHint: .unknown,
                entrySource: entrySource
            )
        }

        // 5. 单笔支付页 / 账单详情解析
        let typeOutcome = detectTransactionTypeAndNotice(rawText: mergedRawText)
        let merchant = extractMerchant(lines: lines)
        let itemDescription = extractItemDescription(lines: lines, merchant: merchant)
        let paymentMethod = normalizePaymentMethod(rawText: mergedRawText, platform: detectedPlatform, available: paymentMethods)
        let extractedDate = extractDate(rawText: mergedRawText, now: now)
        let resolvedDate: Date
        let resolvedTimeSource: TransactionTimeSource
        if let extractedDate {
            resolvedDate = extractedDate
            resolvedTimeSource = .ocrExtracted
        } else if let fallbackCaptureDate {
            resolvedDate = fallbackCaptureDate
            resolvedTimeSource = fallbackTimeSource
        } else {
            resolvedDate = now
            resolvedTimeSource = .fallbackCurrentTime
        }
        let txId = extractTransactionId(rawText: mergedRawText)
        let statusHint: TransactionStatusHint = typeOutcome.type == .refund ? .refunded : (hasSucceededSignal ? .succeeded : .unknown)

        // 6. 4 级分类中的前 3 级纯本地匹配（用户商户规则 -> 历史账单 -> 本地关键词）
        let catMatch = MerchantCategoryMatcher.resolve(
            type: typeOutcome.type,
            merchant: merchant,
            contextText: "\(itemDescription) \(mergedRawText)",
            userRules: merchantRules,
            existingTransactions: existingTransactions,
            customCategories: customCategories
        )

        var uncertain: [String] = []
        if amountOutcome.isAmbiguous { uncertain.append("amount") }
        if typeOutcome.needsTypeReview { uncertain.append("type") }
        if merchant.isEmpty { uncertain.append("merchant") }
        if extractedDate == nil { uncertain.append("transactionTime") }
        if !catMatch.matchedByRule { uncertain.append("category") }

        var notices: [String] = []
        if amountOutcome.isAmbiguous {
            notices.append("页面包含多个金额，请核对实际支付金额")
        }
        if let typeNotice = typeOutcome.notice {
            notices.append(typeNotice)
        }
        if extractedDate == nil, let timeHint = resolvedTimeSource.displayHint, fallbackCaptureDate != nil {
            notices.append(timeHint)
        }

        var confidence = catMatch.matchedByRule ? 0.88 : 0.72
        if amountOutcome.isAmbiguous { confidence = min(confidence, 0.52) }
        if typeOutcome.needsTypeReview { confidence = min(confidence, 0.65) }
        if merchant.isEmpty { confidence = min(confidence, 0.62) }

        let draft = RecognitionValidator.validateAndNormalize(
            draft: RecognizedTransactionDraft(
                amountCents: amountOutcome.actual,
                type: typeOutcome.type,
                merchant: merchant,
                categoryId: catMatch.categoryId,
                categoryName: catMatch.categoryName,
                paymentMethod: paymentMethod,
                fundingSource: extractFundingSource(mergedRawText),
                transactionContent: itemDescription,
                transactionDate: resolvedDate,
                originalAmountCents: amountOutcome.original,
                discountCents: amountOutcome.discount,
                remark: "",
                transactionId: txId,
                confidence: confidence,
                needsReview: !uncertain.isEmpty,
                uncertainFields: uncertain,
                paymentPlatform: detectedPlatform,
                statusHint: statusHint,
                categoryMatchSource: catMatch.source,
                entrySource: entrySource,
                timeSource: resolvedTimeSource,
                specialScenarioNotice: notices.isEmpty ? nil : notices.joined(separator: "；")
            ),
            customCategories: customCategories
        )

        var score = RecognitionValidator.computeReliabilityScore(drafts: [draft], isBill: true)
        if amountOutcome.isAmbiguous { score = min(score, 0.55) }

        return BillRecognitionResult(
            isBill: true,
            transactions: [draft],
            warnings: normalized.wasTruncated ? ["输入文本过长，已自动截取前 \(TextNormalizer.maxAllowedTextLength) 个字符进行识别。"] : [],
            source: recognitionSource,
            imageHash: imageHash,
            rawOcrText: rawText,
            reliabilityScore: score,
            fallbackReason: nil,
            tokenUsage: nil,
            paymentFailedDetected: false,
            maskedFields: [],
            fromCache: false,
            textFingerprint: fingerprint,
            paymentPlatform: detectedPlatform,
            statusHint: statusHint,
            entrySource: entrySource
        )
    }

    // MARK: - 支付平台与有效上下文判定

    static func detectPaymentPlatform(rawText: String, hint: PaymentPlatform? = nil) -> PaymentPlatform {
        let lower = rawText.lowercased()
        if lower.contains("微信支付") || lower.contains("微信转账") || lower.contains("零钱通") || lower.contains("微信零钱") || lower.contains("赞赏码") {
            return .wechat
        }
        if lower.contains("支付宝") || lower.contains("余额宝") || lower.contains("花呗") || lower.contains("蚂蚁") {
            return .alipay
        }
        if lower.contains("云闪付") || lower.contains("银联") {
            return .unionPay
        }
        if let hint, hint != .unknown {
            return hint
        }
        if lower.contains("零钱") { return .wechat }
        if lower.contains("储蓄卡") || lower.contains("信用卡") || lower.contains("借记卡") || lower.contains("银行") {
            return .bank
        }
        return .unknown
    }

    private static func hasValidBillContext(rawText: String, platform: PaymentPlatform) -> Bool {
        if platform != .unknown { return true }
        let lower = rawText.lowercased()
        if billContextKeywords.contains(where: { lower.contains($0.lowercased()) }) {
            return true
        }
        // 至少有明确的货币符号（¥ / RMB）并伴随日期或金额关键字
        let hasCurrencySymbol = rawText.contains("¥") || lower.contains("rmb") || rawText.contains("元")
        let hasDate = extractDate(rawText: rawText) != nil
        return hasCurrencySymbol && hasDate
    }

    // MARK: - 多笔列表解析

    private static func tryParseMultiBillList(
        lines: [String],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        merchantRules: [MerchantCategoryRule],
        existingTransactions: [TransactionSnapshot],
        platform: PaymentPlatform,
        entrySource: CaptureEntrySource,
        now: Date
    ) -> [RecognizedTransactionDraft] {
        guard let signedRegex = try? NSRegularExpression(pattern: #"([+-])\s*[¥￥]?\s*(\d{1,6}(?:,\d{3})*(?:\.\d{1,2}))"#) else {
            return []
        }

        var drafts: [RecognizedTransactionDraft] = []
        for (idx, line) in lines.enumerated() {
            if ignoreAmountKeywords.contains(where: { line.contains($0) }) { continue }
            let ns = line as NSString
            guard let match = signedRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let sign = ns.substring(with: match.range(at: 1))
            let numStr = ns.substring(with: match.range(at: 2))
            guard let cents = Formatters.parseYuanToCents(numStr), cents > 0 else { continue }

            let txType: TransactionType = sign == "+" ? (line.contains("退") ? .refund : .income) : .expense
            let prevLine = idx > 0 ? lines[idx - 1] : ""
            let nextLine = idx + 1 < lines.count ? lines[idx + 1] : ""
            let merchantCandidate = line.replacingOccurrences(of: ns.substring(with: match.range), with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let merchant = merchantCandidate.count >= 2 ? merchantCandidate : cleanMerchantCandidate(prevLine)
            let date = extractDate(rawText: "\(line) \(nextLine)", now: now) ?? now
            let cat = MerchantCategoryMatcher.resolve(
                type: txType,
                merchant: merchant,
                contextText: "\(prevLine) \(line)",
                userRules: merchantRules,
                existingTransactions: existingTransactions,
                customCategories: customCategories
            )
            let pay = normalizePaymentMethod(rawText: "\(line) \(nextLine)", platform: platform, available: paymentMethods)

            drafts.append(
                RecognizedTransactionDraft(
                    amountCents: cents,
                    type: txType,
                    merchant: merchant,
                    categoryId: cat.categoryId,
                    categoryName: cat.categoryName,
                    paymentMethod: pay,
                    fundingSource: extractFundingSource(line),
                    transactionDate: date,
                    remark: "",
                    confidence: 0.78,
                    needsReview: merchant.isEmpty,
                    paymentPlatform: platform,
                    statusHint: txType == .refund ? .refunded : .succeeded,
                    categoryMatchSource: cat.source,
                    entrySource: entrySource
                )
            )
        }
        return drafts
    }

    // MARK: - 交易类型与特殊场景识别

    private struct TypeDetectionOutcome {
        let type: TransactionType
        let needsTypeReview: Bool
        let notice: String?
    }

    private static func detectTransactionTypeAndNotice(rawText: String) -> TypeDetectionOutcome {
        let lower = rawText.lowercased()

        // 1. 退款优先于普通收入
        if refundKeywords.contains(where: { rawText.contains($0) }) {
            return TypeDetectionOutcome(type: .refund, needsTypeReview: false, notice: nil)
        }

        // 2. 信用卡 / 花呗 / 白条还款
        if creditRepaymentKeywords.contains(where: { rawText.contains($0) }) {
            return TypeDetectionOutcome(
                type: .expense,
                needsTypeReview: true,
                notice: "检测到信用还款，请核对是否计入消费，避免与原消费重复统计"
            )
        }

        // 3. 借还款线索
        if loanHintKeywords.contains(where: { lower.contains($0) }) {
            let isIncomeLike = rawText.contains("收款") || rawText.contains("还你") || rawText.contains("已收钱")
            return TypeDetectionOutcome(
                type: isIncomeLike ? .lendRepay : .lend,
                needsTypeReview: true,
                notice: "检测到借还款线索，请核对是否为「借出 / 收回 / 借入 / 还款」"
            )
        }

        // 4. 好友转账（区分转出与转入）
        let isOutgoingTransfer = outgoingTransferKeywords.contains(where: { rawText.contains($0) })
        let isTransferPage = isOutgoingTransfer || transferGeneralKeywords.contains(where: { rawText.contains($0) })
        if isTransferPage {
            let isReceived = !isOutgoingTransfer && (rawText.contains("收到转账") || rawText.contains("转账收款") || rawText.contains("已存入零钱") || rawText.contains("已收款"))
            return TypeDetectionOutcome(
                type: isReceived ? .income : .expense,
                needsTypeReview: true,
                notice: "检测到转账记录，请核对记为支出、收入或借还"
            )
        }

        // 5. 收款与收入
        if incomeKeywords.contains(where: { rawText.contains($0) }) {
            return TypeDetectionOutcome(type: .income, needsTypeReview: false, notice: nil)
        }

        return TypeDetectionOutcome(type: .expense, needsTypeReview: false, notice: nil)
    }

    // MARK: - 金额识别（支持同行/跨行、优惠验算、禁止多金额盲选）

    private struct AmountExtractionOutcome {
        let actual: Int64
        let original: Int64
        let discount: Int64
        let isAmbiguous: Bool
    }

    private static func extractAmounts(
        lines: [String],
        ocrLines: [OcrTextLine],
        imageWidth: Int,
        imageHeight: Int,
        rawText: String
    ) -> AmountExtractionOutcome {
        var actualCents: Int64 = 0
        var originalCents: Int64 = 0
        var discountCents: Int64 = 0
        var hasExplicitActualAnchor = false

        for (idx, line) in lines.enumerated() {
            let nextLine = idx + 1 < lines.count ? lines[idx + 1] : nil

            if originalAmountKeywords.contains(where: { line.contains($0) }) {
                if let val = valueAmountCents(currentLine: line, nextLine: nextLine), originalCents == 0 {
                    originalCents = val
                }
            }
            if discountKeywords.contains(where: { line.contains($0) }) {
                if let val = valueAmountCents(currentLine: line, nextLine: nextLine), discountCents == 0 {
                    discountCents = val
                }
            }
            if actualPayKeywords.contains(where: { line.contains($0) }) {
                // 优先取更高语义的“实付/实际支付”覆盖泛化的“应付金额”
                let isStrongActual = line.contains("实付") || line.contains("实际支付") || line.contains("付款金额") || line.contains("退款金额") || line.contains("收款金额")
                if let val = lastAmountCents(in: line) ?? (isLabelOnlyLine(line) ? nextLine.flatMap { firstAmountCents(in: $0) } : nil) {
                    if isStrongActual || !hasExplicitActualAnchor {
                        actualCents = val
                        hasExplicitActualAnchor = true
                    }
                }
            }
        }

        // 若没有明确实付标签且具备 Vision 边界框信息，优先结合字号高度、页面位置和关键词邻近度锁定真实支付主金额
        if actualCents == 0,
           let layoutHero = resolveHeroAmountByLayout(
               ocrLines: ocrLines,
               imageWidth: imageWidth,
               imageHeight: imageHeight,
               originalCents: originalCents,
               discountCents: discountCents
           ) {
            var resolvedDiscount = discountCents
            if originalCents > layoutHero.amountCents && resolvedDiscount == 0 {
                resolvedDiscount = originalCents - layoutHero.amountCents
            }
            return AmountExtractionOutcome(
                actual: layoutHero.amountCents,
                original: originalCents,
                discount: resolvedDiscount,
                isAmbiguous: layoutHero.isAmbiguous
            )
        }

        // 若没有直接实付锚点，扫描候选金额（保留顺序并排除余额/优惠/原价行）
        if actualCents == 0 {
            var standaloneHeroCandidates: [Int64] = []
            var generalCandidates: [Int64] = []

            for (idx, line) in lines.enumerated() {
                if ignoreAmountKeywords.contains(where: { line.contains($0) }) { continue }
                let amounts = allAmountCents(in: line)
                guard !amounts.isEmpty else { continue }

                // 微信/支付宝支付成功页主金额特征：整行仅包含金额（例如 "¥19.90" 或 "-28.00"）
                if isStandaloneAmountLine(line), let single = amounts.first {
                    let prev = idx > 0 ? lines[idx - 1] : ""
                    if !ignoreAmountKeywords.contains(where: { prev.contains($0) }) {
                        standaloneHeroCandidates.append(single)
                    }
                }
                generalCandidates.append(contentsOf: amounts)
            }

            // 交叉验算：若同时存在原价和优惠且某候选金额等于 原价 - 优惠，则精准锁定实付金额
            if originalCents > 0 && discountCents > 0 && originalCents > discountCents {
                let expectedActual = originalCents - discountCents
                if generalCandidates.contains(expectedActual) || standaloneHeroCandidates.contains(expectedActual) {
                    return AmountExtractionOutcome(
                        actual: expectedActual,
                        original: originalCents,
                        discount: discountCents,
                        isAmbiguous: false
                    )
                }
            }

            let uniqueHero = Array(NSOrderedSet(array: standaloneHeroCandidates)) as? [Int64] ?? []
            if uniqueHero.count == 1, let onlyHero = uniqueHero.first {
                // 若还有其他不同金额且不是原价/优惠推导出的，仍需提示用户核对
                let uniqueGeneral = Set(generalCandidates).subtracting([originalCents, discountCents, onlyHero])
                return AmountExtractionOutcome(
                    actual: onlyHero,
                    original: originalCents,
                    discount: discountCents,
                    isAmbiguous: !uniqueGeneral.isEmpty
                )
            }

            let uniqueGeneral = Array(NSOrderedSet(array: generalCandidates)) as? [Int64] ?? []
            if uniqueGeneral.count == 1, let only = uniqueGeneral.first {
                return AmountExtractionOutcome(
                    actual: only,
                    original: originalCents,
                    discount: discountCents,
                    isAmbiguous: false
                )
            }

            if uniqueGeneral.count >= 2 {
                // 严禁盲目认为最大金额或第一个金额就是确定实付：放入首候选但强制标记 isAmbiguous = true 提示用户核对
                return AmountExtractionOutcome(
                    actual: uniqueHero.first ?? uniqueGeneral.first ?? 0,
                    original: originalCents,
                    discount: discountCents,
                    isAmbiguous: true
                )
            }

            // 兜底：若页面仅给了原价与优惠但未单独打印实付行
            if originalCents > 0 && discountCents > 0 && originalCents > discountCents {
                return AmountExtractionOutcome(
                    actual: originalCents - discountCents,
                    original: originalCents,
                    discount: discountCents,
                    isAmbiguous: true
                )
            }
        }

        // 若有明确实付金额且也识别到原价，自动补齐隐含优惠
        if actualCents > 0 && originalCents > actualCents && discountCents == 0 {
            discountCents = originalCents - actualCents
        }

        return AmountExtractionOutcome(
            actual: actualCents,
            original: originalCents,
            discount: discountCents,
            isAmbiguous: false
        )
    }

    // MARK: - Vision 边界框布局分析（同行键值合并 + 主金额视觉显著度评分）

    private static func mergeHorizontalRowPairs(
        _ ocrLines: [OcrTextLine],
        imageWidth: Int,
        imageHeight: Int
    ) -> [OcrTextLine] {
        guard imageWidth > 0, imageHeight > 0,
              ocrLines.contains(where: { $0.boundingBox != nil }) else {
            return ocrLines
        }

        let sorted = ocrLines.sorted { lhs, rhs in
            let ly = lhs.boundingBox?.centerY ?? 0
            let ry = rhs.boundingBox?.centerY ?? 0
            if abs(ly - ry) <= 14 {
                return (lhs.boundingBox?.left ?? 0) < (rhs.boundingBox?.left ?? 0)
            }
            return ly < ry
        }

        var merged: [OcrTextLine] = []
        var idx = 0
        while idx < sorted.count {
            let current = sorted[idx]
            guard let boxA = current.boundingBox,
                  idx + 1 < sorted.count,
                  let boxB = sorted[idx + 1].boundingBox else {
                merged.append(current)
                idx += 1
                continue
            }

            let maxH = max(boxA.height, boxB.height, 16)
            let sameRow = abs(boxA.centerY - boxB.centerY) <= Int(Double(maxH) * 0.65)
            let leftIsShortLabel = current.text.count <= 10 && boxA.right <= boxB.left + 20
            let similarHeight = Double(max(boxA.height, boxB.height)) / Double(max(1, min(boxA.height, boxB.height))) <= 1.65

            if sameRow && leftIsShortLabel && similarHeight {
                let combinedBox = OcrBoundingBox(
                    left: min(boxA.left, boxB.left),
                    top: min(boxA.top, boxB.top),
                    right: max(boxA.right, boxB.right),
                    bottom: max(boxA.bottom, boxB.bottom)
                )
                merged.append(
                    OcrTextLine(
                        text: "\(current.text) \(sorted[idx + 1].text)",
                        boundingBox: combinedBox,
                        confidence: min(current.confidence ?? 1.0, sorted[idx + 1].confidence ?? 1.0)
                    )
                )
                idx += 2
            } else {
                merged.append(current)
                idx += 1
            }
        }
        return merged
    }

    private struct LayoutHeroAmountCandidate {
        let amountCents: Int64
        let score: Double
        let heightRatio: Double
        let isAmbiguous: Bool
    }

    private static func resolveHeroAmountByLayout(
        ocrLines: [OcrTextLine],
        imageWidth: Int,
        imageHeight: Int,
        originalCents: Int64,
        discountCents: Int64
    ) -> LayoutHeroAmountCandidate? {
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        let boxedLines = ocrLines.compactMap { line -> (line: OcrTextLine, box: OcrBoundingBox)? in
            guard let box = line.boundingBox, box.height > 0 else { return nil }
            return (line, box)
        }
        guard boxedLines.count >= 2 else { return nil }

        let heights = boxedLines.map { Double($0.box.height) }.sorted()
        let medianHeight = max(12.0, heights[heights.count / 2])

        let successAnchorYs = boxedLines.compactMap { entry -> Int? in
            let t = entry.line.text
            if t.contains("支付成功") || t.contains("付款成功") || t.contains("交易成功")
                || t.contains("收款成功") || t.contains("退款成功") || t.contains("消费成功")
                || t.contains("扣款成功") || t.contains("已收钱") || t.contains("微信支付") || t.contains("支付宝") {
                return entry.box.centerY
            }
            return nil
        }

        var scored: [(cents: Int64, score: Double, heightRatio: Double)] = []
        let expectedActual = (originalCents > 0 && discountCents > 0 && originalCents > discountCents)
            ? (originalCents - discountCents)
            : nil

        for (idx, entry) in boxedLines.enumerated() {
            let text = entry.line.text
            let box = entry.box
            if ignoreAmountKeywords.contains(where: { text.contains($0) }) { continue }

            let amounts = allAmountCents(in: text)
            guard !amounts.isEmpty else { continue }

            // 排除同行左侧带“余额 / 优惠 / 原价 / 积分 / 红包 / 尾号”等标签的数值框
            let sameRowIgnore = boxedLines.contains { other in
                guard other.box.centerY != box.centerY || other.box.left != box.left else { return false }
                let yDelta = abs(other.box.centerY - box.centerY)
                let sameRow = yDelta <= Int(Double(max(box.height, other.box.height)) * 0.7)
                return sameRow && ignoreAmountKeywords.contains(where: { other.line.text.contains($0) })
            }
            if sameRowIgnore { continue }

            let prevText = idx > 0 ? boxedLines[idx - 1].line.text : ""
            if isStandaloneAmountLine(text) && ignoreAmountKeywords.contains(where: { prevText.contains($0) }) {
                continue
            }

            let heightRatio = Double(box.height) / medianHeight
            let relY = Double(box.centerY) / Double(imageHeight)
            let centerOffsetRatio = abs(Double(box.centerX) - Double(imageWidth) / 2.0) / Double(imageWidth)

            var score = 0.0
            if isStandaloneAmountLine(text) { score += 28 }
            if text.contains("¥") || text.contains("￥") { score += 16 }
            if heightRatio >= 2.2 {
                score += 48
            } else if heightRatio >= 1.55 {
                score += 34
            } else if heightRatio >= 1.25 {
                score += 14
            }
            if relY >= 0.08 && relY <= 0.56 { score += 14 }
            if centerOffsetRatio <= 0.28 { score += 12 }

            // 若紧邻支付成功锚点下方（或附近），大幅加分
            if let nearestAnchorY = successAnchorYs.min(by: { abs($0 - box.centerY) < abs($1 - box.centerY) }) {
                let deltaY = box.centerY - nearestAnchorY
                if deltaY >= -Int(medianHeight * 2) && deltaY <= Int(Double(imageHeight) * 0.28) {
                    score += 18
                }
            }

            // 避免把单条金额候选之外的纯原价或优惠额当成主金额
            for cents in amounts {
                var itemScore = score
                if let expectedActual, cents == expectedActual {
                    itemScore += 45
                }
                if originalCents > 0 && cents == originalCents && expectedActual != nil {
                    itemScore -= 30
                }
                if discountCents > 0 && cents == discountCents && expectedActual != nil {
                    itemScore -= 35
                }
                scored.append((cents: cents, score: itemScore, heightRatio: heightRatio))
            }
        }

        guard let best = scored.max(by: { $0.score < $1.score }) else { return nil }
        // 仅当视觉显著度明显（大字号或居中孤立大主金额且分值足够高）才采用布局判定
        guard best.score >= 52 && (best.heightRatio >= 1.45 || expectedActual == best.cents) else {
            return nil
        }

        let competing = scored.filter { $0.cents != best.cents && $0.score >= best.score - 18 }
        return LayoutHeroAmountCandidate(
            amountCents: best.cents,
            score: best.score,
            heightRatio: best.heightRatio,
            isAmbiguous: !competing.isEmpty
        )
    }

    private static func valueAmountCents(currentLine: String, nextLine: String?) -> Int64? {
        if let val = firstAmountCents(in: currentLine) {
            return val
        }
        if isLabelOnlyLine(currentLine), let nextLine {
            return firstAmountCents(in: nextLine)
        }
        return nil
    }

    private static func isLabelOnlyLine(_ line: String) -> Bool {
        allAmountCents(in: line).isEmpty && line.count <= 14
    }

    private static func isStandaloneAmountLine(_ line: String) -> Bool {
        let stripped = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.range(of: #"^[+-]?\s*[¥￥]?\s*\d{1,6}(?:,\d{3})*\.\d{1,2}\s*元?$"#, options: .regularExpression) != nil
    }

    private static func firstAmountCents(in text: String) -> Int64? {
        allAmountCents(in: text).first
    }

    private static func lastAmountCents(in text: String) -> Int64? {
        allAmountCents(in: text).last
    }

    private static func allAmountCents(in text: String) -> [Int64] {
        guard let regex = try? NSRegularExpression(pattern: #"(?:[¥￥]\s*|-\s*[¥￥]?\s*|\+\s*[¥￥]?\s*)?(\d{1,6}(?:,\d{3})*\.\d{1,2})"#) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { m in
            // 避免把日期或版本号里的数字片段当金额
            let fullRange = m.range
            if fullRange.location > 0 {
                let prevChar = ns.substring(with: NSRange(location: fullRange.location - 1, length: 1))
                if prevChar == "." || prevChar == "/" { return nil }
            }
            let str = ns.substring(with: m.range(at: 1))
            return Formatters.parseYuanToCents(str)
        }
    }

    // MARK: - 商户名称与商品说明分离提取

    private static func extractMerchant(lines: [String]) -> String {
        let explicitPrefixes = ["收款商户", "商户名称", "收款方", "商户全称", "付款方", "转账给", "商家", "门店", "对方账户"]
        for (idx, line) in lines.enumerated() {
            if line.contains("付款方式") || line.contains("收款方备注") { continue }
            for prefix in explicitPrefixes {
                if let range = line.range(of: prefix) {
                    let tail = String(line[range.upperBound...])
                        .trimmingCharacters(in: CharacterSet(charactersIn: ":： \t"))
                    if tail.count >= 2 && !isNoiseMerchant(tail) {
                        return String(cleanMerchantCandidate(tail).prefix(32))
                    }
                    // 支持支付宝/微信跨行键值对：例如上一行 "收款方"，下一行 "麦当劳餐厅"
                    if tail.isEmpty, idx + 1 < lines.count {
                        let nextCandidate = cleanMerchantCandidate(lines[idx + 1])
                        if nextCandidate.count >= 2 && nextCandidate.count <= 32 && !isNoiseMerchant(nextCandidate) {
                            return nextCandidate
                        }
                    }
                }
            }
        }

        // 微信/支付宝支付成功页顶部紧邻主金额的商户名
        for (idx, line) in lines.prefix(7).enumerated() {
            let cleaned = cleanMerchantCandidate(line)
            guard cleaned.count >= 2 && cleaned.count <= 32 else { continue }
            if isNoiseMerchant(cleaned) { continue }
            if !allAmountCents(in: cleaned).isEmpty && isStandaloneAmountLine(cleaned) { continue }
            if idx == 0 && (cleaned == "微信支付" || cleaned == "支付宝") { continue }
            return cleaned
        }
        return ""
    }

    private static func extractItemDescription(lines: [String], merchant: String) -> String {
        let descPrefixes = ["商品说明", "商品详情", "商品名称", "商品", "交易说明", "转账说明", "交易内容"]
        for (idx, line) in lines.enumerated() {
            for prefix in descPrefixes {
                // 排除 "商品金额"、"商品原价"、"商品总额"
                if prefix == "商品" && (line.contains("商品金额") || line.contains("商品原价") || line.contains("商品总额")) {
                    continue
                }
                if let range = line.range(of: prefix) {
                    let tail = String(line[range.upperBound...])
                        .trimmingCharacters(in: CharacterSet(charactersIn: ":： \t"))
                    if tail.count >= 2 {
                        let cleaned = String(tail.prefix(48))
                        if cleaned != merchant { return cleaned }
                    } else if tail.isEmpty, idx + 1 < lines.count {
                        let next = lines[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                        if next.count >= 2 && next.count <= 48 && next != merchant && !isStandaloneAmountLine(next) {
                            return next
                        }
                    }
                }
            }
        }
        return ""
    }

    private static func isNoiseMerchant(_ raw: String) -> Bool {
        let skipTokens = [
            "微信支付", "支付宝", "微信转账", "支付宝转账", "支付成功", "付款成功", "退款成功",
            "收款成功", "已收钱", "账单详情", "交易成功", "当前状态", "支付时间", "创建时间",
            "退款时间", "转账时间", "支付方式", "付款方式", "实付", "合计", "总计", "账单凭证",
            "商品", "交易内容", "资金来源", "备注", "原价", "优惠金额", "实际支付", "零钱", "余额宝", "原路退回"
        ]
        if skipTokens.contains(where: { raw == $0 || raw.hasPrefix($0) }) { return true }
        if raw.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0 == "+" || $0 == "¥" || $0 == "￥" || $0 == " " }) {
            return true
        }
        if extractDate(rawText: raw) != nil && raw.count <= 22 { return true }
        return false
    }

    private static func cleanMerchantCandidate(_ raw: String) -> String {
        raw.replacingOccurrences(of: "· 电子行程单", with: "")
            .replacingOccurrences(of: "· 支付成功", with: "")
            .replacingOccurrences(of: "账单详情", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 付款方式归一化

    static func normalizePaymentMethod(
        rawText: String,
        platform: PaymentPlatform = .unknown,
        available: [String] = PaymentMethodDefaults.all
    ) -> String {
        if let channel = available.first(where: { !$0.isEmpty && rawText == $0 }) { return channel }
        if rawText.localizedCaseInsensitiveContains("Apple Pay") { return "Apple Pay" }
        let detected = platform == .unknown ? detectPaymentPlatform(rawText: rawText) : platform
        // 卡种只能说明扣款来源，不能据此认定为银行卡直付。
        if detected == .bank && !rawText.contains("银行卡直付") && rawText != "银行卡" { return "" }
        if detected != .unknown { return detected.displayName }
        return rawText.contains("现金支付") || rawText == "现金" ? "现金" : ""
    }

    static func extractFundingSource(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        let labels = ["支付方式", "付款方式", "资金来源", "原路退回至", "原路退回"]
        for (index, line) in lines.enumerated() {
            guard let label = labels.first(where: { line.contains($0) }),
                  let range = line.range(of: label) else { continue }
            var value = String(line[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ：:\t"))
            if value.isEmpty && index + 1 < lines.count {
                value = lines[index + 1]
                let knownSource = PaymentMethodDefaults.sources.contains(value) || value == "微信零钱"
                if !knownSource && !value.contains("银行") && !value.contains("卡") { continue }
            }
            let source = cleanSource(value)
            if !source.isEmpty && !PaymentMethodDefaults.all.contains(source) { return source }
        }
        for line in lines {
            let value = cleanSource(line)
            if PaymentMethodDefaults.sources.contains(value) || value == "微信零钱" { return value }
            if value.count <= 24 && ["储蓄卡", "借记卡", "信用卡"].contains(where: { value.hasSuffix($0) }) {
                return value
            }
        }
        return ""
    }

    static func cleanSource(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"[（(]\s*(尾号)?\d+\s*[)）]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 时间与交易单号提取

    static func extractDate(rawText: String, now: Date = Date()) -> Date? {
        let patterns: [(String, String)] = [
            (#"(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})日?\s+(\d{1,2}):(\d{2})(?::(\d{2}))?"#, "full"),
            (#"(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})日?"#, "dateOnly"),
            (#"(\d{1,2})[-月](\d{1,2})日?\s+(\d{1,2}):(\d{2})"#, "monthDayTime")
        ]
        let cal = Calendar.current
        let nowYear = cal.component(.year, from: now)

        for (pattern, kind) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = rawText as NSString
            guard let match = regex.firstMatch(in: rawText, range: NSRange(location: 0, length: ns.length)) else { continue }
            var comps = DateComponents()
            if kind == "full" {
                comps.year = Int(ns.substring(with: match.range(at: 1)))
                comps.month = Int(ns.substring(with: match.range(at: 2)))
                comps.day = Int(ns.substring(with: match.range(at: 3)))
                comps.hour = Int(ns.substring(with: match.range(at: 4)))
                comps.minute = Int(ns.substring(with: match.range(at: 5)))
                if match.range(at: 6).location != NSNotFound {
                    comps.second = Int(ns.substring(with: match.range(at: 6)))
                }
            } else if kind == "dateOnly" {
                comps.year = Int(ns.substring(with: match.range(at: 1)))
                comps.month = Int(ns.substring(with: match.range(at: 2)))
                comps.day = Int(ns.substring(with: match.range(at: 3)))
                comps.hour = 12
                comps.minute = 0
            } else {
                comps.year = nowYear
                comps.month = Int(ns.substring(with: match.range(at: 1)))
                comps.day = Int(ns.substring(with: match.range(at: 2)))
                comps.hour = Int(ns.substring(with: match.range(at: 3)))
                comps.minute = Int(ns.substring(with: match.range(at: 4)))
            }
            if let date = cal.date(from: comps) {
                return date
            }
        }
        return nil
    }

    private static func extractTransactionId(rawText: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:交易单号|商户单号|商家订单号|订单编号|订单号|流水号|转账单号)\s*[:：]?\s*([A-Za-z0-9]{8,40})"#) else {
            return nil
        }
        let ns = rawText as NSString
        guard let match = regex.firstMatch(in: rawText, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}
