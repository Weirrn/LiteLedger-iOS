import Foundation

struct MaskedOcrPayload: Sendable {
    let sanitizedText: String
    let maskedFields: [String]
    let mayAffectRecognition: Bool
}

/// 在调用云端 AI 文本解析前，自动对证件号、银行卡号、手机号、交易单号、邮箱及个人姓名脱敏
enum PrivacyMasker {
    static func maskForCloudTextAnalysis(_ rawOcrText: String) -> MaskedOcrPayload {
        var text = rawOcrText
        var masked: [String] = []

        func record(_ label: String) {
            if !masked.contains(label) { masked.append(label) }
        }

        // 1. 身份证号
        if let updated = replaceRegex(
            in: text,
            pattern: #"\b[1-9]\d{5}(19|20)\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])\d{3}[\dXx]\b"#,
            template: "[已脱敏证件号]"
        ), updated != text {
            text = updated
            record("证件号")
        }

        // 2. 交易单号 / 订单号
        if let updated = replaceRegex(
            in: text,
            pattern: #"(交易单号|商户单号|订单编号|订单号|流水号|凭证号)\s*[:：]?\s*([A-Za-z0-9]{10,})"#,
            template: "$1：[已脱敏单号]"
        ), updated != text {
            text = updated
            record("交易单号")
        }

        // 3. 银行卡号 (15-19 位)
        if let regex = try? NSRegularExpression(pattern: #"(?<!\d)(?:\d{4}[\s-]?){3,4}\d{3,4}(?!\d)"#) {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            var mutable = text
            for match in matches.reversed() {
                let raw = ns.substring(with: match.range)
                let digits = raw.filter(\.isNumber)
                if digits.count >= 15 && digits.count <= 19 {
                    let replacement = "****\(digits.suffix(4))"
                    if let range = Range(match.range, in: mutable) {
                        mutable.replaceSubrange(range, with: replacement)
                        record("银行卡号")
                    }
                }
            }
            text = mutable
        }

        // 4. 卡号/账号尾号
        if let updated = replaceRegex(
            in: text,
            pattern: #"(卡号|账号)\s*[:：]?\s*\d{2,}(\d{4})"#,
            template: "$1：****$2"
        ), updated != text {
            text = updated
            record("账号")
        }

        // 5. 手机号
        if let regex = try? NSRegularExpression(pattern: #"(?<!\d)1[3-9]\d[\s-]?\d{4}[\s-]?\d{4}(?!\d)"#) {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            var mutable = text
            for match in matches.reversed() {
                let raw = ns.substring(with: match.range)
                let digits = raw.filter(\.isNumber)
                if digits.count == 11, let range = Range(match.range, in: mutable) {
                    let replacement = "\(digits.prefix(3))****\(digits.suffix(4))"
                    mutable.replaceSubrange(range, with: replacement)
                    record("手机号")
                }
            }
            text = mutable
        }

        // 6. 邮箱
        if let updated = replaceRegex(
            in: text,
            pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
            template: "[已脱敏邮箱]"
        ), updated != text {
            text = updated
            record("邮箱")
        }

        // 7. 个人姓名字段
        if let updated = replaceRegex(
            in: text,
            pattern: #"(户名|开户人|持卡人|收款人姓名|付款人姓名|收货人|联系人|账户名|姓名)\s*[:：]\s*([^\s，,。;；]{2,12})"#,
            template: "$1：[已脱敏姓名]"
        ), updated != text {
            text = updated
            record("个人姓名")
        }

        let stripped = max(0, rawOcrText.count - text.count)
        let mayAffect = masked.contains("个人姓名") || (!rawOcrText.isEmpty && Double(stripped) / Double(rawOcrText.count) > 0.35)

        return MaskedOcrPayload(
            sanitizedText: text,
            maskedFields: masked,
            mayAffectRecognition: mayAffect
        )
    }

    private static func replaceRegex(in text: String, pattern: String, template: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
