import Foundation

/// 原始截图凭证与保留策略生命周期管理器
/// - 负责入账时安全复制内部凭证、外部原图授权处理、单笔永久保留标记、占用空间统计与到期安全清理
/// - 安全不变量：
///   1. 绝不清理未确认、识别中或识别失败的截图
///   2. 绝不在正式账单保存失败时删除原图
///   3. 删除或移动外部文件前强制校验 SHA-256 指纹，绝不仅凭文件名操作
///   4. 到期清理只删除截图文件，绝不删除正式账单及交易统计
@MainActor
final class VoucherLifecycleManager {
    private let taskStore: AutoAccountingTaskStore
    private let bookmarkManager: any FolderBookmarkManaging

    init(
        taskStore: AutoAccountingTaskStore,
        bookmarkManager: any FolderBookmarkManaging
    ) {
        self.taskStore = taskStore
        self.bookmarkManager = bookmarkManager
    }

    // MARK: - 入账关联：从暂存图安全复制到托管凭证目录

    struct PreparedVoucherCopy {
        let storedPath: String?
        let fileSizeBytes: Int64
    }

    /// 正式写入 LedgerStore 之前准备托管凭证副本（若保留策略为入账后立即清理或未开启关联，则返回 nil）
    func prepareVoucherCopyIfNeeded(
        for task: AutoAccountingTask,
        settings: AutoAccountingSettings
    ) -> PreparedVoucherCopy {
        guard settings.attachVoucherToBill,
              settings.retentionPolicy != .immediate,
              let imageData = taskStore.loadStagingImageData(named: task.stagingImageName),
              !imageData.isEmpty else {
            return PreparedVoucherCopy(storedPath: nil, fileSizeBytes: 0)
        }

        guard let storedPath = ReceiptPhotoStore.saveAutoVoucherImageData(imageData),
              ReceiptPhotoStore.resolveUrl(for: storedPath) != nil else {
            return PreparedVoucherCopy(storedPath: nil, fileSizeBytes: 0)
        }

        let size = ReceiptPhotoStore.fileSize(for: storedPath)
        return PreparedVoucherCopy(storedPath: storedPath, fileSizeBytes: size)
    }

    /// 仅在正式账单写入成功之后调用：登记凭证记录、清理已转移的暂存图，并按用户策略安全处理外部源文件
    func finalizeVoucherAfterTransactionCommit(
        task: AutoAccountingTask,
        transactionUid: String,
        prepared: PreparedVoucherCopy,
        settings: AutoAccountingSettings,
        confirmedAt: Date = Date()
    ) -> (externalRelativePath: String?, externalHandled: Bool, externalFailed: Bool) {
        // 1. 先处理外部源文件（前提：账单已成功提交；若保留凭证，内部副本已确认落盘）
        var currentExternalPath = task.externalRelativePath
        var externalHandled = task.externalHandled
        var externalFailed = false

        let canSafelyHandleExternal: Bool = {
            if !settings.attachVoucherToBill || settings.retentionPolicy == .immediate {
                return true
            }
            // 需要保留凭证时，必须确认内部副本真实存在于磁盘上才允许处理外部源文件
            return prepared.storedPath != nil && ReceiptPhotoStore.resolveUrl(for: prepared.storedPath) != nil
        }()

        if canSafelyHandleExternal,
           let extPath = currentExternalPath,
           !extPath.isEmpty,
           !task.fileContentSha256.isEmpty {
            switch settings.externalSourceHandling {
            case .keepInFolder:
                externalHandled = true
            case .moveToProcessedSubfolder:
                let moveRes = bookmarkManager.moveExternalFileToProcessedSubfolder(
                    relativePath: extPath,
                    expectedSha256: task.fileContentSha256
                )
                switch moveRes {
                case .success(let movedPath):
                    currentExternalPath = movedPath
                    externalHandled = true
                default:
                    externalFailed = true
                }
            case .deleteAfterImport:
                let delRes = bookmarkManager.deleteExternalFileIfHashMatches(
                    relativePath: extPath,
                    expectedSha256: task.fileContentSha256
                )
                switch delRes {
                case .success:
                    currentExternalPath = nil
                    externalHandled = true
                default:
                    externalFailed = true
                }
            }
        }

        // 2. 登记凭证生命周期元数据
        let immediateCleaned = !settings.attachVoucherToBill || settings.retentionPolicy == .immediate
        let record = AutoVoucherRecord(
            transactionUid: transactionUid,
            taskId: task.id,
            voucherStoredPath: immediateCleaned ? nil : prepared.storedPath,
            fileContentSha256: task.fileContentSha256,
            externalRelativePath: currentExternalPath,
            confirmedAt: confirmedAt,
            isPinnedPermanent: false,
            status: immediateCleaned ? .cleanedByPolicy : (prepared.storedPath != nil ? .active : .missingOnDisk),
            cleanedAt: immediateCleaned ? confirmedAt : nil,
            fileSizeBytes: immediateCleaned ? 0 : prepared.fileSizeBytes
        )
        taskStore.upsertVoucher(record)

        // 3. 安全释放暂存副本（已复制至 ReceiptPhotoStore 或用户选择立即清理）
        if let stagingName = task.stagingImageName {
            if immediateCleaned || prepared.storedPath != nil {
                taskStore.deleteStagingImage(named: stagingName)
            }
        }

        return (currentExternalPath, externalHandled, externalFailed)
    }

    // MARK: - 单笔账单凭证控制（账单详情页调用）

    func voucherRecord(for transactionUid: String) -> AutoVoucherRecord? {
        guard var record = taskStore.voucher(for: transactionUid) else { return nil }
        if record.status == .active,
           ReceiptPhotoStore.resolveUrl(for: record.voucherStoredPath) == nil {
            record.status = .missingOnDisk
            record.fileSizeBytes = 0
            taskStore.upsertVoucher(record)
        }
        return record
    }

    func setPinnedPermanent(transactionUid: String, pinned: Bool) {
        taskStore.updateVoucher(transactionUid: transactionUid) { record in
            record.isPinnedPermanent = pinned
        }
    }

    func removeVoucherManually(transactionUid: String, ledgerStore: LedgerStore, now: Date = Date()) {
        if let record = taskStore.voucher(for: transactionUid) {
            if let path = record.voucherStoredPath {
                ReceiptPhotoStore.deleteImage(for: path)
            }
            taskStore.updateVoucher(transactionUid: transactionUid) { item in
                item.voucherStoredPath = nil
                item.status = .removedByUser
                item.isPinnedPermanent = false
                item.cleanedAt = now
                item.fileSizeBytes = 0
            }
        }
        ledgerStore.detachLocalReceiptPathWithoutSync(uid: transactionUid)
    }

    /// 撤销刚确认的入账账单时，将凭证还原为待确认暂存图，防止用户误撤丢失截图
    func restoreVoucherToStagingOnUndo(transactionUid: String) -> String? {
        guard let record = taskStore.voucher(for: transactionUid) else { return nil }
        var restoredStagingName: String? = nil
        if let path = record.voucherStoredPath,
           let url = ReceiptPhotoStore.resolveUrl(for: path),
           let data = try? Data(contentsOf: url), !data.isEmpty {
            restoredStagingName = taskStore.saveStagingImageData(data)
            ReceiptPhotoStore.deleteImage(for: path)
        }
        taskStore.removeVoucherRecord(transactionUid: transactionUid)
        return restoredStagingName
    }

    // MARK: - 空间统计与到期自动清理

    func computeStorageStats() -> AutoAccountingStorageStats {
        var activeCount = 0
        var pinnedCount = 0
        var voucherBytes: Int64 = 0

        for record in taskStore.allVouchers() where record.status == .active {
            if let path = record.voucherStoredPath,
               ReceiptPhotoStore.resolveUrl(for: path) != nil {
                activeCount += 1
                if record.isPinnedPermanent { pinnedCount += 1 }
                voucherBytes += ReceiptPhotoStore.fileSize(for: path)
            }
        }

        let staging = taskStore.totalStagingFootprint()
        return AutoAccountingStorageStats(
            activeVoucherCount: activeCount,
            pinnedVoucherCount: pinnedCount,
            voucherBytes: voucherBytes,
            stagingCount: staging.count,
            stagingBytes: staging.bytes
        )
    }

    func previewCleanup(policy: ScreenshotRetentionPolicy, now: Date = Date()) -> AutoAccountingCleanupPreview {
        var expiredCount = 0
        var expiredBytes: Int64 = 0
        var pinnedCount = 0

        for record in taskStore.allVouchers() where record.status == .active {
            if record.isPinnedPermanent {
                pinnedCount += 1
                continue
            }
            guard record.isEligibleForPolicyCleanup(policy: policy, now: now) else { continue }
            // 双重安全守卫：仅清理已正式入账任务关联的凭证，绝不清理未确认任务
            if let linkedTask = taskStore.task(byId: record.taskId),
               linkedTask.status != .confirmed {
                continue
            }
            expiredCount += 1
            expiredBytes += ReceiptPhotoStore.fileSize(for: record.voucherStoredPath)
        }

        let staleStaging = taskStore.staleStagingFiles()
        let staleBytes = staleStaging.reduce(Int64(0)) { $0 + $1.sizeBytes }

        return AutoAccountingCleanupPreview(
            expiredVoucherCount: expiredCount,
            expiredVoucherBytes: expiredBytes,
            staleStagingCount: staleStaging.count,
            staleStagingBytes: staleBytes,
            pinnedVoucherCount: pinnedCount
        )
    }

    /// 执行到期清理（仅删除归属于本功能、已确认入账、未标记永久保留且已过期的截图；不影响正式账单与统计）
    @discardableResult
    func runPolicyCleanup(
        ledgerStore: LedgerStore,
        settings: AutoAccountingSettings,
        now: Date = Date()
    ) -> AutoAccountingCleanupReport {
        var cleanedVouchers = 0
        var cleanedExternal = 0
        var freedBytes: Int64 = 0
        var failedExternal = 0

        let policy = settings.retentionPolicy
        let shouldAlsoCleanExternal = settings.externalSourceHandling != .keepInFolder

        for record in taskStore.allVouchers() {
            guard record.isEligibleForPolicyCleanup(policy: policy, now: now) else { continue }
            // 双重防误删：若对应任务尚未处于 confirmed 状态，严禁清理
            if let task = taskStore.task(byId: record.taskId), task.status != .confirmed {
                continue
            }

            let fileSize = ReceiptPhotoStore.fileSize(for: record.voucherStoredPath)
            if let storedPath = record.voucherStoredPath {
                ReceiptPhotoStore.deleteImage(for: storedPath)
                freedBytes += fileSize
            }

            // 静默解除本机账单的图片路径引用，保留正式账单与统计数据 100% 不变
            ledgerStore.detachLocalReceiptPathWithoutSync(uid: record.transactionUid)

            var updatedExternalPath = record.externalRelativePath
            if shouldAlsoCleanExternal,
               let extPath = record.externalRelativePath,
               !extPath.isEmpty,
               !record.fileContentSha256.isEmpty {
                let delRes = bookmarkManager.deleteExternalFileIfHashMatches(
                    relativePath: extPath,
                    expectedSha256: record.fileContentSha256
                )
                switch delRes {
                case .success(let didDelete):
                    if didDelete { cleanedExternal += 1 }
                    updatedExternalPath = nil
                default:
                    failedExternal += 1
                }
            }

            taskStore.updateVoucher(transactionUid: record.transactionUid) { item in
                item.voucherStoredPath = nil
                item.externalRelativePath = updatedExternalPath
                item.status = .cleanedByPolicy
                item.cleanedAt = now
                item.fileSizeBytes = 0
            }

            taskStore.updateTask(id: record.taskId) { task in
                task.voucherStoredPath = nil
                task.cleanedAt = now
            }

            cleanedVouchers += 1
        }

        // 清理仅属于终态任务或已移除任务的残留暂存图（绝不触碰待识别/待确认/识别失败任务）
        var cleanedStaging = 0
        for stale in taskStore.staleStagingFiles() {
            if (try? FileManager.default.removeItem(at: stale.url)) != nil {
                cleanedStaging += 1
                freedBytes += stale.sizeBytes
            }
        }

        taskStore.updateSettings { s in
            s.lastCleanupAt = now
        }

        return AutoAccountingCleanupReport(
            cleanedVouchersCount: cleanedVouchers,
            cleanedExternalFilesCount: cleanedExternal,
            cleanedStagingCount: cleanedStaging,
            freedBytes: freedBytes,
            failedExternalCount: failedExternal
        )
    }
}
