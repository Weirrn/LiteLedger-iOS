import Observation
import SwiftUI

@MainActor
@Observable
final class ThemeStore {
    private enum Keys {
        static let appearance = "liteledger_appearance_mode"
        static let brandSeed = "liteledger_brand_seed"
    }

    private let defaults: UserDefaults

    var appearanceMode: AppAppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: Keys.appearance) }
    }

    var brandSeed: BrandThemeSeed {
        didSet { defaults.set(brandSeed.rawValue, forKey: Keys.brandSeed) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.appearanceMode = AppAppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        self.brandSeed = BrandThemeSeed(rawValue: defaults.string(forKey: Keys.brandSeed) ?? "") ?? .emerald
    }

    func accentColor(for colorScheme: ColorScheme) -> Color {
        brandSeed.accent(for: colorScheme)
    }
}
