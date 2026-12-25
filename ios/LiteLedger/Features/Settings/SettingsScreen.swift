import SwiftUI
import UniformTypeIdentifiers

struct SettingsScreen: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let themeStore: ThemeStore
    let aiConfigStore: AiConfigStore
    let syncScheduler: SyncScheduler
    let autoAccountingCoordinator: AutoAccountingCoordinator
    let onOpenAiSettings: () -> Void
    let onOpenCustomCategories: () -> Void
    let onOpenPaymentMethods: () -> Void
    let onOpenTagManagement: () -> Void
    let onOpenQuickTemplates: () -> Void
    let onOpenRecurring: () -> Void
    let onOpenBillImport: () -> Void
    let onOpenLoans: () -> Void
    let onTriggerQuickCapture: (CaptureInput) -> Void
    let onOpenAutoAccountingBatch: () -> Void

    @State private var exportDocument: LedgerExportDocument?
    @State private var exportContentType: UTType = .json
    @State private var exportDefaultName: String = "LiteLedger_Backup.json"
    @State private var isExportingJsonBackup = false
    @State private var showExporter = false

    @State private var showImporter = false
    @State private var pendingImportJson: String?
    @State private var pendingImportPreview: BackupPreview?
    @State private var showClearConfirm = false
    @State private var showDemoConfirm = false
    @State private var headerScroll = HeaderScrollState()

    private var openLoanCount: Int {
        ledgerStore.loans.filter { $0.status == .open }.count
    }

    private var recognitionBadgeText: String {
        let cfg = aiConfigStore.config
        if cfg.recognitionMode == .offlineOnly {
            return "纯离线 OCR"
        }
        let hasKey = aiConfigStore.hasApiKey(for: cfg.activeProvider)
        if hasKey && (cfg.recognitionMode == .cloudAI || cfg.cloudAiEnabled) {
            return "云端 AI"
        }
        return "本地 OCR"
    }

    private var autoAccountingTrailingInfo: (text: String?, badge: String?) {
        let pending = autoAccountingCoordinator.pendingTasks.count
        if pending > 0 {
            return (nil, "\(pending) 笔待入账")
        }
        if autoAccountingCoordinator.settings.isEnabled && autoAccountingCoordinator.authorizationStatus.needsAttention {
            return (nil, autoAccountingCoordinator.authorizationStatus.label)
        }
        if autoAccountingCoordinator.settings.isEnabled && autoAccountingCoordinator.authorizationStatus == .authorized {
            return ("已开启", nil)
        }
        return ("未开启", nil)
    }

    var body: some View {
        @Bindable var prefs = preferences

        List {
            // 1. 账本状态名片（仅在实际完成备份后显示最近备份时间）
            Section {
                ledgerProfileCard
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .listRowBackground(SummaryBackground())

            // 2. 快捷记账（含自动记账、识图配置、iOS 快捷指令与操作按钮、高频模板）
            Section("快捷记账") {
                NavigationLink {
                    AutoAccountingSettingsView(
                        coordinator: autoAccountingCoordinator,
                        ledgerStore: ledgerStore,
                        preferences: preferences,
                        aiConfigStore: aiConfigStore,
                        onOpenAiSettings: onOpenAiSettings,
                        onOpenBatchConfirm: onOpenAutoAccountingBatch
                    )
                } label: {
                    let info = autoAccountingTrailingInfo
                    SettingsActionRow(
                        icon: "viewfinder.circle.fill",
                        iconColor: .teal,
                        title: "自动记账",
                        subtitle: "双击背面截屏存文件夹 · 后台识别批量入账",
                        trailingText: info.text,
                        trailingBadge: info.badge,
                        showChevron: false
                    )
                }

                Button(action: onOpenAiSettings) {
                    SettingsActionRow(
                        icon: "sparkles",
                        iconColor: .purple,
                        title: "AI 与识图",
                        subtitle: "本地 OCR 与云端增强",
                        trailingBadge: recognitionBadgeText
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    QuickCaptureSettingsView(
                        ledgerStore: ledgerStore,
                        preferences: preferences,
                        aiConfigStore: aiConfigStore,
                        onOpenAiSettings: onOpenAiSettings,
                        onTriggerCapture: onTriggerQuickCapture
                    )
                } label: {
                    SettingsActionRow(
                        icon: "bolt.circle.fill",
                        iconColor: .indigo,
                        title: "快捷记账",
                        subtitle: "轻点背面截屏识账、LiveContainer 与规则",
                        trailingText: preferences.merchantCategoryRules.isEmpty ? nil : "\(preferences.merchantCategoryRules.count) 条规则",
                        showChevron: false
                    )
                }

                Button(action: onOpenQuickTemplates) {
                    SettingsActionRow(
                        icon: "bolt.fill",
                        iconColor: .orange,
                        title: "高频快记模板",
                        trailingText: "\(preferences.quickTemplates.count)"
                    )
                }
                .buttonStyle(.plain)
            }

            // 3. 自动化与周期订阅
            Section("自动化") {
                let recurringCost = RecurringScheduleEngine.computeCostSummary(
                    rules: ledgerStore.recurringRules,
                    pendingItems: ledgerStore.pendingRecurringItems
                )
                let pendingCount = ledgerStore.pendingRecurringItems.count
                NavigationLink {
                    RecurringSubscriptionsView(
                        ledgerStore: ledgerStore,
                        preferences: preferences
                    )
                } label: {
                    SettingsActionRow(
                        icon: "calendar.badge.clock",
                        iconColor: .cyan,
                        title: "周期与订阅",
                        subtitle: recurringCost.activeCount > 0
                            ? "每月固定 \(Formatters.formatCompactYuan(cents: recurringCost.monthlyFixedCents, privacyBlur: preferences.privacyBlurEnabled)) · \(recurringCost.activeCount) 项生效"
                            : "管理固定支出、扣费提醒与待确认",
                        trailingText: pendingCount == 0 ? "\(ledgerStore.recurringRules.count) 条" : nil,
                        trailingBadge: pendingCount > 0 ? "\(pendingCount) 项待确认" : nil,
                        showChevron: false
                    )
                }
            }

            // 4. 账本管理
            Section("账本管理") {
                Button(action: onOpenCustomCategories) {
                    SettingsActionRow(
                        icon: "square.grid.2x2.fill",
                        iconColor: .mint,
                        title: "自定义分类",
                        trailingText: "\(preferences.customCategories.count)"
                    )
                }
                .buttonStyle(.plain)

                Button(action: onOpenPaymentMethods) {
                    SettingsActionRow(
                        icon: "creditcard.fill",
                        iconColor: .blue,
                        title: "支付方式与资金来源"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    MerchantAliasesView(store: ledgerStore, preferences: preferences)
                } label: {
                    SettingsActionRow(
                        icon: "storefront.fill",
                        iconColor: .orange,
                        title: "商家别名",
                        trailingText: "\(preferences.merchantAliases.count)",
                        showChevron: false
                    )
                }

                Button(action: onOpenTagManagement) {
                    SettingsActionRow(
                        icon: "tag.fill",
                        iconColor: .pink,
                        title: "账单标签",
                        trailingText: "\(preferences.billTags.count)"
                    )
                }
                .buttonStyle(.plain)

                Button(action: onOpenLoans) {
                    SettingsActionRow(
                        icon: "arrow.left.arrow.right",
                        iconColor: financeColors.loan,
                        title: "借还往来",
                        trailingText: openLoanCount > 0 ? "\(openLoanCount) 笔待结" : "\(ledgerStore.loans.count) 笔"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    BillTrashView(
                        ledgerStore: ledgerStore,
                        preferences: preferences
                    )
                } label: {
                    SettingsActionRow(
                        icon: "trash.fill",
                        iconColor: .orange,
                        title: "最近删除",
                        subtitle: "暂存 \(LedgerStore.trashRetentionDays) 天，支持随时恢复",
                        trailingText: ledgerStore.trashedTransactions.isEmpty ? "空" : "\(ledgerStore.trashedTransactions.count) 笔",
                        showChevron: false
                    )
                }
            }

            // 5. 外观与交互（主题色与深浅模式收进二级页，释放首屏空间）
            Section("外观与交互") {
                NavigationLink {
                    AppearanceSettingsView(themeStore: themeStore, preferences: preferences)
                } label: {
                    SettingsActionRow(
                        icon: "paintpalette.fill",
                        iconColor: themeStore.brandSeed.lightAccent,
                        title: "外观与交互",
                        trailingText: "\(themeStore.brandSeed.label) · \(themeStore.appearanceMode.label)",
                        showChevron: false
                    )
                }
            }

            // 6. 隐私与安全
            Section("隐私与安全") {
                Toggle(isOn: Binding(
                    get: { prefs.privacyBlurEnabled },
                    set: { newValue in
                        prefs.privacyBlurEnabled = newValue
                        ledgerStore.syncWidgetSnapshot()
                    }
                )) {
                    SettingsToggleLabel(
                        icon: "eye.slash.fill",
                        iconColor: .indigo,
                        title: "隐藏金额",
                        subtitle: "遮挡金额与图表，同步桌面小组件"
                    )
                }
            }

            // 7. 数据管理（云同步与本地备份导入导出）
            Section {
                NavigationLink {
                    CloudSyncSettingsView(
                        syncScheduler: syncScheduler,
                        preferences: preferences
                    )
                } label: {
                    SettingsActionRow(
                        icon: "icloud.fill",
                        iconColor: .blue,
                        title: "云同步（WebDAV）",
                        subtitle: syncScheduler.stateSnapshot.isSyncEnabled
                            ? (syncScheduler.stateSnapshot.serverBaseUrl.lowercased().contains("jianguoyun.com") ? "坚果云多设备双向同步" : "自定义 WebDAV 多设备同步")
                            : "坚果云或自建 WebDAV 无感同步",
                        trailingText: syncScheduler.unresolvedConflicts.isEmpty ? syncScheduler.statusSummaryText : nil,
                        trailingBadge: syncScheduler.unresolvedConflicts.isEmpty ? nil : "\(syncScheduler.unresolvedConflicts.count) 项冲突",
                        showChevron: false
                    )
                }

                Button(action: onOpenBillImport) {
                    SettingsActionRow(
                        icon: "tray.and.arrow.down.fill",
                        iconColor: .teal,
                        title: "导入微信 / 支付宝账单",
                        subtitle: "支持 CSV / XLSX 自动识别"
                    )
                }
                .buttonStyle(.plain)

                Button {
                    prepareJsonBackupExport()
                } label: {
                    SettingsActionRow(
                        icon: "square.and.arrow.up.fill",
                        iconColor: .gray,
                        title: "导出完整备份（JSON）"
                    )
                }
                .buttonStyle(.plain)

                Button {
                    showImporter = true
                } label: {
                    SettingsActionRow(
                        icon: "square.and.arrow.down.fill",
                        iconColor: .gray,
                        title: "从备份恢复（JSON）"
                    )
                }
                .buttonStyle(.plain)

                Button {
                    prepareCsvExport()
                } label: {
                    SettingsActionRow(
                        icon: "tablecells.fill",
                        iconColor: .gray,
                        title: "导出账单明细（CSV）"
                    )
                }
                .buttonStyle(.plain)
            } header: {
                Text("数据管理")
            } footer: {
                Text("可恢复来自轻记 iOS 或 Android 的 Schema v4 JSON 备份。重复导入时按记录 ID 自动去重。")
            }

            // 8. 数据维护与关于
            Section {
                Button {
                    showDemoConfirm = true
                } label: {
                    SettingsActionRow(
                        icon: "wand.and.stars",
                        iconColor: .orange,
                        title: "导入演示数据"
                    )
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "trash.fill", color: .red)
                        Text("清空全部账本数据")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.red)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } header: {
                Text("数据维护")
            }

            Section {
                LabeledContent("版本", value: "1.0.0 (iOS 原生版)")
                    .font(.subheadline)
            } header: {
                Text("关于")
            } footer: {
                Text("轻记 LiteLedger · 本地优先，所有账本数据仅保存在你的设备中。")
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 6)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .observeBottomBarScroll(for: .settings)
        .observeHeaderScroll($headerScroll)
        .adaptiveHeader(scrolled: headerScroll.isScrolled) {
            Text("设置")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: LedgerBarLayout.hitHeight, alignment: .leading)
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportDefaultName
        ) { result in
            switch result {
            case .success:
                if isExportingJsonBackup {
                    preferences.lastBackupDate = Date()
                }
                ledgerStore.showToast("导出成功")
            case .failure(let error):
                ledgerStore.showToast("导出失败：\(error.localizedDescription)")
            }
            isExportingJsonBackup = false
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleImportFileSelection(result)
        }
        .alert("确认导入备份？", isPresented: Binding(
            get: { pendingImportPreview != nil },
            set: { if !$0 { pendingImportPreview = nil; pendingImportJson = nil } }
        )) {
            Button("取消", role: .cancel) {
                pendingImportPreview = nil
                pendingImportJson = nil
            }
            Button("确认恢复") {
                if let raw = pendingImportJson {
                    performBackupImport(raw)
                }
                pendingImportPreview = nil
                pendingImportJson = nil
            }
        } message: {
            if let p = pendingImportPreview {
                Text("Schema v\(p.schemaVersion)：包含 \(p.transactionCount) 笔流水、\(p.budgetCount) 项预算、\(p.loanCount) 笔借还、\(p.recurringCount) 条周期规则。已存在记录将自动跳过。")
            }
        }
        .alert("导入演示数据？", isPresented: $showDemoConfirm) {
            Button("取消", role: .cancel) {}
            Button("导入") {
                ledgerStore.loadDemoData()
            }
        } message: {
            Text("将在当前账本中追加示例预算、消费、退款、借还及周期规则，方便快速体验各项功能。")
        }
        .alert("清空全部账本数据？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清空", role: .destructive) {
                ledgerStore.clearAllData()
            }
        } message: {
            Text("此操作不可恢复，建议先导出完整 JSON 备份。")
        }
    }

    // MARK: - 顶部账本名片

    private var ledgerProfileCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(themeStore.brandSeed.lightAccent.gradient)
                        .frame(width: 40, height: 40)
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("轻记 LiteLedger")
                        .font(.headline)
                    Text("\(ledgerStore.transactions.count) 笔流水 · \(ledgerStore.loans.count) 笔借还")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }

            if syncScheduler.stateSnapshot.isSyncEnabled {
                Divider()
                NavigationLink {
                    CloudSyncSettingsView(
                        syncScheduler: syncScheduler,
                        preferences: preferences
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: syncScheduler.unresolvedConflicts.isEmpty ? "checkmark.icloud" : "exclamationmark.icloud")
                            .foregroundStyle(syncScheduler.unresolvedConflicts.isEmpty ? accent : financeColors.budgetWarning)
                        Text(cloudSyncProfileLine)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if let backupDate = preferences.lastBackupDate {
                Divider()
                Button {
                    prepareJsonBackupExport()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.icloud")
                            .foregroundStyle(accent)
                        Text("最近备份于\(formatBackupDate(backupDate))")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var cloudSyncProfileLine: String {
        if !syncScheduler.unresolvedConflicts.isEmpty {
            return "云同步有 \(syncScheduler.unresolvedConflicts.count) 项冲突待确认"
        }
        switch syncScheduler.phase {
        case .syncing(let text):
            return text
        case .authRequired:
            return "云同步密码已失效，请重新验证"
        case .rateLimited:
            return "云同步限流冷却中"
        case .error:
            return "云同步遇到问题，轻点查看"
        case .idle, .disconnected:
            if syncScheduler.stateSnapshot.lastSyncAtMs > 0 {
                let d = Date(timeIntervalSince1970: Double(syncScheduler.stateSnapshot.lastSyncAtMs) / 1000.0)
                return "最近同步于\(formatBackupDate(d))"
            }
            return "云同步已开启"
        }
    }

    private func formatBackupDate(_ date: Date) -> String {
        let cal = Calendar.current
        let timeText = Formatters.formatTime(date: date)
        if cal.isDateInToday(date) {
            return "今天 \(timeText)"
        }
        if cal.isDateInYesterday(date) {
            return "昨天 \(timeText)"
        }
        return Formatters.formatShortDateTime(date: date)
    }

    // MARK: - 导入导出操作

    private func prepareJsonBackupExport() {
        do {
            let json = try BackupManager.buildBackupJson(
                transactions: ledgerStore.transactions,
                loans: ledgerStore.loans,
                budgets: ledgerStore.budgets,
                recurringRules: ledgerStore.recurringRules,
                customCategories: preferences.customCategories,
                paymentMethods: preferences.paymentMethods,
                quickTemplates: preferences.quickTemplates,
                fundingSources: preferences.fundingSources,
                merchantAliases: preferences.merchantAliases
            )
            exportDocument = LedgerExportDocument(data: Data(json.utf8))
            exportContentType = .json
            exportDefaultName = "LiteLedger_完整备份_\(Formatters.formatDateKey(date: Date())).json"
            isExportingJsonBackup = true
            showExporter = true
        } catch {
            ledgerStore.showToast("生成备份失败：\(error.localizedDescription)")
        }
    }

    private func prepareCsvExport() {
        let data = CsvExporter.buildCsvData(
            transactions: ledgerStore.transactions,
            customCategories: preferences.customCategories
        )
        exportDocument = LedgerExportDocument(data: data)
        exportContentType = .commaSeparatedText
        exportDefaultName = "LiteLedger_账单_\(Formatters.formatDateKey(date: Date())).csv"
        isExportingJsonBackup = false
        showExporter = true
    }

    private func handleImportFileSelection(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                ledgerStore.showToast("无法读取备份文件编码")
                return
            }
            let preview = try BackupManager.parsePreview(jsonText: text)
            pendingImportJson = text
            pendingImportPreview = preview
        } catch {
            ledgerStore.showToast("读取备份失败：\(error.localizedDescription)")
        }
    }

    private func performBackupImport(_ jsonText: String) {
        do {
            let res = try BackupManager.importIdempotently(jsonText: jsonText, into: ledgerStore)
            let extra = res.migratedItems.isEmpty ? "" : "（含 \(res.migratedItems.count) 笔旧分类/支付方式自动映射）"
            ledgerStore.showToast("已恢复 \(res.addedTransactions) 笔流水、\(res.upsertedBudgets) 项预算\(extra)")
        } catch {
            ledgerStore.showToast("恢复失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 独立二级页：外观与交互

private struct AppearanceSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    let themeStore: ThemeStore
    let preferences: PreferencesStore
    @Environment(\.quickEntryActions) private var actions
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var theme = themeStore
        @Bindable var prefs = preferences

        List {
            Section("快捷记账位置") {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(QuickEntryPosition.allCases, id: \.self) { position in
                        let selected = position == prefs.quickEntryPosition
                        Button {
                            prefs.quickEntryPosition = position
                        } label: {
                            EntryPositionPreview(position: position, selected: selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: prefs.quickEntryPosition)
                .sensoryFeedback(.selection, trigger: prefs.quickEntryPosition)
                Toggle(isOn: $prefs.collapseNavigationOnScroll) {
                    SettingsToggleLabel(icon: "arrow.up.and.down", iconColor: accent,
                                        title: "滚动时收起导航栏", subtitle: "浏览内容时自动缩小底部导航栏")
                }
            }

            Section("深浅模式") {
                Picker("外观模式", selection: $theme.appearanceMode) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.vertical, 2)
            }

            Section("主题色") {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 5),
                    spacing: 12
                ) {
                    ForEach(BrandThemeSeed.allCases) { seed in
                        let isSelected = theme.brandSeed == seed
                        let swatchColor = seed.accent(for: colorScheme)
                        Button {
                            theme.brandSeed = seed
                        } label: {
                            VStack(spacing: 6) {
                                ZStack {
                                    Circle()
                                        .fill(swatchColor.gradient)
                                        .frame(width: 34, height: 34)
                                        .padding(4)
                                        .overlay {
                                            if isSelected {
                                                Circle().strokeBorder(swatchColor, lineWidth: 2)
                                            }
                                        }
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                                    }
                                }
                                Text(seed.label)
                                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? swatchColor.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(seed.label)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .listStyle(.insetGrouped)
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let actions, actions.position == .top { QuickEntryBar(actions: actions) }
            }
        }
        .navigationTitle("外观与交互")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct EntryPositionPreview: View {
    let position: QuickEntryPosition
    let selected: Bool
    @Environment(\.ledgerAccent) private var accent

    private var pill: some View {
        HStack(spacing: 3) {
            Image(systemName: "photo")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(.primary)
            ZStack {
                Circle().fill(accent).frame(width: 12, height: 12)
                Image(systemName: "plus")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, 2)
        .frame(height: 16)
        .background(.quaternary, in: Capsule())
    }

    var body: some View {
        VStack(spacing: 7) {
            VStack(spacing: 9) {
                HStack {
                    Capsule().fill(.secondary.opacity(0.45)).frame(width: 24, height: 4)
                    Spacer(minLength: 2)
                    if position == .top { pill }
                }.frame(height: 16)
                RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.13)).frame(height: 24)
                HStack(spacing: 4) {
                    HStack(spacing: 0) {
                        ForEach(AppTab.allCases) { tab in
                            Circle().fill(tab == .ledger ? accent : Color.secondary.opacity(0.5))
                                .frame(width: 5, height: 5).frame(maxWidth: .infinity)
                        }
                    }.frame(height: 16).background(.quaternary, in: Capsule())
                    if position == .bottom { pill }
                }
            }
            .padding(7)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 11))
            .accessibilityHidden(true)
            Text(position == .bottom ? "底部快捷" : "顶部快捷")
                .font(.subheadline.weight(.semibold))
            Text(position == .bottom ? "单手操作，快速录入" : "底部简洁，集中操作")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(8).frame(maxWidth: .infinity)
        .background(accent.opacity(selected ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(selected ? accent : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 设置行统一视觉组件

private struct SettingsIconBadge: View {
    let systemImage: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.gradient)
                .frame(width: 28, height: 28)
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
        }
        .accessibilityHidden(true)
    }
}

private struct SettingsActionRow: View {
    @Environment(\.ledgerAccent) private var accent

    let icon: String
    let iconColor: Color
    let title: String
    var subtitle: String? = nil
    var trailingText: String? = nil
    var trailingBadge: String? = nil
    var showChevron: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(systemImage: icon, color: iconColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailingBadge {
                Text(trailingBadge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.13), in: Capsule())
                    .foregroundStyle(accent)
            }
            if let trailingText {
                Text(trailingText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

private struct SettingsToggleLabel: View {
    let icon: String
    let iconColor: Color
    let title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(systemImage: icon, color: iconColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
