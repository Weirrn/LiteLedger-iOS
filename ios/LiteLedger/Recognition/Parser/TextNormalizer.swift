import CryptoKit
import Foundation

/// OCR 文本规范化与噪点清洗（供快捷指令文本、剪贴板、Vision OCR 统一复用）
enum TextNormalizer {
    static let maxAllowedTextLength = 4000

    struct NormalizedResult: Sendable {
        let document: OcrDocument
        let cleanedText: String
        let fingerprint: String
        let wasTruncated: Bool
    }

    private static let noiseExactTokens: Set<String> = [
        "5g", "4g", "3g", "lte", "wi-fi", "wifi", "完成", "返回", "关闭", "分享", "客服",
        "查看账单", "账单详情", "更多服务", "常见问题", "对此订单有疑惑", "对订单有疑惑",
        "联系商户", "开发票", "申请开票", "摇一摇领优惠", "立即领取", "立即开通", "去看看",
        "全部账单", "下载账单", "定位", "中国移动", "中国联通", "中国电信"
    ]

    /// 规范化原始文本并生成去重指纹
    static func normalize(rawText: String, maxLength: Int = maxAllowedTextLength) -> NormalizedResult {
        var working = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // 移除不可见控制字符与零宽字符（保留换行与制表符）
        working = working.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" { return true }
            if scalar.value == 0x200B || scalar.value == 0x200C || scalar.value == 0x200D || scalar.value == 0xFEFF {
                return false
            }
            return !CharacterSet.controlCharacters.contains(scalar)
        }.map(String.init).joined()

        let wasTruncated = working.count > maxLength
        if wasTruncated {
            working = String(working.prefix(maxLength))
        }

        // 全角数字、标点与货币符号规整
        working = normalizeFullWidthCharacters(working)

        let rawLines = working.components(separatedBy: "\n")
        var cleanedLines: [String] = []
        cleanedLines.reserveCapacity(rawLines.count)

        for line in rawLines {
            let collapsed = line
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !collapsed.isEmpty else { continue }
            if isStatusBarOrUiNoise(collapsed) { continue }
            cleanedLines.append(collapsed)
        }

        let cleanedText = cleanedLines.joined(separator: "\n")
        let ocrLines = cleanedLines.map { OcrTextLine(text: $0, boundingBox: nil, confidence: nil) }
        let doc = OcrDocument(fullText: cleanedText, lines: ocrLines)
        let fingerprint = computeTextFingerprint(cleanedText)

        return NormalizedResult(
            document: doc,
            cleanedText: cleanedText,
            fingerprint: fingerprint,
            wasTruncated: wasTruncated
        )
    }

    /// 对已有坐标的 OcrDocument 做轻度清洗（保留 Vision boundingBox 信息）
    static func normalize(document: OcrDocument) -> NormalizedResult {
        if document.lines.allSatisfy({ $0.boundingBox == nil }) {
            return normalize(rawText: document.fullText)
        }
        var cleanedLines: [OcrTextLine] = []
        cleanedLines.reserveCapacity(document.lines.count)

        for item in document.lines {
            let normalized = normalizeFullWidthCharacters(item.text)
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty, !isStatusBarOrUiNoise(normalized) else { continue }
            cleanedLines.append(OcrTextLine(text: normalized, boundingBox: item.boundingBox, confidence: item.confidence))
        }

        let cleanedText = cleanedLines.map(\.text).joined(separator: "\n")
        let doc = OcrDocument(
            fullText: cleanedText,
            lines: cleanedLines,
            imageWidth: document.imageWidth,
            imageHeight: document.imageHeight,
            segmentCount: document.segmentCount
        )
        return NormalizedResult(
            document: doc,
            cleanedText: cleanedText,
            fingerprint: computeTextFingerprint(cleanedText),
            wasTruncated: false
        )
    }

    static func computeTextFingerprint(_ text: String) -> String {
        let canonical = text
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        guard !canonical.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func computeTransactionIdHash(platform: PaymentPlatform, transactionId: String) -> String? {
        let cleaned = transactionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 6 else { return nil }
        let payload = "\(platform.dedupNamespace):\(cleaned)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(platform.dedupNamespace):\(hex)"
    }

    private static func normalizeFullWidthCharacters(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19: // ０-９
                if let ascii = UnicodeScalar(scalar.value - 0xFF10 + 0x30) {
                    result.unicodeScalars.append(ascii)
                }
            case 0xFF0E: // ．
                result.append(".")
            case 0xFF0C: // ，
                result.append(",")
            case 0xFF0D: // －
                result.append("-")
            case 0xFF0B: // ＋
                result.append("+")
            case 0xFFE5: // ￥
                result.append("¥")
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func isStatusBarOrUiNoise(_ line: String) -> Bool {
        let lower = line.lowercased()
        if noiseExactTokens.contains(lower) { return true }
        // 单独的状态栏时间（如 "09:41"、"14:25"）且不带日期或标签
        if line.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil {
            return true
        }
        // 单独电量百分比（如 "87%"、"100%"）
        if line.range(of: #"^\d{1,3}%$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }
}
