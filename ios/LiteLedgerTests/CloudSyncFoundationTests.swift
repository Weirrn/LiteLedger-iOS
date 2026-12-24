import CryptoKit
import SwiftData
import XCTest
@testable import LiteLedger

final class CloudSyncFoundationTests: XCTestCase {

    // MARK: - Golden Vector V1: HLC 混合逻辑时钟

    func testHlcGoldenVectorReceiveResistsBackwardClockDrift() throws {
        let local = try XCTUnwrap(HybridLogicalClock.parse("1798081200000:0000:ios_aaaaaaaa"))
        let remote = try XCTUnwrap(HybridLogicalClock.parse("1798081205000:0003:and_bbbbbbbb"))
        // 本机时钟比远端落后 15 秒
        let nowMs: Int64 = 1798081190000

        let advanced = HybridLogicalClock.receive(
            nowMs: nowMs,
            last: local,
            remote: remote,
            deviceId: "ios_aaaaaaaa"
        )
        XCTAssertEqual(advanced.formatted, "1798081205000:0004:ios_aaaaaaaa")
        XCTAssertGreaterThan(advanced, remote)
        XCTAssertGreaterThan(advanced, local)
        XCTAssertEqual(HybridLogicalClock.compareRaw(local.formatted, advanced.formatted), .orderedAscending)
    }

    func testHlcMonotonicTickAndCounterOverflow() {
        var clock = HybridLogicalClock(physicalMs: 1798081200000, counter: 9998, deviceId: "ios_12345678")
        clock = HybridLogicalClock.tick(nowMs: 1798081200000, last: clock, deviceId: "ios_12345678")
        XCTAssertEqual(clock.formatted, "1798081200000:9999:ios_12345678")

        // 达到 9999 后自动向物理毫秒进位并归零
        clock = HybridLogicalClock.tick(nowMs: 1798081200000, last: clock, deviceId: "ios_12345678")
        XCTAssertEqual(clock.formatted, "1798081200001:0000:ios_12345678")
    }

    // MARK: - Golden Vector V2: LLSY 信封、RFC 1952 Gzip 与篡改检出

    func testEnvelopeGoldenVectorUncompressedAndTamperDetection() throws {
        let plain = Data(#"{"ping":1}"#.utf8)
        let encoded = try SyncEnvelopeCodec.encode(plain, compress: false)

        // 验证固定 40 字节头 + 10 字节明文
        XCTAssertEqual(encoded.count, 50)
        XCTAssertEqual([UInt8](encoded.prefix(8)), [0x4C, 0x4C, 0x53, 0x59, 0x01, 0x00, 0x00, 0x00])
        let expectedHash = Data(SHA256.hash(data: plain))
        XCTAssertEqual(encoded.subdata(in: 8..<40), expectedHash)
        XCTAssertEqual(encoded.subdata(in: 40..<50), plain)

        let decoded = try SyncEnvelopeCodec.decode(encoded)
        XCTAssertEqual(decoded, plain)

        // 篡改载荷任意 1 bit 必须触发 checksumMismatch
        var tampered = encoded
        tampered[45] ^= 0x01
        XCTAssertThrowsError(try SyncEnvelopeCodec.decode(tampered)) { err in
            XCTAssertEqual(err as? SyncEnvelopeError, .checksumMismatch)
        }

        // 截断上传文件必须触发错误
        let truncated = encoded.prefix(44)
        XCTAssertThrowsError(try SyncEnvelopeCodec.decode(Data(truncated))) { err in
            XCTAssertEqual(err as? SyncEnvelopeError, .checksumMismatch)
        }
    }

    func testEnvelopeCompressedRoundTripAndForwardCompatibilityGuards() throws {
        let sample = SyncBatchDocument(
            protocolVersion: 1,
            minReaderProtocolVersion: 1,
            batchId: "batch_001",
            spaceId: "sp_test",
            epoch: 1,
            deviceId: "ios_11223344",
            deviceSeq: 1,
            createdAtMs: 1798081200000,
            appPlatform: "ios",
            appVersion: "1.0.0",
            records: [
                SyncEntityRecord(
                    entityType: .budget,
                    entityId: "2026-12::ALL",
                    hlc: "1798081200000:0000:ios_11223344",
                    revision: 1,
                    baseRevision: 0,
                    isDeleted: false,
                    createdAtMs: 1798081200000,
                    updatedAtMs: 1798081200000,
                    updatedByDeviceId: "ios_11223344",
                    payload: .budget(SyncBudgetPayload(monthKey: "2026-12", categoryId: nil, monthlyLimitCents: 450000))
                )
            ]
        )

        let encoded = try SyncEnvelopeCodec.encodeJSON(sample, compress: true)
        XCTAssertEqual(encoded[5], SyncEnvelopeCodec.flagCompressed)
        let decoded = try SyncEnvelopeCodec.decodeJSON(SyncBatchDocument.self, from: encoded)
        XCTAssertEqual(decoded, sample)

        // 未来加密标志（0x02）必须明确拒绝而不是误解析
        var encryptedFlagged = encoded
        encryptedFlagged[5] = SyncEnvelopeCodec.flagCompressed | SyncEnvelopeCodec.flagEncrypted
        XCTAssertThrowsError(try SyncEnvelopeCodec.decode(encryptedFlagged)) { err in
            XCTAssertEqual(err as? SyncEnvelopeError, .encryptedPayloadUnsupported)
        }

        // 高版本格式（FormatVer = 2）必须明确拒绝
        var futureVer = encoded
        futureVer[4] = 2
        XCTAssertThrowsError(try SyncEnvelopeCodec.decode(futureVer)) { err in
            XCTAssertEqual(err as? SyncEnvelopeError, .unsupportedFormatVersion(2))
        }
    }

    func testGzipHandlesEmptyDataAndOptionalFilenameHeader() throws {
        let emptyCompressed = try SyncEnvelopeCodec.gzipCompress(Data())
        XCTAssertEqual(try SyncEnvelopeCodec.gzipDecompress(emptyCompressed), Data())

        // 构造带 RFC 1952 FNAME（flag=0x08）可选头的 Gzip 流，验证跨端兼容
        let text = Data("轻记 LiteLedger 跨平台云同步测试文本 1234567890".utf8)
        let baseGzip = try SyncEnvelopeCodec.gzipCompress(text)
        var withFname = Data()
        withFname.append(contentsOf: [0x1F, 0x8B, 0x08, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
        withFname.append(Data("sync.json\0".utf8))
        withFname.append(baseGzip.subdata(in: 10..<baseGzip.count))
        XCTAssertEqual(try SyncEnvelopeCodec.gzipDecompress(withFname), text)
    }

    func testCloudBackupHeaderPreviewAndFullDecode() throws {
        let header = SyncBackupHeader(
            backupId: "bak_001",
            createdAtMs: 1798081200000,
            deviceId: "ios_abcdef12",
            deviceName: "iPhone 17",
            platform: "ios",
            schemaVersion: 4,
            transactionCount: 120,
            loanCount: 3,
            budgetCount: 8,
            recurringCount: 2,
            note: "手动备份"
        )
        let body = Data(#"{"app":"LiteLedger","schemaVersion":4,"transactions":[]}"#.utf8)
        let file = try SyncEnvelopeCodec.encodeBackup(header: header, payloadJsonData: body)

        let preview = try SyncEnvelopeCodec.decodeBackupHeader(from: file)
        XCTAssertEqual(preview, header)

        let full = try SyncEnvelopeCodec.decodeBackup(from: file)
        XCTAssertEqual(full.header, header)
        XCTAssertEqual(full.payloadJsonData, body)
    }

    // MARK: - SwiftData 软删除、Outbox 去重、防循环同步与写收口

    @MainActor
    private func withSyncStore(_ body: (LedgerStore) throws -> Void) throws {
        let schema = LedgerSchema.makeSchema(includeSync: true)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let suite = "CloudSyncFoundationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PreferencesStore(defaults: defaults)
        let store = LedgerStore(modelContext: container.mainContext, preferences: preferences)
        try body(store)
    }

    @MainActor
    func testSoftDeleteResurrectionAndOutboxDeduplication() async throws {
        try withSyncStore { store in
            XCTAssertTrue(store.supportsSyncMetadata)
            var mutationCallbackCount = 0
            store.onLocalDataMutated = { mutationCallbackCount += 1 }

            let uid = try store.saveManualTransaction(
                type: .expense, amountCents: 2500, categoryId: "food_takeout",
                paymentMethod: "微信支付", fundingSource: "零钱",
                transactionContent: "午餐", merchant: "沙县小吃", merchantNote: "",
                timestamp: Date()
            )
            // 连续修改 2 次，验证 Outbox 按 entityId 去重且 revision 递增
            try store.updateTransaction(
                uid: uid, amountCents: 2800, categoryId: "food_takeout",
                timestamp: Date(), paymentMethod: "微信支付", merchant: "沙县小吃", merchantNote: "加蛋"
            )
            try store.updateTransaction(
                uid: uid, amountCents: 3000, categoryId: "food_takeout",
                timestamp: Date(), paymentMethod: "微信支付", merchant: "沙县小吃", merchantNote: "加鸡腿"
            )

            var pending = store.fetchPendingChanges()
            XCTAssertEqual(pending.count, 1)
            XCTAssertEqual(pending.first?.entityId, uid)
            XCTAssertEqual(pending.first?.revision, 3)
            XCTAssertEqual(pending.first?.baseRevision, 0)
            XCTAssertEqual(pending.first?.isTombstone, false)
            XCTAssertEqual(mutationCallbackCount, 3)

            // 软删除：业务列表消失，底层保留 Tombstone，Outbox 标记 isDeleted = true
            try store.deleteTransactionSafely(uid: uid, allowUndoToast: true)
            XCTAssertTrue(store.transactions.isEmpty)
            XCTAssertNil(store.fetchTransaction(uid: uid))
            let tombstone = try XCTUnwrap(store.fetchTransaction(uid: uid, includeDeleted: true))
            XCTAssertTrue(tombstone.isSoftDeleted)
            XCTAssertNotNil(tombstone.deletedAtMs)

            pending = store.fetchPendingChanges()
            XCTAssertEqual(pending.count, 1)
            XCTAssertEqual(pending.first?.isTombstone, true)
            XCTAssertEqual(pending.first?.revision, 4)

            // 点击撤销恢复：必须复活原记录，不能触发主键冲突
            let toastId = try XCTUnwrap(store.toastMessage?.id)
            store.undoToast(id: toastId)
            XCTAssertEqual(store.transactions.count, 1)
            XCTAssertEqual(store.transactions.first?.uid, uid)
            XCTAssertEqual(store.transactions.first?.amountCents, 3000)

            pending = store.fetchPendingChanges()
            XCTAssertEqual(pending.count, 1)
            XCTAssertEqual(pending.first?.isTombstone, false)
            XCTAssertEqual(pending.first?.revision, 5)
        }
    }

    @MainActor
    func testBudgetSoftDeleteAndRecreateResurrection() async throws {
        try withSyncStore { store in
            store.upsertBudget(monthKey: "2026-12", categoryId: nil, monthlyLimitCents: 300000)
            XCTAssertEqual(store.budgets.count, 1)

            // 清零即软删除
            store.upsertBudget(monthKey: "2026-12", categoryId: nil, monthlyLimitCents: 0)
            XCTAssertTrue(store.budgets.isEmpty)
            let softDeleted = try XCTUnwrap(store.fetchBudget(compositeKey: "2026-12::ALL", includeDeleted: true))
            XCTAssertTrue(softDeleted.isSoftDeleted)

            // 重新设置同月预算应平滑复活，不撞唯一约束
            store.upsertBudget(monthKey: "2026-12", categoryId: nil, monthlyLimitCents: 420000)
            XCTAssertEqual(store.budgets.count, 1)
            XCTAssertEqual(store.budgets.first?.monthlyLimitCents, 420000)
        }
    }

    @MainActor
    func testRemoteSyncMutationSuppressesOutboxAndCallbacks() async throws {
        try withSyncStore { store in
            var localMutationTriggered = false
            var prefChangeTriggered = false
            store.onLocalDataMutated = { localMutationTriggered = true }
            store.preferences.onSyncableChange = { _, _, _ in prefChangeTriggered = true }

            try store.performRemoteSyncMutation {
                let remoteTx = TransactionRecord(
                    uid: "remote_tx_001",
                    type: .expense,
                    amountCents: 6800,
                    categoryId: "shopping",
                    merchant: "远端商户",
                    merchantNote: ""
                )
                remoteTx.syncHlc = "1798081200000:0000:and_99887766"
                remoteTx.syncRevision = 1
                store.modelContext.insert(remoteTx)
                store.preferences.merchantAliases["remote"] = "远端统一商户"
            }

            XCTAssertEqual(store.transactions.count, 1)
            XCTAssertTrue(store.fetchPendingChanges().isEmpty)
            XCTAssertFalse(localMutationTriggered)
            XCTAssertFalse(prefChangeTriggered)
        }
    }

    @MainActor
    func testBackupImportFlowsThroughLedgerStoreAndEnqueuesOutbox() async throws {
        try withSyncStore { store in
            let backupJson = """
            {
              "app": "LiteLedger",
              "schemaVersion": 4,
              "exportedAt": 1798081200000,
              "transactions": [
                {
                  "uid": "bak_tx_1",
                  "type": "EXPENSE",
                  "amountCents": 1800,
                  "categoryId": "food_takeout",
                  "paymentMethod": "支付宝",
                  "merchant": "咖啡店",
                  "merchantNote": "美式",
                  "timestamp": 1798081200000
                }
              ],
              "budgets": [
                { "monthKey": "2026-12", "categoryId": null, "monthlyLimitCents": 500000 }
              ]
            }
            """
            let result = try BackupManager.importIdempotently(jsonText: backupJson, into: store)
            XCTAssertEqual(result.addedTransactions, 1)
            XCTAssertEqual(result.upsertedBudgets, 1)

            let pending = store.fetchPendingChanges()
            XCTAssertEqual(pending.count, 2)
            XCTAssertTrue(pending.contains { $0.entityTypeRaw == SyncEntityType.transaction.rawValue && $0.entityId == "bak_tx_1" })
            XCTAssertTrue(pending.contains { $0.entityTypeRaw == SyncEntityType.budget.rawValue && $0.entityId == "2026-12::ALL" })
        }
    }

    // MARK: - WebDAV XML 解析、URL 安全与命名解析

    func testWebDAVMultistatusParserSupportsNutstoreAndNextcloudNamespaces() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/LiteLedger/ops/</d:href>
            <d:propstat>
              <d:prop>
                <d:resourcetype><d:collection/></d:resourcetype>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/LiteLedger/ops/e0001_1798081200123_ios_9f3a2c11_000001.llbin</d:href>
            <d:propstat>
              <d:prop>
                <d:resourcetype/>
                <d:getcontentlength>1420</d:getcontentlength>
                <d:getetag>"abc123etag"</d:getetag>
                <d:getlastmodified>Thu, 24 Dec 2026 04:20:00 GMT</d:getlastmodified>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/LiteLedger/ops/%E5%AD%90%E7%9B%AE%E5%BD%95/</d:href>
            <d:propstat>
              <d:prop>
                <d:resourcetype><d:collection/></d:resourcetype>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
          </d:response>
        </d:multistatus>
        """
        let entries = try WebDAVMultistatusParser.parse(
            xmlData: Data(xml.utf8),
            requestedDirectoryPath: "/dav/LiteLedger/ops/",
            relativeBase: "ops"
        )
        XCTAssertEqual(entries.count, 2)
        let opEntry = try XCTUnwrap(entries.first { !$0.isDirectory })
        XCTAssertEqual(opEntry.name, "e0001_1798081200123_ios_9f3a2c11_000001.llbin")
        XCTAssertEqual(opEntry.relativePath, "ops/e0001_1798081200123_ios_9f3a2c11_000001.llbin")
        XCTAssertEqual(opEntry.contentLength, 1420)
        XCTAssertEqual(opEntry.etag, "\"abc123etag\"")
        XCTAssertNotNil(opEntry.lastModified)

        let dirEntry = try XCTUnwrap(entries.first { $0.isDirectory })
        XCTAssertEqual(dirEntry.name, "子目录")
    }

    func testWebDAVUrlValidationRejectsPublicHttpAndAllowsLocalDebug() throws {
        XCTAssertNoThrow(try WebDAVStorageProvider.validateBaseUrl("https://dav.jianguoyun.com/dav/", allowInsecureLocal: false))
        XCTAssertNoThrow(try WebDAVStorageProvider.validateBaseUrl("https://nas.example.com:8443/webdav/", allowInsecureLocal: false))

        XCTAssertThrowsError(try WebDAVStorageProvider.validateBaseUrl("http://dav.jianguoyun.com/dav/", allowInsecureLocal: true)) { err in
            XCTAssertEqual(err as? CloudStorageError, .insecureUrlNotAllowed)
        }
        XCTAssertThrowsError(try WebDAVStorageProvider.validateBaseUrl("http://127.0.0.1:8080/dav/", allowInsecureLocal: false)) { err in
            XCTAssertEqual(err as? CloudStorageError, .insecureUrlNotAllowed)
        }
        XCTAssertNoThrow(try WebDAVStorageProvider.validateBaseUrl("http://127.0.0.1:8080/dav/", allowInsecureLocal: true))
    }

    func testSyncFileNamingRoundTrip() throws {
        let opName = SyncFileNaming.opFileName(epoch: 2, hlcMs: 1798081200123, deviceId: "ios_9f3a2c11", seq: 42)
        XCTAssertEqual(opName, "e0002_1798081200123_ios_9f3a2c11_000042.llbin")
        let parsed = try XCTUnwrap(SyncFileNaming.parseOpFileName(opName))
        XCTAssertEqual(parsed.epoch, 2)
        XCTAssertEqual(parsed.hlcMs, 1798081200123)
        XCTAssertEqual(parsed.deviceId, "ios_9f3a2c11")
        XCTAssertEqual(parsed.seq, 42)

        let epName = SyncFileNaming.epochFileName(epoch: 3, hlcMs: 1798081200999, deviceId: "and_12345678")
        XCTAssertEqual(SyncFileNaming.parseEpochNumber(from: epName), 3)
    }

    func testUnknownEntityTypeDecodesGracefullyForForwardCompatibility() throws {
        let json = """
        {
          "entityType": "future_wallet_v2",
          "entityId": "w_001",
          "hlc": "1798081200000:0000:ios_11111111",
          "revision": 1,
          "isDeleted": false,
          "payload": { "balance": 9999 }
        }
        """
        let record = try JSONDecoder().decode(SyncEntityRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.entityType)
        XCTAssertEqual(record.payload, .unknown(entityTypeRaw: "future_wallet_v2"))
    }
}
