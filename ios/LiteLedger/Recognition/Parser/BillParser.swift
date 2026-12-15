import Foundation

/// 本地中文账单规则解析引擎（支持纸质小票、微信/支付宝支付详情、银行账单与多笔账单长截图）
enum BillParser {
    private static let failureKeywords = [
        "支付失败", "交易失败", "扣款失败", "交易关闭", "订单已取消", "未支付", "待付款", "付款失败"
    ]

    private static let actualPayKeywords = [
        "实付", "实付款", "实付金额", "实付合计", "实际支付", "应付金额", "支付金额", "交易金额", "合计", "总计", "消费金额"
    ]

    private static let ignoreAmountKeywords = [
        "余额", "可用额度", "积分", "会员卡号", "卡号", "单号", "订单号", "手机号", "电话", "原价", "立减", "优惠", "满减", "折扣"
    ]

    private static let refundKeywords = ["退款成功", "已退款", "退款金额", "商家退款", "退货退款", "原路退回"]
    private static let incomeKeywords = ["工资", "代发工资", "收款成功", "已存入零钱", "转账收款", "奖金", "收益到账", "分红到账"]

    static func parse(
        document: OcrDocument,
        imageHash: String = "",
        customCategories: [CustomCategoryDef] = [],
        paymentMethods: [String] = PaymentMethodDefaults.all,
        now: Date = Date()
    ) -> BillRecognitionResult {
        let rawText = document.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else {
            return BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: ["未在图片中识别到清晰文字，请重新拍摄或选择清晰的账单截图。"],
                source: .localOcr,
                imageHash: imageHash,
                rawOcrText: "",
                reliabilityScore: 0,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: false,
                maskedFields: [],
                fromCache: false
            )
        }

        // 1. 支付失败拦截
        if failureKeywords.contains(where: { rawText.contains($0) }) {
            return BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: ["检测到该账单显示「支付失败 / 交易关闭」，已自动拦截，避免误记账。"],
                source: .localOcr,
                imageHash: imageHash,
                rawOcrText: rawText,
                reliabilityScore: 0.95,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: true,
                maskedFields: [],
                fromCache: false
            )
        }

        let lines = document.lines.map(\.text)

        // 2. 检测是否为多笔账单列表（微信/支付宝/银行明细长截图）
        let multiDrafts = tryParseMultiBillList(
            lines: lines,
            customCategories: customCategories,
            paymentMethods: paymentMethods,
            now: now
        )
        if multiDrafts.count >= 2 {
            let validated = multiDrafts.map { RecognitionValidator.validateAndNormalize(draft: $0, customCategories: customCategories) }
            let score = RecognitionValidator.computeReliabilityScore(drafts: validated, isBill: true)
            return BillRecognitionResult(
                isBill: true,
                transactions: validated,
                warnings: ["检测到多笔账单列表，已提取 \(validated.count) 笔交易，请核对后保存。"],
                source: .localOcr,
                imageHash: imageHash,
                rawOcrText: rawText,
                reliabilityScore: score,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: false,
                maskedFields: [],
                fromCache: false
            )
        }

        // 3. 单笔小票 / 支付详情解析
        let txType = detectTransactionType(rawText: rawText)
        let (amountCents, originalCents, discountCents) = extractAmounts(lines: lines, rawText: rawText)
        let merchant = extractMerchant(lines: lines)
        let paymentMethod = normalizePaymentMethod(rawText: rawText, available: paymentMethods)
        let txDate = extractDate(rawText: rawText, now: now)
        let txId = extractTransactionId(rawText: rawText)

        guard amountCents > 0 else {
            return BillRecognitionResult(
                isBill: false,
                transactions: [],
                warnings: ["未能从图片中定位有效实付金额，可尝试启用云端 AI 识别或手动输入。"],
                source: .localOcr,
                imageHash: imageHash,
                rawOcrText: rawText,
                reliabilityScore: 0.15,
                fallbackReason: nil,
                tokenUsage: nil,
                paymentFailedDetected: false,
                maskedFields: [],
                fromCache: false
            )
        }

        let catMatch = CategoryClassifier.classify(
            type: txType,
            merchant: merchant,
            contextText: rawText,
            customCategories: customCategories
        )

        var uncertain: [String] = []
        if merchant.isEmpty { uncertain.append("merchant") }
        if txDate == nil { uncertain.append("transactionTime") }
        if !catMatch.matchedByRule { uncertain.append("category") }

        let draft = RecognitionValidator.validateAndNormalize(
            draft: RecognizedTransactionDraft(
                amountCents: amountCents,
                type: txType,
                merchant: merchant,
                categoryId: catMatch.categoryId,
                categoryName: catMatch.categoryName,
                paymentMethod: paymentMethod,
                transactionDate: txDate ?? now,
                originalAmountCents: originalCents,
                discountCents: discountCents,
                remark: merchant,
                transactionId: txId,
                confidence: catMatch.matchedByRule ? 0.86 : 0.70,
                needsReview: !uncertain.isEmpty,
                uncertainFields: uncertain
            ),
            customCategories: customCategories
        )

        let score = RecognitionValidator.computeReliabilityScore(drafts: [draft], isBill: true)
        return BillRecognitionResult(
            isBill: true,
            transactions: [draft],
            warnings: [],
            source: .localOcr,
            imageHash: imageHash,
            rawOcrText: rawText,
            reliabilityScore: score,
            fallbackReason: nil,
            tokenUsage: nil,
            paymentFailedDetected: false,
            maskedFields: [],
            fromCache: false
        )
    }

    // MARK: - 多笔列表解析

    private static func tryParseMultiBillList(
        lines: [String],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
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
            let cat = CategoryClassifier.classify(type: txType, merchant: merchant, contextText: "\(prevLine) \(line)", customCategories: customCategories)
            let pay = normalizePaymentMethod(rawText: "\(line) \(nextLine)", available: paymentMethods)

            drafts.append(
                RecognizedTransactionDraft(
                    amountCents: cents,
                    type: txType,
                    merchant: merchant,
                    categoryId: cat.categoryId,
                    categoryName: cat.categoryName,
                    paymentMethod: pay,
                    transactionDate: date,
                    remark: merchant,
                    confidence: 0.78,
                    needsReview: merchant.isEmpty
                )
            )
        }
        return drafts
    }

    // MARK: - 单笔解析辅助

    private static func detectTransactionType(rawText: String) -> TransactionType {
        if refundKeywords.contains(where: { rawText.contains($0) }) { return .refund }
        if incomeKeywords.contains(where: { rawText.contains($0) }) { return .income }
        return .expense
    }

    private static func extractAmounts(lines: [String], rawText: String) -> (actual: Int64, original: Int64, discount: Int64) {
        var actualCents: Int64 = 0
        var originalCents: Int64 = 0
        var discountCents: Int64 = 0

        for line in lines {
            if line.contains("原价") || line.contains("商品总额") {
                if let val = firstAmountCents(in: line), originalCents == 0 {
                    originalCents = val
                }
            }
            if line.contains("优惠") || line.contains("立减") || line.contains("满减") {
                if let val = firstAmountCents(in: line), discountCents == 0 {
                    discountCents = val
                }
            }
            if actualPayKeywords.contains(where: { line.contains($0) }) {
                if let val = lastAmountCents(in: line) {
                    actualCents = val
                }
            }
        }

        if actualCents == 0 {
            var candidates: [Int64] = []
            for line in lines {
                if ignoreAmountKeywords.contains(where: { line.contains($0) }) { continue }
                if let val = firstAmountCents(in: line) {
                    candidates.append(val)
                }
            }
            actualCents = candidates.max() ?? 0
        }

        return (actualCents, originalCents, discountCents)
    }

    private static func firstAmountCents(in text: String) -> Int64? {
        allAmountCents(in: text).first
    }

    private static func lastAmountCents(in text: String) -> Int64? {
        allAmountCents(in: text).last
    }

    private static func allAmountCents(in text: String) -> [Int64] {
        guard let regex = try? NSRegularExpression(pattern: #"(?:[¥￥]\s*|-\s*[¥￥]?\s*)?(\d{1,6}(?:,\d{3})*\.\d{1,2})"#) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { m in
            let str = ns.substring(with: m.range(at: 1))
            return Formatters.parseYuanToCents(str)
        }
    }

    private static func extractMerchant(lines: [String]) -> String {
        let explicitPrefixes = ["收款商户", "商户名称", "收款方", "商户全称", "商家", "门店"]
        for line in lines {
            for prefix in explicitPrefixes {
                if let range = line.range(of: prefix) {
                    let tail = String(line[range.upperBound...])
                        .trimmingCharacters(in: CharacterSet(charactersIn: ":： \t"))
                    if tail.count >= 2 { return String(tail.prefix(32)) }
                }
            }
        }

        let skipTokens = ["支付成功", "账单详情", "交易成功", "零钱", "余额宝", "当前状态", "支付时间", "支付方式", "实付", "合计", "总计"]
        for line in lines.prefix(6) {
            let cleaned = cleanMerchantCandidate(line)
            guard cleaned.count >= 2 && cleaned.count <= 32 else { continue }
            if skipTokens.contains(where: { cleaned.contains($0) }) { continue }
            if cleaned.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0 == "¥" || $0 == "￥" }) { continue }
            return cleaned
        }
        return ""
    }

    private static func cleanMerchantCandidate(_ raw: String) -> String {
        raw.replacingOccurrences(of: "· 电子行程单", with: "")
            .replacingOccurrences(of: "· 支付成功", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizePaymentMethod(rawText: String, available: [String] = PaymentMethodDefaults.all) -> String {
        let lower = rawText.lowercased()
        if lower.contains("微信") || lower.contains("零钱") {
            return available.first(where: { $0.contains("零钱") || $0.contains("微信") }) ?? "零钱"
        }
        if lower.contains("支付宝") || lower.contains("余额宝") {
            return available.first(where: { $0.contains("余额宝") || $0.contains("支付宝") }) ?? "余额宝"
        }
        if lower.contains("信用卡") || lower.contains("花呗") || lower.contains("白条") {
            return available.first(where: { $0.contains("信用卡") }) ?? "信用卡"
        }
        if lower.contains("储蓄卡") || lower.contains("借记卡") || lower.contains("银联") || lower.contains("云闪付") || lower.contains("银行") {
            return available.first(where: { $0.contains("储蓄卡") }) ?? "储蓄卡"
        }
        if lower.contains("现金") {
            return available.first(where: { $0.contains("现金") }) ?? "现金"
        }
        return ""
    }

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
        guard let regex = try? NSRegularExpression(pattern: #"(?:交易单号|商户单号|订单编号|订单号|流水号)\s*[:：]?\s*([A-Za-z0-9]{8,40})"#) else {
            return nil
        }
        let ns = rawText as NSString
        guard let match = regex.firstMatch(in: rawText, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}
