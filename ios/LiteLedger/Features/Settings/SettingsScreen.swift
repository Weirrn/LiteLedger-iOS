import SwiftUI
import UniformTypeIdentifiers

struct SettingsScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.dynamicTypeSize) private var typeSize
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let themeStore: ThemeStore
    let onOpenAiSettings: () -> Void
    let onOpenCustomCategories: () -> Void
    let onOpenPaymentMethods: () -> Void
    let onOpenTagManagement: () -> Void
    let onOpenQuickTemplates: () -> Void
    let onOpenRecurring: () -> Void
    let onOpenBillImport: () -> Void

    @State private var exportDocument: LedgerExportDocument?
    @State private var exportContentType: UTType = .json
    @State private var exportDefaultName: String = "LiteLedger_Backup.json"
    @State private var showExporter = false

    @State private var showImporter = false
    @State private var pendingImportJson: String?
    @State private var pendingImportPreview: BackupPreview?
    @State private var showClearConfirm = false
    @State private var showDemoConfirm = false

    var body: some View {
        @Bindable var theme = themeStore
        @Bindable var prefs = preferences

        List {
            Section("外观与隐私") {
                Picker("外观模式", selection: $theme.appearanceMode) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("主题色")
                        .font(.subheadline)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: typeSize.isAccessibilitySize ? 2 : 5), spacing: 12) {
                        ForEach(BrandThemeSeed.allCases) { seed in
                            let isSelected = theme.brandSeed == seed
                            Button {
                                theme.brandSeed = seed
                            } label: {
                                VStack(spacing: 4) {
                                    ZStack {
                                        Circle()
                                            .fill(seed.accent(for: colorScheme).gradient)
                                            .frame(width: 34, height: 34)
                                            .padding(4)
                                            .overlay {
                                                if isSelected {
                                                    Circle().strokeBorder(seed.accent(for: colorScheme), lineWidth: 2)
                                                }
                                            }
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                                        }
                                    }
                                    Text(seed.label)
                                        .font(.caption2)
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(seed.label)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 4)

                Toggle("隐藏金额", isOn: Binding(
                    get: { prefs.privacyBlurEnabled },
                    set: { newValue in
                        prefs.privacyBlurEnabled = newValue
                        ledgerStore.syncWidgetSnapshot()
                    }
                ))
            }

            Section("智能识图与自动化") {
                Button(action: onOpenAiSettings) {
                    Label("AI 与识图", systemImage: "sparkles")
                }
                .foregroundStyle(.primary)

                Toggle("周期账单自动入账", isOn: $prefs.recurringAutoPost)

                Button(action: onOpenRecurring) {
                    HStack {
                        Label("周期固定账单", systemImage: "calendar.badge.clock")
                        Spacer()
                        Text("\(ledgerStore.recurringRules.count) 条")
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
            }

            Section("自定义管理") {
                Button(action: onOpenCustomCategories) {
                    HStack {
                        Label("自定义分类", systemImage: "square.grid.2x2")
                        Spacer()
                        Text("\(preferences.customCategories.count)")
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)

                Button(action: onOpenPaymentMethods) {
                    HStack {
                        Label("支付方式标签", systemImage: "creditcard")
                        Spacer()
                        Text("\(preferences.paymentMethods.count)")
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)

                Button(action: onOpenTagManagement) {
                    HStack {
                        Label("账单标签管理", systemImage: "tag")
                        Spacer()
                        Text("\(preferences.billTags.count)")
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)

                Button(action: onOpenQuickTemplates) {
                    HStack {
                        Label("高频快记模板", systemImage: "bolt.fill")
                        Spacer()
                        Text("\(preferences.quickTemplates.count)")
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
            }

            Section {
                Button(action: onOpenBillImport) {
                    Label("导入微信 / 支付宝账单", systemImage: "tray.and.arrow.down")
                }

                Button {
                    prepareJsonBackupExport()
                } label: {
                    Label("导出完整备份（JSON）", systemImage: "square.and.arrow.up")
                }

                Button {
                    showImporter = true
                } label: {
                    Label("从备份恢复", systemImage: "square.and.arrow.down")
                }

                Button {
                    prepareCsvExport()
                } label: {
                    Label("导出账单明细（CSV）", systemImage: "tablecells")
                }
            } header: {
                Text("数据与备份")
            } footer: {
                Text("可恢复来自轻记 iOS 或 Android 的 JSON 备份。重复导入时按记录 ID 去重。")
            }

            Section("体验与重置") {
                Button {
                    showDemoConfirm = true
                } label: {
                    Label("导入演示数据", systemImage: "wand.and.stars")
                }

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清空全部账本数据", systemImage: "trash")
                }
            }

            Section("关于轻记") {
                HStack {
                    Text("版本")
                    Spacer()
                    Text("1.0.0 (iOS 原生版)")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("当前记录")
                    Spacer()
                    Text("\(ledgerStore.transactions.count) 笔流水 · \(ledgerStore.loans.count) 笔借还")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportDefaultName
        ) { result in
            switch result {
            case .success:
                ledgerStore.showToast("导出成功")
            case .failure(let error):
                ledgerStore.showToast("导出失败：\(error.localizedDescription)")
            }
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

    private func prepareJsonBackupExport() {
        do {
            let json = try BackupManager.buildBackupJson(
                transactions: ledgerStore.transactions,
                loans: ledgerStore.loans,
                budgets: ledgerStore.budgets,
                recurringRules: ledgerStore.recurringRules,
                customCategories: preferences.customCategories,
                paymentMethods: preferences.paymentMethods,
                quickTemplates: preferences.quickTemplates
            )
            exportDocument = LedgerExportDocument(data: Data(json.utf8))
            exportContentType = .json
            exportDefaultName = "LiteLedger_完整备份_\(Formatters.formatDateKey(date: Date())).json"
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
