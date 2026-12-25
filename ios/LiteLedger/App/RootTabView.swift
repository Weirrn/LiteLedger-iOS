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
        case .budget: return "wallet.pass"
        case .analytics: return "chart.bar"
        case .settings: return "gearshape"
        }
    }
}

enum ActiveSheet: Identifiable {
    case record(
        RecordEntryMode,
        copy: TransactionSnapshot? = nil,
        prefillDraft: RecognizedTransactionDraft? = nil,
        prefillDedupKey: String? = nil,
        rememberMerchantRule: Bool = false
    )
    case detail(TransactionSnapshot, initialEdit: Bool, initialRefund: Bool)
    case templates
    case recurring
    case trash
    case customCategories
    case paymentMethods
    case tagManagement
    case scanReceipt(token: UUID = UUID(), initialImageData: Data? = nil, autoOpenCamera: Bool = false)
    case quickCapture(sessionId: UUID)
    case autoAccountingBatch
    case autoAccountingSettings
    case aiSettings
    case importBills

    var id: String {
        switch self {
        case .record(let mode, let copy, let draft, _, _):
            return "record_\(mode.rawValue)_\(copy?.uid ?? "")_\(draft?.id ?? "")"
        case .detail(let tx, let edit, let refund): return "detail_\(tx.uid)_\(edit)_\(refund)"
        case .templates: return "templates"
        case .recurring: return "recurring"
        case .trash: return "trash"
        case .customCategories: return "custom_categories"
        case .paymentMethods: return "payment_methods"
        case .tagManagement: return "tag_management"
        case .scanReceipt(let token, _, _): return "scan_receipt_\(token.uuidString)"
        case .quickCapture(let sessionId): return "quick_capture_\(sessionId.uuidString)"
        case .autoAccountingBatch: return "auto_accounting_batch"
        case .autoAccountingSettings: return "auto_accounting_settings"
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
    let syncScheduler: SyncScheduler
    let autoAccountingCoordinator: AutoAccountingCoordinator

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
    private let captureCoordinator = CaptureCoordinator.shared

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
                        },
                        onOpenTrash: { activeSheet = .trash },
                        onCopyTransaction: { activeSheet = .record(.manual, copy: $0) },
                        onSelectTransaction: { tx, edit in
                            activeSheet = .detail(tx, initialEdit: edit, initialRefund: false)
                        },
                        onRequestRefund: { tx in
                            activeSheet = .detail(tx, initialEdit: false, initialRefund: true)
                        },
                        autoAccountingCoordinator: autoAccountingCoordinator,
                        onOpenAutoAccountingBatch: {
                            autoAccountingCoordinator.presentBatchSheetManually()
                            activeSheet = .autoAccountingBatch
                        },
                        onOpenAutoAccountingSettings: {
                            activeSheet = .autoAccountingSettings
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
                        syncScheduler: syncScheduler,
                        autoAccountingCoordinator: autoAccountingCoordinator,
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
                        },
                        onTriggerQuickCapture: { input in
                            triggerQuickCapture(input)
                        },
                        onOpenAutoAccountingBatch: {
                            autoAccountingCoordinator.presentBatchSheetManually()
                            activeSheet = .autoAccountingBatch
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
                    controller: bottomBarController
                )
            }
            .animation(reduceMotion ? nil : .snappy, value: ledgerStore.toastMessage?.id)
        }
        .environment(\.quickEntryActions, QuickEntryActions(
            position: preferencesStore.quickEntryPosition,
            record: { activeSheet = .record(.manual) },
            photo: { showQuickPhotoPicker = true },
            camera: { activeSheet = .scanReceipt(autoOpenCamera: true) },
            scan: { activeSheet = .scanReceipt() },
            templates: { activeSheet = .templates },
            loan: { activeSheet = .record(.loan) },
            importBills: { activeSheet = .importBills }
        ))
        .onChange(of: preferencesStore.collapseNavigationOnScroll, initial: true) { _, enabled in
            bottomBarController.setAutomaticCollapse(enabled)
        }
        .onChange(of: selectedTab) { _, tab in
            bottomBarController.onTabChanged(to: tab)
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
        .sheet(item: $activeSheet, onDismiss: {
            handleSheetDismissed()
        }) { sheet in
            sheetView(for: sheet)
        }
        .onChange(of: captureCoordinator.activeSession?.id) { _, newId in
            guard let newId else { return }
            if activeSheet == nil {
                activeSheet = .quickCapture(sessionId: newId)
            }
        }
        .onChange(of: autoAccountingCoordinator.shouldAutoPresentBatchSheet) { _, shouldPresent in
            guard shouldPresent, !autoAccountingCoordinator.pendingTasks.isEmpty else { return }
            // 不抢占其他正在进行中的弹窗或编辑界面，待其关闭后由 handleSheetDismissed 平滑承接
            if activeSheet == nil {
                activeSheet = .autoAccountingBatch
            }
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
            } else if let existingSessionId = captureCoordinator.activeSession?.id, activeSheet == nil {
                activeSheet = .quickCapture(sessionId: existingSessionId)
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
        case .record(let mode, let copy, let prefillDraft, let prefillDedupKey, let rememberRule):
            RecordEntrySheet(
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                initialMode: mode,
                copy: copy,
                defaultDate: defaultDateForSelectedMonth(),
                prefillDraft: prefillDraft,
                prefillDedupKey: prefillDedupKey,
                rememberMerchantCategoryOnSave: rememberRule
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)

        case .detail(let tx, let edit, let refund):
            TransactionDetailSheet(
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                transaction: tx,
                initialEditing: edit,
                initialRefundMode: refund,
                syncScheduler: syncScheduler,
                autoAccountingCoordinator: autoAccountingCoordinator
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)

        case .templates:
            QuickTemplatesSheet(ledgerStore: ledgerStore, preferences: preferencesStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)

        case .recurring:
            NavigationStack {
                RecurringSubscriptionsView(
                    ledgerStore: ledgerStore,
                    preferences: preferencesStore,
                    isPresentedInSheet: true
                )
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)

        case .trash:
            NavigationStack {
                BillTrashView(
                    ledgerStore: ledgerStore,
                    preferences: preferencesStore,
                    isPresentedInSheet: true
                )
            }
            .presentationDetents([.large])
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

        case .quickCapture:
            QuickCaptureConfirmSheet(
                coordinator: captureCoordinator,
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                aiConfigStore: aiConfigStore,
                onEditMore: { draft, dedupKey, rememberRule in
                    captureCoordinator.cancelAndCleanup()
                    activeSheet = .record(
                        .manual,
                        prefillDraft: draft,
                        prefillDedupKey: dedupKey,
                        rememberMerchantRule: rememberRule
                    )
                },
                onOpenManualEntry: {
                    activeSheet = .record(.manual)
                },
                onOpenAiSettings: {
                    activeSheet = .aiSettings
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)

        case .autoAccountingBatch:
            AutoAccountingBatchConfirmSheet(
                coordinator: autoAccountingCoordinator,
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                aiConfigStore: aiConfigStore,
                onOpenManualEntry: {
                    activeSheet = .record(.manual)
                },
                onOpenAiSettings: {
                    activeSheet = .aiSettings
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)

        case .autoAccountingSettings:
            NavigationStack {
                AutoAccountingSettingsView(
                    coordinator: autoAccountingCoordinator,
                    ledgerStore: ledgerStore,
                    preferences: preferencesStore,
                    aiConfigStore: aiConfigStore,
                    onOpenAiSettings: {
                        activeSheet = .aiSettings
                    },
                    onOpenBatchConfirm: {
                        autoAccountingCoordinator.presentBatchSheetManually()
                        activeSheet = .autoAccountingBatch
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            activeSheet = nil
                        }
                    }
                }
            }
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
        if captureCoordinator.handleIncomingURL(
            url,
            isAnotherSheetPresented: isNonCaptureSheetPresented,
            ledgerStore: ledgerStore,
            preferences: preferencesStore,
            aiConfigStore: aiConfigStore
        ) {
            if !isNonCaptureSheetPresented,
               let sessionId = captureCoordinator.activeSession?.id,
               activeSheet == nil {
                activeSheet = .quickCapture(sessionId: sessionId)
            }
            return
        }
        switch url.host?.lowercased() {
        case "record": applyRoute(.quickRecord)
        case "scan": applyRoute(.quickScan)
        case "budget": applyRoute(.budget)
        case "loans": applyRoute(.loans)
        case "templates": applyRoute(.templates)
        case "recurring": applyRoute(.recurring)
        default: break
        }
    }

    private var isNonCaptureSheetPresented: Bool {
        guard let activeSheet else { return false }
        if case .quickCapture = activeSheet { return false }
        return true
    }

    private func triggerQuickCapture(_ input: CaptureInput) {
        captureCoordinator.submit(
            input: input,
            isAnotherSheetPresented: isNonCaptureSheetPresented,
            ledgerStore: ledgerStore,
            preferences: preferencesStore,
            aiConfigStore: aiConfigStore
        )
        if !isNonCaptureSheetPresented, let sessionId = captureCoordinator.activeSession?.id {
            activeSheet = .quickCapture(sessionId: sessionId)
        }
    }

    private func handleSheetDismissed() {
        // 若用户下拉关闭了快捷记账确认页，清理临时会话
        if captureCoordinator.activeSession != nil, activeSheet == nil {
            captureCoordinator.cancelAndCleanup()
        }
        // 如果用户正在编辑其他表单期间收到了快捷记账请求，表单关闭后平滑承接排队请求
        if captureCoordinator.queuedInput != nil, activeSheet == nil {
            captureCoordinator.acceptQueuedInput(
                ledgerStore: ledgerStore,
                preferences: preferencesStore,
                aiConfigStore: aiConfigStore
            )
            if let nextId = captureCoordinator.activeSession?.id {
                activeSheet = .quickCapture(sessionId: nextId)
                return
            }
        }
        // 如果其他弹窗期间后台完成了自动记账识别，待弹窗关闭后再平滑展示批量确认面板
        if autoAccountingCoordinator.shouldAutoPresentBatchSheet,
           !autoAccountingCoordinator.pendingTasks.isEmpty,
           activeSheet == nil {
            activeSheet = .autoAccountingBatch
        }
    }

    private func applyRoute(_ route: AppNavigationRouter.PendingRoute) {
        switch route {
        case .quickRecord:
            activeSheet = .record(.manual)
        case .quickScan:
            activeSheet = .scanReceipt()
        case .quickCapture(let input):
            triggerQuickCapture(input)
        case .budget:
            budgetSubTab = .budget
            selectedTab = .budget
        case .loans:
            budgetSubTab = .loans
            selectedTab = .budget
        case .templates:
            activeSheet = .templates
        case .recurring:
            activeSheet = .recurring
        }
    }
}
