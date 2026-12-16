import Foundation

enum ExternalBillParseError: LocalizedError, Sendable {
    case unsupportedFormat(String)
    case emptyBill(String)
    case unreadableText(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let name):
            return "未能识别「\(name)」的账单格式。目前支持微信支付（.xlsx / .csv）与支付宝（记账本或交易明细 .csv）。"
        case .emptyBill(let name):
            return "「\(name)」中未解析到有效流水记录。"
        case .unreadableText(let name):
            return "无法读取「\(name)」的文本编码，请确认文件未损坏。"
        }
    }
}

struct ParsedBillFile: Sendable {
    let summary: BillImportFileSummary
    let records: [ParsedBillRecord]
}

/// 微信支付（.xlsx / .csv）与支付宝（记账本 / 交易明细 .csv）统一账单解析器
enum ExternalBillParser {
    static func parse(data: Data, fileName: String) throws -> ParsedBillFile {
        let lower = fileName.lowercased()
        let isZipMagic = data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04

        let rows: [[String]]
        if lower.hasSuffix(".xlsx") || isZipMagic {
            rows = try XlsxReader.readFirstSheetRows(from: data)
        } else {
            let text = try decodeText(data: data, fileName: fileName)
            rows = parseCsvRows(text)
        }

        guard let detection = detectHeader(in: rows) else {
            throw ExternalBillParseError.unsupportedFormat(fileName)
        }

        let records: [ParsedBillRecord]
        switch detection.platform {
        case .wechat:
            records = parseWechatRows(
                rows: rows,
                headerIndex: detection.headerIndex,
                headers: detection.headers,
                fileName: fileName
            )
        case .alipayCashbook:
            records = parseAlipayCashbookRows(
                rows: rows,
                headerIndex: detection.headerIndex,
                headers: detection.headers,
                fileName: fileName
            )
        case .alipayTrade:
            records = parseAlipayTradeRows(
                rows: rows,
                headerIndex: detection.headerIndex,
                headers: detection.headers,
                fileName: fileName
            )
        }

        guard !records.isEmpty else {
            throw ExternalBillParseError.emptyBill(fileName)
        }

        let dates = records.map(\.timestamp)
        let summary = BillImportFileSummary(
            fileName: fileName,
            platform: detection.platform,
            recordCount: records.count,
            startDate: dates.min(),
            endDate: dates.max()
        )
        return ParsedBillFile(summary: summary, records: records)
    }

    // MARK: - 文本编码自动探测（UTF-8 / GB18030）

    static func decodeText(data: Data, fileName: String) throws -> String {
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
            if let s = String(data: data.dropFirst(3), encoding: .utf8) {
                return s
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let gb18030Raw = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gb18030Raw)) {
            return gb
        }
        let gbkRaw = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosChineseSimplif.rawValue)
        )
        if let gbk = String(data: data, encoding: String.Encoding(rawValue: gbkRaw)) {
            return gbk
        }
        throw ExternalBillParseError.unreadableText(fileName)
    }

    // MARK: - RFC 4180 CSV 解析器

    static func parseCsvRows(_ text: String) -> [[String]] {
        // Swift 中 Character 会把 "\r\n" 合并为单个字形簇，必须先统一为 "\n"
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(normalized)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(c)
                }
            } else {
                if c == "\"" {
                    inQuotes = true
                } else if c == "," {
                    currentRow.append(currentField.trimmingCharacters(in: .whitespaces))
                    currentField = ""
                } else if c == "\n" {
                    currentRow.append(currentField.trimmingCharacters(in: .whitespaces))
                    currentField = ""
                    if currentRow.contains(where: { !$0.isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                } else {
                    currentField.append(c)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField.trimmingCharacters(in: .whitespaces))
            if currentRow.contains(where: { !$0.isEmpty }) {
                rows.append(currentRow)
            }
        }

        return rows
    }

    // MARK: - 表头嗅探

    private struct HeaderDetection {
        let platform: BillPlatform
        let headerIndex: Int
        let headers: [String]
    }

    private static func detectHeader(in rows: [[String]]) -> HeaderDetection? {
        let limit = min(rows.count, 40)
        for idx in 0..<limit {
            let normalized = rows[idx].map { cleanHeaderCell($0) }
            let set = Set(normalized)

            // 1. 微信支付账单
            if set.contains("交易时间") && set.contains("交易类型") && set.contains("交易对方") && (set.contains("收/支") || set.contains("金额(元)")) {
                return HeaderDetection(platform: .wechat, headerIndex: idx, headers: normalized)
            }

            // 2. 支付宝记账本 CSV
            if set.contains("记录时间") && set.contains("收支类型") && set.contains("金额") {
                return HeaderDetection(platform: .alipayCashbook, headerIndex: idx, headers: normalized)
            }

            // 3. 支付宝交易明细 CSV
            if (set.contains("交易时间") || set.contains("交易创建时间"))
                && set.contains("交易对方")
                && (set.contains("收/支") || set.contains("收/支类型"))
                && (set.contains("金额") || set.contains("金额（元）") || set.contains("金额(元)")) {
                return HeaderDetection(platform: .alipayTrade, headerIndex: idx, headers: normalized)
            }
        }
        return nil
    }

    private static func cleanHeaderCell(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    // MARK: - 微信账单解析

    private static func parseWechatRows(
        rows: [[String]],
        headerIndex: Int,
        headers: [String],
        fileName: String
    ) -> [ParsedBillRecord] {
        var result: [ParsedBillRecord] = []

        for rowIdx in (headerIndex + 1)..<rows.count {
            let row = rows[rowIdx]
            let map = rowDict(headers: headers, row: row)

            guard let date = parseDate(map["交易时间"] ?? ""),
                  let amountCents = parseAmountCents(map["金额(元)"] ?? map["金额"] ?? ""),
                  amountCents > 0
            else {
                continue
            }

            let directionRaw = cleanPlaceholder(map["收/支"] ?? "")
            let txTypeRaw = cleanPlaceholder(map["交易类型"] ?? "")
            let counterparty = cleanPlaceholder(map["交易对方"] ?? "")
            let product = cleanPlaceholder(map["商品"] ?? "")
            let payMethod = cleanPlaceholder(map["支付方式"] ?? "")
            let status = cleanPlaceholder(map["当前状态"] ?? "")
            let txId = cleanPlaceholder(map["交易单号"] ?? "")
            let merchantOrderId = cleanPlaceholder(map["商户单号"] ?? "")
            let userRemark = cleanPlaceholder(map["备注"] ?? "")

            let isRefund = status.contains("退款") || txTypeRaw.contains("退款")
            let isNeutral = directionRaw.isEmpty
                || directionRaw == "不计收支"
                || directionRaw == "中性交易"
                || isNeutralHint(txTypeRaw)

            let txType: TransactionType
            if isRefund {
                txType = .refund
            } else if directionRaw.contains("收入") {
                txType = .income
            } else {
                txType = .expense
            }

            let cleanedTitle = buildWechatTitle(counterparty: counterparty, product: product, txType: txTypeRaw)
            let note = buildWechatNote(
                cleanedTitle: cleanedTitle,
                product: product,
                userRemark: userRemark,
                status: status,
                isRefund: isRefund
            )

            let rawMerchant = counterparty.isEmpty ? cleanedTitle : counterparty
            let fingerprint = makeFingerprint(
                prefix: "wx",
                timestamp: date,
                amountCents: amountCents,
                keyText: txId.isEmpty ? "\(counterparty)|\(product)|\(txTypeRaw)" : txId
            )

            var rawFields: [BillRawField] = []
            appendRawField(&rawFields, "交易时间", formatDateForDisplay(date))
            appendRawField(&rawFields, "交易类型", txTypeRaw)
            appendRawField(&rawFields, "交易对方", counterparty)
            appendRawField(&rawFields, "商品", product)
            appendRawField(&rawFields, "收/支", directionRaw.isEmpty ? "不计收支" : directionRaw)
            appendRawField(&rawFields, "支付方式", payMethod)
            appendRawField(&rawFields, "当前状态", status)
            appendRawField(&rawFields, "交易单号", txId)
            appendRawField(&rawFields, "商户单号", merchantOrderId)
            appendRawField(&rawFields, "备注", userRemark)

            result.append(
                ParsedBillRecord(
                    platform: .wechat,
                    sourceFileName: fileName,
                    timestamp: date,
                    type: txType,
                    amountCents: amountCents,
                    rawCategory: txTypeRaw,
                    rawMerchant: rawMerchant,
                    cleanedTitle: cleanedTitle,
                    note: note,
                    rawPaymentMethod: payMethod,
                    transactionId: txId.count >= 6 ? txId : nil,
                    isNeutral: isNeutral,
                    isRefund: isRefund,
                    stableFingerprint: fingerprint,
                    rawFields: rawFields
                )
            )
        }

        return result
    }

    // MARK: - 支付宝记账本 CSV 解析

    private static func parseAlipayCashbookRows(
        rows: [[String]],
        headerIndex: Int,
        headers: [String],
        fileName: String
    ) -> [ParsedBillRecord] {
        var result: [ParsedBillRecord] = []

        for rowIdx in (headerIndex + 1)..<rows.count {
            let row = rows[rowIdx]
            let map = rowDict(headers: headers, row: row)

            guard let date = parseDate(map["记录时间"] ?? ""),
                  let amountCents = parseAmountCents(map["金额"] ?? ""),
                  amountCents > 0
            else {
                continue
            }

            let rawCategory = cleanPlaceholder(map["分类"] ?? "")
            let directionRaw = cleanPlaceholder(map["收支类型"] ?? "")
            let rawRemark = cleanPlaceholder(map["备注"] ?? "")
            let account = cleanPlaceholder(map["账户"] ?? "")
            let source = cleanPlaceholder(map["来源"] ?? "")
            let tag = cleanPlaceholder(map["标签"] ?? "")

            let isRefund = rawCategory.contains("退款") || rawRemark.contains("退款")
            let isNeutral = directionRaw.contains("不计收支")
                || directionRaw.contains("转")
                || directionRaw.isEmpty

            let txType: TransactionType
            if isRefund {
                txType = .refund
            } else if directionRaw.contains("收入") {
                txType = .income
            } else {
                txType = .expense
            }

            let cleanedTitle = cleanAlipayRemarkTitle(rawRemark, fallback: rawCategory.isEmpty ? "支付宝消费" : rawCategory)
            let note = tag.isEmpty ? "" : tag
            let fingerprint = makeFingerprint(
                prefix: "ali_cb",
                timestamp: date,
                amountCents: amountCents,
                keyText: "\(rawCategory)|\(rawRemark)|\(account)"
            )

            var rawFields: [BillRawField] = []
            appendRawField(&rawFields, "记录时间", map["记录时间"])
            appendRawField(&rawFields, "原分类", rawCategory)
            appendRawField(&rawFields, "收支类型", directionRaw)
            appendRawField(&rawFields, "原备注", rawRemark)
            appendRawField(&rawFields, "账户", account)
            appendRawField(&rawFields, "来源", source)
            appendRawField(&rawFields, "标签", tag)

            result.append(
                ParsedBillRecord(
                    platform: .alipayCashbook,
                    sourceFileName: fileName,
                    timestamp: date,
                    type: txType,
                    amountCents: amountCents,
                    rawCategory: rawCategory,
                    rawMerchant: cleanedTitle,
                    cleanedTitle: cleanedTitle,
                    note: note,
                    rawPaymentMethod: account,
                    transactionId: nil,
                    isNeutral: isNeutral,
                    isRefund: isRefund,
                    stableFingerprint: fingerprint,
                    rawFields: rawFields
                )
            )
        }

        return result
    }

    // MARK: - 支付宝交易明细 CSV 解析

    private static func parseAlipayTradeRows(
        rows: [[String]],
        headerIndex: Int,
        headers: [String],
        fileName: String
    ) -> [ParsedBillRecord] {
        var result: [ParsedBillRecord] = []

        for rowIdx in (headerIndex + 1)..<rows.count {
            let row = rows[rowIdx]
            let map = rowDict(headers: headers, row: row)

            let timeText = map["交易时间"] ?? map["交易创建时间"] ?? ""
            let amountText = map["金额"] ?? map["金额（元）"] ?? map["金额(元)"] ?? ""
            guard let date = parseDate(timeText),
                  let amountCents = parseAmountCents(amountText),
                  amountCents > 0
            else {
                continue
            }

            let status = cleanPlaceholder(map["交易状态"] ?? "")
            if status.contains("交易关闭") || status.contains("失败") {
                continue
            }

            let rawCategory = cleanPlaceholder(map["交易分类"] ?? "")
            let counterparty = cleanPlaceholder(map["交易对方"] ?? "")
            let product = cleanPlaceholder(map["商品说明"] ?? map["商品名称"] ?? "")
            let directionRaw = cleanPlaceholder(map["收/支"] ?? map["收/支类型"] ?? "")
            let payMethod = cleanPlaceholder(map["收/付款方式"] ?? "")
            let txId = cleanPlaceholder(map["交易订单号"] ?? map["交易号"] ?? "")
            let userRemark = cleanPlaceholder(map["备注"] ?? "")

            let isRefund = status.contains("退款") || rawCategory.contains("退款") || product.contains("退款")
            let isNeutral = directionRaw.contains("不计收支") || directionRaw.isEmpty || isNeutralHint(rawCategory)

            let txType: TransactionType
            if isRefund {
                txType = .refund
            } else if directionRaw.contains("收入") {
                txType = .income
            } else {
                txType = .expense
            }

            let cleanedTitle: String
            if !counterparty.isEmpty {
                cleanedTitle = cleanAlipayRemarkTitle(counterparty, fallback: product)
            } else {
                cleanedTitle = cleanAlipayRemarkTitle(product, fallback: rawCategory.isEmpty ? "支付宝交易" : rawCategory)
            }

            let note = userRemark.isEmpty ? (product == cleanedTitle ? "" : cleanAlipayRemarkTitle(product, fallback: "")) : userRemark
            let fingerprint = makeFingerprint(
                prefix: "ali_tr",
                timestamp: date,
                amountCents: amountCents,
                keyText: txId.isEmpty ? "\(counterparty)|\(product)" : txId
            )

            var rawFields: [BillRawField] = []
            appendRawField(&rawFields, "交易时间", timeText)
            appendRawField(&rawFields, "交易分类", rawCategory)
            appendRawField(&rawFields, "交易对方", counterparty)
            appendRawField(&rawFields, "商品说明", product)
            appendRawField(&rawFields, "收/支", directionRaw.isEmpty ? "不计收支" : directionRaw)
            appendRawField(&rawFields, "收/付款方式", payMethod)
            appendRawField(&rawFields, "交易状态", status)
            appendRawField(&rawFields, "交易订单号", txId)
            appendRawField(&rawFields, "备注", userRemark)

            result.append(
                ParsedBillRecord(
                    platform: .alipayTrade,
                    sourceFileName: fileName,
                    timestamp: date,
                    type: txType,
                    amountCents: amountCents,
                    rawCategory: rawCategory,
                    rawMerchant: counterparty.isEmpty ? cleanedTitle : counterparty,
                    cleanedTitle: cleanedTitle,
                    note: note,
                    rawPaymentMethod: payMethod,
                    transactionId: txId.count >= 6 ? txId : nil,
                    isNeutral: isNeutral,
                    isRefund: isRefund,
                    stableFingerprint: fingerprint,
                    rawFields: rawFields
                )
            )
        }

        return result
    }

    // MARK: - 文本清洗与辅助方法

    private static func rowDict(headers: [String], row: [String]) -> [String: String] {
        var map: [String: String] = [:]
        let count = min(headers.count, row.count)
        for i in 0..<count {
            let key = headers[i]
            if !key.isEmpty {
                map[key] = row[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return map
    }

    private static func cleanPlaceholder(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "/" || trimmed == "-" || trimmed == "--" || trimmed == "无" {
            return ""
        }
        return trimmed
    }

    private static func isNeutralHint(_ text: String) -> Bool {
        let keywords = ["零钱通", "提现", "充值", "信用卡还款", "理财通", "余额宝转入", "余额宝转出", "转账到银行卡"]
        return keywords.contains(where: { text.contains($0) })
    }

    static func cleanAlipayRemarkTitle(_ raw: String, fallback: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return fallback }

        let prefixes = [
            "扫经营码付款-给",
            "收钱码收款-给",
            "收钱码付款-给",
            "二维码收款-给",
            "扫码付款-给",
            "向商家付款-",
            "美团-美团订单-"
        ]
        for prefix in prefixes where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
        }

        // 去掉末尾时间戳（如 -2026-12-14 08:24:42）
        s = s.replacingOccurrences(
            of: #"[-_\s]*\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}$"#,
            with: "",
            options: .regularExpression
        )

        // 精简过长的连字符片段（例如 美团骑行-单车-骑行费 -> 美团骑行 · 骑行费）
        let segments = s.split(separator: "-").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if segments.count >= 3 {
            s = "\(segments[0]) · \(segments.last ?? "")"
        }

        let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private static func buildWechatTitle(counterparty: String, product: String, txType: String) -> String {
        if !counterparty.isEmpty {
            if product.contains("好友代付") {
                return "\(counterparty) · 好友代付"
            }
            if product.contains("堂食-") {
                let cleaned = product.replacingOccurrences(of: "堂食-", with: "")
                return cleaned.isEmpty ? counterparty : cleaned
            }
            return counterparty
        }
        if !product.isEmpty && !product.hasPrefix("收款方备注:") {
            return stripOrderNo(product)
        }
        return txType.isEmpty ? "微信支付" : txType
    }

    private static func buildWechatNote(
        cleanedTitle: String,
        product: String,
        userRemark: String,
        status: String,
        isRefund: Bool
    ) -> String {
        if !userRemark.isEmpty { return userRemark }
        if isRefund && !status.isEmpty { return status }
        if product.isEmpty || product.hasPrefix("收款方备注:") || product.contains("好友代付订单") {
            return ""
        }
        let stripped = stripOrderNo(product)
        if stripped.isEmpty || stripped == cleanedTitle || cleanedTitle.contains(stripped) {
            return ""
        }
        return stripped
    }

    private static func stripOrderNo(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: #"[，,\s]*(商户单号|订单号|单号)[:：]?\s*[A-Za-z0-9\-]+"#,
            with: "",
            options: .regularExpression
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func appendRawField(_ list: inout [BillRawField], _ key: String, _ value: String?) {
        guard let value else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        list.append(BillRawField(key: key, value: trimmed))
    }

    static func parseAmountCents(_ raw: String) -> Int64? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "+", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard !cleaned.isEmpty, let decimal = Decimal(string: cleaned) else { return nil }
        let absDecimal = decimal < 0 ? -decimal : decimal
        var scaled = absDecimal * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 兼容 Excel 1900 序列日期浮点数（如微信新版 .xlsx 中的 46371.65692129629）
        if let serial = Double(trimmed), serial >= 20_000, serial <= 100_000 {
            return dateFromExcelSerial(serial)
        }

        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy/MM/dd HH:mm",
            "yyyy-MM-dd"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current

        for fmt in formats {
            formatter.dateFormat = fmt
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    /// Excel 1900 日期系统基准为 1899-12-30 00:00:00（包含 1900 年闰年偏移），微信账单按本地时间存储
    static func dateFromExcelSerial(_ serial: Double) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        guard let epoch = calendar.date(from: DateComponents(year: 1899, month: 12, day: 30, hour: 0, minute: 0, second: 0)) else {
            return nil
        }
        let wholeDays = Int(floor(serial))
        let fraction = serial - Double(wholeDays)
        let secondsInDay = Int((fraction * 86_400.0).rounded())
        guard let dayDate = calendar.date(byAdding: .day, value: wholeDays, to: epoch) else {
            return nil
        }
        return calendar.date(byAdding: .second, value: secondsInDay, to: dayDate)
    }

    private static func formatDateForDisplay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// 跨进程稳定的 FNV-1a 64-bit 指纹，用于无交易单号账单的幂等去重
    static func makeFingerprint(prefix: String, timestamp: Date, amountCents: Int64, keyText: String) -> String {
        let epochSec = Int64(timestamp.timeIntervalSince1970)
        let payload = "\(prefix)|\(epochSec)|\(amountCents)|\(keyText)"
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in payload.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        let hex = String(format: "%016llx", hash)
        return "\(prefix):\(epochSec)_\(amountCents)_\(hex.prefix(10))"
    }
}
