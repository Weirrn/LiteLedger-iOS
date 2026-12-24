import SwiftUI

/// 独立云备份列表与三模式恢复页（单笔恢复 / 合并备份 / 整本 Epoch 恢复）
struct CloudBackupListView: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors

    let syncScheduler: SyncScheduler
    let preferences: PreferencesStore

    @State private var isLoading = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var statusBanner: String?

    @State private var selectedForActions: CloudBackupEntry?
    @State private var pickerEntry: CloudBackupEntry?
    @State private var confirmMergeEntry: CloudBackupEntry?
    @State private var confirmFullRestoreEntry: CloudBackupEntry?

    var body: some View {
        List {
            Section {
                Button {
                    createBackupNow()
                } label: {
                    HStack(spacing: 8) {
                        if isWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "externaldrive.badge.plus")
                        }
                        Text(isWorking ? "正在创建云备份..." : "立即创建一份云备份")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                }
                .ledgerAction()
                .disabled(isWorking)
            } footer: {
                Text("云备份独立保存在 /backups/ 目录，自动保留最近 7 份及近 6 个月每月 1 份，不受日常同步清理影响。")
            }

            if let statusBanner {
                Section {
                    Label(statusBanner, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(financeColors.income)
                }
            }

            if let errorMessage {
                Section {
                    InputWarning(errorMessage)
                }
            }

            Section("历史云备份") {
                if isLoading && syncScheduler.cloudBackups.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("正在读取云端备份列表...")
                            .font(.footnote)
                        Spacer()
                    }
                    .padding(.vertical, 12)
                } else if syncScheduler.cloudBackups.isEmpty {
                    ContentUnavailableView(
                        "暂无云端历史备份",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("点击上方按钮创建第一份独立云备份。")
                    )
                    .padding(.vertical, 12)
                } else {
                    ForEach(syncScheduler.cloudBackups) { entry in
                        Button {
                            selectedForActions = entry
                        } label: {
                            backupRow(entry)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleteEntry(entry)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("云端历史备份")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadList()
        }
        .task {
            await loadList()
        }
        .confirmationDialog(
            "选择恢复方式",
            isPresented: Binding(
                get: { selectedForActions != nil },
                set: { if !$0 { selectedForActions = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let entry = selectedForActions {
                Button("浏览并恢复单条 / 部分账单") {
                    pickerEntry = entry
                    selectedForActions = nil
                }
                Button("合并备份到当前账本（补录缺失项）") {
                    confirmMergeEntry = entry
                    selectedForActions = nil
                }
                Button("将整个账本恢复至此时间点", role: .destructive) {
                    confirmFullRestoreEntry = entry
                    selectedForActions = nil
                }
                Button("取消", role: .cancel) { selectedForActions = nil }
            }
        } message: {
            if let entry = selectedForActions {
                Text("\(formatBackupTime(entry.header.createdAtMs)) · \(entry.header.transactionCount) 笔流水 · 来自 \(entry.header.deviceName)")
            }
        }
        .alert(
            "确认合并历史备份？",
            isPresented: Binding(
                get: { confirmMergeEntry != nil },
                set: { if !$0 { confirmMergeEntry = nil } }
            )
        ) {
            Button("取消", role: .cancel) { confirmMergeEntry = nil }
            Button("确认合并") {
                if let entry = confirmMergeEntry {
                    confirmMergeEntry = nil
                    runMerge(entry)
                }
            }
        } message: {
            Text("本机已有账单会自动跳过，仅补录历史备份中的缺失记录，并同步到其他设备。")
        }
        .alert(
            "确认整本恢复到历史状态？",
            isPresented: Binding(
                get: { confirmFullRestoreEntry != nil },
                set: { if !$0 { confirmFullRestoreEntry = nil } }
            )
        ) {
            Button("取消", role: .cancel) { confirmFullRestoreEntry = nil }
            Button("确认整本恢复", role: .destructive) {
                if let entry = confirmFullRestoreEntry {
                    confirmFullRestoreEntry = nil
                    runFullRestore(entry)
                }
            }
        } message: {
            Text("恢复前会自动在本地创建一份紧急安全备份。恢复后云端将切换至新代际，其他设备同步时会弹出确认并跟随切换，不会把已删数据同步回来。")
        }
        .sheet(item: $pickerEntry) { entry in
            CloudBackupTransactionPickerSheet(
                entry: entry,
                syncScheduler: syncScheduler,
                preferences: preferences
            ) { restoredCount in
                statusBanner = "已从历史备份恢复 \(restoredCount) 笔账单"
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private func backupRow(_ entry: CloudBackupEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(formatBackupTime(entry.header.createdAtMs))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                Spacer()
                if let bytes = entry.sizeBytes {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Text("\(entry.header.transactionCount) 笔流水 · \(entry.header.budgetCount) 项预算 · \(entry.header.loanCount) 笔借还")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            HStack(spacing: 6) {
                Image(systemName: entry.header.platform == "android" ? "smartphone" : "iphone")
                    .font(.caption2)
                Text(entry.header.deviceName)
                if !entry.header.note.isEmpty {
                    Text("· \(entry.header.note)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func formatBackupTime(_ ms: Int64) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        return Formatters.formatFullDateTime(date: d)
    }

    private func loadList() async {
        isLoading = true
        errorMessage = nil
        do {
            try await syncScheduler.refreshCloudBackups()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func createBackupNow() {
        isWorking = true
        errorMessage = nil
        statusBanner = nil
        Task {
            do {
                let entry = try await syncScheduler.createCloudBackup(note: "手动云备份")
                statusBanner = "已创建云备份（共 \(entry.header.transactionCount) 笔流水）"
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func deleteEntry(_ entry: CloudBackupEntry) {
        Task {
            do {
                try await syncScheduler.deleteCloudBackup(entry)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runMerge(_ entry: CloudBackupEntry) {
        isWorking = true
        errorMessage = nil
        statusBanner = nil
        Task {
            do {
                let res = try await syncScheduler.mergeCloudBackup(entry)
                statusBanner = "已合并补录 \(res.addedTransactions) 笔流水、\(res.upsertedBudgets) 项预算"
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func runFullRestore(_ entry: CloudBackupEntry) {
        isWorking = true
        errorMessage = nil
        statusBanner = nil
        Task {
            do {
                let rep = try await syncScheduler.restoreFullCloudBackup(entry)
                statusBanner = "已整本恢复 \(rep.restoredTransactions) 笔流水（已切换至新代际 #\(rep.newEpoch)）"
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}

// MARK: - 单笔 / 部分账单勾选恢复 Sheet

private struct CloudBackupTransactionPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent

    let entry: CloudBackupEntry
    let syncScheduler: SyncScheduler
    let preferences: PreferencesStore
    let onRestored: (Int) -> Void

    @State private var items: [CloudBackupTransactionItem] = []
    @State private var selectedUids: Set<String> = []
    @State private var query: String = ""
    @State private var isLoading = true
    @State private var isRestoring = false
    @State private var errorMessage: String?

    private var filteredItems: [CloudBackupTransactionItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            let cat = CategoryCatalog.byId($0.categoryId, custom: preferences.customCategories).name.lowercased()
            return "\($0.merchant) \($0.transactionContent) \($0.merchantNote) \(cat)".lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView("正在读取备份明细...")
                        Spacer()
                    }
                    .padding(.vertical, 20)
                } else if let errorMessage {
                    InputWarning(errorMessage)
                } else if filteredItems.isEmpty {
                    ContentUnavailableView("没有匹配的账单", systemImage: "magnifyingglass")
                } else {
                    ForEach(filteredItems) { item in
                        let selected = selectedUids.contains(item.uid)
                        let cat = CategoryCatalog.byId(item.categoryId, custom: preferences.customCategories)
                        Button {
                            if selected { selectedUids.remove(item.uid) } else { selectedUids.insert(item.uid) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? accent : .secondary)
                                CategoryIconBadge(category: cat, size: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.merchant.isEmpty ? (item.transactionContent.isEmpty ? cat.name : item.transactionContent) : item.merchant)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if item.existsLocally {
                                            Text("本机已有")
                                                .font(.caption2)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.secondary.opacity(0.14), in: Capsule())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text("\(cat.name) · \(Formatters.formatShortDateTime(date: Date(timeIntervalSince1970: Double(item.timestampMs) / 1000.0)))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Formatters.formatYuan(cents: item.amountCents))
                                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                    .monospacedDigit()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索商家、内容或分类")
            .navigationTitle("选择要恢复的账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRestoring ? "恢复中..." : "恢复(\(selectedUids.count))") {
                        performRestore()
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedUids.isEmpty || isRestoring)
                }
            }
            .task {
                do {
                    items = try await syncScheduler.loadBackupTransactions(entry)
                } catch {
                    errorMessage = error.localizedDescription
                }
                isLoading = false
            }
        }
    }

    private func performRestore() {
        isRestoring = true
        errorMessage = nil
        Task {
            do {
                let res = try await syncScheduler.restoreSelectedTransactions(entry: entry, selectedUids: selectedUids)
                onRestored(res.addedTransactions)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isRestoring = false
        }
    }
}
