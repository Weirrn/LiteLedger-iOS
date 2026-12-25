import Foundation
import UIKit

/// 自动记账本地设备持久化存储（原子 JSON 写入 + 独立暂存截图目录 + 内容指纹去重索引）
/// - 严格隔离于 SwiftData 账本表与 WebDAV 同步协议，不触发跨平台 Schema 变更
@MainActor
final class AutoAccountingTaskStore {
    private static let currentSchemaVersion = 1
    private static let maxHistoryTasks = 300
    private static let maxKnownHashes = 5000

    private struct PersistedState: Codable {
        var schemaVersion: Int = 1
        var settings: AutoAccountingSettings = AutoAccountingSettings()
        var tasks: [AutoAccountingTask] = []
        var vouchers: [String: AutoVoucherRecord] = [:]
        var knownImageHashes: [String] = []
    }

    let baseDirectory: URL
    let stagingDirectory: URL
    private let stateFileURL: URL

    private(set) var settings: AutoAccountingSettings
    private(set) var tasks: [AutoAccountingTask]
    private(set) var vouchers: [String: AutoVoucherRecord]
    private var knownHashOrder: [String]
    private var knownHashSet: Set<String>

    init(baseDirectory: URL? = nil) {
        let dir = baseDirectory ?? FolderBookmarkManager.defaultStorageDirectory()
        self.baseDirectory = dir
        self.stagingDirectory = dir.appendingPathComponent("StagingImages", isDirectory: true)
        self.stateFileURL = dir.appendingPathComponent("auto_accounting_state.json")

        Self.ensureDirectory(dir)
        Self.ensureDirectory(stagingDirectory)

        if let loaded = Self.loadState(from: stateFileURL) {
            self.settings = loaded.settings
            self.tasks = loaded.tasks
            self.vouchers = loaded.vouchers
            self.knownHashOrder = loaded.knownImageHashes
            self.knownHashSet = Set(loaded.knownImageHashes)
        } else {
            self.settings = AutoAccountingSettings()
            self.tasks = []
            self.vouchers = [:]
            self.knownHashOrder = []
            self.knownHashSet = []
        }

        // 确保现有未清理任务中的图片指纹全部在已知索引内
        for task in tasks where !task.fileContentSha256.isEmpty {
            registerKnownHashInternal(task.fileContentSha256)
        }
    }

    // MARK: - 设置读写

    func updateSettings(_ mutate: (inout AutoAccountingSettings) -> Void) {
        mutate(&settings)
        persist()
    }

    // MARK: - 任务查询与生命周期

    var knownImageSha256Set: Set<String> {
        knownHashSet
    }

    var actionablePendingTasks: [AutoAccountingTask] {
        tasks.filter { $0.status.isActionablePending }
            .sorted { lhs, rhs in
                let lt = lhs.draft?.transactionDate ?? lhs.capturedAt ?? lhs.discoveredAt
                let rt = rhs.draft?.transactionDate ?? rhs.capturedAt ?? rhs.discoveredAt
                if lt != rt { return lt > rt }
                return lhs.discoveredAt > rhs.discoveredAt
            }
    }

    var inProgressTasks: [AutoAccountingTask] {
        tasks.filter { $0.status.isInProgress }
            .sorted { ($0.capturedAt ?? $0.discoveredAt) < ($1.capturedAt ?? $1.discoveredAt) }
    }

    var historyTasks: [AutoAccountingTask] {
        tasks.filter { $0.status.isTerminal }
            .sorted { ($0.confirmedAt ?? $0.recognizedAt ?? $0.discoveredAt) > ($1.confirmedAt ?? $1.recognizedAt ?? $1.discoveredAt) }
    }

    var failedTasks: [AutoAccountingTask] {
        tasks.filter { $0.status == .failed }
            .sorted { $0.discoveredAt > $1.discoveredAt }
    }

    /// 供确认面板判断是否有未确认的新批次，生成稳定签名以防重复弹窗
    func actionableBatchSignature() -> String {
        let ids = actionablePendingTasks.map(\.id).sorted()
        return ids.joined(separator: ",")
    }

    /// 应用启动时将因闪退或强杀中断在 `.recognizing` 状态的任务重置为 `.pending` 以便断点续识
    @discardableResult
    func recoverInterruptedTasksOnLaunch() -> Int {
        var recovered = 0
        for idx in tasks.indices {
            if tasks[idx].status == .recognizing {
                tasks[idx].status = .pending
                recovered += 1
            }
        }
        if recovered > 0 {
            persist()
        }
        return recovered
    }

    func task(byId id: String) -> AutoAccountingTask? {
        tasks.first { $0.id == id }
    }

    func task(byTransactionUid uid: String) -> AutoAccountingTask? {
        tasks.first { $0.linkedTransactionUid == uid }
    }

    /// 将扫描到的新截图入队并立即持久化（先保存安全暂存图，防止后续目录失权）
    @discardableResult
    func enqueueDiscoveredCandidate(
        _ candidate: ScannedScreenshotCandidate,
        imageData: Data,
        batchId: String,
        discoveredAt: Date = Date()
    ) -> AutoAccountingTask? {
        guard !knownHashSet.contains(candidate.fileContentSha256) else {
            return nil
        }

        let stagingName = saveStagingImageData(imageData)
        let task = AutoAccountingTask(
            sourceFileIdentifier: candidate.relativePath,
            sourceFileName: candidate.fileName,
            fileContentSha256: candidate.fileContentSha256,
            fileSizeBytes: candidate.fileSizeBytes,
            capturedAt: candidate.capturedAt,
            capturedTimeSource: candidate.capturedTimeSource,
            discoveredAt: discoveredAt,
            status: .pending,
            stagingImageName: stagingName,
            externalRelativePath: candidate.relativePath,
            batchId: batchId
        )

        tasks.insert(task, at: 0)
        registerKnownHashInternal(candidate.fileContentSha256)
        pruneHistoryIfNeeded()
        persist()
        return task
    }

    func updateTask(id: String, _ mutate: (inout AutoAccountingTask) -> Void) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tasks[idx])
        pruneHistoryIfNeeded()
        persist()
    }

    func updateTasks(_ mutate: (inout [AutoAccountingTask]) -> Void) {
        mutate(&tasks)
        pruneHistoryIfNeeded()
        persist()
    }

    func removeTaskFromHistory(id: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }),
              tasks[idx].status.isTerminal else { return }
        if let staging = tasks[idx].stagingImageName {
            deleteStagingImage(named: staging)
        }
        tasks.remove(at: idx)
        persist()
    }

    // MARK: - 凭证元数据管理

    func voucher(for transactionUid: String) -> AutoVoucherRecord? {
        vouchers[transactionUid]
    }

    func allVouchers() -> [AutoVoucherRecord] {
        Array(vouchers.values).sorted { $0.confirmedAt > $1.confirmedAt }
    }

    func upsertVoucher(_ record: AutoVoucherRecord) {
        vouchers[record.transactionUid] = record
        persist()
    }

    func updateVoucher(transactionUid: String, _ mutate: (inout AutoVoucherRecord) -> Void) {
        guard var existing = vouchers[transactionUid] else { return }
        mutate(&existing)
        vouchers[transactionUid] = existing
        persist()
    }

    func removeVoucherRecord(transactionUid: String) {
        guard vouchers.removeValue(forKey: transactionUid) != nil else { return }
        persist()
    }

    // MARK: - 暂存图片读写

    func saveStagingImageData(_ data: Data) -> String? {
        Self.ensureDirectory(stagingDirectory)
        let name = "stage_\(UUID().uuidString).img"
        let url = stagingDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    func stagingImageURL(named name: String?) -> URL? {
        guard let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else {
            return nil
        }
        let url = stagingDirectory.appendingPathComponent(clean)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func loadStagingImageData(named name: String?) -> Data? {
        guard let url = stagingImageURL(named: name) else { return nil }
        return try? Data(contentsOf: url)
    }

    func loadStagingUIImage(named name: String?) -> UIImage? {
        guard let data = loadStagingImageData(named: name) else { return nil }
        return UIImage(data: data)
    }

    func deleteStagingImage(named name: String?) {
        guard let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else {
            return
        }
        let url = stagingDirectory.appendingPathComponent(clean)
        try? FileManager.default.removeItem(at: url)
    }

    /// 统计暂存区孤立文件（属于终态任务或已不在任务表中的残留暂存图，待清理）
    func staleStagingFiles() -> [(url: URL, sizeBytes: Int64)] {
        let protectedNames = Set(
            tasks.filter { !$0.status.isTerminal }
                .compactMap(\.stagingImageName)
        )
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: stagingDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return files.compactMap { url in
            guard !protectedNames.contains(url.lastPathComponent) else { return nil }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return (url, max(0, size))
        }
    }

    func totalStagingFootprint() -> (count: Int, bytes: Int64) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: stagingDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0)
        }
        var total: Int64 = 0
        for file in files {
            let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            total += max(0, size)
        }
        return (files.count, total)
    }

    // MARK: - 持久化核心

    private func registerKnownHashInternal(_ sha256: String) {
        guard !sha256.isEmpty else { return }
        if knownHashSet.insert(sha256).inserted {
            knownHashOrder.append(sha256)
            if knownHashOrder.count > Self.maxKnownHashes {
                let overflow = knownHashOrder.count - Self.maxKnownHashes
                let removed = knownHashOrder.prefix(overflow)
                knownHashOrder.removeFirst(overflow)
                for h in removed {
                    knownHashSet.remove(h)
                }
            }
        }
    }

    private func pruneHistoryIfNeeded() {
        let terminalIndices = tasks.indices.filter { tasks[$0].status.isTerminal }
        guard terminalIndices.count > Self.maxHistoryTasks else { return }
        let sortedTerminal = terminalIndices.sorted { lhs, rhs in
            let lt = tasks[lhs].confirmedAt ?? tasks[lhs].discoveredAt
            let rt = tasks[rhs].confirmedAt ?? tasks[rhs].discoveredAt
            return lt > rt
        }
        let dropIndices = Set(sortedTerminal.dropFirst(Self.maxHistoryTasks))
        for idx in dropIndices.sorted(by: >) {
            if let staging = tasks[idx].stagingImageName {
                deleteStagingImage(named: staging)
            }
            tasks.remove(at: idx)
        }
    }

    func persist() {
        Self.ensureDirectory(baseDirectory)
        let state = PersistedState(
            schemaVersion: Self.currentSchemaVersion,
            settings: settings,
            tasks: tasks,
            vouchers: vouchers,
            knownImageHashes: knownHashOrder
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: stateFileURL, options: .atomic)
    }

    private static func loadState(from url: URL) -> PersistedState? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(PersistedState.self, from: data)
    }

    private static func ensureDirectory(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
