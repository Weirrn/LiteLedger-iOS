import Foundation
import Observation
import SwiftUI

/// 自动记账全局核心协调器（@MainActor + Swift 6 严格并发安全）
/// - 统一调度：生命周期防抖扫描 -> 并发受限后台 OCR（上限 2 张）-> 布局解析与分类 -> 两层去重 -> 批量确认入账 -> 凭证生命周期清理
@MainActor
@Observable
final class AutoAccountingCoordinator {
    typealias OcrProvider = @Sendable (Data) async throws -> OcrDocument

    private static let automaticScanCooldownSeconds: TimeInterval = 4.0
    private static let automaticCleanupIntervalSeconds: TimeInterval = 30 * 60
    private static let maxConcurrentOcrWorkers = 2
    private static let progressBannerDelayMilliseconds: UInt64 = 350

    let taskStore: AutoAccountingTaskStore
    let bookmarkManager: any FolderBookmarkManaging
    let voucherManager: VoucherLifecycleManager

    private let ledgerStore: LedgerStore
    private let preferences: PreferencesStore
    private let aiConfigStore: AiConfigStore
    private let orchestrator: RecognitionOrchestrator
    private let ocrProvider: OcrProvider
    private let writeStabilitySeconds: TimeInterval

    // MARK: - UI 可观察状态

    var settings: AutoAccountingSettings
    var authorizationStatus: FolderAuthorizationStatus = .notConfigured
    var progress: AutoAccountingProgress = AutoAccountingProgress()
    /// 延迟显示的轻量进度条标志（避免极快任务短暂闪烁）
    var showProgressBanner: Bool = false
    var pendingTasks: [AutoAccountingTask] = []
    var historyTasks: [AutoAccountingTask] = []
    var failedTasks: [AutoAccountingTask] = []
    var storageStats: AutoAccountingStorageStats = AutoAccountingStorageStats(
        activeVoucherCount: 0,
        pinnedVoucherCount: 0,
        voucherBytes: 0,
        stagingCount: 0,
        stagingBytes: 0
    )

    /// 触发统一批量确认面板展示信号（由 RootTabView 协调，不抢占其他弹窗）
    var shouldAutoPresentBatchSheet: Bool = false
    /// 批量确认防连点提交锁
    private(set) var isCommitting: Bool = false
    /// 最近一次扫描/操作状态提示
    var lastScanNotice: String? = nil

    private var scanAndRecognizeTask: Task<Void, Never>?
    private var progressDelayTask: Task<Void, Never>?
    private var lastAutomaticScanTriggerAt: Date?
    private var isPipelineRunning: Bool = false

    init(
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        aiConfigStore: AiConfigStore,
        taskStore: AutoAccountingTaskStore? = nil,
        bookmarkManager: (any FolderBookmarkManaging)? = nil,
        ocrProvider: @escaping OcrProvider = { data in
            try await VisionOcrEngine.recognize(imageData: data)
        },
        writeStabilitySeconds: TimeInterval = ScreenshotFileScanner.defaultWriteStabilitySeconds
    ) {
        let store = taskStore ?? AutoAccountingTaskStore()
        let bookmarks = bookmarkManager ?? FolderBookmarkManager(storageDirectory: store.baseDirectory)

        self.ledgerStore = ledgerStore
        self.preferences = preferences
        self.aiConfigStore = aiConfigStore
        self.taskStore = store
        self.bookmarkManager = bookmarks
        self.voucherManager = VoucherLifecycleManager(taskStore: store, bookmarkManager: bookmarks)
        self.orchestrator = RecognitionOrchestrator(aiConfigStore: aiConfigStore)
        self.ocrProvider = ocrProvider
        self.writeStabilitySeconds = writeStabilitySeconds
        self.settings = store.settings

        attachUndoObserver()
        reloadPublishedState()
    }

    // MARK: - 生命周期入口

    func handleAppLaunch() {
        let recovered = taskStore.recoverInterruptedTasksOnLaunch()
        authorizationStatus = bookmarkManager.probeAuthorizationStatus()
        runPeriodicCleanupIfDue()
        reloadPublishedState()

        if recovered > 0 || !taskStore.inProgressTasks.isEmpty {
            startRecognitionPipelineIfNeeded(reason: "launch_resume")
        }
        if settings.isEnabled {
            triggerAutomaticScanIfEligible(force: false)
        }
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        guard phase == .active else { return }
        authorizationStatus = bookmarkManager.probeAuthorizationStatus()
        runPeriodicCleanupIfDue()
        reloadPublishedState()

        if !taskStore.inProgressTasks.isEmpty {
            startRecognitionPipelineIfNeeded(reason: "foreground_resume")
        }
        if settings.isEnabled && settings.autoScanOnForeground {
            triggerAutomaticScanIfEligible(force: false)
        }
    }

    // MARK: - 设置更新

    func updateSettings(_ mutate: (inout AutoAccountingSettings) -> Void) {
        let oldRetention = taskStore.settings.retentionPolicy
        taskStore.updateSettings(mutate)
        settings = taskStore.settings

        // 若用户调短了截图保留时间，按新策略检查到期清理（绝不触碰未确认任务）
        if oldRetention != settings.retentionPolicy {
            _ = voucherManager.runPolicyCleanup(ledgerStore: ledgerStore, settings: settings)
        }
        reloadPublishedState()
    }

    // MARK: - 目录授权与一次性导入（含 LiveContainer 降级路径）

    @discardableResult
    func authorizeFolder(url: URL) -> Result<FolderAuthorizationInfo, Error> {
        do {
            let info = try bookmarkManager.authorizeFolder(url: url)
            taskStore.updateSettings { s in
                s.authorizedFolderName = info.folderName
                s.authorizedFolderDisplayHint = info.displayHint
                s.isAuthorizedFolderUbiquitous = info.isUbiquitous
                s.lastFolderVerifiedAt = info.verifiedAt
                s.isEnabled = true
            }
            authorizationStatus = .authorized
            lastScanNotice = "已授权目录「\(info.folderName)」"
            reloadPublishedState()
            triggerManualScan(showFeedbackToast: false)
            return .success(info)
        } catch {
            authorizationStatus = bookmarkManager.probeAuthorizationStatus()
            lastScanNotice = error.localizedDescription
            reloadPublishedState()
            return .failure(error)
        }
    }

    func clearAuthorizedFolder() {
        bookmarkManager.clearAuthorization()
        taskStore.updateSettings { s in
            s.authorizedFolderName = ""
            s.authorizedFolderDisplayHint = ""
            s.isAuthorizedFolderUbiquitous = false
            s.lastFolderVerifiedAt = nil
        }
        authorizationStatus = .notConfigured
        reloadPublishedState()
    }

    /// 一次性手动选择文件夹扫描导入（即使在 LiveContainer 环境下书签无法持久化，也能稳定完成当次扫描）
    func importOnceFromFolder(url: URL) async {
        guard !isPipelineRunning else { return }
        isPipelineRunning = true
        beginProgress(isScanning: true)
        defer {
            isPipelineRunning = false
            finishProgress()
        }

        let knownHashes = taskStore.knownImageSha256Set
        let stability = writeStabilitySeconds
        let scanOutcome: Result<[(ScannedScreenshotCandidate, Data)], Error> = await Task.detached(priority: .utility) {
            let started = url.startAccessingSecurityScopedResource()
            defer {
                if started { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let output = try ScreenshotFileScanner.scanDirectory(
                    at: url,
                    knownSha256Set: knownHashes,
                    writeStabilitySeconds: stability
                )
                var loaded: [(ScannedScreenshotCandidate, Data)] = []
                for cand in output.newCandidates {
                    if let data = try? Data(contentsOf: cand.url), !data.isEmpty {
                        loaded.append((cand, data))
                    }
                }
                return .success(loaded)
            } catch {
                return .failure(error)
            }
        }.value

        switch scanOutcome {
        case .success(let items):
            let batchId = UUID().uuidString
            var enqueuedCount = 0
            for (cand, data) in items {
                if taskStore.enqueueDiscoveredCandidate(cand, imageData: data, batchId: batchId) != nil {
                    enqueuedCount += 1
                }
            }
            taskStore.updateSettings { $0.lastScanAt = Date() }
            reloadPublishedState()
            if enqueuedCount > 0 {
                await recognizeAllPendingTasks()
            } else {
                lastScanNotice = "所选目录中没有新的支付截图"
                ledgerStore.showToast("所选目录中没有新的支付截图")
            }
        case .failure(let error):
            lastScanNotice = "读取目录失败：\(error.localizedDescription)"
            ledgerStore.showToast("无法读取所选目录")
        }
    }

    // MARK: - 扫描与异步识别管线

    func triggerManualScan(showFeedbackToast: Bool = true) {
        triggerScanPipeline(isManual: true, showFeedbackToast: showFeedbackToast)
    }

    func triggerAutomaticScanIfEligible(force: Bool = false) {
        guard settings.isEnabled else { return }
        if !force, let last = lastAutomaticScanTriggerAt,
           Date().timeIntervalSince(last) < Self.automaticScanCooldownSeconds {
            return
        }
        lastAutomaticScanTriggerAt = Date()
        triggerScanPipeline(isManual: false, showFeedbackToast: false)
    }

    /// 供测试或同步等待完整扫描+识别周期的 async 方法
    func scanAndRecognizeNow(isManual: Bool = true, showFeedbackToast: Bool = false) async {
        guard !isPipelineRunning else { return }
        isPipelineRunning = true
        beginProgress(isScanning: true)
        defer {
            isPipelineRunning = false
            finishProgress()
        }

        let knownHashes = taskStore.knownImageSha256Set
        let stability = writeStabilitySeconds
        let bookmarks = bookmarkManager

        // 在后台线程执行安全作用域目录列举、流式哈希去重与暂存字节读取，绝不阻塞主线程
        let accessResult: FolderAccessResult<(ScreenshotScanOutput, [(ScannedScreenshotCandidate, Data)])> = await Task.detached(priority: .utility) {
            bookmarks.withAuthorizedFolder { folderURL in
                let output = try ScreenshotFileScanner.scanDirectory(
                    at: folderURL,
                    knownSha256Set: knownHashes,
                    writeStabilitySeconds: stability
                )
                var loaded: [(ScannedScreenshotCandidate, Data)] = []
                loaded.reserveCapacity(output.newCandidates.count)
                for candidate in output.newCandidates {
                    var readData: Data?
                    let coordinator = NSFileCoordinator()
                    var coordErr: NSError?
                    coordinator.coordinate(readingItemAt: candidate.url, options: .withoutChanges, error: &coordErr) { coordURL in
                        readData = try? Data(contentsOf: coordURL)
                    }
                    if let data = readData, !data.isEmpty {
                        loaded.append((candidate, data))
                    }
                }
                return (output, loaded)
            }
        }.value

        authorizationStatus = accessResult.status

        switch accessResult {
        case .notConfigured:
            if isManual && showFeedbackToast {
                ledgerStore.showToast("请先选择识别文件夹")
            }
            reloadPublishedState()
            if !taskStore.inProgressTasks.isEmpty {
                await recognizeAllPendingTasks()
            }
            return

        case .authorizationExpired(let msg), .folderMissing(let msg), .accessDenied(let msg), .ioFailure(let msg):
            lastScanNotice = msg
            if isManual && showFeedbackToast {
                ledgerStore.showToast("目录授权不可用，请重新授权")
            }
            reloadPublishedState()
            // 即使外部目录失权，仍继续完成已安全暂存到本地的待识别任务
            if !taskStore.inProgressTasks.isEmpty {
                await recognizeAllPendingTasks()
            }
            return

        case .success(let (scanOutput, loadedItems)):
            let now = Date()
            let batchId = UUID().uuidString
            var enqueuedCount = 0

            for (candidate, data) in loadedItems {
                if taskStore.enqueueDiscoveredCandidate(candidate, imageData: data, batchId: batchId, discoveredAt: now) != nil {
                    enqueuedCount += 1
                }
            }

            taskStore.updateSettings { s in
                s.lastFolderVerifiedAt = now
                s.lastScanAt = now
            }

            progress.downloadingICloudCount = scanOutput.triggeredICloudDownloadCount

            if scanOutput.triggeredICloudDownloadCount > 0 {
                lastScanNotice = "发现 \(scanOutput.triggeredICloudDownloadCount) 张 iCloud 截图正在下载，下载完成后自动识别"
            } else if scanOutput.truncatedBySafetyCap {
                lastScanNotice = "目录截图较多，本批先处理 \(enqueuedCount) 张，完成后可继续扫描剩余截图"
            } else if enqueuedCount > 0 {
                lastScanNotice = "发现 \(enqueuedCount) 张新截图"
            } else {
                lastScanNotice = nil
                if isManual && showFeedbackToast {
                    if !taskStore.actionablePendingTasks.isEmpty {
                        ledgerStore.showToast("暂无新增截图，仍有 \(taskStore.actionablePendingTasks.count) 笔待处理")
                    } else {
                        ledgerStore.showToast("扫描完成，暂无新增支付截图")
                    }
                }
            }

            reloadPublishedState()

            if !taskStore.inProgressTasks.isEmpty {
                await recognizeAllPendingTasks()
            } else if isManual && !taskStore.actionablePendingTasks.isEmpty {
                shouldAutoPresentBatchSheet = true
            }
        }
    }

    private func triggerScanPipeline(isManual: Bool, showFeedbackToast: Bool) {
        guard !isPipelineRunning else { return }
        scanAndRecognizeTask?.cancel()
        scanAndRecognizeTask = Task { [weak self] in
            guard let self else { return }
            await self.scanAndRecognizeNow(isManual: isManual, showFeedbackToast: showFeedbackToast)
        }
    }

    private func startRecognitionPipelineIfNeeded(reason _: String) {
        guard !isPipelineRunning, !taskStore.inProgressTasks.isEmpty else { return }
        scanAndRecognizeTask?.cancel()
        scanAndRecognizeTask = Task { [weak self] in
            guard let self else { return }
            self.isPipelineRunning = true
            self.beginProgress(isScanning: false)
            defer {
                self.isPipelineRunning = false
                self.finishProgress()
            }
            await self.recognizeAllPendingTasks()
        }
    }

    private struct OcrWorkItem: Sendable {
        let taskId: String
        let fileHash: String
        let imageData: Data?
        let capturedAt: Date?
        let capturedTimeSource: TransactionTimeSource
    }

    private struct OcrWorkerOutput: Sendable {
        let taskId: String
        let fileHash: String
        let capturedAt: Date?
        let capturedTimeSource: TransactionTimeSource
        let ocrDocument: OcrDocument?
        let failureReason: String?
    }

    nonisolated private static func runOcrWorker(
        item: OcrWorkItem,
        provider: OcrProvider
    ) async -> OcrWorkerOutput {
        guard let data = item.imageData, !data.isEmpty else {
            return OcrWorkerOutput(
                taskId: item.taskId,
                fileHash: item.fileHash,
                capturedAt: item.capturedAt,
                capturedTimeSource: item.capturedTimeSource,
                ocrDocument: nil,
                failureReason: "无法读取本地暂存图片，可能已被清理或损坏。"
            )
        }
        guard ScreenshotFileScanner.isValidImageHeader(data) else {
            return OcrWorkerOutput(
                taskId: item.taskId,
                fileHash: item.fileHash,
                capturedAt: item.capturedAt,
                capturedTimeSource: item.capturedTimeSource,
                ocrDocument: nil,
                failureReason: "图片文件损坏或格式不受支持，已跳过。"
            )
        }
        do {
            let doc = try await provider(data)
            return OcrWorkerOutput(
                taskId: item.taskId,
                fileHash: item.fileHash,
                capturedAt: item.capturedAt,
                capturedTimeSource: item.capturedTimeSource,
                ocrDocument: doc,
                failureReason: nil
            )
        } catch {
            return OcrWorkerOutput(
                taskId: item.taskId,
                fileHash: item.fileHash,
                capturedAt: item.capturedAt,
                capturedTimeSource: item.capturedTimeSource,
                ocrDocument: nil,
                failureReason: "本地文字识别失败：\(error.localizedDescription)"
            )
        }
    }

    /// 并发受限的后台识别池（同时最多 2 张执行 Apple Vision OCR，单张失败隔离，每完成 1 张即落盘持久化）
    func recognizeAllPendingTasks() async {
        let queue = taskStore.inProgressTasks
        guard !queue.isEmpty else { return }

        progress.isScanning = false
        progress.isRecognizing = true
        progress.totalCount = queue.count
        progress.completedCount = 0

        var workItems: [OcrWorkItem] = []
        workItems.reserveCapacity(queue.count)
        for task in queue {
            taskStore.updateTask(id: task.id) { item in
                item.status = .recognizing
            }
            let data = taskStore.loadStagingImageData(named: task.stagingImageName)
            workItems.append(
                OcrWorkItem(
                    taskId: task.id,
                    fileHash: task.fileContentSha256,
                    imageData: data,
                    capturedAt: task.capturedAt,
                    capturedTimeSource: task.capturedTimeSource
                )
            )
        }
        reloadPublishedState()

        let provider = self.ocrProvider
        let maxWorkers = Self.maxConcurrentOcrWorkers

        await withTaskGroup(of: OcrWorkerOutput.self) { group in
            var nextIndex = 0
            let initialCount = min(maxWorkers, workItems.count)
            while nextIndex < initialCount {
                let item = workItems[nextIndex]
                nextIndex += 1
                group.addTask {
                    await Self.runOcrWorker(item: item, provider: provider)
                }
            }

            while let workerOutput = await group.next() {
                await applyOcrResultAndPersist(
                    taskId: workerOutput.taskId,
                    fileHash: workerOutput.fileHash,
                    capturedAt: workerOutput.capturedAt,
                    capturedTimeSource: workerOutput.capturedTimeSource,
                    ocrDocument: workerOutput.ocrDocument,
                    ocrError: workerOutput.failureReason,
                    forceCloudAi: false
                )
                progress.completedCount += 1

                if nextIndex < workItems.count {
                    let item = workItems[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.runOcrWorker(item: item, provider: provider)
                    }
                }
            }
        }

        // 整批完成后做一次跨任务全局重复重算（确保并发乱序完成时同批次重复检测完全确定）
        refreshDuplicatesAcrossPendingQueue()
        reloadPublishedState()

        // 统一批量弹窗控制：不重复打扰已点「稍后处理」且无新增变化的同一批数据
        let signature = taskStore.actionableBatchSignature()
        if !signature.isEmpty,
           settings.autoPresentConfirmSheet,
           signature != settings.dismissedBatchSignature {
            shouldAutoPresentBatchSheet = true
        }
    }

    /// 单张重新识别（支持可选强制云端 AI，不阻塞其他任务）
    func retryRecognition(taskId: String, forceCloudAi: Bool = false) async {
        guard let task = taskStore.task(byId: taskId) else { return }
        guard let data = taskStore.loadStagingImageData(named: task.stagingImageName), !data.isEmpty else {
            taskStore.updateTask(id: taskId) { item in
                item.status = .failed
                item.failureReason = "暂存截图已不存在，无法重新识别。"
            }
            reloadPublishedState()
            return
        }

        taskStore.updateTask(id: taskId) { item in
            item.status = .recognizing
            item.failureReason = nil
        }
        reloadPublishedState()

        let provider = self.ocrProvider
        do {
            let doc = try await provider(data)
            await applyOcrResultAndPersist(
                taskId: taskId,
                fileHash: task.fileContentSha256,
                capturedAt: task.capturedAt,
                capturedTimeSource: task.capturedTimeSource,
                ocrDocument: doc,
                ocrError: nil,
                forceCloudAi: forceCloudAi
            )
        } catch {
            taskStore.updateTask(id: taskId) { item in
                item.status = .failed
                item.failureReason = "重新识别失败：\(error.localizedDescription)"
            }
        }

        refreshDuplicatesAcrossPendingQueue()
        reloadPublishedState()
    }

    private func applyOcrResultAndPersist(
        taskId: String,
        fileHash: String,
        capturedAt: Date?,
        capturedTimeSource: TransactionTimeSource,
        ocrDocument: OcrDocument?,
        ocrError: String?,
        forceCloudAi: Bool
    ) async {
        let now = Date()
        if let ocrError {
            taskStore.updateTask(id: taskId) { item in
                item.status = .failed
                item.recognizedAt = now
                item.failureReason = ocrError
                item.isSelectedForConfirm = false
            }
            reloadPublishedState()
            return
        }

        guard let doc = ocrDocument,
              !doc.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            taskStore.updateTask(id: taskId) { item in
                item.status = .failed
                item.recognizedAt = now
                item.failureReason = "未从截图中识别到文字，可能为空白图或画面过于模糊。"
                item.isSelectedForConfirm = false
            }
            reloadPublishedState()
            return
        }

        let allowCloud = forceCloudAi || (aiConfigStore.config.cloudAiEnabled && aiConfigStore.config.recognitionMode != .offlineOnly)
        let customCats = preferences.customCategories
        let payMethods = preferences.paymentMethods
        let rules = settings.smartClassificationEnabled ? preferences.merchantCategoryRules : []
        let historyTxs = settings.smartClassificationEnabled ? ledgerStore.transactions : []

        let result: BillRecognitionResult
        do {
            let outcome = try await orchestrator.recognizePreparedOcrDocument(
                doc,
                imageHash: fileHash,
                fallbackCaptureDate: capturedAt,
                fallbackTimeSource: capturedTimeSource,
                existingTransactions: historyTxs,
                customCategories: customCats,
                paymentMethods: payMethods,
                merchantRules: rules,
                allowCloudAi: allowCloud,
                forceCloudAi: forceCloudAi
            )
            switch outcome {
            case .completed(let r):
                result = r
            case .cloudKeyRequired(let localRes, _, _):
                result = localRes
            }
        } catch {
            taskStore.updateTask(id: taskId) { item in
                item.status = .failed
                item.recognizedAt = now
                item.failureReason = "账单解析异常：\(error.localizedDescription)"
                item.isSelectedForConfirm = false
            }
            reloadPublishedState()
            return
        }

        guard result.isBill, let primary = result.transactions.first, primary.amountCents > 0 else {
            let reason = result.warnings.first ?? (result.paymentFailedDetected ? "检测到支付失败或未付款页面，已自动拦截。" : "未检测到有效支付信息（可能为聊天记录或普通页面）。")
            taskStore.updateTask(id: taskId) { item in
                item.status = .failed
                item.recognizedAt = now
                item.failureReason = reason
                item.recognitionSourceLabel = result.source.rawValue
                item.isSelectedForConfirm = false
            }
            reloadPublishedState()
            return
        }

        var draftToPersist = PersistedRecognizedDraft(
            from: primary,
            textFingerprint: result.textFingerprint,
            fallbackDate: capturedAt ?? now
        )

        // 若关闭了智能分类，则回退默认分类避免意外归类
        if !settings.smartClassificationEnabled {
            let defaultId = draftToPersist.type == .income ? "salary" : "other"
            let cat = CategoryCatalog.byId(defaultId, custom: customCats)
            draftToPersist.categoryId = cat.id
            draftToPersist.categoryName = cat.name
            draftToPersist.categoryMatchSource = .fallback
        }

        taskStore.updateTask(id: taskId) { item in
            item.draft = draftToPersist
            item.recognizedAt = now
            item.confidence = draftToPersist.confidence
            item.recognitionSourceLabel = result.source.rawValue
            item.failureReason = nil
            item.status = draftToPersist.isCompleteForSafeConfirm ? .readyToConfirm : .needsReview
            item.isSelectedForConfirm = item.status == .readyToConfirm
        }
        reloadPublishedState()
    }

    /// 跨正式账本、本批次及待确认队列刷新全部待处理任务的重复状态
    func refreshDuplicatesAcrossPendingQueue() {
        let activePending = taskStore.actionablePendingTasks
        guard !activePending.isEmpty else { return }

        let existingTxs = ledgerStore.transactions
        let aliases = preferences.merchantAliases
        let detectEnabled = settings.duplicateDetectionEnabled

        taskStore.updateTasks { allTasks in
            let actionable = allTasks.filter { $0.status.isActionablePending && $0.draft != nil }
            for idx in allTasks.indices {
                guard allTasks[idx].status.isActionablePending,
                      let draft = allTasks[idx].draft else { continue }

                if !detectEnabled {
                    allTasks[idx].duplicateAlerts = []
                    allTasks[idx].status = draft.isCompleteForSafeConfirm ? .readyToConfirm : .needsReview
                    continue
                }

                let sameBatchPeers = actionable.filter { $0.batchId == allTasks[idx].batchId }
                let otherPending = actionable.filter { $0.batchId != allTasks[idx].batchId }
                let alerts = BatchDuplicateDetector.detectAllDuplicates(
                    for: allTasks[idx],
                    batchPeers: sameBatchPeers,
                    existingPendingTasks: otherPending,
                    existingTransactions: existingTxs,
                    merchantAliases: aliases
                )
                allTasks[idx].duplicateAlerts = alerts

                if !alerts.isEmpty {
                    allTasks[idx].status = .suspectedDuplicate
                    allTasks[idx].isSelectedForConfirm = false
                } else if draft.isCompleteForSafeConfirm {
                    if allTasks[idx].status == .suspectedDuplicate {
                        allTasks[idx].status = .readyToConfirm
                        allTasks[idx].isSelectedForConfirm = true
                    } else {
                        allTasks[idx].status = .readyToConfirm
                    }
                } else {
                    allTasks[idx].status = .needsReview
                    allTasks[idx].isSelectedForConfirm = false
                }
            }
        }
    }

    // MARK: - 批量确认界面操作

    func toggleTaskSelection(id: String) {
        taskStore.updateTask(id: id) { task in
            guard task.canBeSelectedByUser else { return }
            task.isSelectedForConfirm.toggle()
        }
        reloadPublishedState()
    }

    /// 安全全选：仅选中无风险的「待入账」记录，严禁无提示地选入「需要核对」或「疑似重复」记录
    @discardableResult
    func selectAllSafeTasks() -> (selectedCount: Int, skippedRiskyCount: Int) {
        var selected = 0
        var skippedRisky = 0
        taskStore.updateTasks { all in
            for idx in all.indices where all[idx].status.isActionablePending {
                if all[idx].canSafelyDefaultSelect {
                    all[idx].isSelectedForConfirm = true
                    selected += 1
                } else if all[idx].canBeSelectedByUser {
                    all[idx].isSelectedForConfirm = false
                    skippedRisky += 1
                }
            }
        }
        reloadPublishedState()
        return (selected, skippedRisky)
    }

    func deselectAllTasks() {
        taskStore.updateTasks { all in
            for idx in all.indices where all[idx].status.isActionablePending {
                all[idx].isSelectedForConfirm = false
            }
        }
        reloadPublishedState()
    }

    func updateTaskDraft(id: String, draft updatedDraft: PersistedRecognizedDraft) {
        var normalized = updatedDraft
        normalized.merchant = normalized.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.remark = normalized.remark.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.transactionContent = normalized.transactionContent.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.amountCents > 0 {
            normalized.uncertainFields.removeAll { $0 == "amount" }
        }
        if !normalized.merchant.isEmpty {
            normalized.uncertainFields.removeAll { $0 == "merchant" }
        }
        normalized.uncertainFields.removeAll { $0 == "type" }
        let cat = CategoryCatalog.byId(normalized.categoryId, custom: preferences.customCategories)
        normalized.categoryId = cat.id
        normalized.categoryName = cat.name
        normalized.needsReview = !normalized.isCompleteForSafeConfirm

        taskStore.updateTask(id: id) { task in
            task.draft = normalized
            task.failureReason = nil
            if task.duplicateAlerts.isEmpty {
                task.status = normalized.isCompleteForSafeConfirm ? .readyToConfirm : .needsReview
                task.isSelectedForConfirm = normalized.isCompleteForSafeConfirm
            } else {
                task.status = .suspectedDuplicate
            }
        }
        refreshDuplicatesAcrossPendingQueue()
        reloadPublishedState()
    }

    func ignoreTask(id: String) {
        if let staging = taskStore.task(byId: id)?.stagingImageName {
            taskStore.deleteStagingImage(named: staging)
        }
        taskStore.updateTask(id: id) { task in
            task.status = .ignored
            task.isSelectedForConfirm = false
            task.stagingImageName = nil
        }
        refreshDuplicatesAcrossPendingQueue()
        reloadPublishedState()
    }

    func deferBatchForLater() {
        let sig = taskStore.actionableBatchSignature()
        taskStore.updateSettings { s in
            s.dismissedBatchSignature = sig
            s.dismissedBatchAt = Date()
        }
        shouldAutoPresentBatchSheet = false
        reloadPublishedState()
    }

    func presentBatchSheetManually() {
        refreshDuplicatesAcrossPendingQueue()
        reloadPublishedState()
        shouldAutoPresentBatchSheet = true
    }

    // MARK: - 批量确认入账（严格防重、防连点、部分失败安全恢复）

    @discardableResult
    func commitSelectedTasks(now: Date = Date()) -> AutoAccountingBatchCommitReport {
        guard !isCommitting else {
            return AutoAccountingBatchCommitReport(
                confirmedTransactionUids: [],
                failedTaskIds: [],
                failureMessages: ["正在入账，请勿重复提交"],
                externalActionFailures: 0
            )
        }

        let targets = taskStore.actionablePendingTasks.filter { $0.isSelectedForConfirm }
        guard !targets.isEmpty else {
            return AutoAccountingBatchCommitReport(
                confirmedTransactionUids: [],
                failedTaskIds: [],
                failureMessages: ["请至少勾选一笔有效交易"],
                externalActionFailures: 0
            )
        }

        isCommitting = true
        defer { isCommitting = false }

        var confirmedUids: [String] = []
        var confirmedSnapshots: [TransactionSnapshot] = []
        var failedIds: [String] = []
        var failureMessages: [String] = []
        var externalFailures = 0

        for task in targets {
            guard let draft = task.draft, draft.amountCents > 0 else {
                taskStore.updateTask(id: task.id) { item in
                    item.status = .needsReview
                    item.isSelectedForConfirm = false
                    item.failureReason = "金额无效，请补充大于 0 的金额后重试"
                }
                failedIds.append(task.id)
                failureMessages.append("\(task.sourceFileName)：金额无效")
                continue
            }

            // 1. 先准备托管凭证副本（确认未落库前不触碰外部原图）
            let preparedVoucher = voucherManager.prepareVoucherCopyIfNeeded(for: task, settings: settings)
            let dedupKey = BatchDuplicateDetector.buildTransactionDedupKey(for: task)

            do {
                let savedUid: String
                if draft.type == .lend || draft.type == .borrow {
                    let dir: LoanDirection = draft.type == .lend ? .lend : .borrow
                    let person = !draft.counterparty.isEmpty
                        ? draft.counterparty
                        : (!draft.merchant.isEmpty ? draft.merchant : "对方")
                    savedUid = try ledgerStore.createLoan(
                        direction: dir,
                        counterparty: person,
                        amountCents: draft.amountCents,
                        createdAt: draft.transactionDate,
                        dueAt: nil,
                        note: draft.remark.isEmpty ? draft.merchant : draft.remark,
                        paymentMethod: draft.paymentMethod,
                        fundingSource: draft.fundingSource,
                        transactionContent: draft.transactionContent
                    )
                } else {
                    let cat = CategoryCatalog.byId(draft.categoryId, custom: preferences.customCategories)
                    savedUid = try ledgerStore.saveManualTransaction(
                        type: draft.type,
                        amountCents: draft.amountCents,
                        categoryId: cat.id,
                        paymentMethod: draft.paymentMethod,
                        fundingSource: draft.fundingSource,
                        transactionContent: draft.transactionContent,
                        merchant: draft.merchant,
                        merchantNote: draft.remark,
                        timestamp: draft.transactionDate,
                        source: .ocr,
                        receiptLocalPath: preparedVoucher.storedPath,
                        externalDedupKey: dedupKey,
                        tags: draft.tags
                    )

                    if draft.rememberMerchantRule,
                       !draft.merchant.isEmpty,
                       (draft.type == .expense || draft.type == .income) {
                        preferences.upsertMerchantCategoryRule(
                            merchant: draft.merchant,
                            type: draft.type,
                            categoryId: cat.id,
                            now: now
                        )
                    }
                }

                // 2. 账单正式写入成功后，再登记凭证、释放暂存图并按用户授权处理外部文件
                let externalOutcome = voucherManager.finalizeVoucherAfterTransactionCommit(
                    task: task,
                    transactionUid: savedUid,
                    prepared: preparedVoucher,
                    settings: settings,
                    confirmedAt: now
                )
                if externalOutcome.externalFailed {
                    externalFailures += 1
                }

                taskStore.updateTask(id: task.id) { item in
                    item.status = .confirmed
                    item.isSelectedForConfirm = false
                    item.linkedTransactionUid = savedUid
                    item.confirmedAt = now
                    item.voucherStoredPath = settings.retentionPolicy == .immediate ? nil : preparedVoucher.storedPath
                    item.cleanedAt = settings.retentionPolicy == .immediate ? now : nil
                    item.stagingImageName = nil
                    item.externalRelativePath = externalOutcome.externalRelativePath
                    item.externalHandled = externalOutcome.externalHandled
                    item.failureReason = nil
                }

                confirmedUids.append(savedUid)
                if let snap = ledgerStore.transactions.first(where: { $0.uid == savedUid }) {
                    confirmedSnapshots.append(snap)
                }
            } catch {
                // 部分失败隔离：回滚刚复制的托管凭证，保留原始暂存截图与外部原图，绝不丢失数据
                if let copiedPath = preparedVoucher.storedPath {
                    ReceiptPhotoStore.deleteImage(for: copiedPath)
                }
                taskStore.updateTask(id: task.id) { item in
                    item.status = .needsReview
                    item.isSelectedForConfirm = false
                    item.failureReason = "保存失败：\(error.localizedDescription)"
                }
                failedIds.append(task.id)
                failureMessages.append("\(draft.merchant.isEmpty ? task.sourceFileName : draft.merchant)：\(error.localizedDescription)")
            }
        }

        // 刷新剩余待确认项的重复状态
        refreshDuplicatesAcrossPendingQueue()
        reloadPublishedState()

        if !confirmedUids.isEmpty {
            let totalExpense = confirmedSnapshots
                .filter { $0.cashFlowDirection == .out }
                .reduce(Int64(0)) { $0 + $1.amountCents }
            let toastMsg: String
            if confirmedUids.count == 1, let only = confirmedSnapshots.first {
                let amountText = Formatters.formatYuan(cents: only.amountCents, privacyBlur: preferences.privacyBlurEnabled)
                let catName = CategoryCatalog.byId(only.categoryId, custom: preferences.customCategories).name
                toastMsg = "已入账 \(amountText) · \(catName)"
            } else if totalExpense > 0 {
                let amountText = Formatters.formatCompactYuan(cents: totalExpense, privacyBlur: preferences.privacyBlurEnabled)
                toastMsg = "已批量入账 \(confirmedUids.count) 笔（支出 \(amountText)）"
            } else {
                toastMsg = "已批量入账 \(confirmedUids.count) 笔账单"
            }

            if confirmedSnapshots.count == 1, let only = confirmedSnapshots.first {
                ledgerStore.showToast(toastMsg, undo: .remove(only))
            } else if !confirmedSnapshots.isEmpty {
                ledgerStore.showToast(toastMsg, undo: .removeBatch(confirmedSnapshots))
            } else {
                ledgerStore.showToast(toastMsg)
            }
        }

        if failedIds.isEmpty && taskStore.actionablePendingTasks.isEmpty {
            shouldAutoPresentBatchSheet = false
        }

        return AutoAccountingBatchCommitReport(
            confirmedTransactionUids: confirmedUids,
            failedTaskIds: failedIds,
            failureMessages: failureMessages,
            externalActionFailures: externalFailures
        )
    }

    // MARK: - 凭证管理与清理入口

    func previewCleanup(now: Date = Date()) -> AutoAccountingCleanupPreview {
        voucherManager.previewCleanup(policy: settings.retentionPolicy, now: now)
    }

    @discardableResult
    func runManualCleanup(now: Date = Date()) -> AutoAccountingCleanupReport {
        let report = voucherManager.runPolicyCleanup(ledgerStore: ledgerStore, settings: settings, now: now)
        reloadPublishedState()
        return report
    }

    func runPeriodicCleanupIfDue(now: Date = Date()) {
        if let last = settings.lastCleanupAt,
           now.timeIntervalSince(last) < Self.automaticCleanupIntervalSeconds {
            return
        }
        _ = voucherManager.runPolicyCleanup(ledgerStore: ledgerStore, settings: settings, now: now)
    }

    func voucherRecord(for transactionUid: String) -> AutoVoucherRecord? {
        voucherManager.voucherRecord(for: transactionUid)
    }

    func setVoucherPinnedPermanent(transactionUid: String, pinned: Bool) {
        voucherManager.setPinnedPermanent(transactionUid: transactionUid, pinned: pinned)
        reloadPublishedState()
    }

    func removeVoucherManually(transactionUid: String) {
        voucherManager.removeVoucherManually(transactionUid: transactionUid, ledgerStore: ledgerStore)
        reloadPublishedState()
    }

    func loadTaskPreviewImage(for task: AutoAccountingTask) -> UIImage? {
        if let img = taskStore.loadStagingUIImage(named: task.stagingImageName) {
            return img
        }
        if let voucherPath = task.voucherStoredPath {
            return ReceiptPhotoStore.loadImage(for: voucherPath)
        }
        return nil
    }

    func findExistingTransaction(uid: String) -> TransactionSnapshot? {
        ledgerStore.transactions.first { $0.uid == uid }
    }

    // MARK: - 撤销同步与内部状态刷新

    private func attachUndoObserver() {
        let existingCallback = ledgerStore.onUndoRemovedTransactions
        ledgerStore.onUndoRemovedTransactions = { [weak self] removedUids in
            existingCallback?(removedUids)
            guard let self else { return }
            self.handleUndoneTransactions(uids: removedUids)
        }
    }

    func handleUndoneTransactions(uids: [String]) {
        guard !uids.isEmpty else { return }
        var restoredAny = false
        for uid in uids {
            guard let task = taskStore.task(byTransactionUid: uid) else { continue }
            let restoredStaging = voucherManager.restoreVoucherToStagingOnUndo(transactionUid: uid)
            taskStore.updateTask(id: task.id) { item in
                item.linkedTransactionUid = nil
                item.confirmedAt = nil
                item.voucherStoredPath = nil
                if let restoredStaging {
                    item.stagingImageName = restoredStaging
                }
                if let draft = item.draft, draft.isCompleteForSafeConfirm {
                    item.status = .readyToConfirm
                    item.isSelectedForConfirm = true
                } else {
                    item.status = .needsReview
                    item.isSelectedForConfirm = false
                }
            }
            restoredAny = true
        }
        if restoredAny {
            refreshDuplicatesAcrossPendingQueue()
            reloadPublishedState()
        }
    }

    func reloadPublishedState() {
        settings = taskStore.settings
        pendingTasks = taskStore.actionablePendingTasks
        historyTasks = taskStore.historyTasks
        failedTasks = taskStore.failedTasks
        storageStats = voucherManager.computeStorageStats()
    }

    private func beginProgress(isScanning: Bool) {
        progress = AutoAccountingProgress(
            isScanning: isScanning,
            isRecognizing: !isScanning,
            totalCount: taskStore.inProgressTasks.count,
            completedCount: 0,
            downloadingICloudCount: 0,
            startedAt: Date()
        )
        progressDelayTask?.cancel()
        progressDelayTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Self.progressBannerDelayMilliseconds)))
            guard let self, !Task.isCancelled, self.progress.isActive else { return }
            self.showProgressBanner = true
        }
    }

    private func finishProgress() {
        progressDelayTask?.cancel()
        progressDelayTask = nil
        progress = AutoAccountingProgress()
        showProgressBanner = false
    }
}
