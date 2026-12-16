import SwiftData
import SwiftUI

@main
struct LiteLedgerApp: App {
    private let container: ModelContainer
    @State private var themeStore = ThemeStore()
    @State private var preferencesStore = PreferencesStore()
    @State private var aiConfigStore = AiConfigStore()
    @State private var ledgerStore: LedgerStore

    init() {
        let schema = Schema([
            TransactionRecord.self,
            BudgetRecord.self,
            LoanRecord.self,
            RecurringRuleRecord.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            let modelContainer = try ModelContainer(for: schema, configurations: [config])
            self.container = modelContainer
            let prefs = PreferencesStore()
            _preferencesStore = State(initialValue: prefs)
            _ledgerStore = State(initialValue: LedgerStore(modelContext: modelContainer.mainContext, preferences: prefs))
        } catch {
            fatalError("无法初始化 SwiftData 容器: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootThemeContainer(
                themeStore: themeStore,
                preferencesStore: preferencesStore,
                aiConfigStore: aiConfigStore,
                ledgerStore: ledgerStore
            )
            .modelContainer(container)
        }
    }
}

private struct RootThemeContainer: View {
    @Environment(\.colorScheme) private var systemScheme
    let themeStore: ThemeStore
    let preferencesStore: PreferencesStore
    let aiConfigStore: AiConfigStore
    let ledgerStore: LedgerStore

    private var effectiveScheme: ColorScheme {
        themeStore.appearanceMode.preferredColorScheme ?? systemScheme
    }

    var body: some View {
        RootTabView(
            ledgerStore: ledgerStore,
            preferencesStore: preferencesStore,
            themeStore: themeStore,
            aiConfigStore: aiConfigStore
        )
        .environment(\.ledgerAccent, themeStore.accentColor(for: effectiveScheme))
        .tint(themeStore.accentColor(for: effectiveScheme))
        .preferredColorScheme(themeStore.appearanceMode.preferredColorScheme)
        .environment(\.financeColors, FinanceSemanticColors.resolve(for: effectiveScheme))
        .task {
            ledgerStore.autoPostDueRecurringRulesIfNeeded()
        }
    }
}
