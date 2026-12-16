import Foundation

/// 只验证表单输入，避免 Decimal 截取含有非法字符的前缀或静默舍入。
enum LedgerAmountInput {
    static func cents(_ input: String) -> Int64? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "¥" || text.first == "￥" {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        guard !text.isEmpty, text.count <= 32 else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.count <= 2, fraction.allSatisfy(isDigit) else { return nil }
        let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
        if groups.count > 1 {
            guard (1...3).contains(groups[0].count),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        }
        let digits = groups.joined()
        guard digits.allSatisfy(isDigit) else { return nil }
        let padded = String(fraction) + String(repeating: "0", count: 2 - fraction.count)
        guard let result = Int64(digits + padded), result > 0 else { return nil }
        return result
    }

    private static func isDigit(_ c: Character) -> Bool {
        c.isASCII && c.isNumber
    }
}
