import Foundation
import Observation

@MainActor
@Observable
final class AiConfigStore {
    private static let storageKey = "liteledger_ai_recognition_config_v1"

    private let defaults: UserDefaults
    let keyStore: SecretKeyStoreProtocol

    var config: AiRecognitionConfig {
        didSet { persist() }
    }

    init(defaults: UserDefaults = .standard, keyStore: SecretKeyStoreProtocol = KeychainStore.shared) {
        self.defaults = defaults
        self.keyStore = keyStore
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(AiRecognitionConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = AiRecognitionConfig()
        }
    }

    func apiKey(for provider: AiProviderType) -> String? {
        keyStore.getApiKey(for: provider.rawValue)
    }

    func maskedApiKey(for provider: AiProviderType) -> String? {
        keyStore.maskedKey(for: provider.rawValue)
    }

    func hasApiKey(for provider: AiProviderType) -> Bool {
        guard let key = apiKey(for: provider) else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func saveApiKey(_ key: String, for provider: AiProviderType) {
        keyStore.saveApiKey(key, for: provider.rawValue)
    }

    func deleteApiKey(for provider: AiProviderType) {
        keyStore.deleteApiKey(for: provider.rawValue)
    }

    func updateEndpoint(for provider: AiProviderType, baseUrl: String, modelId: String, timeoutSeconds: Int, disableThinking: Bool) {
        var updated = config
        let cleanUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        updated.providerConfigs[provider.rawValue] = ProviderEndpointConfig(
            baseUrl: cleanUrl,
            modelId: modelId.trimmingCharacters(in: .whitespacesAndNewlines),
            timeoutSeconds: min(max(timeoutSeconds, 10), 120),
            disableThinking: disableThinking
        )
        config = updated
    }

    func resetEndpointToDefault(for provider: AiProviderType) {
        var updated = config
        updated.providerConfigs[provider.rawValue] = ProviderEndpointConfig.defaultConfig(for: provider)
        config = updated
    }

    func recordTokenUsage(_ usage: TokenUsageInfo) {
        var updated = config
        updated.usageStats.totalCalls += 1
        updated.usageStats.totalPromptTokens += Int64(max(0, usage.promptTokens))
        updated.usageStats.totalCompletionTokens += Int64(max(0, usage.completionTokens))
        config = updated
    }

    func resetTokenUsageStats() {
        var updated = config
        updated.usageStats = TokenUsageStats()
        config = updated
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
