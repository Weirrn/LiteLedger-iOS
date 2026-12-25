import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 设置 -> 自动记账配置中心（截图采集、智能识别、识别管理、截图保留与清理、快捷指令教程）
struct AutoAccountingSettingsView: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors

    let coordinator: AutoAccountingCoordinator
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let aiConfigStore: AiConfigStore
    let onOpenAiSettings: () -> Void
    let onOpenBatchConfirm: () -> Void

    @State private var showFolderPicker = false
    @State private var showOneTimeImportPicker = false
    @State private var cleanupPreview: AutoAccountingCleanupPreview?
    @State private var showCleanupConfirm = false
    @State private var folderErrorMessage: String?

    private var aiSummaryText: String {
        let cfg = aiConfigStore.config
        if cfg.recognitionMode == .offlineOnly {
            return "纯离线本地识别"
        }
        if cfg.cloudAiEnabled && aiConfigStore.hasApiKey(for: cfg.activeProvider) {
            return "本地优先 + AI 脱敏辅助"
        }
        return "仅本地 OCR"
    }

    private var storageSizeText: String {
        ByteCountFormatter.string(fromByteCount: coordinator.storageStats.totalBytes, countStyle: .file)
    }

    var body: some View {
        List {
            // 1. 截图采集
            Section {
                Toggle(isOn: Binding(
                    get: { coordinator.settings.isEnabled },
                    set: { newVal in
                        coordinator.updateSettings { $0.isEnabled = newVal }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动识别支付截图")
                            .font(.subheadline.weight(.medium))
                        Text("关闭后不删除已有待处理账单，仅停止自动扫描")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    showFolderPicker = true
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("识别文件夹")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(coordinator.settings.authorizedFolderDisplayHint.isEmpty
                                 ? "点击选择「我的 iPhone」或「iCloud 云盘」中的目录"
                                 : coordinator.settings.authorizedFolderDisplayHint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Text(coordinator.settings.authorizedFolderName.isEmpty ? "选择目录" : "更换")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accent)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack {
                    Text("目录授权状态")
                        .font(.subheadline)
                    Spacer()
                    statusBadge(for: coordinator.authorizationStatus)
                }

                if coordinator.authorizationStatus.needsAttention {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(coordinator.authorizationStatus.guidanceMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button("重新授权文件夹") {
                                showFolderPicker = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("一次性导入目录") {
                                showOneTimeImportPicker = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    coordinator.triggerManualScan(showFeedbackToast: true)
                } label: {
                    HStack {
                        Label("立即扫描", systemImage: "magnifyingglass.circle.fill")
                        Spacer()
                        if coordinator.progress.isActive {
                            ProgressView().controlSize(.small)
                        } else if let last = coordinator.settings.lastScanAt {
                            Text("上次 \(Formatters.formatTime(date: last))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(coordinator.progress.isActive)

                Button {
                    showOneTimeImportPicker = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("手动选择目录一次性扫描", systemImage: "folder.badge.plus")
                        Text("若 LiveContainer 重启后书签失效，可直接点选目录立即导入新截图")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                NavigationLink {
                    AutoAccountingShortcutGuideView()
                } label: {
                    Label("快捷指令配置教程", systemImage: "command.square.fill")
                }
            } header: {
                Text("截图采集")
            } footer: {
                Text("使用系统「文件」App 独立文件夹保存截图，不访问也不污染系统相册。建议创建「我的 iPhone/轻记/待识别」或「iCloud 云盘/轻记/待识别」。")
            }

            // 2. 智能识别
            Section {
                Toggle("进入前台时自动扫描", isOn: Binding(
                    get: { coordinator.settings.autoScanOnForeground },
                    set: { val in coordinator.updateSettings { $0.autoScanOnForeground = val } }
                ))

                Toggle("识别完成后自动弹出确认面板", isOn: Binding(
                    get: { coordinator.settings.autoPresentConfirmSheet },
                    set: { val in coordinator.updateSettings { $0.autoPresentConfirmSheet = val } }
                ))

                Toggle("智能分类", isOn: Binding(
                    get: { coordinator.settings.smartClassificationEnabled },
                    set: { val in coordinator.updateSettings { $0.smartClassificationEnabled = val } }
                ))

                NavigationLink {
                    MerchantCategoryRulesView(preferences: preferences)
                } label: {
                    LabeledContent("商户分类规则", value: "\(preferences.merchantCategoryRules.count) 条")
                }

                Toggle("重复账单检测", isOn: Binding(
                    get: { coordinator.settings.duplicateDetectionEnabled },
                    set: { val in coordinator.updateSettings { $0.duplicateDetectionEnabled = val } }
                ))

                Button(action: onOpenAiSettings) {
                    HStack {
                        Text("AI 辅助识别")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(aiSummaryText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
            } header: {
                Text("智能识别")
            } footer: {
                Text("默认优先使用 Apple Vision 本地离线 OCR 与本地规则，未开启在线 AI 时绝不上传任何截图或支付文本。")
            }

            // 3. 识别管理
            Section("识别管理") {
                Button(action: onOpenBatchConfirm) {
                    HStack {
                        Text("待处理账单")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(coordinator.pendingTasks.count) 笔")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(coordinator.pendingTasks.isEmpty ? Color.secondary : accent)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)

                NavigationLink {
                    AutoAccountingHistoryView(
                        coordinator: coordinator,
                        preferences: preferences,
                        initialFilter: .failed
                    )
                } label: {
                    LabeledContent("识别失败") {
                        Text("\(coordinator.failedTasks.count) 张")
                            .monospacedDigit()
                            .foregroundStyle(coordinator.failedTasks.isEmpty ? Color.secondary : financeColors.budgetWarning)
                    }
                }

                NavigationLink {
                    AutoAccountingHistoryView(
                        coordinator: coordinator,
                        preferences: preferences,
                        initialFilter: .all
                    )
                } label: {
                    LabeledContent("识别历史", value: "\(coordinator.historyTasks.count) 条")
                }
            }

            // 4. 截图管理与保留策略
            Section {
                Toggle("截图关联到账单", isOn: Binding(
                    get: { coordinator.settings.attachVoucherToBill },
                    set: { val in coordinator.updateSettings { $0.attachVoucherToBill = val } }
                ))

                Picker("截图保留时间", selection: Binding(
                    get: { coordinator.settings.retentionPolicy },
                    set: { val in coordinator.updateSettings { $0.retentionPolicy = val } }
                )) {
                    ForEach(ScreenshotRetentionPolicy.allCases) { policy in
                        Text(policy.label).tag(policy)
                    }
                }

                Picker("外部目录原图处理", selection: Binding(
                    get: { coordinator.settings.externalSourceHandling },
                    set: { val in coordinator.updateSettings { $0.externalSourceHandling = val } }
                )) {
                    ForEach(ExternalSourceHandlingPolicy.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Text(coordinator.settings.externalSourceHandling.detailDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LabeledContent("截图占用空间") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(storageSizeText)
                            .monospacedDigit()
                        Text("凭证 \(coordinator.storageStats.activeVoucherCount) 张（永久 \(coordinator.storageStats.pinnedVoucherCount) 张）· 暂存 \(coordinator.storageStats.stagingCount) 张")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    cleanupPreview = coordinator.previewCleanup()
                    showCleanupConfirm = true
                } label: {
                    Label("清理已到期截图", systemImage: "sparkles.rectangle.stack")
                }
            } header: {
                Text("截图管理")
            } footer: {
                Text("保留期限从成功入账时间起算；到期清理仅删除相关截图，绝不删除账单与交易统计。原始支付截图默认仅保存本机，不会自动上传至 WebDAV。单笔账单详情中可单独设为永久保留。")
            }

            // 5. 帮助
            Section("帮助") {
                NavigationLink {
                    AutoAccountingShortcutGuideView()
                } label: {
                    Label("快捷指令设置教程", systemImage: "book.pages")
                }

                Button {
                    showFolderPicker = true
                } label: {
                    Label("重新授权文件夹", systemImage: "folder.badge.gearshape")
                }

                NavigationLink {
                    AutoAccountingFaqView()
                } label: {
                    Label("常见问题与 LiveContainer 说明", systemImage: "questionmark.circle")
                }
            }
        }
        .listStyle(.insetGrouped)
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("自动记账")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let folderURL = urls.first else { return }
                let outcome = coordinator.authorizeFolder(url: folderURL)
                if case .failure(let error) = outcome {
                    folderErrorMessage = error.localizedDescription
                }
            case .failure(let error):
                folderErrorMessage = error.localizedDescription
            }
        }
        .fileImporter(
            isPresented: $showOneTimeImportPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let folderURL = urls.first else { return }
                Task { await coordinator.importOnceFromFolder(url: folderURL) }
            case .failure(let error):
                folderErrorMessage = error.localizedDescription
            }
        }
        .alert("目录授权提示", isPresented: Binding(
            get: { folderErrorMessage != nil },
            set: { if !$0 { folderErrorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(folderErrorMessage ?? "")
        }
        .alert("确认清理已到期截图？", isPresented: $showCleanupConfirm) {
            Button("取消", role: .cancel) {}
            if (cleanupPreview?.totalCleanableCount ?? 0) > 0 {
                Button("确认清理", role: .destructive) {
                    let report = coordinator.runManualCleanup()
                    let freed = ByteCountFormatter.string(fromByteCount: report.freedBytes, countStyle: .file)
                    ledgerStore.showToast("已清理 \(report.cleanedVouchersCount + report.cleanedStagingCount) 张截图，释放 \(freed)")
                }
            }
        } message: {
            if let p = cleanupPreview {
                if p.totalCleanableCount == 0 {
                    Text("当前没有已到期的凭证或残留暂存截图需要清理（未确认、识别失败及设为永久保留的 \(p.pinnedVoucherCount) 张凭证均受保护）。")
                } else {
                    let sizeStr = ByteCountFormatter.string(fromByteCount: p.totalCleanableBytes, countStyle: .file)
                    Text("将清理 \(p.expiredVoucherCount) 张已到期凭证和 \(p.staleStagingCount) 张已完成暂存图（共释放约 \(sizeStr)）。此操作仅删除截图文件，绝不删除任何账单，并保留已设为永久保留的 \(p.pinnedVoucherCount) 张凭证。")
                }
            }
        }
        .onAppear {
            coordinator.authorizationStatus = coordinator.bookmarkManager.probeAuthorizationStatus()
            coordinator.reloadPublishedState()
        }
    }

    private func statusBadge(for status: FolderAuthorizationStatus) -> some View {
        let color: Color = {
            switch status {
            case .authorized: return financeColors.income
            case .notConfigured: return .secondary
            case .authorizationExpired, .accessDenied: return financeColors.budgetWarning
            case .folderMissing: return financeColors.expense
            }
        }()
        return Text(status.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

// MARK: - 识别历史与失败列表

struct AutoAccountingHistoryView: View {
    enum FilterMode: String, CaseIterable, Identifiable {
        case all = "全部历史"
        case confirmed = "已入账"
        case failed = "识别失败"
        case ignored = "已忽略"

        var id: String { rawValue }
    }

    @Environment(\.financeColors) private var financeColors
    let coordinator: AutoAccountingCoordinator
    let preferences: PreferencesStore
    @State var filter: FilterMode

    init(
        coordinator: AutoAccountingCoordinator,
        preferences: PreferencesStore,
        initialFilter: FilterMode = .all
    ) {
        self.coordinator = coordinator
        self.preferences = preferences
        _filter = State(initialValue: initialFilter)
    }

    private var displayedTasks: [AutoAccountingTask] {
        switch filter {
        case .all:
            return coordinator.historyTasks + coordinator.failedTasks
        case .confirmed:
            return coordinator.historyTasks.filter { $0.status == .confirmed }
        case .failed:
            return coordinator.failedTasks
        case .ignored:
            return coordinator.historyTasks.filter { $0.status == .ignored }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("筛选", selection: $filter) {
                    ForEach(FilterMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            if displayedTasks.isEmpty {
                Section {
                    ContentUnavailableView(
                        "暂无记录",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("此处展示自动识别的历史记录与状态。")
                    )
                }
            } else {
                Section {
                    ForEach(displayedTasks) { task in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(task.draft?.merchant.isEmpty == false ? task.draft!.merchant : task.sourceFileName)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text(task.status.label)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(badgeColor(for: task.status).opacity(0.14), in: Capsule())
                                    .foregroundStyle(badgeColor(for: task.status))
                            }

                            HStack(spacing: 8) {
                                if let draft = task.draft, draft.amountCents > 0 {
                                    Text(Formatters.formatYuan(cents: draft.amountCents, privacyBlur: preferences.privacyBlurEnabled))
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                }
                                Text(Formatters.formatShortDateTime(date: task.confirmedAt ?? task.recognizedAt ?? task.discoveredAt))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if task.cleanedAt != nil {
                                    Text("截图已清理")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }

                            if let reason = task.failureReason, !reason.isEmpty {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(financeColors.budgetWarning)
                            }

                            if task.status == .failed {
                                HStack(spacing: 10) {
                                    Button("重新识别") {
                                        Task { await coordinator.retryRecognition(taskId: task.id) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    Button("忽略", role: .destructive) {
                                        coordinator.ignoreTask(id: task.id)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("识别记录")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func badgeColor(for status: AutoTaskStatus) -> Color {
        switch status {
        case .confirmed: return financeColors.income
        case .failed: return financeColors.expense
        case .ignored: return .secondary
        default: return financeColors.budgetWarning
        }
    }
}

// MARK: - 快捷指令配置教程（零跳转无打断截屏方案）

struct AutoAccountingShortcutGuideView: View {
    @Environment(\.ledgerAccent) private var accent
    @State private var copiedHint: String?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("全程不打断支付 · 不进相册", systemImage: "hand.tap.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                    Text("付款成功后轻点 iPhone 背面两下，快捷指令自动截屏、按时间命名并存入「文件」指定目录，轻震一下即完成；无需打开轻记、无需剪贴板、无需 LiveContainer 启动链接。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Text("工作原理")
            }

            Section("第一步：创建识别文件夹") {
                guideStep("1", "打开系统「文件」App，进入「我的 iPhone」（或「iCloud 云盘」）")
                guideStep("2", "新建文件夹「轻记」，再在里面新建子文件夹「待识别」")
                guideStep("3", "回到轻记 → 设置 → 自动记账 → 识别文件夹，选择刚才创建的「待识别」文件夹并授权")
            }

            Section {
                guideStep("1", "打开系统「快捷指令」App，点右上角「+」，将指令命名为「轻记自动记账」")
                guideStep("2", "添加动作「截取屏幕」", detail: "输出变量：屏幕快照（不存入相册，也不做 OCR）")
                guideStep("3", "添加动作「格式化日期」", detail: "输入选择「当前日期」→ 日期格式选「自定」→ 填写 yyyyMMdd_HHmmss")
                guideStep("4", "添加动作「随机数字」", detail: "范围填写 1000 到 9999（防止同一秒连续截屏覆盖重名文件）")
                guideStep(
                    "5",
                    "添加动作「设定名称」",
                    detail: "将「屏幕快照」重命名为：LiteLedger_<格式化后的日期>_<随机数字>.png（例如 LiteLedger_20261225_143215_4829.png），关闭「不包含文件扩展名」"
                )
                guideStep(
                    "6",
                    "添加动作「存储文件」",
                    detail: "展开选项：① 关闭「询问存储位置」；② 点「快捷指令」切换为你创建的「我的 iPhone/轻记/待识别」（或 iCloud 云盘目录）；③ 开启「覆盖同名文件」设为关闭"
                )
                guideStep("7", "添加动作「使设备振动」", detail: "截屏保存完成后给予轻微触感反馈")

                Button("复制日期格式 yyyyMMdd_HHmmss") {
                    UIPasteboard.general.string = "yyyyMMdd_HHmmss"
                    showCopied("已复制日期格式")
                }
                .font(.caption.weight(.semibold))

                Button("复制文件名前缀 LiteLedger_") {
                    UIPasteboard.general.string = "LiteLedger_"
                    showCopied("已复制文件名前缀")
                }
                .font(.caption.weight(.semibold))
            } header: {
                Text("第二步：创建「轻记自动记账」快捷指令")
            } footer: {
                Text("因苹果系统限制，未经苹果签名的 .shortcut 文件无法直接导入，按以上 7 步拼装约需 2 分钟且长期稳定。")
            }

            Section("第三步：绑定轻点背面两下") {
                guideStep("1", "打开系统「设置」→「辅助功能」→「触控」")
                guideStep("2", "滑到底部进入「轻点背面」→ 选择「轻点两下」")
                guideStep("3", "在底部「快捷指令」列表中选中「轻记自动记账」")
            }

            Section("第四步：测试是否生效") {
                guideStep("1", "打开一笔历史微信或支付宝支付成功页，轻点手机背面两下")
                guideStep("2", "首次运行若系统弹出「允许快捷指令保存文件 / 截屏」，点击「始终允许」")
                guideStep("3", "感受轻微震动后，打开「文件」App 确认「轻记/待识别」目录中出现 LiteLedger_...png")
                guideStep("4", "切回轻记，首页将自动扫描并在识别完成后弹出批量确认面板")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("快捷指令教程")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let copiedHint {
                Text(copiedHint)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 16)
            }
        }
    }

    private func guideStep(_ number: String, _ title: String, detail: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(accent, in: Circle())
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func showCopied(_ message: String) {
        withAnimation { copiedHint = message }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { copiedHint = nil }
        }
    }
}

// MARK: - 常见问题与 LiveContainer 说明

private struct AutoAccountingFaqView: View {
    var body: some View {
        List {
            Section("权限与目录访问") {
                faqRow(
                    q: "为什么在 LiveContainer 下重启后提示目录授权失效？",
                    a: "iOS 安全作用域书签与宿主容器签名绑定。切换 LiveContainer 实例、重签或部分容器重启可能导致持久化书签失效。此时轻记不会丢失已入队的待确认记录，点击「重新授权文件夹」或使用「手动选择目录一次性扫描」即可立即恢复；使用「iCloud 云盘」文件夹通常也更便于管理。"
                )
                faqRow(
                    q: "快捷指令每次运行都弹出询问提示怎么办？",
                    a: "请检查「存储文件」动作中是否已关闭「询问存储位置」；并在首次运行弹窗时点选「始终允许」，必要时在「系统设置 → 快捷指令 → 高级」中确认允许运行权限。"
                )
                faqRow(
                    q: "外部目录里保留着旧截图，会被反复识别吗？",
                    a: "不会。轻记按图片完整内容的 SHA-256 指纹建立去重索引，即使旧截图保留在原目录或被重命名、复制，都不会重复执行 OCR。"
                )
            }

            Section("隐私与清理") {
                faqRow(
                    q: "原始支付截图会上传到云端或 WebDAV 吗？",
                    a: "不会。自动记账默认纯本地 Apple Vision OCR 与本地规则解析，不联网也不上传截图；即使开启了 WebDAV 票据照片同步，自动记账原始支付截图也默认仅保存在本机。"
                )
                faqRow(
                    q: "截图到期自动清理后，账单会被删掉吗？",
                    a: "绝对不会。到期清理只删除已入账且未设为永久保留的交易凭证图片，所有正式账单、金额、预算、统计与云同步数据完全不受影响。"
                )
                faqRow(
                    q: "和原来的「快捷记账」有什么区别？可以同时用吗？",
                    a: "可以完全共存。原有「快捷记账」适合单笔即时跳转确认；「自动记账」适合高频支付时无打断批量截屏、空闲打开轻记再统一批量入账。"
                )
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("常见问题")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func faqRow(q: String, a: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(q)
                .font(.subheadline.weight(.semibold))
            Text(a)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
    }
}
