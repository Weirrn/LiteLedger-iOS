import SwiftUI

/// 设置 → 云同步（WebDAV）二级页：状态卡片、自动同步、冲突确认、已连接设备与账户管理
struct CloudSyncSettingsView: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors

    let syncScheduler: SyncScheduler
    let preferences: PreferencesStore

    @State private var showSetupSheet = false
    @State private var showDisconnectConfirm = false
    @State private var isAdoptingEpoch = false

    private var state: SyncStateDTO { syncScheduler.stateSnapshot }

    var body: some View {
        List {
            if !state.isSyncEnabled {
                notConnectedSections
            } else {
                connectedSections
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .refreshable {
            if state.isSyncEnabled {
                await syncScheduler.syncNow(manual: true)
                await syncScheduler.refreshConnectedDevices()
            }
        }
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("云同步")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            syncScheduler.refreshLocalSnapshot()
            if state.isSyncEnabled {
                await syncScheduler.refreshConnectedDevices()
            }
        }
        .sheet(isPresented: $showSetupSheet) {
            CloudSyncSetupSheet(syncScheduler: syncScheduler)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .confirmationDialog("断开云同步？", isPresented: $showDisconnectConfirm, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) {
                syncScheduler.disconnect(clearPassword: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("断开后不会删除本机或云端已有账单。之后随时可以重新连接。")
        }
    }

    // MARK: - 未连接态

    @ViewBuilder
    private var notConnectedSections: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.blue.gradient)
                            .frame(width: 44, height: 44)
                        Image(systemName: "icloud.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("多设备无感云同步")
                            .font(.headline)
                        Text("基于坚果云或自建 WebDAV，不经过第三方服务器")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    featureBullet(icon: "iphone.and.arrow.forward", text: "本地优先，断网可完整记账，联网自动合并")
                    featureBullet(icon: "arrow.triangle.2.circlepath", text: "支持 iOS、Android 与多台设备双向同步")
                    featureBullet(icon: "checkmark.shield", text: "数据按设备隔离存储，防多端并发覆盖丢账")
                }

                Button {
                    showSetupSheet = true
                } label: {
                    Text("连接 WebDAV 云同步")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .ledgerAction()
            }
            .padding(.vertical, 6)
        }
        .listRowBackground(SummaryBackground())
    }

    // MARK: - 已连接态

    @ViewBuilder
    private var connectedSections: some View {
        // 1. 顶部实时状态卡片
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    statusIconView
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusHeadline)
                            .font(.headline)
                        Text(statusSubheadline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                }

                if case .error(let msg) = syncScheduler.phase {
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(financeColors.budgetExceeded)
                        .fixedSize(horizontal: false, vertical: true)
                } else if case .rateLimited(let until) = syncScheduler.phase {
                    Label("已触发坚果云频率保护，将在 \(Formatters.formatTime(date: until)) 后恢复自动同步", systemImage: "clock.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(financeColors.budgetWarning)
                        .fixedSize(horizontal: false, vertical: true)
                } else if case .authRequired = syncScheduler.phase {
                    Label("应用专用密码已失效，请重新配置密码以恢复同步", systemImage: "key.slash")
                        .font(.caption)
                        .foregroundStyle(financeColors.budgetExceeded)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await syncScheduler.syncNow(manual: true) }
                    } label: {
                        HStack(spacing: 6) {
                            if syncScheduler.phase.isSyncing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(syncScheduler.phase.isSyncing ? "同步中..." : "立即同步")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 2)
                    }
                    .ledgerAction()
                    .disabled(syncScheduler.phase.isSyncing)

                    if case .authRequired = syncScheduler.phase {
                        Button("更新密码") {
                            showSetupSheet = true
                        }
                        .ledgerAction(prominent: false)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(SummaryBackground())

        // 1.5 他端整本恢复（新代际）待确认切换横幅
        if let epochSwitch = syncScheduler.pendingEpochSwitch {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label("另一台设备恢复了历史备份", systemImage: "arrow.counterclockwise.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(financeColors.budgetWarning)
                    Text("设备「\(epochSwitch.sourceDeviceName)」将云端账本恢复到了历史版本（代际 #\(epochSwitch.remoteEpoch)）。切换前本机会自动保存一份本地安全备份。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if epochSwitch.unsyncedLocalCount > 0 {
                        Button {
                            adoptRemoteEpoch(preserveUnsynced: true)
                        } label: {
                            Text(isAdoptingEpoch ? "正在切换..." : "跟随切换并保留本机未同步的 \(epochSwitch.unsyncedLocalCount) 项（推荐）")
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .ledgerAction()
                        .disabled(isAdoptingEpoch)
                    }

                    Button {
                        adoptRemoteEpoch(preserveUnsynced: false)
                    } label: {
                        Text(isAdoptingEpoch ? "正在切换..." : "完全跟随云端历史版本")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isAdoptingEpoch)
                }
                .padding(.vertical, 4)
            } header: {
                Text("代际版本更新")
            }
        }

        // 2. 待确认冲突提醒（无冲突时不显示）
        if !syncScheduler.unresolvedConflicts.isEmpty {
            Section {
                NavigationLink {
                    SyncConflictResolutionView(
                        syncScheduler: syncScheduler,
                        preferences: preferences
                    )
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title3)
                            .foregroundStyle(financeColors.budgetWarning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(syncScheduler.unresolvedConflicts.count) 项同步冲突待确认")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("轻点查看双端差异并选择保留版本")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("需要你的确认")
            }
        }

        // 3. 自动同步与同步内容偏好
        Section("同步选项") {
            Toggle(isOn: Binding(
                get: { syncScheduler.repository.autoSyncEnabled },
                set: { syncScheduler.repository.autoSyncEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动同步")
                        .font(.subheadline.weight(.medium))
                    Text("智能低频拉取，记账改动将在退后台或空闲后合并上传")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: Binding(
                get: { syncScheduler.repository.syncOptionalTemplatesAndRules },
                set: { syncScheduler.repository.syncOptionalTemplatesAndRules = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("同步模板与自动分类规则")
                        .font(.subheadline.weight(.medium))
                    Text("包含高频快记模板、分类排序与商户学习规则")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: Binding(
                get: { syncScheduler.repository.syncReceiptPhotosEnabled },
                set: { syncScheduler.repository.syncReceiptPhotosEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("仅 Wi-Fi 同步票据照片")
                        .font(.subheadline.weight(.medium))
                    Text("默认关闭以节省坚果云流量；开启后按需在账单详情页下载查看")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }

        // 3.5 云端历史备份（独立于日常同步）
        Section("云端历史备份") {
            Toggle(isOn: Binding(
                get: { syncScheduler.repository.autoWeeklyBackupEnabled },
                set: { syncScheduler.repository.autoWeeklyBackupEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动每周云备份")
                        .font(.subheadline.weight(.medium))
                    Text("仅在 Wi-Fi 下自动创建，保留最近 7 份及近 6 个月月度快照")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                CloudBackupListView(
                    syncScheduler: syncScheduler,
                    preferences: preferences
                )
            } label: {
                HStack {
                    Label("管理历史备份与恢复", systemImage: "clock.arrow.circlepath")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if !syncScheduler.cloudBackups.isEmpty {
                        Text("\(syncScheduler.cloudBackups.count) 份")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        // 4. 已连接设备
        Section("已连接设备") {
            if syncScheduler.connectedDevices.isEmpty {
                HStack {
                    Text("当前设备")
                        .font(.subheadline)
                    Spacer()
                    Text("已在线")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(syncScheduler.connectedDevices, id: \.deviceId) { dev in
                    let isSelf = dev.deviceId == state.localDeviceId
                    HStack(spacing: 12) {
                        Image(systemName: dev.platform == "android" ? "smartphone" : "iphone")
                            .font(.body)
                            .foregroundStyle(isSelf ? accent : .secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(dev.deviceName.isEmpty ? "未命名设备" : dev.deviceName)
                                    .font(.subheadline.weight(.medium))
                                if isSelf {
                                    Text("本机")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(accent.opacity(0.14), in: Capsule())
                                        .foregroundStyle(accent)
                                }
                            }
                            Text("\(dev.platform.uppercased()) · 最近活跃于 \(formatRelativeTime(ms: dev.lastSeenAtMs))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }
        }

        // 5. 连接信息与账户管理
        Section("服务器连接") {
            LabeledContent("服务商", value: state.serverBaseUrl.lowercased().contains("jianguoyun.com") ? "坚果云" : "自定义 WebDAV")
                .font(.subheadline)
            LabeledContent("账号", value: state.username)
                .font(.subheadline)
            LabeledContent("同步目录", value: "/\(state.remoteRootPath)/")
                .font(.subheadline)

            Button("修改连接配置或密码") {
                showSetupSheet = true
            }
            .font(.subheadline)
        }

        Section {
            Button(role: .destructive) {
                showDisconnectConfirm = true
            } label: {
                HStack {
                    Spacer()
                    Text("断开云同步")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
            }
        }
    }

    // MARK: - 视觉辅助

    @ViewBuilder
    private var statusIconView: some View {
        let (symbol, color): (String, Color) = {
            if !syncScheduler.unresolvedConflicts.isEmpty {
                return ("exclamationmark.icloud.fill", financeColors.budgetWarning)
            }
            switch syncScheduler.phase {
            case .syncing: return ("icloud.and.arrow.up.fill", accent)
            case .authRequired, .error: return ("exclamationmark.icloud.fill", financeColors.budgetExceeded)
            case .rateLimited: return ("clock.fill", financeColors.budgetWarning)
            case .idle, .disconnected: return ("checkmark.icloud.fill", financeColors.income)
            }
        }()

        ZStack {
            Circle()
                .fill(color.opacity(0.14))
                .frame(width: 42, height: 42)
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(color)
        }
    }

    private var statusHeadline: String {
        if !syncScheduler.unresolvedConflicts.isEmpty {
            return "已同步（有待确认冲突）"
        }
        switch syncScheduler.phase {
        case .syncing(let text): return text
        case .authRequired: return "需要重新验证密码"
        case .rateLimited: return "同步已暂停（限流保护）"
        case .error: return "同步未完成"
        case .idle, .disconnected:
            return state.pendingChangeCount > 0 ? "有 \(state.pendingChangeCount) 项待同步" : "数据已同步"
        }
    }

    private var statusSubheadline: String {
        let base = state.lastSyncAtMs > 0
            ? "最近同步：\(formatRelativeTime(ms: state.lastSyncAtMs))"
            : "尚未完成首次同步"
        if !syncScheduler.isOnline {
            return "\(base) · 当前离线"
        }
        return base
    }

    private func featureBullet(icon: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .frame(width: 18)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func adoptRemoteEpoch(preserveUnsynced: Bool) {
        isAdoptingEpoch = true
        Task {
            try? await syncScheduler.adoptPendingRemoteEpoch(preserveUnsyncedLocal: preserveUnsynced)
            isAdoptingEpoch = false
        }
    }

    private func formatRelativeTime(ms: Int64) -> String {
        guard ms > 0 else { return "未知" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let cal = Calendar.current
        let t = Formatters.formatTime(date: date)
        if cal.isDateInToday(date) { return "今天 \(t)" }
        if cal.isDateInYesterday(date) { return "昨天 \(t)" }
        return Formatters.formatShortDateTime(date: date)
    }
}

// MARK: - 2 步极简连接向导（坚果云预设 + 自定义标准 WebDAV）

struct CloudSyncSetupSheet: View {
    private enum Step { case credentials, preview }
    private enum Field: Hashable { case serverUrl, username, password, remoteRootPath }
    @FocusState private var focusedField: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent

    let syncScheduler: SyncScheduler

    @State private var step: Step = .credentials
    @State private var preset: WebDAVServerPreset = .nutstore
    @State private var serverUrl: String = WebDAVServerPreset.nutstore.defaultBaseUrl
    @State private var remoteRootPath: String = "LiteLedger"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var allowLocalHttp: Bool = false
    @State private var showNutstoreGuide: Bool = false

    @State private var isTesting = false
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var inspection: RemoteSpaceInspection?
    @State private var selectedDualSideStrategy: InitialSyncStrategy = .mergeWithCloud

    var body: some View {
        NavigationStack {
            Form {
                if step == .credentials {
                    credentialsSections
                } else {
                    previewSections
                }
            }
            .ledgerKeyboard($focusedField, order: preset == .custom ? [.serverUrl, .username, .password, .remoteRootPath] : [.username, .password, .remoteRootPath])
            .navigationTitle(step == .credentials ? "连接 WebDAV" : "确认首次同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(step == .credentials ? "取消" : "上一步") {
                        if step == .preview {
                            step = .credentials
                            errorMessage = nil
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isTesting || isConnecting)
                }
            }
            .onAppear {
                let s = syncScheduler.stateSnapshot
                if !s.serverBaseUrl.isEmpty {
                    serverUrl = s.serverBaseUrl
                    preset = s.serverBaseUrl.lowercased().contains("jianguoyun.com") ? .nutstore : .custom
                }
                if !s.remoteRootPath.isEmpty { remoteRootPath = s.remoteRootPath }
                if !s.username.isEmpty { username = s.username }
                if let saved = syncScheduler.savedPassword() { password = saved }
                allowLocalHttp = syncScheduler.repository.allowInsecureLocalHTTP
            }
        }
    }

    @ViewBuilder
    private var credentialsSections: some View {
        Section {
            Picker("服务器类型", selection: $preset) {
                ForEach(WebDAVServerPreset.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: preset) { _, newValue in
                if newValue == .nutstore {
                    serverUrl = WebDAVServerPreset.nutstore.defaultBaseUrl
                    allowLocalHttp = false
                } else if serverUrl == WebDAVServerPreset.nutstore.defaultBaseUrl {
                    serverUrl = "https://"
                }
            }

            if preset == .custom {
                TextField("服务器地址（https://...）", text: $serverUrl)
                    .focused($focusedField, equals: .serverUrl)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            TextField(preset == .nutstore ? "坚果云注册邮箱" : "WebDAV 账号", text: $username)
                .focused($focusedField, equals: .username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            SecureField(preset == .nutstore ? "坚果云应用专用密码（非登录密码）" : "密码", text: $password)
                .focused($focusedField, equals: .password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("账号配置")
        } footer: {
            if preset == .nutstore {
                Text("密码仅安全保存在本机系统钥匙串中，绝不会上传或写入备份。")
            }
        }

        Section("同步目录") {
            HStack {
                Text("/")
                    .foregroundStyle(.secondary)
                TextField("LiteLedger", text: $remoteRootPath)
                    .focused($focusedField, equals: .remoteRootPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            if preset == .custom {
                Toggle("允许局域网 HTTP（仅本地调试）", isOn: $allowLocalHttp)
                    .font(.subheadline)
            }
        }

        if preset == .nutstore {
            Section {
                DisclosureGroup("如何获取坚果云应用专用密码？", isExpanded: $showNutstoreGuide) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 打开坚果云网页版或手机 App，进入「账户信息 → 安全选项」。")
                        Text("2. 找到「第三方应用管理」，点击「添加应用密码」。")
                        Text("3. 名称填写「轻记」，生成后复制该专用密码粘贴到上方即可。")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                }
                .font(.subheadline)
            }
        }

        if let errorMessage {
            Section {
                InputWarning(errorMessage)
            }
        }

        Section {
            Button {
                runConnectionTest()
            } label: {
                HStack {
                    Spacer()
                    if isTesting {
                        ProgressView().controlSize(.small)
                        Text("正在测试连接...")
                    } else {
                        Text("测试连接并继续")
                            .fontWeight(.semibold)
                    }
                    Spacer()
                }
            }
            .disabled(isTesting || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder
    private var previewSections: some View {
        let localCount = syncScheduler.stateSnapshot.localTransactionCount
        let remoteEmpty = inspection?.isEmpty ?? true
        let remoteCount = inspection?.remoteTransactionEstimate ?? 0
        let isReconnectingSameSpace = !remoteEmpty
            && !syncScheduler.stateSnapshot.spaceId.isEmpty
            && inspection?.spaceMeta?.spaceId == syncScheduler.stateSnapshot.spaceId
        let bothHaveData = localCount > 0 && !remoteEmpty && !isReconnectingSameSpace

        Section("数据概览") {
            LabeledContent("本机账单", value: "\(localCount) 笔")
            if remoteEmpty {
                LabeledContent("云端目录", value: "空目录（将新建同步空间）")
            } else if isReconnectingSameSpace {
                LabeledContent("云端状态", value: "已识别原同步空间，可直接恢复同步")
            } else {
                LabeledContent("云端账单", value: "约 \(remoteCount) 笔")
            }
        }

        if bothHaveData {
            Section("合并方式") {
                strategyOptionRow(
                    title: "智能合并（推荐）",
                    subtitle: "保留本机与云端双方全部账单，自动去重合并",
                    selected: selectedDualSideStrategy == .mergeWithCloud
                ) {
                    selectedDualSideStrategy = .mergeWithCloud
                }

                strategyOptionRow(
                    title: "仅使用云端数据",
                    subtitle: "覆盖本机前会自动在本地保存一份安全备份",
                    selected: selectedDualSideStrategy == .overwriteLocalWithCloud
                ) {
                    selectedDualSideStrategy = .overwriteLocalWithCloud
                }
            }
        }

        if let errorMessage {
            Section {
                InputWarning(errorMessage)
            }
        }

        Section {
            Button {
                performFinalConnect()
            } label: {
                HStack {
                    Spacer()
                    if isConnecting {
                        ProgressView().controlSize(.small)
                        Text("正在同步数据...")
                    } else {
                        Text(remoteEmpty ? "开始初始化并同步" : "确认并立即同步")
                            .fontWeight(.semibold)
                    }
                    Spacer()
                }
            }
            .disabled(isConnecting)
        }
    }

    private func strategyOptionRow(
        title: String,
        subtitle: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func makeCurrentConfig() -> CloudStorageConfig {
        CloudStorageConfig(
            baseUrl: serverUrl,
            remoteRootPath: remoteRootPath.isEmpty ? "LiteLedger" : remoteRootPath,
            username: username,
            allowInsecureLocalHTTP: preset == .custom && allowLocalHttp
        )
    }

    private func runConnectionTest() {
        focusedField = nil
        errorMessage = nil
        isTesting = true
        let cfg = makeCurrentConfig()
        let pwd = password
        Task {
            do {
                let result = try await syncScheduler.testAndInspectConnection(config: cfg, password: pwd)
                inspection = result
                step = .preview
            } catch {
                errorMessage = error.localizedDescription
            }
            isTesting = false
        }
    }

    private func performFinalConnect() {
        errorMessage = nil
        isConnecting = true
        let cfg = makeCurrentConfig()
        let pwd = password
        let strategy: InitialSyncStrategy
        if inspection?.isEmpty == true {
            strategy = .initializeEmptyCloud
        } else if syncScheduler.stateSnapshot.localTransactionCount == 0 {
            strategy = .mergeWithCloud
        } else {
            strategy = selectedDualSideStrategy
        }

        Task {
            do {
                try await syncScheduler.connect(config: cfg, password: pwd, strategy: strategy)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isConnecting = false
        }
    }
}

// MARK: - 冲突对比与用户确认页

struct SyncConflictResolutionView: View {
    @Environment(\.financeColors) private var financeColors
    @Environment(\.ledgerAccent) private var accent

    let syncScheduler: SyncScheduler
    let preferences: PreferencesStore

    @State private var resolvingId: String?

    var body: some View {
        List {
            if syncScheduler.unresolvedConflicts.isEmpty {
                Section {
                    ContentUnavailableView(
                        "暂无待处理冲突",
                        systemImage: "checkmark.seal.fill",
                        description: Text("所有多设备账单均已保持一致。")
                    )
                    .padding(.vertical, 20)
                }
            } else {
                ForEach(syncScheduler.unresolvedConflicts) { item in
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 6) {
                                Text(item.kind.displayTitle)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(financeColors.budgetWarning.opacity(0.16), in: Capsule())
                                    .foregroundStyle(financeColors.budgetWarning)
                                Spacer()
                                Text(Formatters.formatShortDateTime(date: Date(timeIntervalSince1970: Double(item.createdAtMs) / 1000.0)))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Text(item.summaryText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            versionCard(title: "本机版本", record: item.localRecord, highlighted: item.autoChosenSide == "local")
                            versionCard(title: "其他设备版本", record: item.remoteRecord, highlighted: item.autoChosenSide == "remote")

                            HStack(spacing: 10) {
                                Button("保留本机") {
                                    resolve(item.conflictId, choice: .keepLocal)
                                }
                                .buttonStyle(.bordered)
                                .frame(maxWidth: .infinity)

                                Button("采用远端") {
                                    resolve(item.conflictId, choice: .useRemote)
                                }
                                .ledgerAction()
                                .frame(maxWidth: .infinity)
                            }
                            .disabled(resolvingId == item.conflictId)

                            if item.kind == .deleteVsEdit || item.kind == .duplicateImport {
                                Button(role: .destructive) {
                                    resolve(item.conflictId, choice: .deleteBoth)
                                } label: {
                                    Text(item.kind == .duplicateImport ? "删除这条重复导入记录" : "确认删除该记录")
                                        .font(.footnote.weight(.medium))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderless)
                                .disabled(resolvingId == item.conflictId)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("冲突处理")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func versionCard(title: String, record: SyncEntityRecord?, highlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(highlighted ? accent : .secondary)
                if highlighted {
                    Text("当前展示")
                        .font(.caption2)
                        .foregroundStyle(accent)
                }
                Spacer()
                if let rec = record, rec.isDeleted {
                    Text("已删除")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(financeColors.budgetExceeded)
                }
            }

            if let rec = record {
                switch rec.payload {
                case .transaction(let p):
                    let cat = CategoryCatalog.byId(p.categoryId, custom: preferences.customCategories)
                    HStack {
                        Text(p.merchant.isEmpty ? (p.transactionContent.isEmpty ? cat.name : p.transactionContent) : p.merchant)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text(Formatters.formatYuan(cents: p.amountCents))
                            .font(.system(.subheadline, design: .rounded).weight(.bold))
                            .monospacedDigit()
                    }
                    HStack(spacing: 8) {
                        Text(cat.name)
                        if !p.paymentMethod.isEmpty { Text(p.paymentMethod) }
                        if !p.merchantNote.isEmpty { Text("· \(p.merchantNote)").lineLimit(1) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                case .loan(let p):
                    HStack {
                        Text(p.counterparty)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(Formatters.formatYuan(cents: p.principalCents))
                            .font(.system(.subheadline, design: .rounded).weight(.bold))
                            .monospacedDigit()
                    }
                default:
                    Text(rec.entityId)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("无记录快照")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func resolve(_ id: String, choice: SyncConflictResolutionChoice) {
        resolvingId = id
        Task {
            await syncScheduler.resolveConflict(conflictId: id, choice: choice)
            resolvingId = nil
        }
    }
}
