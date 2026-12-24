import SwiftData
import XCTest
@testable import LiteLedger

/// 内存 Mock WebDAV 服务端（用于多设备并发同步与故障注入自动化测试）
private actor MockCloudStorageServer: CloudStorageProvider {
    private var directories: Set<String> = [""]
    private var files: [String: Data] = [:]
    private(set) var uploadedPaths: [String] = []
    var failNextUploadWith: CloudStorageError? = nil

    private func norm(_ path: String) -> String {
        path.split(separator: "/").map(String.init).filter { !$0.isEmpty }.joined(separator: "/")
    }

    func testConnection() async throws {}

    func ensureDirectory(_ relativePath: String) async throws {
        let p = norm(relativePath)
        directories.insert(p)
    }

    func listDirectory(_ relativePath: String) async throws -> [CloudRemoteEntry] {
        let dir = norm(relativePath)
        guard directories.contains(dir) else {
            throw CloudStorageError.notFound(relativePath)
        }
        let prefix = dir.isEmpty ? "" : "\(dir)/"
        var result: [CloudRemoteEntry] = []

        for (path, data) in files {
            guard path.hasPrefix(prefix) else { continue }
            let rest = String(path.dropFirst(prefix.count))
            guard !rest.isEmpty, !rest.contains("/") else { continue }
            result.append(
                CloudRemoteEntry(
                    name: rest,
                    relativePath: path,
                    isDirectory: false,
                    contentLength: Int64(data.count),
                    etag: "\"\(data.count)\"",
                    lastModified: Date()
                )
            )
        }
        return result.sorted { $0.name < $1.name }
    }

    func download(_ relativePath: String) async throws -> Data {
        let key = norm(relativePath)
        guard let data = files[key] else {
            throw CloudStorageError.notFound(relativePath)
        }
        return data
    }

    func upload(_ relativePath: String, data: Data) async throws {
        if let err = failNextUploadWith {
            failNextUploadWith = nil
            throw err
        }
        let key = norm(relativePath)
        if let slash = key.lastIndex(of: "/") {
            directories.insert(String(key[..<slash]))
        }
        files[key] = data
        uploadedPaths.append(key)
    }

    func resetUploadLog() {
        uploadedPaths.removeAll()
    }

    func delete(_ relativePath: String) async throws {
        files.removeValue(forKey: norm(relativePath))
    }

    func injectRawFile(_ relativePath: String, data: Data) {
        let key = norm(relativePath)
        if let slash = key.lastIndex(of: "/") {
            directories.insert(String(key[..<slash]))
        }
        files[key] = data
        uploadedPaths.append(key)
    }

    func resetUploadLog() {
        uploadedPaths.removeAll()
    }

    func fileNames(in dir: String) -> [String] {
        let prefix = norm(dir) + "/"
        return files.keys
            .filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
            .sorted()
    }
}

final class CloudSyncEngineTests: XCTestCase {

    @MainActor
    private struct DeviceHarness {
        let name: String
        let container: ModelContainer
        let suiteName: String
        let defaults: UserDefaults
        let preferences: PreferencesStore
        let store: LedgerStore
        let repository: SyncRepository
        let engine: SyncEngine

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    @MainActor
    private func makeDevice(name: String, policy: SyncEngine.Policy = .init()) throws -> DeviceHarness {
        let schema = LedgerSchema.makeSchema(includeSync: true)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let suite = "CloudSyncEngineTests.\(name).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let prefs = PreferencesStore(defaults: defaults)
        let store = LedgerStore(modelContext: container.mainContext, preferences: prefs)
        let repo = SyncRepository(ledgerStore: store, preferences: prefs, defaults: defaults)
        let engine = SyncEngine(repository: repo, policy: policy, deviceNameProvider: { name })
        return DeviceHarness(
            name: name,
            container: container,
            suiteName: suite,
            defaults: defaults,
            preferences: prefs,
            store: store,
            repository: repo,
            engine: engine
        )
    }

    private func testConfig() -> CloudStorageConfig {
        CloudStorageConfig(
            baseUrl: "https://dav.jianguoyun.com/dav/",
            remoteRootPath: "LiteLedger_Test",
            username: "tester@example.com"
        )
    }

    // MARK: - 1. 双端离线新增、预算、删除与双向最终一致

    @MainActor
    func testTwoDevicesOfflineMutationsConvergeToIdenticalLedger() async throws {
        let cloud = MockCloudStorageServer()
        let devA = try makeDevice(name: "iPhone-A")
        let devB = try makeDevice(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        let now = Date()
        let txShared = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 4200, categoryId: "food_takeout",
            paymentMethod: "微信支付", fundingSource: "零钱",
            transactionContent: "午餐", merchant: "老乡鸡", merchantNote: "", timestamp: now
        )
        devA.store.upsertBudget(monthKey: "2026-12", categoryId: nil, monthlyLimitCents: 500000)

        // A 初始化空云端空间
        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)

        // B 接入并拉取初始数据
        _ = try await devB.engine.connectAndInitialize(config: testConfig(), strategy: .mergeWithCloud, using: cloud)
        XCTAssertEqual(devB.store.transactions.count, 1)
        XCTAssertEqual(devB.store.budgets.first?.monthlyLimitCents, 500000)

        // 双端离线各自操作：A 新增 1 笔并删除原账单；B 新增 1 笔并设置餐饮预算
        let txFromA = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 1800, categoryId: "food_takeout",
            paymentMethod: "支付宝", merchant: "瑞幸咖啡", merchantNote: "美式", timestamp: now
        )
        try devA.store.deleteTransactionSafely(uid: txShared, allowUndoToast: false)

        let txFromB = try devB.store.saveManualTransaction(
            type: .income, amountCents: 800000, categoryId: "salary",
            paymentMethod: "储蓄卡", merchant: "公司", merchantNote: "薪资", timestamp: now
        )
        devB.store.upsertBudget(monthKey: "2026-12", categoryId: "food_takeout", monthlyLimitCents: 120000)

        // 双端各自联网同步并交换批次
        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)
        _ = try await devA.engine.syncNow(using: cloud)

        let uidsA = Set(devA.store.transactions.map(\.uid))
        let uidsB = Set(devB.store.transactions.map(\.uid))
        XCTAssertEqual(uidsA, Set([txFromA, txFromB]))
        XCTAssertEqual(uidsB, Set([txFromA, txFromB]))
        XCTAssertFalse(uidsA.contains(txShared))
        XCTAssertEqual(devA.store.budgets.count, 2)
        XCTAssertEqual(devB.store.budgets.count, 2)
    }

    // MARK: - 2. Golden Vector V3：双端并发还款确定性重算

    @MainActor
    func testLoanConcurrentRepaymentsRecomputeDeterministically_GoldenVectorV3() async throws {
        let cloud = MockCloudStorageServer()
        let devA = try makeDevice(name: "iPhone-A")
        let devB = try makeDevice(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        let loanUid = try devA.store.createLoan(
            direction: .lend,
            counterparty: "小王",
            amountCents: 50000,
            paymentMethod: "微信支付"
        )
        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)
        _ = try await devB.engine.connectAndInitialize(config: testConfig(), strategy: .mergeWithCloud, using: cloud)

        // A 离线收回 200 元；B 离线收回 150 元
        try devA.store.recordLoanRepayment(loanUid: loanUid, repayCents: 20000, paymentMethod: "微信支付", note: "A记录")
        try devB.store.recordLoanRepayment(loanUid: loanUid, repayCents: 15000, paymentMethod: "微信支付", note: "B记录")

        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)
        _ = try await devA.engine.syncNow(using: cloud)

        let loanA = try XCTUnwrap(devA.store.loans.first { $0.uid == loanUid })
        let loanB = try XCTUnwrap(devB.store.loans.first { $0.uid == loanUid })
        XCTAssertEqual(loanA.remainingCents, 15000)
        XCTAssertEqual(loanB.remainingCents, 15000)
        XCTAssertEqual(loanA.status, .open)
        XCTAssertEqual(loanB.status, .open)
        XCTAssertTrue(devA.repository.fetchUnresolvedConflicts().isEmpty)
        XCTAssertTrue(devB.repository.fetchUnresolvedConflicts().isEmpty)
    }

    // MARK: - 3. Golden Vector V4：金额并发冲突保留快照并广播解决

    @MainActor
    func testFinancialFieldConflictAndResolutionBroadcast_GoldenVectorV4() async throws {
        let cloud = MockCloudStorageServer()
        let devA = try makeDevice(name: "iPhone-A")
        let devB = try makeDevice(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        let now = Date()
        let txUid = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 3000, categoryId: "food_takeout",
            paymentMethod: "支付宝", merchant: "麦当劳", merchantNote: "", timestamp: now
        )
        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)
        _ = try await devB.engine.connectAndInitialize(config: testConfig(), strategy: .mergeWithCloud, using: cloud)

        // 双端离线修改同一笔账单的金额（3200 vs 3500）
        try devA.store.updateTransaction(
            uid: txUid, amountCents: 3200, categoryId: "food_takeout",
            timestamp: now, paymentMethod: "支付宝", merchant: "麦当劳", merchantNote: "A改"
        )
        try devB.store.updateTransaction(
            uid: txUid, amountCents: 3500, categoryId: "food_takeout",
            timestamp: now, paymentMethod: "支付宝", merchant: "麦当劳", merchantNote: "B改"
        )

        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)
        _ = try await devA.engine.syncNow(using: cloud)

        let conflictsB = devB.repository.fetchUnresolvedConflicts()
        XCTAssertEqual(conflictsB.count, 1)
        XCTAssertEqual(conflictsB.first?.kind, .financialFieldConflict)

        // B 确认保留本机（3500）并同步广播
        let conflictId = try XCTUnwrap(conflictsB.first?.conflictId)
        try devB.repository.resolveConflict(conflictId: conflictId, choice: .keepLocal)
        XCTAssertTrue(devB.repository.fetchUnresolvedConflicts().isEmpty)

        _ = try await devB.engine.syncNow(using: cloud)
        _ = try await devA.engine.syncNow(using: cloud)

        XCTAssertEqual(devA.store.transactions.first { $0.uid == txUid }?.amountCents, 3500)
        XCTAssertEqual(devB.store.transactions.first { $0.uid == txUid }?.amountCents, 3500)
    }

    // MARK: - 4. 删改并发防误删保护

    @MainActor
    func testDeleteVsEditConflictProtectsActiveModification() async throws {
        let cloud = MockCloudStorageServer()
        let devA = try makeDevice(name: "iPhone-A")
        let devB = try makeDevice(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        let now = Date()
        let txUid = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 9900, categoryId: "shopping",
            paymentMethod: "微信支付", merchant: "京东", merchantNote: "", timestamp: now
        )
        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)
        _ = try await devB.engine.connectAndInitialize(config: testConfig(), strategy: .mergeWithCloud, using: cloud)

        // A 删除，B 修改
        try devA.store.deleteTransactionSafely(uid: txUid, allowUndoToast: false)
        try devB.store.updateTransaction(
            uid: txUid, amountCents: 10900, categoryId: "shopping",
            timestamp: now, paymentMethod: "微信支付", merchant: "京东", merchantNote: "补运费"
        )

        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)

        // B 绝不静默丢弃修改，且生成 deleteVsEdit 冲突待确认
        XCTAssertNotNil(devB.store.transactions.first { $0.uid == txUid })
        let conflicts = devB.repository.fetchUnresolvedConflicts()
        XCTAssertEqual(conflicts.first?.kind, .deleteVsEdit)
    }

    // MARK: - 5. 云端损坏批次防御与周期快照压缩

    @MainActor
    func testCorruptedRemoteBatchIsSkippedAndSnapshotCompactionBootstrapsThirdDevice() async throws {
        let cloud = MockCloudStorageServer()
        var compactPolicy = SyncEngine.Policy()
        compactPolicy.compactionOpThreshold = 2

        let devA = try makeDevice(name: "iPhone-A", policy: compactPolicy)
        let devC = try makeDevice(name: "iPhone-C", policy: compactPolicy)
        defer { devA.cleanup(); devC.cleanup() }

        let now = Date()
        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)

        // 连续产生 2 个独立批次以触发周期快照压缩
        let uid1 = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 1000, categoryId: "transport",
            paymentMethod: "微信支付", merchant: "地铁", merchantNote: "", timestamp: now
        )
        _ = try await devA.engine.syncNow(using: cloud)

        let uid2 = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 2000, categoryId: "food_takeout",
            paymentMethod: "支付宝", merchant: "包子铺", merchantNote: "", timestamp: now
        )
        let compactReport = try await devA.engine.syncNow(using: cloud)
        XCTAssertTrue(compactReport.compactedSnapshot)

        // 向 ops/ 注入一个损坏截断文件
        await cloud.injectRawFile(
            "ops/e0001_1798089999999_ios_corrupt_000001.llbin",
            data: Data([0x4C, 0x4C, 0x53, 0x59, 0x01, 0x01, 0x00, 0x00, 0xFF, 0xAA])
        )

        // 第 3 台全新设备接入：应通过最新快照完整拉取两笔账单并安全跳过损坏文件
        let reportC = try await devC.engine.connectAndInitialize(config: testConfig(), strategy: .mergeWithCloud, using: cloud)
        XCTAssertEqual(reportC.corruptedFilesSkipped, 1)
        XCTAssertEqual(Set(devC.store.transactions.map(\.uid)), Set([uid1, uid2]))

        // 幂等重复同步：不产生重复账单，也不产生新 Outbox
        let repeatReport = try await devC.engine.syncNow(using: cloud)
        XCTAssertEqual(repeatReport.appliedRecords, 0)
        XCTAssertEqual(repeatReport.pushedBatches, 0)
        XCTAssertEqual(devC.store.transactions.count, 2)
    }

    // MARK: - 6. 远端 Epoch 升级拦截保护

    @MainActor
    func testRemoteEpochAdvanceBlocksMerge() async throws {
        let cloud = MockCloudStorageServer()
        let devA = try makeDevice(name: "iPhone-A")
        defer { devA.cleanup() }

        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)

        // 模拟另一台设备执行了整本恢复并写入 epoch_0002
        let epoch2Doc = SyncEpochDocument(
            protocolVersion: 1,
            minReaderProtocolVersion: 1,
            spaceId: devA.repository.readState().spaceId,
            epoch: 2,
            reason: "full_restore",
            baseSnapshotFile: nil,
            sourceDeviceId: "ios_other001",
            sourceDeviceName: "iPhone 17 Pro",
            createdAtMs: SyncFileNaming.currentUtcMillis(),
            restoredBackupTimeMs: SyncFileNaming.currentUtcMillis() - 86_400_000
        )
        let epoch2File = SyncFileNaming.epochFileName(epoch: 2, hlcMs: SyncFileNaming.currentUtcMillis(), deviceId: "ios_other001")
        await cloud.injectRawFile(
            "epochs/\(epoch2File)",
            data: try SyncEnvelopeCodec.encodeJSON(epoch2Doc, compress: true)
        )

        do {
            _ = try await devA.engine.syncNow(using: cloud)
            XCTFail("期望检测到新 Epoch 并暂停常规合并")
        } catch let err as SyncEngineError {
            XCTAssertEqual(err, .remoteEpochAdvanced(remoteEpoch: 2, sourceDeviceName: "iPhone 17 Pro"))
        }
    }

    // MARK: - 7. Preferences 可同步配置（自定义分类、商家别名、支付渠道）跨端收敛回归测试

    @MainActor
    func testPreferencesCustomCategoryAndMerchantAliasSyncAcrossDevices() async throws {
        let cloud = MockCloudStorageServer()
        let devA = try makeDevice(name: "iPhone-A")
        let devB = try makeDevice(name: "iPhone-B")
        defer { devA.cleanup(); devB.cleanup() }

        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)
        _ = try await devB.engine.connectAndInitialize(config: testConfig(), strategy: .mergeWithCloud, using: cloud)

        // A 新增自定义分类、商家别名与自定义支付方式
        let petCat = CustomCategoryDef(id: "cat_pet", name: "宠物", type: TransactionType.expense.rawValue, iconKey: "pets", colorHex: 0xFFEA580C)
        devA.preferences.addOrUpdateCustomCategory(petCat)
        devA.preferences.merchantAliases["luckin"] = "瑞幸咖啡"
        devA.preferences.mergePaymentMethods(["招商掌上生活"])

        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)

        XCTAssertTrue(devB.preferences.customCategories.contains { $0.id == "cat_pet" && $0.name == "宠物" })
        XCTAssertEqual(devB.preferences.merchantAliases["luckin"], "瑞幸咖啡")
        XCTAssertTrue(devB.preferences.paymentMethods.contains("招商掌上生活"))

        // A 删除自定义分类后，B 同步应一并删除
        devA.preferences.deleteCustomCategory(id: "cat_pet")
        _ = try await devA.engine.syncNow(using: cloud)
        _ = try await devB.engine.syncNow(using: cloud)
        XCTAssertFalse(devB.preferences.customCategories.contains { $0.id == "cat_pet" })
    }

    // MARK: - 8. 智能低频调度策略与心跳请求瘦身验证

    @MainActor
    func testLowFrequencyCadencePolicyAndHeartbeatThrottle() async throws {
        let policy = SyncAutoCadencePolicy()
        XCTAssertEqual(policy.pullCooldownSeconds, 600)
        XCTAssertEqual(policy.pendingForegroundCooldownSeconds, 120)
        XCTAssertEqual(policy.mutationQuietDebounceSeconds, 120)
        XCTAssertEqual(policy.maxMutationBatchWaitSeconds, 300)

        // 无待同步改动时，10 分钟内切回前台或冷启动不触发自动拉取
        XCTAssertFalse(policy.shouldTriggerLaunchOrForegroundSync(secondsSinceLastSync: 45, pendingChangeCount: 0))
        XCTAssertFalse(policy.shouldTriggerLaunchOrForegroundSync(secondsSinceLastSync: 599, pendingChangeCount: 0))
        XCTAssertTrue(policy.shouldTriggerLaunchOrForegroundSync(secondsSinceLastSync: 600, pendingChangeCount: 0))

        // 存在未传改动时，2 分钟冷却内不频繁打断，满 2 分钟自动补传
        XCTAssertFalse(policy.shouldTriggerLaunchOrForegroundSync(secondsSinceLastSync: 60, pendingChangeCount: 2))
        XCTAssertTrue(policy.shouldTriggerLaunchOrForegroundSync(secondsSinceLastSync: 120, pendingChangeCount: 2))

        // 断网恢复：无待传且未过冷却期不发无效请求；有待传或过冷却期立即恢复同步
        XCTAssertFalse(policy.shouldTriggerNetworkRecoverySync(secondsSinceLastSync: 120, pendingChangeCount: 0))
        XCTAssertTrue(policy.shouldTriggerNetworkRecoverySync(secondsSinceLastSync: 120, pendingChangeCount: 1))
        XCTAssertTrue(policy.shouldTriggerNetworkRecoverySync(secondsSinceLastSync: 600, pendingChangeCount: 0))

        // 心跳瘦身：初始化后 60 分钟内推送增量批次，不应重复覆写 devices/*.llbin
        let cloud = MockCloudStorageServer()
        let devA = try makeDevice(name: "iPhone-A")
        defer { devA.cleanup() }

        _ = try await devA.engine.connectAndInitialize(config: testConfig(), strategy: .initializeEmptyCloud, using: cloud)
        await cloud.resetUploadLog()

        _ = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 2500, categoryId: "food_dining",
            paymentMethod: "微信支付", merchant: "面馆", merchantNote: "", timestamp: Date()
        )
        _ = try devA.store.saveManualTransaction(
            type: .expense, amountCents: 1500, categoryId: "transport",
            paymentMethod: "支付宝", merchant: "地铁", merchantNote: "", timestamp: Date()
        )
        let report = try await devA.engine.syncNow(using: cloud)
        XCTAssertEqual(report.pushedBatches, 1)
        XCTAssertEqual(report.pushedRecords, 2)

        let uploaded = await cloud.uploadedPaths
        XCTAssertEqual(uploaded.count, 1, "两笔改动应合并为 1 个 ops 批次上传，且不触发多余设备心跳 PUT")
        XCTAssertTrue(uploaded[0].hasPrefix("ops/"))
    }
}
