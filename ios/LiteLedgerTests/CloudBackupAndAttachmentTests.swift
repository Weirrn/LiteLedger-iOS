import CryptoKit
import SwiftData
import UIKit
import XCTest
@testable import LiteLedger

private actor MockBackupCloudServer: CloudStorageProvider {
    private var dirs: Set<String> = [""]
    private var files: [String: Data] = [:]

    private func norm(_ path: String) -> String {
        path.split(separator: "/").map(String.init).filter { !$0.isEmpty }.joined(separator: "/")
    }

    func testConnection() async throws {}

    func ensureDirectory(_ relativePath: String) async throws {
        dirs.insert(norm(relativePath))
    }

    func listDirectory(_ relativePath: String) async throws -> [CloudRemoteEntry] {
        let dir = norm(relativePath)
        guard dirs.contains(dir) else { throw CloudStorageError.notFound(relativePath) }
        let prefix = dir.isEmpty ? "" : "\(dir)/"
        return files.compactMap { path, data in
            guard path.hasPrefix(prefix) else { return nil }
            let rest = String(path.dropFirst(prefix.count))
            guard !rest.isEmpty, !rest.contains("/") else { return nil }
            return CloudRemoteEntry(
                name: rest,
                relativePath: path,
                isDirectory: false,
                contentLength: Int64(data.count),
                etag: "\"\(data.count)\"",
                lastModified: Date()
            )
        }.sorted { $0.name < $1.name }
    }

    func download(_ relativePath: String) async throws -> Data {
        guard let data = files[norm(relativePath)] else { throw CloudStorageError.notFound(relativePath) }
        return data
    }

    func upload(_ relativePath: String, data: Data) async throws {
        let key = norm(relativePath)
        if let slash = key.lastIndex(of: "/") {
            dirs.insert(String(key[..<slash]))
        }
        files[key] = data
    }

    func delete(_ relativePath: String) async throws {
        files.removeValue(forKey: norm(relativePath))
    }

    func corruptFile(_ relativePath: String) {
        let key = norm(relativePath)
        guard var data = files[key], data.count > 42 else { return }
        data[41] ^= 0xFF
        files[key] = data
    }
}

final class CloudBackupAndAttachmentTests: XCTestCase {

    @MainActor
    private struct Node {
        let container: ModelContainer
        let suite: String
        let defaults: UserDefaults
        let prefs: PreferencesStore
        let store: LedgerStore
        let repo: SyncRepository
        let engine: SyncEngine
        let backup: CloudBackupManager
        let attachments: SyncAttachmentService

        func cleanup() {
            defaults.removePersistentDomain(forName: suite)
        }
    }

    @MainActor
    private func makeNode(name: String) throws -> Node {
        let schema = LedgerSchema.makeSchema(includeSync: true)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let suite = "CloudBackupTests.\(name).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let prefs = PreferencesStore(defaults: defaults)
        let store = LedgerStore(modelContext: container.mainContext, preferences: prefs)
        let repo = SyncRepository(ledgerStore: store, preferences: prefs, defaults: defaults)
        let engine = SyncEngine(repository: repo, deviceNameProvider: { name })
        let backup = CloudBackupManager(repository: repo, engine: engine, deviceNameProvider: { name })
        let attachments = SyncAttachmentService(repository: repo)
        return Node(
            container: container,
            suite: suite, defaults: defaults, prefs: prefs, store: store,
            repo: repo, engine: engine, backup: backup, attachments: attachments
        )
    }

    private func cfg() -> CloudStorageConfig {
        CloudStorageConfig(
            baseUrl: "https://dav.jianguoyun.com/dav/",
            remoteRootPath: "LiteLedger_BackupTest",
            username: "tester@example.com"
        )
    }

    // MARK: - 1. 单笔恢复与合并恢复

    @MainActor
    func testSelectiveSingleTransactionRestoreAndSync() async throws {
        let cloud = MockBackupCloudServer()
        let devA = try makeNode(name: "iPhone-A")
        let devB = try makeNode(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        let now = Date()
        let tx1 = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 1500, categoryId: "food_takeout",
            paymentMethod: "微信支付", merchant: "早餐店", merchantNote: "", timestamp: now
        )
        let tx2 = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 6800, categoryId: "shopping",
            paymentMethod: "支付宝", merchant: "超市", merchantNote: "", timestamp: now
        )

        _ = try await devA.engine.connectAndInitialize(config: cfg(), strategy: .initializeEmptyCloud, using: cloud)
        _ = try await devB.engine.connectAndInitialize(config: cfg(), strategy: .mergeWithCloud, using: cloud)

        // 创建独立云备份
        let entry = try await devA.backup.createBackup(note: "快照1", using: cloud)
        XCTAssertEqual(entry.header.transactionCount, 2)

        // 删除两笔账单并同步给 B
        try devA.store.deleteTransactionSafely(uid: tx1, allowUndoToast: false)
        try devA.store.deleteTransactionSafely(uid: tx2, allowUndoToast: false)
        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)
        XCTAssertTrue(devA.store.transactions.isEmpty)
        XCTAssertTrue(devB.store.transactions.isEmpty)

        // 仅勾选恢复 tx1（不恢复 tx2）
        let list = try await devA.backup.loadBackupTransactions(entry: entry, using: cloud)
        XCTAssertEqual(list.count, 2)
        let res = try await devA.backup.restoreSelectedTransactions(entry: entry, selectedUids: [tx1], using: cloud)
        XCTAssertEqual(res.addedTransactions, 1)
        XCTAssertEqual(devA.store.transactions.map(\.uid), [tx1])

        // 同步到 B 后，B 也只恢复 tx1，tx2 绝不复活
        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)
        XCTAssertEqual(devB.store.transactions.map(\.uid), [tx1])
    }

    // MARK: - 2. 整本恢复递增 Epoch + 他端安全切换并保留本机未同步新账

    @MainActor
    func testFullRestoreEpochBroadcastAndPeerAdoptionPreservesUnsyncedLocalTransactions() async throws {
        let cloud = MockBackupCloudServer()
        let devA = try makeNode(name: "iPhone-A")
        let devB = try makeNode(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        let now = Date()
        let tx1 = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 2000, categoryId: "food_takeout",
            paymentMethod: "微信支付", merchant: "面馆", merchantNote: "", timestamp: now
        )
        _ = try await devA.engine.connectAndInitialize(config: cfg(), strategy: .initializeEmptyCloud, using: cloud)
        _ = try await devB.engine.connectAndInitialize(config: cfg(), strategy: .mergeWithCloud, using: cloud)

        // 在仅有 tx1 时创建云备份
        let backupAtT1 = try await devA.backup.createBackup(note: "回到T1", using: cloud)

        // 之后新增 tx2 并同步到双方
        let tx2 = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 99900, categoryId: "shopping",
            paymentMethod: "支付宝", merchant: "误导入大额", merchantNote: "", timestamp: now
        )
        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)
        XCTAssertEqual(Set(devB.store.transactions.map(\.uid)), Set([tx1, tx2]))

        // B 离线记了一笔全新账单 tx3（尚未同步）
        let tx3 = try devB.store.saveManualTransaction(
            type: .expense, amountCents: 3500, categoryId: "transport",
            paymentMethod: "微信支付", merchant: "打车", merchantNote: "离线新账", timestamp: now
        )

        // A 将整本账本恢复到 backupAtT1（Epoch 从 1 -> 2，抹掉 tx2）
        let fullRep = try await devA.backup.restoreFullBackup(entry: backupAtT1, using: cloud)
        XCTAssertEqual(fullRep.newEpoch, 2)
        XCTAssertEqual(devA.store.transactions.map(\.uid), [tx1])

        // B 尝试常规同步时必须被拦截，防止把已抹掉的 tx2 重新同步回云端！
        do {
            _ = try await devB.engine.syncNow(using: cloud)
            XCTFail("期望拦截旧 Epoch 设备的常规合并")
        } catch let err as SyncEngineError {
            XCTAssertEqual(err, .remoteEpochAdvanced(remoteEpoch: 2, sourceDeviceName: "iPhone-A"))
        }

        // B 确认跟随切换至 Epoch 2，并选择保留本机未同步的 tx3
        _ = try await devB.engine.adoptRemoteEpoch(targetEpoch: 2, preserveUnsyncedLocal: true, using: cloud)
        _ = try await devA.engine.syncNow(using: cloud)

        // 最终双端均精确为 {tx1, tx3}：离线新账 tx3 零丢失，已回滚的 tx2 绝不复活！
        XCTAssertEqual(Set(devA.store.transactions.map(\.uid)), Set([tx1, tx3]))
        XCTAssertEqual(Set(devB.store.transactions.map(\.uid)), Set([tx1, tx3]))
    }

    // MARK: - 3. Phase 5 可选票据照片按需上传、按需下载与篡改拦截

    @MainActor
    func testOptionalReceiptAttachmentUploadAndOnDemandDownload() async throws {
        let cloud = MockBackupCloudServer()
        let devA = try makeNode(name: "iPhone-A")
        let devB = try makeNode(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        // 生成一张纯色测试图并存入本地 ReceiptPhotoStore
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        let img = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let savedPath = try XCTUnwrap(ReceiptPhotoStore.saveImage(img))
        defer { ReceiptPhotoStore.deleteImage(for: savedPath) }

        let txUid = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 4800, categoryId: "food_takeout",
            paymentMethod: "微信支付", merchant: "星巴克", merchantNote: "含小票",
            timestamp: Date(), receiptLocalPath: savedPath
        )

        // 默认关闭照片同步，不应上传任何附件
        XCTAssertFalse(devA.repo.syncReceiptPhotosEnabled)
        let skipped = await devA.attachments.uploadPendingAttachmentsIfNeeded(using: cloud)
        XCTAssertEqual(skipped, 0)

        // 用户手动开启照片同步后执行上传
        devA.repo.syncReceiptPhotosEnabled = true
        let uploaded = await devA.attachments.uploadPendingAttachmentsIfNeeded(using: cloud)
        XCTAssertEqual(uploaded, 1)

        // 再次调用应幂等跳过，不重复消耗流量
        let uploadedAgain = await devA.attachments.uploadPendingAttachmentsIfNeeded(using: cloud)
        XCTAssertEqual(uploadedAgain, 0)

        // 同步账单元数据到 B，验证 B 拿到 receiptSha256 但未预下载本地文件
        _ = try await devA.engine.connectAndInitialize(config: cfg(), strategy: .initializeEmptyCloud, using: cloud)
        _ = try await devB.engine.connectAndInitialize(config: cfg(), strategy: .mergeWithCloud, using: cloud)
        let syncedTxB = try XCTUnwrap(devB.store.transactions.first { $0.uid == txUid })
        let sha = try XCTUnwrap(syncedTxB.receiptSha256)
        XCTAssertNil(syncedTxB.receiptLocalPath)

        // B 详情页按需下载并缓存
        let downloaded = try await devB.attachments.downloadReceiptOnDemand(transactionUid: txUid, sha256: sha, using: cloud)
        XCTAssertGreaterThan(downloaded.size.width, 0)
        let cachedPath = devB.store.transactions.first { $0.uid == txUid }?.receiptLocalPath
        XCTAssertNotNil(cachedPath)
        ReceiptPhotoStore.deleteImage(for: cachedPath)

        // 篡改云端附件 1 字节，再次下载必须报错拦截
        await cloud.corruptFile(SyncAttachmentService.remotePath(for: sha))
        do {
            _ = try await devB.attachments.downloadReceiptOnDemand(transactionUid: txUid, sha256: sha, using: cloud)
            XCTFail("篡改后的云端附件必须被校验拦截")
        } catch let err as SyncEnvelopeError {
            XCTAssertEqual(err, .checksumMismatch)
        }
    }
}
