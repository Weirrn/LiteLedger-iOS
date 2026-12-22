import SwiftUI
import UIKit

/// 设置页 -> 快捷记账完整配置中心（教程、LiveContainer 助手、测试工具、商户规则、去重与隐私说明）
struct QuickCaptureSettingsView: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let aiConfigStore: AiConfigStore
    let onOpenAiSettings: () -> Void
    let onTriggerCapture: (CaptureInput) -> Void

    @State private var selectedGuideTab: SetupGuideMode = .liveContainer
    @State private var customTestText: String = ""
    @State private var copiedHint: String?

    private enum SetupGuideMode: String, CaseIterable, Identifiable {
        case liveContainer = "LiveContainer 版"
        case standalone = "独立安装版"
        case clipboardFallback = "剪贴板兜底"

        var id: String { rawValue }
    }

    private var aiModeSummary: String {
        let cfg = aiConfigStore.config
        if cfg.recognitionMode == .offlineOnly {
            return "纯离线本地规则"
        }
        if aiConfigStore.hasApiKey(for: cfg.activeProvider) && (cfg.recognitionMode == .cloudAI || cfg.cloudAiEnabled) {
            return "本地优先 + AI 增强"
        }
        return "免费本地识别（未配 AI）"
    }

    var body: some View {
        @Bindable var prefs = preferences

        List {
            // 1. 核心工作流与原则说明
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "hand.tap.fill")
                            .font(.title3)
                            .foregroundStyle(accent)
                            .frame(width: 34, height: 34)
                            .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("轻点两下背面 · 一键确认记账")
                                .font(.subheadline.weight(.semibold))
                            Text("微信 / 支付宝付款后截屏 OCR → 弹出确认面板 → 点击一次入账")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text("严格遵循「自动识别、人工确认」原则：任何快捷指令都不会静默写入数据库，取消后零残留。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Text("使用说明")
            }

            // 2. 快捷测试与剪贴板实测
            Section {
                // 剪贴板原生导入（方案 B）
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("从剪贴板粘贴识别")
                            .font(.subheadline.weight(.medium))
                        Text("系统原生授权，无需弹出允许粘贴提示")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PasteButton(payloadType: String.self) { strings in
                        let joined = strings.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { @MainActor in
                            guard !joined.isEmpty else {
                                ledgerStore.showToast("剪贴板中没有可识别的文字")
                                return
                            }
                            onTriggerCapture(
                                .text(
                                    rawText: String(joined.prefix(CaptureRouter.maxUrlTextLength)),
                                    source: .clipboard,
                                    platformHint: nil,
                                    requestId: UUID().uuidString,
                                    wasTruncated: joined.count > CaptureRouter.maxUrlTextLength
                                )
                            )
                        }
                    }
                    .buttonBorderShape(.capsule)
                    .tint(accent)
                }
                .padding(.vertical, 2)

                NavigationLink {
                    QuickCaptureTestBenchView(
                        customText: $customTestText,
                        onTriggerCapture: onTriggerCapture
                    )
                } label: {
                    LabeledContent {
                        Text("\(QuickCaptureTestSample.samples.count) 个场景")
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("测试快捷记账（内置脱敏样本）", systemImage: "play.circle.fill")
                    }
                }
            } header: {
                Text("测试与快速导入")
            }

            // 3. 识别与智能分类规则管理
            Section {
                NavigationLink {
                    MerchantCategoryRulesView(preferences: preferences)
                } label: {
                    LabeledContent {
                        Text("\(preferences.merchantCategoryRules.count) 条")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } label: {
                        Label("商户分类规则管理", systemImage: "list.bullet.rectangle.portrait")
                    }
                }

                Button(action: onOpenAiSettings) {
                    HStack {
                        Label("本地识别与在线 AI 设置", systemImage: "sparkles")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(aiModeSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
            } header: {
                Text("识别与分类")
            } footer: {
                Text("分类按「用户商户规则 → 历史已确认账单 → 本地关键词 → 在线 AI（可选）」四级匹配，离线也可完整使用。")
            }

            // 4. 快捷指令配置教程（含 LiveContainer 专属助手）
            Section {
                Picker("运行环境", selection: $selectedGuideTab) {
                    ForEach(SetupGuideMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.vertical, 2)

                switch selectedGuideTab {
                case .liveContainer:
                    liveContainerSetupSteps(launchURLBinding: $prefs.liveContainerLaunchURL)
                case .standalone:
                    standaloneSetupSteps
                case .clipboardFallback:
                    clipboardFallbackSteps(launchURL: preferences.liveContainerLaunchURL)
                }
            } header: {
                Text("iOS 快捷指令配置教程")
            } footer: {
                Text("因苹果系统限制，未经苹果签名的 .shortcut 文件无法直接导入，请按上述步骤在「快捷指令」App 中手动拼装（约 2 分钟完成）。")
            }

            // 5. 轻点背面配置教程
            Section("轻点背面绑定教程") {
                stepRow(num: "1", title: "打开系统「设置」→「辅助功能」→「触控」")
                stepRow(num: "2", title: "滑到底部进入「轻点背面」→ 选择「轻点两下」")
                stepRow(num: "3", title: "在底部「快捷指令」分类中选中刚创建的「轻记快捷记账」")
                stepRow(num: "4", title: "验证：打开任意一笔已完成的微信/支付宝账单页，轻点两下手机背面，确认自动拉起轻记并显示确认面板")
            }

            // 6. 重复账单检测说明
            Section("重复账单检测说明") {
                VStack(alignment: .leading, spacing: 8) {
                    bulletRow(
                        icon: "checkmark.shield",
                        title: "确定重复拦截",
                        detail: "相同支付平台与交易单号指纹、或同一截图/支付页重复触发时，自动标出原账单并支持查看原账单，防止重复提交。"
                    )
                    bulletRow(
                        icon: "exclamationmark.triangle",
                        title: "疑似重复提醒",
                        detail: "金额、商户、支付方式与时间窗口高度一致时展示原账单对比；绝不会仅凭金额相同就误判不同商户为重复。"
                    )
                }
                .padding(.vertical, 4)
            }

            // 7. 隐私及数据处理说明
            Section("隐私及数据处理说明") {
                VStack(alignment: .leading, spacing: 8) {
                    bulletRow(
                        icon: "lock.shield",
                        title: "默认全程本地处理",
                        detail: "截屏 OCR 与账单解析均在本机完成，无需配置 API Key 也可记账；除非主动附票据，否则不长期保存原始截图。"
                    )
                    bulletRow(
                        icon: "eye.slash",
                        title: "敏感字段自动脱敏",
                        detail: "入口自动过滤银行卡号、证件号与邮箱；交易单号仅以不可逆哈希指纹用于去重；启用在线 AI 时默认仅发脱敏文字，不传原始支付截图。"
                    )
                    bulletRow(
                        icon: "trash",
                        title: "取消即清理临时数据",
                        detail: "外部链接无法执行任何写入或删除数据库操作；取消确认面板后立即释放内存中的临时识别文本。"
                    )
                }
                .padding(.vertical, 4)
            }
        }
        .listStyle(.insetGrouped)
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("快捷记账")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let copiedHint {
                Text(copiedHint)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - LiveContainer 专属配置步骤

    @ViewBuilder
    private func liveContainerSetupSteps(launchURLBinding: Binding<String>) -> some View {
        let validation = CaptureRouter.validateLiveContainerLaunchURL(launchURLBinding.wrappedValue)

        VStack(alignment: .leading, spacing: 8) {
            Text("LiveContainer 专属说明")
                .font(.subheadline.weight(.semibold))
            Text("LiveContainer 中运行的应用无法直接向系统注册 liteledger:// 或 App Intents，需通过 LiveContainer 官方协议 livecontainer://livecontainer-launch?...&open-url=<Base64> 转发（已支持冷启动、热启动与前台运行）。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)

        VStack(alignment: .leading, spacing: 8) {
            Text("第 0 步：粘贴你的 LiveContainer 启动链接")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("在 LiveContainer 长按「轻记」→ Add to Home Screen → Copy Launch URL，粘贴到下方自动校验：")
                .font(.caption2)
                .foregroundStyle(.secondary)

            TextField("livecontainer://livecontainer-launch?bundle-name=...", text: launchURLBinding, axis: .vertical)
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(2...4)

            if !launchURLBinding.wrappedValue.isEmpty {
                Label(
                    validation.message,
                    systemImage: validation.isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption2)
                .foregroundStyle(validation.isValid ? financeColors.income : financeColors.budgetWarning)
            }

            if validation.isValid {
                Button("复制拼接前缀（含 &open-url=）") {
                    copyToPasteboard("\(validation.normalizedBase)&open-url=", notice: "已复制 LiveContainer 拼接前缀")
                }
                .font(.caption.weight(.semibold))
            }
        }
        .padding(.vertical, 4)

        stepRow(num: "1", title: "添加动作「截取屏幕」", detail: "输出变量：屏幕快照")
        stepRow(num: "2", title: "添加动作「从图像提取文本」", detail: "输入选择上一步的「屏幕快照」")
        stepRow(
            num: "3",
            title: "（推荐）添加动作「替换文本」脱敏卡号",
            detail: "开启正则表达式，查找 (?<!\\d)(?:\\d{4}[\\s-]?){3,4}\\d{3,4}(?!\\d) 替换为 [卡号已隐藏]"
        )
        stepRow(num: "4", title: "添加动作「URL 编码」", detail: "模式选「编码」，输入上一步提取的文字")
        stepRow(
            num: "5",
            title: "添加动作「文本」构造轻记内部链接",
            detail: "填写：liteledger://capture?source=shortcut&text=<URL 编码后的文本>"
        )
        stepRow(
            num: "6",
            title: "添加动作「Base64 编码」（关键：换行符设为「无」）",
            detail: "输入上一步「文本」，展开选项将 Line Breaks / 换行符 改为「无（None）」，否则 LiveContainer 无法解码"
        )
        stepRow(num: "7", title: "添加动作「URL 编码」保护 Base64", detail: "对上一步 Base64 结果再次 URL 编码（保护 + / = 符号）")
        stepRow(
            num: "8",
            title: "添加动作「打开 URL」（或 LiveContainer 的 Launch App）",
            detail: "填入：<你的 Launch URL>&open-url=<第 7 步 URL 编码结果>"
        )

        Button("复制内部链接前缀 liteledger://capture?source=shortcut&text=") {
            copyToPasteboard("liteledger://capture?source=shortcut&text=", notice: "已复制内部链接前缀")
        }
        .font(.caption.weight(.semibold))
    }

    // MARK: - 独立安装版配置步骤

    @ViewBuilder
    private var standaloneSetupSteps: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("方式 A：使用轻记内置动作（3 步，推荐）")
                .font(.subheadline.weight(.semibold))
            Text("仅适用于常规独立签名/安装的轻记；LiveContainer 请切换到「LiveContainer 版」。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)

        stepRow(num: "1", title: "添加动作「截取屏幕」")
        stepRow(num: "2", title: "添加动作「从图像提取文本」", detail: "输入：屏幕快照")
        stepRow(num: "3", title: "添加动作「轻记 · 识别账单文字」", detail: "参数「支付页面文字」选择「图像中的文本」")

        VStack(alignment: .leading, spacing: 6) {
            Text("方式 B：使用自定义 URL Scheme（4 步）")
                .font(.subheadline.weight(.semibold))
        }
        .padding(.top, 4)

        stepRow(num: "1", title: "截取屏幕 → 从图像提取文本 → URL 编码")
        stepRow(num: "2", title: "打开 URL", detail: "liteledger://capture?source=shortcut&text=<URL 编码后的文本>")
    }

    // MARK: - 剪贴板兜底方案步骤

    @ViewBuilder
    private func clipboardFallbackSteps(launchURL: String) -> some View {
        let clipboardInternalURL = URL(string: "liteledger://capture?source=clipboard")!
        let clipboardB64 = Data(clipboardInternalURL.absoluteString.utf8).base64EncodedString()
        let encodedB64 = clipboardB64.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clipboardB64

        VStack(alignment: .leading, spacing: 6) {
            Text("若 LiveContainer 旧版无法转发长文本参数，可用此 4 步稳定方案：")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)

        stepRow(num: "1", title: "添加动作「截取屏幕」")
        stepRow(num: "2", title: "添加动作「从图像提取文本」")
        stepRow(num: "3", title: "添加动作「拷贝至剪贴板」", detail: "展开勾「仅限本地」防止同步到其他设备")
        stepRow(
            num: "4",
            title: "添加动作「打开 URL」启动轻记",
            detail: "可直接在你的 Launch URL 后追加 &open-url=\(encodedB64)，拉起后点击「粘贴」按钮即可一键导入"
        )

        if let built = CaptureRouter.buildLiveContainerForwardURL(baseLaunchURL: launchURL, internalURL: clipboardInternalURL) {
            Button("复制已拼好的剪贴板模式启动链接") {
                copyToPasteboard(built.absoluteString, notice: "已复制剪贴板模式启动链接")
            }
            .font(.caption.weight(.semibold))
        }
    }

    // MARK: - 辅助组件

    private func stepRow(num: String, title: String, detail: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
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

    private func bulletRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(accent)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func copyToPasteboard(_ text: String, notice: String) {
        UIPasteboard.general.string = text
        withAnimation {
            copiedHint = notice
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation {
                copiedHint = nil
            }
        }
    }
}

// MARK: - 快捷记账测试台（内置脱敏样本 + 自定义文本模拟完整 URL 编解码）

private struct QuickCaptureTestBenchView: View {
    @Environment(\.ledgerAccent) private var accent
    @Binding var customText: String
    let onTriggerCapture: (CaptureInput) -> Void

    var body: some View {
        List {
            Section {
                ForEach(QuickCaptureTestSample.samples) { sample in
                    Button {
                        onTriggerCapture(
                            .text(
                                rawText: sample.ocrText,
                                source: .testSample,
                                platformHint: sample.platform,
                                requestId: "sample_\(sample.id)_\(UUID().uuidString.prefix(8))"
                            )
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "bolt.circle.fill")
                                .font(.title3)
                                .foregroundStyle(accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sample.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(sample.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("测试")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(accent)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("内置脱敏模拟样本")
            } footer: {
                Text("点击任意样本将按真实快捷指令流程解析并弹出「确认记账」面板，取消不会写入账本。")
            }

            Section {
                TextEditor(text: $customText)
                    .frame(minHeight: 110)
                    .font(.footnote)

                Button {
                    let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    if let url = CaptureRouter.buildInternalCaptureURL(text: trimmed, source: "shortcut", requestId: UUID().uuidString),
                       case .capture(let input) = CaptureRouter.parseCaptureURL(url) {
                        onTriggerCapture(input)
                    }
                } label: {
                    Text("模拟深链接解析并打开确认面板")
                        .frame(maxWidth: .infinity)
                }
                .ledgerAction()
                .disabled(customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("自定义文本模拟（验证 URL 编码与解析）")
            }
        }
        .listStyle(.insetGrouped)
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .navigationTitle("测试快捷记账")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 商户分类规则管理页（查看 / 新增 / 修改 / 删除）

struct MerchantCategoryRulesView: View {
    let preferences: PreferencesStore

    @State private var searchText: String = ""
    @State private var editingRule: MerchantCategoryRule?
    @State private var showAddSheet: Bool = false

    private var filteredRules: [MerchantCategoryRule] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return preferences.merchantCategoryRules }
        return preferences.merchantCategoryRules.filter { rule in
            let catName = CategoryCatalog.byId(rule.categoryId, custom: preferences.customCategories).name
            return rule.displayMerchant.localizedCaseInsensitiveContains(q) || catName.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        List {
            if filteredRules.isEmpty {
                Section {
                    ContentUnavailableView(
                        searchText.isEmpty ? "暂无商户分类规则" : "没有匹配的规则",
                        systemImage: "building.2",
                        description: Text(searchText.isEmpty
                            ? "在确认记账面板勾选「记住该商户的分类」，或点击右上角手动添加规则。"
                            : "试试搜索其他商户或分类名称。")
                    )
                }
            } else {
                Section {
                    ForEach(filteredRules) { rule in
                        let cat = CategoryCatalog.byId(rule.categoryId, custom: preferences.customCategories)
                        Button {
                            editingRule = rule
                        } label: {
                            HStack(spacing: 12) {
                                CategoryIconBadge(category: cat, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.displayMerchant)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(rule.transactionType.displayLabel) · \(cat.name)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        let toDelete = offsets.map { filteredRules[$0].id }
                        for id in toDelete {
                            preferences.deleteMerchantCategoryRule(id: id)
                        }
                    }
                } footer: {
                    Text("识别到相同或包含关系商户时，优先匹配这里的自定义规则。向左滑动可删除。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "搜索商户或分类")
        .observeBottomBarScroll(for: .settings)
        .toolbar(.hidden, for: .tabBar)
        .navigationTitle("商户分类规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新增商户规则")
            }
        }
        .sheet(isPresented: $showAddSheet) {
            MerchantRuleEditorSheet(preferences: preferences, existingRule: nil)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingRule) { rule in
            MerchantRuleEditorSheet(preferences: preferences, existingRule: rule)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }
}

private struct MerchantRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let preferences: PreferencesStore
    let existingRule: MerchantCategoryRule?

    @State private var merchantName: String = ""
    @State private var transactionType: TransactionType = .expense
    @State private var categoryId: String = "food_takeout"

    private var availableCategories: [LedgerCategory] {
        CategoryCatalog.forType(transactionType == .income ? .income : .expense, custom: preferences.customCategories)
    }

    private var canSave: Bool {
        MerchantCategoryMatcher.normalizeMerchant(merchantName).count >= 2 && !categoryId.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("商户名称") {
                    TextField("例如：瑞幸咖啡、盒马鲜生", text: $merchantName)
                }

                Section("匹配分类") {
                    Picker("交易类型", selection: $transactionType) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: transactionType) { _, _ in
                        if !availableCategories.contains(where: { $0.id == categoryId }) {
                            categoryId = availableCategories.first?.id ?? "other"
                        }
                    }

                    Picker("默认分类", selection: $categoryId) {
                        ForEach(availableCategories) { cat in
                            Text(cat.name).tag(cat.id)
                        }
                    }
                }
            }
            .navigationTitle(existingRule == nil ? "新增商户规则" : "编辑商户规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveRule()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                if let existingRule {
                    merchantName = existingRule.displayMerchant
                    transactionType = existingRule.transactionType == .income ? .income : .expense
                    categoryId = existingRule.categoryId
                } else {
                    categoryId = availableCategories.first?.id ?? "food_takeout"
                }
            }
        }
    }

    private func saveRule() {
        guard canSave else { return }
        if var existingRule {
            existingRule.displayMerchant = merchantName.trimmingCharacters(in: .whitespacesAndNewlines)
            existingRule.transactionType = transactionType
            existingRule.categoryId = categoryId
            preferences.updateMerchantCategoryRule(existingRule)
        } else {
            preferences.upsertMerchantCategoryRule(
                merchant: merchantName,
                type: transactionType,
                categoryId: categoryId
            )
        }
        dismiss()
    }
}
