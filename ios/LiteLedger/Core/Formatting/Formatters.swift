import Foundation

/// 金额与日期格式化工具（所有金额基于 Int64 分，纯整数拆分避免浮点误差，100% Sendable）
enum Formatters {
    private static let chinaLocale = Locale(identifier: "zh_CN")

    static func formatYuan(
        cents: Int64,
        privacyBlur: Bool = false,
        showSign: Bool = false,
        includeSymbol: Bool = true
    ) -> String {
        if privacyBlur {
            return includeSymbol ? "¥****" : "****"
        }
        let sign: String
        if cents < 0 {
            sign = "-"
        } else if showSign && cents > 0 {
            sign = "+"
        } else {
            sign = ""
        }
        let absVal = cents == Int64.min ? UInt64(Int64.max) + 1 : UInt64(abs(cents))
        let whole = absVal / 100
        let frac = absVal % 100
        let wholeStr = formatGroupedInteger(whole)
        let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
        let symbol = includeSymbol ? "¥" : ""
        return "\(sign)\(symbol)\(wholeStr).\(fracStr)"
    }

    static func formatCompactYuan(cents: Int64, privacyBlur: Bool = false) -> String {
        if privacyBlur { return "¥****" }
        let sign = cents < 0 ? "-" : ""
        let absVal = cents == Int64.min ? UInt64(Int64.max) + 1 : UInt64(abs(cents))
        let whole = absVal / 100
        let frac = absVal % 100
        let wholeStr = formatGroupedInteger(whole)
        if frac == 0 {
            return "\(sign)¥\(wholeStr)"
        }
        let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
        return "\(sign)¥\(wholeStr).\(fracStr)"
    }

    /// 月度热力日历格内紧凑金额（不含 ¥ 与千分位逗号）：
    /// - 绝对值 < 100 元：保留小数并省略无意义尾随 0（如 71.54、8.6、4）
    /// - 100 ~ 9999 元：四舍五入取整（如 235、1165、1611）
    /// - >= 10000 元：万元紧凑格式（如 1万、1.2万、12万）
    static func formatCalendarAmount(cents: Int64) -> String {
        if cents == 0 { return "0" }
        let sign = cents < 0 ? "-" : ""
        let absCents = cents == Int64.min ? UInt64(Int64.max) + 1 : UInt64(abs(cents))

        if absCents < 10_000 {
            let whole = absCents / 100
            let frac = absCents % 100
            if frac == 0 { return "\(sign)\(whole)" }
            if frac % 10 == 0 { return "\(sign)\(whole).\(frac / 10)" }
            let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
            return "\(sign)\(whole).\(fracStr)"
        }

        let roundedYuan = (absCents + 50) / 100
        if roundedYuan < 10_000 {
            return "\(sign)\(roundedYuan)"
        }

        // 万元级：1万~9.9万保留最多 1 位小数，>=10万取整万
        let tenthsOfWan = (roundedYuan + 500) / 1_000
        if tenthsOfWan < 100 {
            let wanWhole = tenthsOfWan / 10
            let wanFrac = tenthsOfWan % 10
            if wanFrac == 0 { return "\(sign)\(wanWhole)万" }
            return "\(sign)\(wanWhole).\(wanFrac)万"
        }
        let wholeWan = (roundedYuan + 5_000) / 10_000
        return "\(sign)\(wholeWan)万"
    }

    /// 精确将用户输入的元字符串转为分（Int64），避免 Double 精度丢失
    static func parseYuanToCents(_ raw: String) -> Int64? {
        let cleaned = raw
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        guard let decimal = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")),
              !decimal.isNaN, decimal > 0 else {
            return nil
        }
        var multiplied = decimal * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &multiplied, 0, .plain)
        let ns = NSDecimalNumber(decimal: rounded)
        let value = ns.int64Value
        return value > 0 ? value : nil
    }

    static func centsToInputString(_ cents: Int64) -> String {
        guard cents > 0 else { return "" }
        let whole = cents / 100
        let frac = cents % 100
        if frac == 0 { return "\(whole)" }
        if frac % 10 == 0 { return "\(whole).\(frac / 10)" }
        return String(format: "%lld.%02lld", whole, frac)
    }

    static func formatMonthKey(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    static func formatMonthKey(date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return formatMonthKey(year: comps.year ?? 2026, month: comps.month ?? 1)
    }

    static func formatDateKey(date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    static func formatMonthTitle(year: Int, month: Int) -> String {
        "\(year)年\(month)月"
    }

    static func formatTime(date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    static func formatShortDateTime(date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%d/%d %02d:%02d", comps.month ?? 1, comps.day ?? 1, comps.hour ?? 0, comps.minute ?? 0)
    }

    static func formatFullDateTime(date: Date, calendar: Calendar = .current) -> String {
        let df = DateFormatter()
        df.locale = chinaLocale
        df.calendar = calendar
        df.dateFormat = "yyyy年M月d日 EEE HH:mm"
        return df.string(from: date)
    }

    static func splitYuanParts(cents: Int64) -> (sign: String, whole: String, fraction: String) {
        let sign = cents < 0 ? "-" : ""
        let absVal = cents == Int64.min ? UInt64(Int64.max) + 1 : UInt64(abs(cents))
        let whole = formatGroupedInteger(absVal / 100)
        let frac = absVal % 100
        let fraction = frac < 10 ? ".0\(frac)" : ".\(frac)"
        return (sign, whole, fraction)
    }

    static func formatDayHeader(date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let df = DateFormatter()
        df.locale = chinaLocale
        df.calendar = calendar
        df.dateFormat = "M月d日 EEEE"
        let base = df.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            return "今天 · \(base)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天 · \(base)"
        }
        return base
    }

    static func parseDateKey(_ key: String, defaultTime: Date = Date(), calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else { return nil }
        let timeComps = calendar.dateComponents([.hour, .minute], from: defaultTime)
        var target = DateComponents()
        target.year = y
        target.month = m
        target.day = d
        target.hour = timeComps.hour ?? 12
        target.minute = timeComps.minute ?? 0
        return calendar.date(from: target)
    }

    private static func formatGroupedInteger(_ value: UInt64) -> String {
        let raw = String(value)
        guard raw.count > 3 else { return raw }
        var result = ""
        result.reserveCapacity(raw.count + raw.count / 3)
        let chars = Array(raw)
        for (idx, ch) in chars.enumerated() {
            let remaining = chars.count - idx
            if idx > 0 && remaining % 3 == 0 {
                result.append(",")
            }
            result.append(ch)
        }
        return result
    }
}
