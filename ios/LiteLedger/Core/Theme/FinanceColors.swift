import SwiftUI

extension Color {
    /// 支持 ARGB (0xAARRGGBB) 或 RGB (0xRRGGBB) 整型色值构造，兼容 Android Color(0xFFxxxxxx)
    init(argbHex: UInt64) {
        let hasAlpha = argbHex > 0xFFFFFF
        let a = hasAlpha ? Double((argbHex >> 24) & 0xFF) / 255.0 : 1.0
        let r = Double((argbHex >> 16) & 0xFF) / 255.0
        let g = Double((argbHex >> 8) & 0xFF) / 255.0
        let b = Double(argbHex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    init(argbHexSigned: Int64) {
        self.init(argbHex: UInt64(bitPattern: argbHexSigned))
    }
}

/// 5 套品牌强调色（对照 Android DesignTokens.kt BrandThemeSeed）
enum BrandThemeSeed: String, CaseIterable, Identifiable, Codable, Sendable {
    case emerald = "EMERALD"
    case pixelBlue = "PIXEL_BLUE"
    case teal = "TEAL"
    case iris = "IRIS"
    case terracotta = "TERRACOTTA"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .emerald: return "翡翠绿"
        case .pixelBlue: return "像素蓝"
        case .teal: return "青黛绿"
        case .iris: return "鸢尾紫"
        case .terracotta: return "暖陶橙"
        }
    }

    var lightAccent: Color {
        switch self {
        case .emerald: return Color(argbHex: 0xFF006C4C)
        case .pixelBlue: return Color(argbHex: 0xFF1A56DB)
        case .teal: return Color(argbHex: 0xFF006A6A)
        case .iris: return Color(argbHex: 0xFF5B4BDB)
        case .terracotta: return Color(argbHex: 0xFFA64B00)
        }
    }

    var darkAccent: Color {
        switch self {
        case .emerald: return Color(argbHex: 0xFF6CDBAC)
        case .pixelBlue: return Color(argbHex: 0xFF8AB4F8)
        case .teal: return Color(argbHex: 0xFF4CDADA)
        case .iris: return Color(argbHex: 0xFFC8BFFF)
        case .terracotta: return Color(argbHex: 0xFFFFB784)
        }
    }

    func accent(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? darkAccent : lightAccent
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "SYSTEM"
    case light = "LIGHT"
    case dark = "DARK"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 独立于品牌强调色的金融语义色，确保深浅色模式高对比度
struct FinanceSemanticColors: Sendable {
    let income: Color
    let incomeContainer: Color
    let expense: Color
    let expenseContainer: Color
    let refund: Color
    let refundContainer: Color
    let loan: Color
    let loanContainer: Color
    let budgetHealthy: Color
    let budgetHealthyContainer: Color
    let budgetWarning: Color
    let budgetWarningContainer: Color
    let budgetExceeded: Color
    let budgetExceededContainer: Color

    static let light = FinanceSemanticColors(
        income: Color(argbHex: 0xFF006C4C),
        incomeContainer: Color(argbHex: 0xFFD3F8E2),
        expense: Color(argbHex: 0xFFC62828),
        expenseContainer: Color(argbHex: 0xFFFFDAD6),
        refund: Color(argbHex: 0xFF006A6A),
        refundContainer: Color(argbHex: 0xFFCCEBE9),
        loan: Color(argbHex: 0xFF5B4BDB),
        loanContainer: Color(argbHex: 0xFFE6E1FF),
        budgetHealthy: Color(argbHex: 0xFF006C4C),
        budgetHealthyContainer: Color(argbHex: 0xFFD3F8E2),
        budgetWarning: Color(argbHex: 0xFFB45309),
        budgetWarningContainer: Color(argbHex: 0xFFFEF3C7),
        budgetExceeded: Color(argbHex: 0xFFBA1A1A),
        budgetExceededContainer: Color(argbHex: 0xFFFFDAD6)
    )

    static let dark = FinanceSemanticColors(
        income: Color(argbHex: 0xFF6CDBAC),
        incomeContainer: Color(argbHex: 0xFF005138),
        expense: Color(argbHex: 0xFFFFB4AB),
        expenseContainer: Color(argbHex: 0xFF690005),
        refund: Color(argbHex: 0xFF6FD6D6),
        refundContainer: Color(argbHex: 0xFF004F4F),
        loan: Color(argbHex: 0xFFC8BFFF),
        loanContainer: Color(argbHex: 0xFF3A2C99),
        budgetHealthy: Color(argbHex: 0xFF6CDBAC),
        budgetHealthyContainer: Color(argbHex: 0xFF005138),
        budgetWarning: Color(argbHex: 0xFFFCD34D),
        budgetWarningContainer: Color(argbHex: 0xFF5C3404),
        budgetExceeded: Color(argbHex: 0xFFFFB4AB),
        budgetExceededContainer: Color(argbHex: 0xFF690005)
    )

    static func resolve(for scheme: ColorScheme) -> FinanceSemanticColors {
        scheme == .dark ? .dark : .light
    }
}

private struct FinanceColorsKey: EnvironmentKey {
    static let defaultValue: FinanceSemanticColors = .light
}

extension EnvironmentValues {
    var financeColors: FinanceSemanticColors {
        get { self[FinanceColorsKey.self] }
        set { self[FinanceColorsKey.self] = newValue }
    }
}
