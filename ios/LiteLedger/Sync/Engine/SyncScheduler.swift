import Foundation
import Network
import Observation
import SwiftUI
import UIKit

enum SyncUIPhase: Equatable, Sendable {
    case disconnected
    case idle
    case syncing(String)
    case rateLimited(until: Date)
    case authRequired
    case error(String)

    var isSyncing: Bool {
        if case .syncing = self { return true }
        return false
    }
}

/// 智能低频自动同步策略（纯值类型，便于单测与精准控频）
/// - 切回前台/冷启动冷却 10 分钟，避免频繁切换微信/支付宝查账重复请求；
/// - 记账改动先原子写入本地 Outbox，退后台时一次性打包成 1 个批次上传，停留前台时安静满 2 分钟（最长 5 分钟）再合并上传。
struct SyncAutoCadencePolicy: Equatable, Sendable {
    var launchDelaySeconds: Double = 2.0
    var pullCooldownSeconds: TimeInterval = 600
    var pendingForegroundCooldownSeconds: TimeInterval = 120
    var mutationQuietDebounceSeconds: Double = 120
    var maxMutationBatchWaitSeconds: TimeInterval = 300
    var networkRecoveryDelaySeconds: Double = 3.0
    var autoTriggerDedupSeconds: TimeInterval = 5.0

    func shouldTriggerLaunchOrForegroundSync(
        secondsSinceLastSync: TimeInterval,
        pendingChangeCount: Int
    ) -> Bool {
        if pendingChangeCount > 0 {
            return secondsSinceLastSync >= pendingForegroundCooldownSeconds
        }
        return secondsSinceLastSync >= pullCooldownSeconds
    }

    func shouldTriggerNetworkRecoverySync(
        secondsSinceLastSync: TimeInterval,
        pendingChangeCount: Int
    ) -> Bool {
        pendingChangeCount > 0 || secondsSinceLastSync >= pullCooldownSeconds
    }
}

/// 自动同步调度与状态发布中心（@MainActor @Observable）
/// - 采用智能低频拉取（10 分钟冷却）+ 记账合包上传（退后台立即合包 / 前台安静 2 分钟防抖、最长 5 分钟）+ NWPathMonitor 网络恢复 + 指数退避与限流冷却。
@MainActor
@Observable
final class SyncScheduler {
    let repository: SyncRepository
    let engine: SyncEngine
    let backupManager: CloudBackupManager
    let attachmentService: SyncAttachmentService
    let keyStore: KeychainStore
    let cadencePolicy: SyncAutoCadencePolicy

    var phase: SyncUIPhase = .disconnected
    var stateSnapshot: SyncStateDTO
    var unresolvedConflicts: [SyncConflictItemDTO] = []
    var connectedDevices: [SyncDeviceHeartbeat] = []
    var cloudBackups: [CloudBackupEntry] = []
    var pendingEpochSwitch: PendingEpochSwitchInfo? = nil
    var lastReport: SyncCycleReport?
    var isOnline: Bool = true
    var isOnWiFi: Bool = false

    // 供单元测试或自定义注入覆盖 WebDAV 工厂
    var providerFactory: ((CloudStorageConfig, String) throws -> any CloudStorageProvider)?

    private var launchSyncTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var activeSyncTask: Task<Void, Never>?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var firstPendingAt: Date?
    private var lastAutoTriggerAt: Date?
    private var consecutiveFailures: Int = 0
    private var nextAllowedAutoSyncAt: Date?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.liteledger.ios.sync.network", qos: .utility)
    private var wasOffline: Bool = false

    init(
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        keyStore: KeychainStore = .syncShared,
        defaults: UserDefaults = .standard,
        cadencePolicy: SyncAutoCadencePolicy = SyncAutoCadencePolicy()
    ) {
        self.keyStore = keyStore
        self.cadencePolicy = cadencePolicy
        let repo = SyncRepository(ledgerStore: ledgerStore, preferences: preferences, defaults: defaults)
        self.repository = repo
        let deviceName = UIDevice.current.name
        let syncEngine = SyncEngine(repository: repo, deviceNameProvider: { deviceName })
        self.engine = syncEngine
        self.backupManager = CloudBackupManager(repository: repo, engine: syncEngine, deviceNameProvider: { deviceName })
        self.attachmentService = SyncAttachmentService(repository: repo)
        self.stateSnapshot = repo.readState()
        self.unresolvedConflicts = repo.fetchUnresolvedConflicts()
        self.phase = stateSnapshot.isSyncEnabled ? .idle : .disconnected

        ledgerStore.onLocalDataMutated = { [weak self] in
            self?.handleLocalMutation()
        }
        repo.onLocalSyncableChange = { [weak self] in
            self?.handleLocalMutation()
        }
    }

    // MARK: - 生命周期与网络监控

    func startMonitoring() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            let wifi = path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                self?.handleNetworkStatusChange(isOnline: online, isOnWiFi: wifi)
            }
        }
        monitor.start(queue: monitorQueue)
        self.pathMonitor = monitor
    }

    func triggerLaunchSync() {
        refreshLocalSnapshot()
        guard stateSnapshot.isSyncEnabled, repository.autoSyncEnabled else { return }
        guard cadencePolicy.shouldTriggerLaunchOrForegroundSync(
            secondsSinceLastSync: secondsSinceLastSync,
            pendingChangeCount: stateSnapshot.pendingChangeCount
        ) else { return }
        guard allowAutoTriggerNow() else { return }

        launchSyncTask?.cancel()
        let delay = cadencePolicy.launchDelaySeconds
        launchSyncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.syncNow(manual: false)
        }
    }

    func handleScenePhaseChange(_ scenePhase: ScenePhase) {
        switch scenePhase {
        case .active:
            refreshLocalSnapshot()
            guard stateSnapshot.isSyncEnabled, repository.autoSyncEnabled else { return }
            guard cadencePolicy.shouldTriggerLaunchOrForegroundSync(
                secondsSinceLastSync: secondsSinceLastSync,
                pendingChangeCount: stateSnapshot.pendingChangeCount
            ) else { return }
            guard allowAutoTriggerNow() else { return }

            launchSyncTask?.cancel()
            launchSyncTask = nil
            Task { [weak self] in
                await self?.syncNow(manual: false)
            }
        case .background:
            launchSyncTask?.cancel()
            launchSyncTask = nil
            debounceTask?.cancel()
            debounceTask = nil
            firstPendingAt = nil
            refreshLocalSnapshot()
            guard stateSnapshot.isSyncEnabled,
                  repository.autoSyncEnabled,
                  stateSnapshot.pendingChangeCount > 0,
                  isOnline else { return }
            flushPendingInBackgroundWindow()
        default:
            break
        }
    }

    private func handleNetworkStatusChange(isOnline online: Bool, isOnWiFi wifi: Bool) {
        let recovered = wasOffline && online
        self.isOnline = online
        self.isOnWiFi = wifi
        self.wasOffline = !online

        guard recovered, stateSnapshot.isSyncEnabled, repository.autoSyncEnabled else { return }
        refreshLocalSnapshot()
        guard cadencePolicy.shouldTriggerNetworkRecoverySync(
            secondsSinceLastSync: secondsSinceLastSync,
            pendingChangeCount: stateSnapshot.pendingChangeCount
        ) else { return }

        let delay = cadencePolicy.networkRecoveryDelaySeconds
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.isOnline else { return }
            await self.syncNow(manual: false)
        }
    }

    private func handleLocalMutation() {
        refreshLocalSnapshot()
        guard stateSnapshot.isSyncEnabled, repository.autoSyncEnabled else { return }

        let now = Date()
        if firstPendingAt == nil {
            firstPendingAt = now
        }
        let waited = now.timeIntervalSince(firstPendingAt ?? now)
        if waited >= cadencePolicy.maxMutationBatchWaitSeconds {
            debounceTask?.cancel()
            debounceTask = nil
            firstPendingAt = nil
            Task { [weak self] in
                await self?.syncNow(manual: false)
            }
            return
        }

        let quietWait = cadencePolicy.mutationQuietDebounceSeconds
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(quietWait))
            guard !Task.isCancelled else { return }
            self?.firstPendingAt = nil
            await self?.syncNow(manual: false)
        }
    }

    private func allowAutoTriggerNow() -> Bool {
        if phase.isSyncing { return false }
        let now = Date()
        if let last = lastAutoTriggerAt, now.timeIntervalSince(last) < cadencePolicy.autoTriggerDedupSeconds {
            return false
        }
        lastAutoTriggerAt = now
        return true
    }

    private func flushPendingInBackgroundWindow() {
        endBackgroundTaskIfNeeded()
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "LiteLedgerCloudSyncFlush") { [weak self] in
            Task { @MainActor [weak self] in
                self?.activeSyncTask?.cancel()
                self?.endBackgroundTaskIfNeeded()
            }
        }
        guard backgroundTaskId != .invalid else { return }

        Task { @MainActor [weak self] in
            await self?.syncNow(manual: false)
            self?.endBackgroundTaskIfNeeded()
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskId != .invalid else { return }
        let id = backgroundTaskId
        backgroundTaskId = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    // MARK: - 连接配置与测试

    func savedPassword() -> String? {
        keyStore.getApiKey(for: CloudStorageConfig.passwordKeychainAccount)
    }

    func testAndInspectConnection(
        config: CloudStorageConfig,
        password: String
    ) async throws -> RemoteSpaceInspection {
        let provider = try makeProvider(config: config, password: password)
        return try await engine.inspectRemoteSpace(using: provider)
    }

    func connect(
        config: CloudStorageConfig,
        password: String,
        strategy: InitialSyncStrategy
    ) async throws {
        let provider = try makeProvider(config: config, password: password)
        phase = .syncing("正在初始化云同步...")
        do {
            keyStore.saveApiKey(password, for: CloudStorageConfig.passwordKeychainAccount)
            let report = try await engine.connectAndInitialize(config: config, strategy: strategy, using: provider)
            lastReport = report
            consecutiveFailures = 0
            nextAllowedAutoSyncAt = nil
            refreshLocalSnapshot()
            phase = .idle
            await refreshConnectedDevices()
        } catch {
            refreshLocalSnapshot()
            handleSyncError(error)
            throw error
        }
    }

    func disconnect(clearPassword: Bool = true) {
        launchSyncTask?.cancel()
        launchSyncTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        activeSyncTask?.cancel()
        firstPendingAt = nil
        lastAutoTriggerAt = nil
        try? repository.disconnectCloudSync()
        if clearPassword {
            keyStore.deleteApiKey(for: CloudStorageConfig.passwordKeychainAccount)
        }
        connectedDevices = []
        consecutiveFailures = 0
        nextAllowedAutoSyncAt = nil
        refreshLocalSnapshot()
        phase = .disconnected
    }

    // MARK: - 执行同步

    func syncNow(manual: Bool = true) async {
        if manual {
            launchSyncTask?.cancel()
            launchSyncTask = nil
            debounceTask?.cancel()
            debounceTask = nil
            firstPendingAt = nil
        }
        refreshLocalSnapshot()
        guard stateSnapshot.isSyncEnabled else {
            phase = .disconnected
            return
        }
        guard isOnline else {
            if manual { phase = .error("当前无网络连接，恢复联网后将自动同步") }
            return
        }
        if !manual, let nextAt = nextAllowedAutoSyncAt, Date() < nextAt {
            return
        }
        if case .rateLimited(let until) = phase, Date() < until {
            return
        }
        guard let password = savedPassword(), !password.isEmpty else {
            phase = .authRequired
            return
        }

        let config = CloudStorageConfig(
            baseUrl: stateSnapshot.serverBaseUrl,
            remoteRootPath: stateSnapshot.remoteRootPath,
            username: stateSnapshot.username,
            allowInsecureLocalHTTP: repository.allowInsecureLocalHTTP
        )

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.phase = .syncing(manual ? "正在同步..." : "同步中...")
            do {
                let provider = try self.makeProvider(config: config, password: password)
                let report = try await self.engine.syncNow(using: provider)
                self.lastReport = report
                self.consecutiveFailures = 0
                self.nextAllowedAutoSyncAt = nil
                self.pendingEpochSwitch = nil
                self.refreshLocalSnapshot()
                if report.corruptedFilesSkipped > 0 {
                    self.phase = .error("已完成同步，已跳过 \(report.corruptedFilesSkipped) 个损坏的云端批次文件")
                } else {
                    self.phase = .idle
                }
                await self.runPostSyncMaintenanceIfEligible(using: provider)
            } catch SyncEngineError.remoteEpochAdvanced(let remoteEpoch, let sourceDeviceName) {
                self.refreshLocalSnapshot()
                let provider = try? self.makeProvider(config: config, password: password)
                let epochDoc: SyncEpochDocument? = if let provider {
                    await self.engine.fetchEpochDocument(epoch: remoteEpoch, using: provider)
                } else { nil }
                self.pendingEpochSwitch = PendingEpochSwitchInfo(
                    remoteEpoch: remoteEpoch,
                    sourceDeviceName: sourceDeviceName,
                    createdAtMs: epochDoc?.createdAtMs ?? SyncFileNaming.currentUtcMillis(),
                    restoredBackupTimeMs: epochDoc?.restoredBackupTimeMs,
                    unsyncedLocalCount: self.stateSnapshot.pendingChangeCount
                )
                self.phase = .error("设备「\(sourceDeviceName)」将账本恢复到了历史版本，请确认是否跟随切换")
            } catch {
                self.refreshLocalSnapshot()
                self.handleSyncError(error)
            }
        }
        activeSyncTask = task
        await task.value
    }

    // MARK: - 云备份与三模式恢复接口

    func refreshCloudBackups() async throws {
        let provider = try activeProvider()
        cloudBackups = try await backupManager.listBackups(using: provider)
    }

    @discardableResult
    func createCloudBackup(note: String = "手动云备份") async throws -> CloudBackupEntry {
        let provider = try activeProvider()
        let entry = try await backupManager.createBackup(note: note, using: provider)
        repository.preferences.lastBackupDate = Date()
        cloudBackups = (try? await backupManager.listBackups(using: provider)) ?? ([entry] + cloudBackups)
        return entry
    }

    func deleteCloudBackup(_ entry: CloudBackupEntry) async throws {
        let provider = try activeProvider()
        try await backupManager.deleteBackup(entry, using: provider)
        cloudBackups.removeAll { $0.fileName == entry.fileName }
    }

    func loadBackupTransactions(_ entry: CloudBackupEntry) async throws -> [CloudBackupTransactionItem] {
        let provider = try activeProvider()
        return try await backupManager.loadBackupTransactions(entry: entry, using: provider)
    }

    func restoreSelectedTransactions(entry: CloudBackupEntry, selectedUids: Set<String>) async throws -> BackupImportResult {
        let provider = try activeProvider()
        let result = try await backupManager.restoreSelectedTransactions(entry: entry, selectedUids: selectedUids, using: provider)
        refreshLocalSnapshot()
        if stateSnapshot.isSyncEnabled && isOnline {
            await syncNow(manual: true)
        }
        return result
    }

    func mergeCloudBackup(_ entry: CloudBackupEntry) async throws -> BackupImportResult {
        let provider = try activeProvider()
        let result = try await backupManager.mergeBackup(entry: entry, using: provider)
        refreshLocalSnapshot()
        if stateSnapshot.isSyncEnabled && isOnline {
            await syncNow(manual: true)
        }
        return result
    }

    func restoreFullCloudBackup(_ entry: CloudBackupEntry) async throws -> CloudBackupFullRestoreReport {
        let provider = try activeProvider()
        phase = .syncing("正在整本恢复并同步新代际...")
        do {
            let report = try await backupManager.restoreFullBackup(entry: entry, using: provider)
            pendingEpochSwitch = nil
            refreshLocalSnapshot()
            phase = .idle
            return report
        } catch {
            refreshLocalSnapshot()
            handleSyncError(error)
            throw error
        }
    }

    func adoptPendingRemoteEpoch(preserveUnsyncedLocal: Bool) async throws {
        guard let pending = pendingEpochSwitch else { return }
        let provider = try activeProvider()
        phase = .syncing("正在切换至云端最新版本...")
        do {
            let report = try await engine.adoptRemoteEpoch(
                targetEpoch: pending.remoteEpoch,
                preserveUnsyncedLocal: preserveUnsyncedLocal,
                using: provider
            )
            lastReport = report
            pendingEpochSwitch = nil
            refreshLocalSnapshot()
            phase = .idle
        } catch {
            refreshLocalSnapshot()
            handleSyncError(error)
            throw error
        }
    }

    // MARK: - 按需拉取远端票据照片（Phase 5）

    func downloadReceiptOnDemand(transactionUid: String, sha256: String) async throws -> UIImage {
        let provider = try activeProvider()
        return try await attachmentService.downloadReceiptOnDemand(
            transactionUid: transactionUid,
            sha256: sha256,
            using: provider
        )
    }

    private func activeProvider() throws -> any CloudStorageProvider {
        guard stateSnapshot.isSyncEnabled else { throw SyncEngineError.notConfigured }
        guard let password = savedPassword(), !password.isEmpty else { throw CloudStorageError.unauthorized }
        let config = CloudStorageConfig(
            baseUrl: stateSnapshot.serverBaseUrl,
            remoteRootPath: stateSnapshot.remoteRootPath,
            username: stateSnapshot.username,
            allowInsecureLocalHTTP: repository.allowInsecureLocalHTTP
        )
        return try makeProvider(config: config, password: password)
    }

    private func runPostSyncMaintenanceIfEligible(using provider: any CloudStorageProvider) async {
        guard isOnWiFi else { return }

        // 1. 可选：Wi-Fi 下静默上传未同步的票据照片（默认关闭）
        if repository.syncReceiptPhotosEnabled {
            _ = await attachmentService.uploadPendingAttachmentsIfNeeded(using: provider, maxPerRun: 10)
        }

        // 2. 自动每周云备份（仅当账本非空且距上次自动备份 >= 7 天）
        let weekMs: Int64 = 7 * 86_400_000
        let nowMs = SyncFileNaming.currentUtcMillis()
        let dueForAutoBackup = repository.autoWeeklyBackupEnabled
            && stateSnapshot.localTransactionCount > 0
            && (repository.lastAutoBackupAtMs == 0 || (nowMs - repository.lastAutoBackupAtMs) >= weekMs)
        if dueForAutoBackup {
            if (try? await backupManager.createBackup(note: "自动每周备份", using: provider)) != nil {
                repository.lastAutoBackupAtMs = nowMs
                repository.preferences.lastBackupDate = Date()
            }
        }
    }

    func refreshConnectedDevices() async {
        guard stateSnapshot.isSyncEnabled,
              let password = savedPassword(), !password.isEmpty else {
            connectedDevices = []
            return
        }
        let config = CloudStorageConfig(
            baseUrl: stateSnapshot.serverBaseUrl,
            remoteRootPath: stateSnapshot.remoteRootPath,
            username: stateSnapshot.username,
            allowInsecureLocalHTTP: repository.allowInsecureLocalHTTP
        )
        guard let provider = try? makeProvider(config: config, password: password) else { return }
        if let list = try? await engine.fetchConnectedDevices(using: provider) {
            connectedDevices = list
        }
    }

    func resolveConflict(conflictId: String, choice: SyncConflictResolutionChoice) async {
        do {
            try repository.resolveConflict(conflictId: conflictId, choice: choice)
            refreshLocalSnapshot()
            if stateSnapshot.isSyncEnabled && isOnline {
                await syncNow(manual: true)
            }
        } catch {
            phase = .error("解决冲突失败：\(error.localizedDescription)")
        }
    }

    func refreshLocalSnapshot() {
        stateSnapshot = repository.readState()
        unresolvedConflicts = repository.fetchUnresolvedConflicts()
        if !stateSnapshot.isSyncEnabled {
            phase = .disconnected
        }
    }

    // MARK: - 辅助逻辑

    var statusSummaryText: String {
        if !stateSnapshot.isSyncEnabled { return "未开启" }
        if !unresolvedConflicts.isEmpty { return "\(unresolvedConflicts.count) 项冲突" }
        switch phase {
        case .disconnected: return "未开启"
        case .syncing: return "同步中..."
        case .authRequired: return "密码失效"
        case .rateLimited: return "限流冷却中"
        case .error: return "同步异常"
        case .idle:
            if stateSnapshot.pendingChangeCount > 0 {
                return "待同步 \(stateSnapshot.pendingChangeCount) 项"
            }
            return "已同步"
        }
    }

    private var secondsSinceLastSync: TimeInterval {
        guard stateSnapshot.lastSyncAtMs > 0 else { return .greatestFiniteMagnitude }
        let last = Date(timeIntervalSince1970: Double(stateSnapshot.lastSyncAtMs) / 1000.0)
        return Date().timeIntervalSince(last)
    }

    private func makeProvider(config: CloudStorageConfig, password: String) throws -> any CloudStorageProvider {
        if let factory = providerFactory {
            return try factory(config, password)
        }
        return try WebDAVStorageProvider(config: config, password: password)
    }

    private func handleSyncError(_ error: Error) {
        if let storageErr = error as? CloudStorageError {
            switch storageErr {
            case .unauthorized:
                phase = .authRequired
                nextAllowedAutoSyncAt = nil
                return
            case .rateLimited(let seconds):
                let cooldown = TimeInterval(seconds ?? 1800) // 默认冷却 30 分钟
                let until = Date().addingTimeInterval(cooldown)
                phase = .rateLimited(until: until)
                nextAllowedAutoSyncAt = until
                return
            default:
                break
            }
        }
        consecutiveFailures += 1
        let backoffTable: [TimeInterval] = [30, 60, 300, 900]
        let delay = backoffTable[min(consecutiveFailures - 1, backoffTable.count - 1)]
        nextAllowedAutoSyncAt = Date().addingTimeInterval(delay)
        phase = .error(error.localizedDescription)
    }
}
