import SwiftData
import SwiftUI

@main
struct LiteLedgerApp: App {
    private let container: ModelContainer
    @State private var themeStore = ThemeStore()
    @State private var preferencesStore = PreferencesStore()
    @State private var aiConfigStore = AiConfigStore()
    @State private var ledgerStore: LedgerStore
    @State private var syncScheduler: SyncScheduler
    @State private var autoAccountingCoordinator: AutoAccountingCoordinator

    init() {
        let schema = LedgerSchema.makeSchema(includeSync: true)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        SwiftDataMigrationGuard.backupStoreBeforeSchemaUpgradeIfNeeded(storeURL: config.url, targetSchemaVersion: 3)
        do {
            let modelContainer = try ModelContainer(for: schema, configurations: [config])
            SwiftDataMigrationGuard.markSchemaUpgraded(version: 3)
            self.container = modelContainer
            let prefs = PreferencesStore()
            let aiConfig = AiConfigStore()
            let store = LedgerStore(modelContext: modelContainer.mainContext, preferences: prefs)
            let scheduler = SyncScheduler(ledgerStore: store, preferences: prefs)
            let autoCoordinator = AutoAccountingCoordinator(
                ledgerStore: store,
                preferences: prefs,
                aiConfigStore: aiConfig
            )
            _preferencesStore = State(initialValue: prefs)
            _aiConfigStore = State(initialValue: aiConfig)
            _ledgerStore = State(initialValue: store)
            _syncScheduler = State(initialValue: scheduler)
            _autoAccountingCoordinator = State(initialValue: autoCoordinator)
        } catch {
            fatalError("无法初始化 SwiftData 容器（已保留迁移前备份）: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootThemeContainer(
                themeStore: themeStore,
                preferencesStore: preferencesStore,
                aiConfigStore: aiConfigStore,
                ledgerStore: ledgerStore,
                syncScheduler: syncScheduler,
                autoAccountingCoordinator: autoAccountingCoordinator
            )
            .modelContainer(container)
        }
    }
}

private struct RootThemeContainer: View {
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.scenePhase) private var scenePhase
    let themeStore: ThemeStore
    let preferencesStore: PreferencesStore
    let aiConfigStore: AiConfigStore
    let ledgerStore: LedgerStore
    let syncScheduler: SyncScheduler
    let autoAccountingCoordinator: AutoAccountingCoordinator

    private var effectiveScheme: ColorScheme {
        themeStore.appearanceMode.preferredColorScheme ?? systemScheme
    }

    var body: some View {
        RootTabView(
            ledgerStore: ledgerStore,
            preferencesStore: preferencesStore,
            themeStore: themeStore,
            aiConfigStore: aiConfigStore,
            syncScheduler: syncScheduler,
            autoAccountingCoordinator: autoAccountingCoordinator
        )
        .environment(\.ledgerAccent, themeStore.accentColor(for: effectiveScheme))
        .tint(themeStore.accentColor(for: effectiveScheme))
        .preferredColorScheme(themeStore.appearanceMode.preferredColorScheme)
        .environment(\.financeColors, FinanceSemanticColors.resolve(for: effectiveScheme))
        .task {
            RecurringReminderScheduler.shared.installDelegateIfNeeded()
            _ = ledgerStore.purgeExpiredTrashIfNeeded()
            _ = ledgerStore.processDueRecurringRulesIfNeeded()
            syncScheduler.startMonitoring()
            syncScheduler.triggerLaunchSync()
            autoAccountingCoordinator.handleAppLaunch()
            await RecurringReminderScheduler.shared.refreshScheduledReminders(
                rules: ledgerStore.recurringRules,
                reminderHour: preferencesStore.recurringReminderHour,
                reminderMinute: preferencesStore.recurringReminderMinute
            )
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                _ = ledgerStore.purgeExpiredTrashIfNeeded()
                _ = ledgerStore.processDueRecurringRulesIfNeeded()
                Task {
                    await RecurringReminderScheduler.shared.refreshScheduledReminders(
                        rules: ledgerStore.recurringRules,
                        reminderHour: preferencesStore.recurringReminderHour,
                        reminderMinute: preferencesStore.recurringReminderMinute
                    )
                }
            }
            syncScheduler.handleScenePhaseChange(newPhase)
            autoAccountingCoordinator.handleScenePhaseChange(newPhase)
        }
    }
}
