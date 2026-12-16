import SwiftUI

struct AiSettingsSheet: View {
    private enum Field: Hashable { case endpoint, model, key }
    @FocusState private var field: Field?

    @Environment(\.dismiss) private var dismiss
    let aiConfigStore: AiConfigStore

    @State private var baseUrl = ""
    @State private var modelId = ""
    @State private var timeoutSeconds = 35
    @State private var disableThinking = true
    @State private var apiKeyInput = ""
    @State private var isTesting = false
    @State private var testResult: AiConnectionTestResult?

    private var activeProvider: AiProviderType {
        aiConfigStore.config.activeProvider
    }

    var body: some View {
        @Bindable var store = aiConfigStore

        NavigationStack {
            Form {
                Section {
                    Picker("识别模式", selection: $store.config.recognitionMode) {
                        ForEach(RecognitionMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(store.config.recognitionMode.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("识别策略")
                }

                Section("隐私与降级保护") {
                    Toggle("允许调用云端 AI", isOn: $store.config.cloudAiEnabled)
                    Toggle("云端失败自动降级本地", isOn: $store.config.autoFallbackToLocal)
                    Toggle("优先仅上传脱敏 OCR 文本", isOn: $store.config.preferOcrTextForAi)
                    Toggle("允许上传压缩原图（复杂票据）", isOn: $store.config.cloudImageConsentAccepted)
                }

                Section {
                    Picker("服务商", selection: $store.config.activeProvider) {
                        ForEach(AiProviderType.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .onChange(of: store.config.activeProvider) { _, newProvider in
                        field = nil
                        loadProviderFields(for: newProvider)
                        testResult = nil
                    }

                    TextField("Base URL", text: $baseUrl)
                        .focused($field, equals: .endpoint)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    TextField("模型 ID", text: $modelId)
                        .focused($field, equals: .model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !activeProvider.presetModels.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(activeProvider.presetModels) { preset in
                                    Button(preset.label) {
                                        field = nil
                                        modelId = preset.modelId
                                    }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }

                    Stepper("超时时间：\(timeoutSeconds) 秒", value: $timeoutSeconds, in: 10...120, step: 5)

                    if activeProvider.supportsThinkingToggle {
                        Toggle("关闭深度思考（更快更省 Token）", isOn: $disableThinking)
                    }

                    Button("保存当前服务商端点配置") {
                        aiConfigStore.updateEndpoint(
                            for: activeProvider,
                            baseUrl: baseUrl,
                            modelId: modelId,
                            timeoutSeconds: timeoutSeconds,
                            disableThinking: disableThinking
                        )
                    }

                    Button("恢复官方默认地址与模型", role: .destructive) {
                        aiConfigStore.resetEndpointToDefault(for: activeProvider)
                        loadProviderFields(for: activeProvider)
                    }
                } header: {
                    Text("云端模型服务商")
                }

                Section {
                    if let masked = aiConfigStore.maskedApiKey(for: activeProvider) {
                        HStack {
                            Label("已存 Keychain", systemImage: "lock.shield.fill")
                                .foregroundStyle(.green)
                            Spacer()
                            Text(masked)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    SecureField("输入 \(activeProvider.displayName) API Key", text: $apiKeyInput)
                        .focused($field, equals: .key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("保存到 Keychain") {
                            field = nil
                            aiConfigStore.saveApiKey(apiKeyInput, for: activeProvider)
                            apiKeyInput = ""
                        }
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if aiConfigStore.hasApiKey(for: activeProvider) {
                            Button("删除密钥", role: .destructive) {
                                aiConfigStore.deleteApiKey(for: activeProvider)
                            }
                        }
                    }

                    Button {
                        runConnectionTest()
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView().padding(.trailing, 4)
                            }
                            Text(isTesting ? "正在测试连通性…" : "测试 API 连接")
                        }
                    }
                    .disabled(isTesting)

                    if let testResult {
                        Label(
                            testResult.message,
                            systemImage: testResult.success ? "checkmark.circle.fill" : "xmark.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(testResult.success ? .green : .red)
                    }
                } header: {
                    Text("API Key（安全存储于 Keychain）")
                } footer: {
                    Text("API Key 仅保存在本机 Apple Keychain 中，按服务商严格隔离，绝不写入普通配置或同步上传。")
                }

                Section("本地 Token 用量统计") {
                    LabeledContent("累计调用次数", value: "\(aiConfigStore.config.usageStats.totalCalls) 次")
                    LabeledContent("总消耗 Tokens", value: "\(aiConfigStore.config.usageStats.totalTokens)")
                    if aiConfigStore.config.usageStats.totalCalls > 0 {
                        Button("重置统计", role: .destructive) {
                            aiConfigStore.resetTokenUsageStats()
                        }
                    }
                }
            }
            .ledgerKeyboard($field, order: [.endpoint, .model, .key])
            .navigationTitle("AI 与智能识别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        aiConfigStore.updateEndpoint(
                            for: activeProvider,
                            baseUrl: baseUrl,
                            modelId: modelId,
                            timeoutSeconds: timeoutSeconds,
                            disableThinking: disableThinking
                        )
                        dismiss()
                    }
                }
            }
            .onAppear {
                loadProviderFields(for: activeProvider)
            }
        }
    }

    private func loadProviderFields(for provider: AiProviderType) {
        let ep = aiConfigStore.config.endpoint(for: provider)
        baseUrl = ep.baseUrl
        modelId = ep.modelId
        timeoutSeconds = ep.timeoutSeconds
        disableThinking = ep.disableThinking
    }

    private func runConnectionTest() {
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (aiConfigStore.apiKey(for: activeProvider) ?? "")
            : apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            testResult = AiConnectionTestResult(success: false, message: "请先输入或保存 API Key。", latencyMs: 0, tokenUsage: nil)
            return
        }

        let endpoint = ProviderEndpointConfig(
            baseUrl: baseUrl,
            modelId: modelId,
            timeoutSeconds: timeoutSeconds,
            disableThinking: disableThinking
        )
        isTesting = true
        Task {
            let res = await OpenAICompatibleClient.testConnection(
                provider: activeProvider,
                endpoint: endpoint,
                apiKey: key
            )
            if let usage = res.tokenUsage {
                aiConfigStore.recordTokenUsage(usage)
            }
            testResult = res
            isTesting = false
        }
    }
}
