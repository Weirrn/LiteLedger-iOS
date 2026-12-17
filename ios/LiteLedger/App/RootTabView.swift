import PhotosUI
import SwiftUI

enum AppTab: String, CaseIterable, Hashable, Identifiable, Sendable {
    case ledger
    case budget
    case analytics
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ledger: return "明细"
        case .budget: return "预算"
        case .analytics: return "统计"
        case .settings: return "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .ledger: return "list.bullet.rectangle"
        case .budget: return "wallet.bifold"
        case .analytics: return "chart.bar"
        case .settings: return "gearshape"
        }
    }
}

enum ActiveSheet: Identifiable {
    case record(RecordEntryMode, copy: TransactionSnapshot? = nil)
    case detail(TransactionSnapshot, initialEdit: Bool, initialRefund: Bool)
    case templates
    case recurring
    case customCategories
    case paymentMethods
    case tagManagement
    case scanReceipt(token: UUID = UUID(), initialImageData: Data? = nil, autoOpenCamera: Bool = false)
    case aiSettings
    case importBills

    var id: String {
        switch self {
        case .record(let mode, let copy): return "record_\(mode.rawValue)_\(copy?.uid ?? "")"
        case .detail(let tx, let edit, let refund): return "detail_\(tx.uid)_\(edit)_\(refund)"
        case .templates: return "templates"
        case .recurring: return "recurring"
        case .customCategories: return "custom_categories"
        case .paymentMethods: return "payment_methods"
        case .tagManagement: return "tag_management"
        case .scanReceipt(let token, _, _): return "scan_receipt_\(token.uuidString)"
        case .aiSettings: return "ai_settings"
        case .importBills: return "import_bills"
        }
    }
}

struct RootTabView: View {
    let ledgerStore: LedgerStore
    let preferencesStore: PreferencesStore
    let themeStore: ThemeStore
    let aiConfigStore: AiConfigStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: AppTab = .ledger
    @State private var budgetSubTab: BudgetSubTab = .budget
    @State private var selectedYear: Int = Calendar.current.component(.year, from: Date())
    @State private var selectedMonth: Int = Calendar.current.component(.month, from: Date())
    @State private var activeSheet: ActiveSheet?
    @State private var bottomBarController = BottomBarScrollController()
    @State private var showQuickPhotoPicker = false
    @State private var quickPickedPhotoItem: PhotosPickerItem?
    private let router = AppNavigationRouter.shared

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab(AppTab.ledger.title, systemImage: AppTab.ledger.systemImage, value: AppTab.ledger) {
                navigation {
                    LedgerScreen(
                        ledgerStore: ledgerStore,
                        preferences: preferencesStore,
                        selectedYear: $selectedYear,
                        selectedMonth: $selectedMonth,
                        onOpenImportBills: { activeSheet = .importBills },
                        onOpenTemplates: { activeSheet = .templates },
                        onOpenLoanRecord: { activeSheet = .record(.loan) },
                        onOpenRecurring: { activeSheet = .recurring },
                        onOpenBudgetTab: {
                            budgetSubTab = .budget
                            selectedTab = .budget
                            bottomBarController.onTabChanged(to: .budget)
                        },
                        onCopyTransaction: { activeSheet = .record(.manual, copy: $0) },
                        onSelectTransaction: { tx, edit in
                            activeSheet = .detail(tx, initialEdit: edit, initialRefund: false)
                        },
                        onRequestRefund: { tx in
                            activeSheet = .detail(tx, initialEdit: false, initialRefund: true)
                        }
                    )
                }
            }

            Tab(AppTab.budget.title, systemImage: AppTab.budget.systemImage, value: AppTab.budget) {
                navigation {
                    BudgetAndLoansScreen(
                        ledgerStore: ledgerStore,
                        preferences: preferencesStore,
                        subTab: $budgetSubTab,
                        selectedYear: $selectedYear,
                        selectedMonth: $selectedMonth,
                        onOpenNewLoan: { activeSheet = .record(.loan) }
                    )
                }
            }

            Tab(AppTab.analytics.title, systemImage: AppTab.analytics.systemImage, value: AppTab.analytics) {
                navigation {
                    AnalyticsScreen(
                        ledgerStore: ledgerStore,
                        preferences: preferencesStore,
                        onSelectTransaction: { tx in
                            activeSheet = .detail(tx, initialEdit: false, initialRefund: false)
                        }
                    )
                }
            }

            Tab(AppTab.settings.title, systemImage: AppTab.settings.systemImage, value: AppTab.settings) {
                navigation {
                    SettingsScreen(
                        ledgerStore: ledgerStore,
                        preferences: preferencesStore,
                        themeStore: themeStore,
                        aiConfigStore: aiConfigStore,
                        onOpenAiSettings: { activeSheet = .aiSettings },
                        onOpenCustomCategories: { activeSheet = .customCategories },
                        onOpenPaymentMethods: { activeSheet = .paymentMethods },
                        onOpenTagManagement: { activeSheet = .tagManagement },
                        onOpenQuickTemplates: { activeSheet = .templates },
                        onOpenRecurring: { activeSheet = .recurring },
                        onOpenBillImport: { activeSheet = .importBills },
                        onOpenLoans: {
                            budgetSubTab = .loans
                            selectedTab = .budget
                            bottomBarController.onTabChanged(to: .budget)
                        }
                    )
                }
            }
        }
        .environment(\.bottomBarController, bottomBarController)
        .environment(\.activeAppTab, selectedTab)
        .overlay(alignment: .bottom) {
            VStack(spacing: 4) {
                if let toast = ledgerStore.toastMessage {
                    UndoToastOverlay(
                        toast: toast,
                        onUndo: { ledgerStore.undoToast(id: toast.id) },
                        onDismiss: { ledgerStore.toastMessage = nil }
                    )
                }

                FloatingLedgerBottomBar(
                    selectedTab: $selectedTab,
                    controller: bottomBarController,
                    primaryButtonFill: themeStore.brandSeed.lightAccent,
                    onQuickRecord: { activeSheet = .record(.manual) },
                    onQuickScanPhoto: { showQuickPhotoPicker = true },
                    onQuickScanCamera: {
                        activeSheet = .scanReceipt(autoOpenCamera: true)
                    },
                    onOpenScanSheet: {
                        activeSheet = .scanReceipt()
                    },
                    onOpenTemplates: { activeSheet = .templates },
                    onOpenLoanRecord: { activeSheet = .record(.loan) },
                    onOpenImportBills: { activeSheet = .importBills }
                )
            }
            .animation(reduceMotion ? nil : .snappy, value: ledgerStore.toastMessage?.id)
        }
        .photosPicker(
            isPresented: $showQuickPhotoPicker,
            selection: $quickPickedPhotoItem,
            matching: .images
        )
        .onChange(of: quickPickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                defer { quickPickedPhotoItem = nil }
                if let data = try? await newItem.loadTransferable(type: Data.self), !data.isEmpty {
                    activeSheet = .scanReceipt(initialImageData: data, autoOpenCamera: false)
                } else {
                    ledgerStore.showToast("无法读取所选图片，请重试")
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            sheetView(for: sheet)
        }
        .task(id: ledgerStore.toastMessage?.id) {
            guard let toast = ledgerStore.toastMessage else { return }
            try? await Task.sleep(for: .seconds(toast.undo != nil ? 4.5 : 2.5))
            guard !Task.isCancelled, ledgerStore.toastMessage?.id == toast.id else { return }
            ledgerStore.toastMessage = nil
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .onChange(of: router.pendingRoute) { _, newRoute in
            guard let route = newRoute else { return }
            _ = router.consume()
            applyRoute(route)
        }
        .onAppear {
            if let route = router.consume() {
                applyRoute(route)
            }
        }
    }

    private func navigation<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .toolbar(.hidden, for: .tabBar)
        }
    }

    @ViewBuilder
    private func sheetView(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .record(let mode, let copy):
            RecordEntrySheet(
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                initialMode: mode,
                copy: copy,
                defaultDate: defaultDateForSelectedMonth()
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)

        case .detail(let tx, let edit, let refund):
            TransactionDetailSheet(
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                transaction: tx,
                initialEditing: edit,
                initialRefundMode: refund
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)

        case .templates:
            QuickTemplatesSheet(ledgerStore: ledgerStore, preferences: preferencesStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)

        case .recurring:
            RecurringBillsSheet(ledgerStore: ledgerStore, preferences: preferencesStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)

        case .customCategories:
            CustomCategoryManagementSheet(preferences: preferencesStore)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)

        case .paymentMethods:
            PaymentMethodManagementSheet(preferences: preferencesStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)

        case .tagManagement:
            TagManagementSheet(preferences: preferencesStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)

        case .scanReceipt(_, let initialImageData, let autoOpenCamera):
            ReceiptScanSheet(
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                aiConfigStore: aiConfigStore,
                onOpenAiSettings: {
                    activeSheet = .aiSettings
                },
                initialImageData: initialImageData,
                autoOpenCamera: autoOpenCamera
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)

        case .aiSettings:
            AiSettingsSheet(aiConfigStore: aiConfigStore)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)

        case .importBills:
            BillImportSheet(
                ledgerStore: ledgerStore,
                preferences: preferencesStore
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private func defaultDateForSelectedMonth() -> Date {
        let now = Date()
        let cal = Calendar.current
        let nowComps = cal.dateComponents([.year, .month, .hour, .minute], from: now)
        if nowComps.year == selectedYear && nowComps.month == selectedMonth {
            return now
        }
        return cal.date(from: DateComponents(
            year: selectedYear,
            month: selectedMonth,
            day: 1,
            hour: nowComps.hour ?? 12,
            minute: nowComps.minute ?? 0
        )) ?? now
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "liteledger" else { return }
        switch url.host?.lowercased() {
        case "record": applyRoute(.quickRecord)
        case "scan": applyRoute(.quickScan)
        case "budget": applyRoute(.budget)
        case "loans": applyRoute(.loans)
        case "templates": applyRoute(.templates)
        default: break
        }
    }

    private func applyRoute(_ route: AppNavigationRouter.PendingRoute) {
        switch route {
        case .quickRecord:
            activeSheet = .record(.manual)
        case .quickScan:
            activeSheet = .scanReceipt()
        case .budget:
            budgetSubTab = .budget
            selectedTab = .budget
            bottomBarController.onTabChanged(to: .budget)
        case .loans:
            budgetSubTab = .loans
            selectedTab = .budget
            bottomBarController.onTabChanged(to: .budget)
        case .templates:
            activeSheet = .templates
        }
    }
}
