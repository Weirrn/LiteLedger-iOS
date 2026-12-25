import Foundation
import SwiftData
import UIKit
import XCTest
@testable import LiteLedger

final class AutoAccountingTests: XCTestCase {

    // MARK: - 测试辅助工具与 Mock 书签管理器

    private final class MockFolderBookmarkManager: FolderBookmarkManaging, @unchecked Sendable {
        enum Mode: Sendable {
            case authorized(URL)
            case notConfigured
            case expired
            case missing
            case denied
        }

        private let lock = NSLock()
        private var _mode: Mode
        private var _deletedRelativePaths: [String] = []
        private var _movedRelativePaths: [String] = []

        var mode: Mode {
            get { lock.lock(); defer { lock.unlock() }; return _mode }
            set { lock.lock(); defer { lock.unlock() }; _mode = newValue }
        }

        var deletedRelativePaths: [String] {
            lock.lock(); defer { lock.unlock() }; return _deletedRelativePaths
        }

        var movedRelativePaths: [String] {
            lock.lock(); defer { lock.unlock() }; return _movedRelativePaths
        }

        init(mode: Mode) {
            self._mode = mode
        }

        func hasSavedBookmark() -> Bool {
            if case .notConfigured = mode { return false }
            return true
        }

        func authorizeFolder(url: URL) throws -> FolderAuthorizationInfo {
            mode = .authorized(url)
            return FolderAuthorizationInfo(
                folderName: url.lastPathComponent,
                displayHint: "测试目录 / \(url.lastPathComponent)",
                isUbiquitous: false,
                verifiedAt: Date()
            )
        }

        func clearAuthorization() {
            mode = .notConfigured
        }

        func probeAuthorizationStatus() -> FolderAuthorizationStatus {
            switch mode {
            case .authorized: return .authorized
            case .notConfigured: return .notConfigured
            case .expired: return .authorizationExpired
            case .missing: return .folderMissing
            case .denied: return .accessDenied
            }
        }

        func withAuthorizedFolder<T>(_ operation: (URL) throws -> T) -> FolderAccessResult<T> {
            switch mode {
            case .notConfigured:
                return .notConfigured
            case .expired:
                return .authorizationExpired("模拟书签失效")
            case .missing:
                return .folderMissing("模拟目录已被删除")
            case .denied:
                return .accessDenied("模拟权限被拒")
            case .authorized(let url):
                do {
                    return .success(try operation(url))
                } catch {
                    return .ioFailure(error.localizedDescription)
                }
            }
        }

        func moveExternalFileToProcessedSubfolder(relativePath: String, expectedSha256: String) -> FolderAccessResult<String> {
            withAuthorizedFolder { folderURL in
                let src = folderURL.appendingPathComponent(relativePath)
                let hash = try ScreenshotFileScanner.streamSha256(of: src)
                guard hash.caseInsensitiveCompare(expectedSha256) == .orderedSame else {
                    throw NSError(domain: "MockBookmark", code: 409)
                }
                let processed = folderURL.appendingPathComponent("已处理", isDirectory: true)
                try FileManager.default.createDirectory(at: processed, withIntermediateDirectories: true)
                let dst = processed.appendingPathComponent(src.lastPathComponent)
                try FileManager.default.moveItem(at: src, to: dst)
                lock.lock()
                _movedRelativePaths.append(relativePath)
                lock.unlock()
                return "已处理/\(src.lastPathComponent)"
            }
        }

        func deleteExternalFileIfHashMatches(relativePath: String, expectedSha256: String) -> FolderAccessResult<Bool> {
            withAuthorizedFolder { folderURL in
                let target = folderURL.appendingPathComponent(relativePath)
                guard FileManager.default.fileExists(atPath: target.path) else { return false }
                let hash = try ScreenshotFileScanner.streamSha256(of: target)
                guard hash.caseInsensitiveCompare(expectedSha256) == .orderedSame else {
                    return false
                }
                try FileManager.default.removeItem(at: target)
                lock.lock()
                _deletedRelativePaths.append(relativePath)
                lock.unlock()
                return true
            }
        }
    }

    private func makeDistinctPngData(seed: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24), format: format)
        let image = renderer.image { ctx in
            let r = CGFloat((seed * 53) % 255) / 255.0
            let g = CGFloat((seed * 97) % 255) / 255.0
            let b = CGFloat((seed * 149) % 255) / 255.0
            UIColor(red: r, green: g, blue: b, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        return image.pngData() ?? Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, UInt8(seed % 255), 0, 0, 0])
    }

    @MainActor
    private func withEnvironment(
        includeSyncSchema: Bool = false,
        bookmarkMode: MockFolderBookmarkManager.Mode? = nil,
        ocrMap: [String: OcrDocument] = [:],
        _ body: (
            LedgerStore,
            PreferencesStore,
            AiConfigStore,
            AutoAccountingTaskStore,
            MockFolderBookmarkManager,
            AutoAccountingCoordinator,
            URL
        ) async throws -> Void
    ) async throws {
        let schema = LedgerSchema.makeSchema(includeSync: includeSyncSchema)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])

        let suite = "AutoAccountingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoAccountingTest_\(UUID().uuidString)", isDirectory: true)
        let watchDir = tempRoot.appendingPathComponent("WatchFolder", isDirectory: true)
        let storageDir = tempRoot.appendingPathComponent("Store", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let preferences = PreferencesStore(defaults: defaults)
        let aiConfig = AiConfigStore(defaults: defaults)
        aiConfig.config.recognitionMode = .offlineOnly
        aiConfig.config.cloudAiEnabled = false

        let store = LedgerStore(modelContext: container.mainContext, preferences: preferences)
        let taskStore = AutoAccountingTaskStore(baseDirectory: storageDir)
        let bookmarks = MockFolderBookmarkManager(mode: bookmarkMode ?? .authorized(watchDir))

        let immutableMap = ocrMap
        let coordinator = AutoAccountingCoordinator(
            ledgerStore: store,
            preferences: preferences,
            aiConfigStore: aiConfig,
            taskStore: taskStore,
            bookmarkManager: bookmarks,
            ocrProvider: { data in
                let hash = VisionOcrEngine.computeImageHash(data: data)
                if let doc = immutableMap[hash] {
                    return doc
                }
                return OcrDocument(fullText: "")
            },
            writeStabilitySeconds: 0
        )

        defer {
            // 清理本用例中可能写入 ReceiptPhotoStore 的测试凭证文件
            for v in taskStore.allVouchers() {
                ReceiptPhotoStore.deleteImage(for: v.voucherStoredPath)
            }
            for tx in store.transactions {
                if ReceiptPhotoStore.isAutoAccountingVoucher(tx.receiptLocalPath) {
                    ReceiptPhotoStore.deleteImage(for: tx.receiptLocalPath)
                }
            }
        }

        try await body(store, preferences, aiConfig, taskStore, bookmarks, coordinator, watchDir)
    }

    // MARK: - 1. 文件筛选、忽略隐藏/临时/子目录与按采集时间排序

    func testScannerFiltersSupportedImagesIgnoresTempAndSortsByCaptureTime() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ScanSort_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngLater = makeDistinctPngData(seed: 1)
        let jpgEarlier = makeDistinctPngData(seed: 2)
        let heicMiddle = makeDistinctPngData(seed: 3)

        try pngLater.write(to: dir.appendingPathComponent("LiteLedger_20251225_143215_9001.png"))
        try jpgEarlier.write(to: dir.appendingPathComponent("LiteLedger_20251225_081005_1002.JPG"))
        try heicMiddle.write(to: dir.appendingPathComponent("LiteLedger_20251225_120000_5555.heic"))

        // 应被忽略的文件与子目录
        try Data("hello".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try pngLater.write(to: dir.appendingPathComponent(".hidden_shot.png"))
        try pngLater.write(to: dir.appendingPathComponent("LiteLedger_20251225_100000.png.tmp"))
        try Data().write(to: dir.appendingPathComponent("LiteLedger_20251225_090000_empty.png"))
        let processedDir = dir.appendingPathComponent("已处理", isDirectory: true)
        try FileManager.default.createDirectory(at: processedDir, withIntermediateDirectories: true)
        try makeDistinctPngData(seed: 9).write(to: processedDir.appendingPathComponent("LiteLedger_20251225_070000.png"))

        let output = try ScreenshotFileScanner.scanDirectory(
            at: dir,
            knownSha256Set: [],
            writeStabilitySeconds: 0,
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )

        XCTAssertEqual(output.newCandidates.count, 3)
        XCTAssertEqual(output.newCandidates.map(\.fileName), [
            "LiteLedger_20251225_081005_1002.JPG",
            "LiteLedger_20251225_120000_5555.heic",
            "LiteLedger_20251225_143215_9001.png"
        ])
        XCTAssertTrue(output.newCandidates.allSatisfy { $0.capturedTimeSource == .filenameTimestamp })
        XCTAssertGreaterThanOrEqual(output.skippedUnsupportedCount, 3)
        XCTAssertEqual(output.skippedWritingCount, 1) // 0 字节空文件
    }

    // MARK: - 2. 第一层图片内容指纹去重（重命名或复制不重复 OCR）

    func testContentSha256DeduplicatesRenamedAndCopiedScreenshots() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HashDedup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let identicalBytes = makeDistinctPngData(seed: 42)
        try identicalBytes.write(to: dir.appendingPathComponent("LiteLedger_20251225_100001_1111.png"))
        try identicalBytes.write(to: dir.appendingPathComponent("Copied_Shot_Renamed.png"))

        let firstScan = try ScreenshotFileScanner.scanDirectory(at: dir, knownSha256Set: [], writeStabilitySeconds: 0)
        XCTAssertEqual(firstScan.newCandidates.count, 1)
        XCTAssertEqual(firstScan.skippedKnownCount, 1)

        let known = Set(firstScan.newCandidates.map(\.fileContentSha256))
        try identicalBytes.write(to: dir.appendingPathComponent("ThirdCopy.jpg"))
        let secondScan = try ScreenshotFileScanner.scanDirectory(at: dir, knownSha256Set: known, writeStabilitySeconds: 0)
        XCTAssertEqual(secondScan.newCandidates.count, 0)
        XCTAssertEqual(secondScan.skippedKnownCount, 3)
    }

    // MARK: - 3. 第二层同批次交易去重 & 同金额连续真实消费不误杀

    @MainActor
    func testSameBatchDuplicateScreenshotsFlagSecondAndPreserveDistinctSameAmountPayments() async throws {
        let img1 = makeDistinctPngData(seed: 101)
        let img2 = makeDistinctPngData(seed: 102) // 同一笔交易的第二张不同截屏
        let img3 = makeDistinctPngData(seed: 103) // 同金额但不同单号的真实第二笔消费

        let ocr1 = OcrDocument(fullText: """
        微信支付
        支付成功
        瑞幸咖啡
        实付金额 ¥18.00
        支付方式 零钱
        支付时间 2025-12-25 14:32:10
        交易单号 42000024992025122500000001
        """)
        let ocr2 = OcrDocument(fullText: """
        微信支付
        账单详情
        收款商户 瑞幸咖啡
        支付金额 ¥18.00
        付款方式 零钱
        支付时间 2025-12-25 14:32:10
        交易单号 42000024992025122500000001
        """)
        let ocr3 = OcrDocument(fullText: """
        微信支付
        支付成功
        瑞幸咖啡
        实付金额 ¥18.00
        支付方式 零钱
        支付时间 2025-12-25 14:35:00
        交易单号 42000024992025122500000099
        """)

        let map = [
            VisionOcrEngine.computeImageHash(data: img1): ocr1,
            VisionOcrEngine.computeImageHash(data: img2): ocr2,
            VisionOcrEngine.computeImageHash(data: img3): ocr3
        ]

        try await withEnvironment(ocrMap: map) { _, _, _, _, _, coordinator, watchDir in
            try img1.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_143211_0001.png"))
            try img2.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_143218_0002.png"))
            try img3.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_143502_0003.png"))

            await coordinator.scanAndRecognizeNow(isManual: true)

            XCTAssertEqual(coordinator.pendingTasks.count, 3)
            let ready = coordinator.pendingTasks.filter { $0.status == .readyToConfirm }
            let dupes = coordinator.pendingTasks.filter { $0.status == .suspectedDuplicate }

            // img1 与 img3（不同单号）均为正常待入账且默认选中；img2 标记疑似重复且默认不选中
            XCTAssertEqual(ready.count, 2)
            XCTAssertTrue(ready.allSatisfy(\.isSelectedForConfirm))
            XCTAssertEqual(dupes.count, 1)
            XCTAssertEqual(dupes.first?.isSelectedForConfirm, false)
            XCTAssertEqual(dupes.first?.duplicateAlerts.first?.sourceKind, .currentBatch)
        }
    }

    // MARK: - 4. 与历史账单重复检测（含微信/支付宝导入 txid 与商家别名）

    @MainActor
    func testHistoricalDuplicateDetectionMatchesImportedTxIdAndMerchantAlias() async throws {
        let imgImportedDup = makeDistinctPngData(seed: 201)
        let imgAliasDup = makeDistinctPngData(seed: 202)

        let txTime = Date(timeIntervalSince1970: 1_766_640_000) // 2025-12-25 固定时间
        let ocrImported = OcrDocument(fullText: """
        支付宝
        支付成功
        收款方 麦当劳餐厅
        实付金额 ¥25.00
        付款方式 余额宝
        创建时间 2025-12-25 12:00:00
        订单号 202512252200148899001122
        """)
        let ocrAlias = OcrDocument(fullText: """
        微信支付
        支付成功
        深南精品咖啡坊
        实付金额 ¥32.00
        支付方式 零钱
        支付时间 2025-12-25 12:15:00
        """)

        let map = [
            VisionOcrEngine.computeImageHash(data: imgImportedDup): ocrImported,
            VisionOcrEngine.computeImageHash(data: imgAliasDup): ocrAlias
        ]

        try await withEnvironment(ocrMap: map) { store, preferences, _, _, _, coordinator, watchDir in
            preferences.merchantAliases["深南精品咖啡坊"] = "星巴克"
            // 模拟历史导入的支付宝账单（externalDedupKey 为 txid:<明文单号>）
            _ = try store.saveManualTransaction(
                type: .expense,
                amountCents: 2500,
                categoryId: "food_takeout",
                paymentMethod: "支付宝",
                merchant: "麦当劳",
                merchantNote: "",
                timestamp: txTime,
                source: .import,
                externalDedupKey: "txid:202512252200148899001122"
            )
            // 模拟历史统一别名商家消费
            let calDate = BillParser.extractDate(rawText: "2025-12-25 12:10:00") ?? txTime
            _ = try store.saveManualTransaction(
                type: .expense,
                amountCents: 3200,
                categoryId: "food_takeout",
                paymentMethod: "微信支付",
                merchant: "星巴克",
                merchantNote: "",
                timestamp: calDate,
                source: .manual
            )

            try imgImportedDup.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_120100_0001.png"))
            try imgAliasDup.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_121600_0002.png"))

            await coordinator.scanAndRecognizeNow(isManual: true)

            XCTAssertEqual(coordinator.pendingTasks.count, 2)
            XCTAssertTrue(coordinator.pendingTasks.allSatisfy { $0.status == .suspectedDuplicate })
            XCTAssertTrue(coordinator.pendingTasks.allSatisfy { !$0.isSelectedForConfirm })
            XCTAssertTrue(coordinator.pendingTasks.allSatisfy { $0.duplicateAlerts.first?.sourceKind == .existingLedger })
        }
    }

    // MARK: - 5. 任务状态转换 & 安全全选不误选风险项

    @MainActor
    func testTaskStateTransitionsAndSafeSelectAllSkipsRiskyItems() async throws {
        let imgReady = makeDistinctPngData(seed: 301)
        let imgNeedsReview = makeDistinctPngData(seed: 302)
        let imgFailedChat = makeDistinctPngData(seed: 303)

        let map = [
            VisionOcrEngine.computeImageHash(data: imgReady): OcrDocument(fullText: """
            微信支付
            支付成功
            美团外卖
            实付金额 ¥28.50
            支付方式 零钱
            支付时间 2026-12-25 12:15:00
            """),
            VisionOcrEngine.computeImageHash(data: imgNeedsReview): OcrDocument(fullText: """
            微信转账
            已收钱
            转账给 李四
            ¥200.00
            转账时间 2026-12-25 13:00:00
            """),
            VisionOcrEngine.computeImageHash(data: imgFailedChat): OcrDocument(fullText: """
            群聊消息
            晚上吃什么？
            随便吧
            """)
        ]

        try await withEnvironment(ocrMap: map) { _, _, _, _, _, coordinator, watchDir in
            try imgReady.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_121501_0001.png"))
            try imgNeedsReview.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_130001_0002.png"))
            try imgFailedChat.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_130501_0003.png"))

            await coordinator.scanAndRecognizeNow(isManual: true)

            XCTAssertEqual(coordinator.pendingTasks.filter { $0.status == .readyToConfirm }.count, 1)
            XCTAssertEqual(coordinator.pendingTasks.filter { $0.status == .needsReview }.count, 1)
            XCTAssertEqual(coordinator.pendingTasks.filter { $0.status == .failed }.count, 1)

            coordinator.deselectAllTasks()
            XCTAssertTrue(coordinator.pendingTasks.allSatisfy { !$0.isSelectedForConfirm })

            // 安全全选只选 readyToConfirm，跳过 needsReview 与 failed
            let res = coordinator.selectAllSafeTasks()
            XCTAssertEqual(res.selectedCount, 1)
            XCTAssertEqual(res.skippedRiskyCount, 1)
            XCTAssertEqual(coordinator.pendingTasks.first(where: { $0.status == .needsReview })?.isSelectedForConfirm, false)
        }
    }

    // MARK: - 6. 中断后任务恢复（冷启动将 recognizing 重置为 pending 并继续完成识别）

    @MainActor
    func testInterruptedRecognizingTasksRecoverToPendingOnColdLaunch() async throws {
        let img = makeDistinctPngData(seed: 401)
        let hash = VisionOcrEngine.computeImageHash(data: img)
        let ocr = OcrDocument(fullText: """
        微信支付
        支付成功
        全家便利店
        实付金额 ¥12.00
        支付方式 零钱
        支付时间 2026-12-25 08:30:00
        """)

        try await withEnvironment(ocrMap: [hash: ocr]) { _, _, _, taskStore, _, coordinator, _ in
            let cand = ScannedScreenshotCandidate(
                url: URL(fileURLWithPath: "/tmp/test.png"),
                relativePath: "LiteLedger_20261225_083001_1234.png",
                fileName: "LiteLedger_20261225_083001_1234.png",
                fileSizeBytes: Int64(img.count),
                fileContentSha256: hash,
                capturedAt: Date(),
                capturedTimeSource: .filenameTimestamp,
                modificationDate: Date()
            )
            let created = try XCTUnwrap(taskStore.enqueueDiscoveredCandidate(cand, imageData: img, batchId: "b1"))
            // 模拟应用被系统终止时停留在 recognizing 状态
            taskStore.updateTask(id: created.id) { $0.status = .recognizing }

            let recoveredCount = taskStore.recoverInterruptedTasksOnLaunch()
            XCTAssertEqual(recoveredCount, 1)
            XCTAssertEqual(taskStore.task(byId: created.id)?.status, .pending)

            await coordinator.recognizeAllPendingTasks()
            let finished = try XCTUnwrap(taskStore.task(byId: created.id))
            XCTAssertEqual(finished.status, .readyToConfirm)
            XCTAssertEqual(finished.draft?.amountCents, 1200)
        }
    }

    // MARK: - 7. 交易时间回退逻辑（OCR 优先 -> 文件名采集时间 -> 文件创建时间，绝不使用打开应用时间）

    func testTransactionTimeFallbackPrefersOcrThenFilenameThenFileCreationNotAppOpenTime() throws {
        let cal = Calendar.current
        let appOpenNow = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 21, minute: 0)))
        let filenameCapture = try XCTUnwrap(ScreenshotFileScanner.parseCaptureDateFromFilename("LiteLedger_20261220_091530_4567.png", now: appOpenNow))

        // 无截图内时间时，采用文件名采集时间，绝不是 appOpenNow
        let noDateOcr = OcrDocument(fullText: """
        微信支付
        支付成功
        早餐店
        ¥8.00
        支付方式 零钱
        """)
        let parsedFallback = BillParser.parse(
            document: noDateOcr,
            entrySource: .autoFolder,
            now: appOpenNow,
            fallbackCaptureDate: filenameCapture,
            fallbackTimeSource: .filenameTimestamp
        )
        let fallbackDraft = try XCTUnwrap(parsedFallback.transactions.first)
        XCTAssertEqual(fallbackDraft.transactionDate, filenameCapture)
        XCTAssertNotEqual(fallbackDraft.transactionDate, appOpenNow)
        XCTAssertEqual(fallbackDraft.timeSource, .filenameTimestamp)
        XCTAssertTrue(fallbackDraft.uncertainFields.contains("transactionTime"))

        // 截图内有明确交易时间时，优先使用截图时间
        let withDateOcr = OcrDocument(fullText: """
        微信支付
        支付成功
        早餐店
        ¥8.00
        支付时间 2026-12-19 07:45:00
        """)
        let parsedExplicit = BillParser.parse(
            document: withDateOcr,
            entrySource: .autoFolder,
            now: appOpenNow,
            fallbackCaptureDate: filenameCapture,
            fallbackTimeSource: .filenameTimestamp
        )
        let explicitDraft = try XCTUnwrap(parsedExplicit.transactions.first)
        XCTAssertEqual(explicitDraft.timeSource, .ocrExtracted)
        XCTAssertEqual(cal.component(.day, from: try XCTUnwrap(explicitDraft.transactionDate)), 19)
        XCTAssertFalse(explicitDraft.uncertainFields.contains("transactionTime"))
    }

    // MARK: - 8. 边界框布局金额识别（排除原价、优惠、账户余额、积分与卡尾号）

    func testLayoutAwareAmountRecognitionPrefersHeroPaidAmountOverDiscountAndBalance() throws {
        let lines: [OcrTextLine] = [
            OcrTextLine(text: "微信支付", boundingBox: OcrBoundingBox(left: 420, top: 120, right: 660, bottom: 164), confidence: 0.99),
            OcrTextLine(text: "支付成功", boundingBox: OcrBoundingBox(left: 420, top: 185, right: 660, bottom: 230), confidence: 0.99),
            OcrTextLine(text: "瑞幸咖啡", boundingBox: OcrBoundingBox(left: 410, top: 270, right: 670, bottom: 318), confidence: 0.99),
            // 大号居中实付金额（字框高度 120px vs 中位行高 44px）
            OcrTextLine(text: "¥18.50", boundingBox: OcrBoundingBox(left: 340, top: 345, right: 740, bottom: 465), confidence: 0.99),
            // 同行干扰项：原价、优惠、账户余额、积分、尾号
            OcrTextLine(text: "商品金额", boundingBox: OcrBoundingBox(left: 60, top: 560, right: 240, bottom: 604), confidence: 0.98),
            OcrTextLine(text: "¥26.50", boundingBox: OcrBoundingBox(left: 820, top: 560, right: 1000, bottom: 604), confidence: 0.98),
            OcrTextLine(text: "优惠券立减", boundingBox: OcrBoundingBox(left: 60, top: 630, right: 270, bottom: 674), confidence: 0.98),
            OcrTextLine(text: "-¥8.00", boundingBox: OcrBoundingBox(left: 830, top: 630, right: 1000, bottom: 674), confidence: 0.98),
            OcrTextLine(text: "账户余额", boundingBox: OcrBoundingBox(left: 60, top: 700, right: 240, bottom: 744), confidence: 0.98),
            OcrTextLine(text: "¥3520.88", boundingBox: OcrBoundingBox(left: 780, top: 700, right: 1000, bottom: 744), confidence: 0.98),
            OcrTextLine(text: "支付方式", boundingBox: OcrBoundingBox(left: 60, top: 770, right: 240, bottom: 814), confidence: 0.98),
            OcrTextLine(text: "招商银行储蓄卡(8821)", boundingBox: OcrBoundingBox(left: 580, top: 770, right: 1000, bottom: 814), confidence: 0.98)
        ]
        let doc = OcrDocument(
            fullText: lines.map(\.text).joined(separator: "\n"),
            lines: lines,
            imageWidth: 1080,
            imageHeight: 2340,
            segmentCount: 1
        )

        let result = BillParser.parse(document: doc, entrySource: .autoFolder)
        XCTAssertTrue(result.isBill)
        let draft = try XCTUnwrap(result.transactions.first)
        XCTAssertEqual(draft.amountCents, 1850)
        XCTAssertEqual(draft.originalAmountCents, 2650)
        XCTAssertEqual(draft.discountCents, 800)
        XCTAssertEqual(draft.fundingSource, "招商银行储蓄卡")
        XCTAssertFalse(draft.uncertainFields.contains("amount"))
    }

    // MARK: - 9. 识别结果分类（用户规则优先、开关关闭时回退默认分类）

    @MainActor
    func testClassificationFollowsUserRuleAndRespectsSmartToggle() async throws {
        let img = makeDistinctPngData(seed: 501)
        let hash = VisionOcrEngine.computeImageHash(data: img)
        let ocr = OcrDocument(fullText: """
        微信支付
        支付成功
        瑞幸咖啡
        实付金额 ¥19.90
        支付方式 零钱
        支付时间 2026-12-25 09:00:00
        """)

        try await withEnvironment(ocrMap: [hash: ocr]) { _, preferences, _, _, _, coordinator, watchDir in
            preferences.upsertMerchantCategoryRule(merchant: "瑞幸咖啡", type: .expense, categoryId: "entertainment")
            try img.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_090005_1111.png"))

            await coordinator.scanAndRecognizeNow(isManual: true)
            let task = try XCTUnwrap(coordinator.pendingTasks.first)
            XCTAssertEqual(task.draft?.categoryId, "entertainment")

            // 关闭智能分类后重新识别，应回退为默认「其他」
            coordinator.updateSettings { $0.smartClassificationEnabled = false }
            await coordinator.retryRecognition(taskId: task.id)
            let retried = try XCTUnwrap(coordinator.taskStore.task(byId: task.id))
            XCTAssertEqual(retried.draft?.categoryId, "other")
        }
    }

    // MARK: - 10 & 11. 批量确认入账、防重复提交、撤销恢复与 WebDAV 隔离

    @MainActor
    func testBatchCommitAttachesLocalOnlyVouchersPreventsDoubleSubmitAndSupportsUndo() async throws {
        let img1 = makeDistinctPngData(seed: 601)
        let img2 = makeDistinctPngData(seed: 602)

        let map = [
            VisionOcrEngine.computeImageHash(data: img1): OcrDocument(fullText: """
            微信支付
            支付成功
            早餐店
            实付金额 ¥8.00
            支付方式 零钱
            支付时间 2026-12-25 08:10:00
            """),
            VisionOcrEngine.computeImageHash(data: img2): OcrDocument(fullText: """
            支付宝
            支付成功
            收款方 地铁出行
            实付金额 ¥5.00
            付款方式 余额宝
            创建时间 2026-12-25 08:40:00
            """)
        ]

        try await withEnvironment(includeSyncSchema: true, ocrMap: map) { store, preferences, _, _, _, coordinator, watchDir in
            try img1.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_081005_1001.png"))
            try img2.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_084005_1002.png"))

            await coordinator.scanAndRecognizeNow(isManual: true)
            XCTAssertEqual(store.transactions.count, 0) // 未确认前绝不入正式账本
            XCTAssertEqual(coordinator.pendingTasks.count, 2)

            let report = coordinator.commitSelectedTasks()
            XCTAssertEqual(report.confirmedTransactionUids.count, 2)
            XCTAssertTrue(report.failedTaskIds.isEmpty)
            XCTAssertEqual(store.transactions.count, 2)
            XCTAssertTrue(coordinator.pendingTasks.isEmpty)

            // 二次调用不会重复入账
            let secondReport = coordinator.commitSelectedTasks()
            XCTAssertTrue(secondReport.confirmedTransactionUids.isEmpty)
            XCTAssertEqual(store.transactions.count, 2)

            // 原始截图已以 auto_voucher_ 前缀关联至账单，且不计入 WebDAV 票据同步队列
            for uid in report.confirmedTransactionUids {
                let tx = try XCTUnwrap(store.transactions.first { $0.uid == uid })
                XCTAssertTrue(ReceiptPhotoStore.isAutoAccountingVoucher(tx.receiptLocalPath))
                XCTAssertNil(tx.receiptSha256)
                XCTAssertNotNil(coordinator.voucherRecord(for: uid))
            }
            let syncRepo = SyncRepository(ledgerStore: store, preferences: preferences)
            XCTAssertTrue(syncRepo.fetchLocalReceiptCandidates(limit: 20).isEmpty)

            // 验证 Toast 批量撤销可撤回账单并恢复待确认任务与暂存图
            let toast = try XCTUnwrap(store.toastMessage)
            store.undoToast(id: toast.id)
            XCTAssertEqual(store.transactions.count, 0)
            XCTAssertEqual(coordinator.pendingTasks.count, 2)
            XCTAssertTrue(coordinator.pendingTasks.allSatisfy { $0.stagingImageName != nil })
        }
    }

    // MARK: - 12. 部分入账失败恢复（保留失败任务与暂存图，成功项正常落库）

    @MainActor
    func testPartialCommitFailurePreservesFailedTaskAndStagingImage() async throws {
        let imgGood = makeDistinctPngData(seed: 701)
        let imgBad = makeDistinctPngData(seed: 702)

        let map = [
            VisionOcrEngine.computeImageHash(data: imgGood): OcrDocument(fullText: """
            微信支付
            支付成功
            盒马鲜生
            实付金额 ¥46.00
            支付方式 零钱
            支付时间 2026-12-25 18:00:00
            """)
        ]

        try await withEnvironment(ocrMap: map) { store, _, _, taskStore, _, coordinator, watchDir in
            try imgGood.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_180005_0001.png"))
            await coordinator.scanAndRecognizeNow(isManual: true)

            // 人为构造一条异常金额=0但处于选中状态的待确认任务，模拟部分失败场景
            let badCand = ScannedScreenshotCandidate(
                url: watchDir.appendingPathComponent("bad.png"),
                relativePath: "bad.png",
                fileName: "bad.png",
                fileSizeBytes: Int64(imgBad.count),
                fileContentSha256: VisionOcrEngine.computeImageHash(data: imgBad),
                capturedAt: Date(),
                capturedTimeSource: .fileCreationDate,
                modificationDate: Date()
            )
            let badTask = try XCTUnwrap(taskStore.enqueueDiscoveredCandidate(badCand, imageData: imgBad, batchId: "b_bad"))
            taskStore.updateTask(id: badTask.id) { item in
                item.status = .readyToConfirm
                item.isSelectedForConfirm = true
                item.draft = PersistedRecognizedDraft(
                    from: RecognizedTransactionDraft(amountCents: 0, merchant: "异常金额商户"),
                    textFingerprint: "fp",
                    fallbackDate: Date()
                )
            }
            coordinator.reloadPublishedState()

            let report = coordinator.commitSelectedTasks()
            XCTAssertEqual(report.confirmedTransactionUids.count, 1)
            XCTAssertEqual(report.failedTaskIds, [badTask.id])
            XCTAssertEqual(store.transactions.count, 1)
            // 异常项转为 needsReview 且暂存截图仍保留
            let keptBad = try XCTUnwrap(taskStore.task(byId: badTask.id))
            XCTAssertEqual(keptBad.status, .needsReview)
            XCTAssertNotNil(taskStore.loadStagingImageData(named: keptBad.stagingImageName))
        }
    }

    // MARK: - 13, 14, 15, 16. 保留期限计算、永久保留凭证、未确认不清理、到期清理不影响账单

    @MainActor
    func testRetentionPolicyPinnedVoucherAndSafeCleanupWithoutAffectingBills() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_766_620_800) // 2025-12-25 00:00:00 UTC

        // 验证 5 种保留策略到期计算
        XCTAssertTrue(ScreenshotRetentionPolicy.immediate.isExpired(confirmedAt: baseDate, now: baseDate))
        XCTAssertFalse(ScreenshotRetentionPolicy.days7.isExpired(confirmedAt: baseDate, now: baseDate.addingTimeInterval(6 * 86_400)))
        XCTAssertTrue(ScreenshotRetentionPolicy.days7.isExpired(confirmedAt: baseDate, now: baseDate.addingTimeInterval(7 * 86_400)))
        XCTAssertTrue(ScreenshotRetentionPolicy.days30.isExpired(confirmedAt: baseDate, now: baseDate.addingTimeInterval(31 * 86_400)))
        XCTAssertTrue(ScreenshotRetentionPolicy.days90.isExpired(confirmedAt: baseDate, now: baseDate.addingTimeInterval(91 * 86_400)))
        XCTAssertFalse(ScreenshotRetentionPolicy.permanent.isExpired(confirmedAt: baseDate, now: baseDate.addingTimeInterval(3650 * 86_400)))

        let imgExpired = makeDistinctPngData(seed: 801)
        let imgPinned = makeDistinctPngData(seed: 802)
        let imgUnconfirmed = makeDistinctPngData(seed: 803)
        let imgUnrelated = makeDistinctPngData(seed: 804)

        let map = [
            VisionOcrEngine.computeImageHash(data: imgExpired): OcrDocument(fullText: """
            微信支付
            支付成功
            快餐店A
            实付金额 ¥22.00
            支付时间 2025-12-25 12:00:00
            """),
            VisionOcrEngine.computeImageHash(data: imgPinned): OcrDocument(fullText: """
            微信支付
            支付成功
            电子商城B
            实付金额 ¥1999.00
            支付时间 2025-12-25 12:05:00
            """),
            VisionOcrEngine.computeImageHash(data: imgUnconfirmed): OcrDocument(fullText: """
            微信支付
            支付成功
            咖啡店C
            实付金额 ¥18.00
            支付时间 2025-12-25 12:10:00
            """)
        ]

        try await withEnvironment(ocrMap: map) { store, _, _, taskStore, bookmarks, coordinator, watchDir in
            coordinator.updateSettings { s in
                s.retentionPolicy = .days7
                s.externalSourceHandling = .moveToProcessedSubfolder
            }

            try imgExpired.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_120001_0001.png"))
            try imgPinned.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_120501_0002.png"))
            try imgUnconfirmed.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_121001_0003.png"))
            // 外部目录中一个与轻记无关的用户图片
            let unrelatedFile = watchDir.appendingPathComponent("family_photo.png")
            try imgUnrelated.write(to: unrelatedFile)

            await coordinator.scanAndRecognizeNow(isManual: true)
            // 取消勾选咖啡店C，保持其未确认状态
            if let unconfirmedTask = coordinator.pendingTasks.first(where: { $0.draft?.merchant == "咖啡店C" }) {
                coordinator.toggleTaskSelection(id: unconfirmedTask.id)
            }

            let commitReport = coordinator.commitSelectedTasks(now: baseDate)
            XCTAssertEqual(commitReport.confirmedTransactionUids.count, 2)
            XCTAssertEqual(bookmarks.movedRelativePaths.count, 2)

            // 将 1999 元电子商城凭证设为永久保留
            let pinnedTx = try XCTUnwrap(store.transactions.first { $0.merchant == "电子商城B" })
            let expiredTx = try XCTUnwrap(store.transactions.first { $0.merchant == "快餐店A" })
            coordinator.setVoucherPinnedPermanent(transactionUid: pinnedTx.uid, pinned: true)

            // 8 天后执行到期清理
            let eightDaysLater = baseDate.addingTimeInterval(8 * 86_400)
            let preview = coordinator.previewCleanup(now: eightDaysLater)
            XCTAssertEqual(preview.expiredVoucherCount, 1)
            XCTAssertEqual(preview.pinnedVoucherCount, 1)

            let cleanupReport = coordinator.runManualCleanup(now: eightDaysLater)
            XCTAssertEqual(cleanupReport.cleanedVouchersCount, 1)
            XCTAssertEqual(cleanupReport.cleanedExternalFilesCount, 1)

            // 1. 到期账单本身与总金额统计 100% 保留，仅截图解绑并标记为 cleanedByPolicy
            let refreshedExpiredTx = try XCTUnwrap(store.transactions.first { $0.uid == expiredTx.uid })
            XCTAssertEqual(refreshedExpiredTx.amountCents, 2200)
            XCTAssertNil(refreshedExpiredTx.receiptLocalPath)
            XCTAssertEqual(coordinator.voucherRecord(for: expiredTx.uid)?.status, .cleanedByPolicy)

            // 2. 永久保留凭证依然完好
            let refreshedPinnedTx = try XCTUnwrap(store.transactions.first { $0.uid == pinnedTx.uid })
            XCTAssertNotNil(ReceiptPhotoStore.resolveUrl(for: refreshedPinnedTx.receiptLocalPath))
            XCTAssertEqual(coordinator.voucherRecord(for: pinnedTx.uid)?.status, .active)

            // 3. 未确认任务（咖啡店C）的暂存截图绝不被清理
            let stillPending = try XCTUnwrap(coordinator.pendingTasks.first { $0.draft?.merchant == "咖啡店C" })
            XCTAssertNotNil(taskStore.loadStagingImageData(named: stillPending.stagingImageName))

            // 4. 目录中用户其他文件绝不被删除
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedFile.path))
        }
    }

    // MARK: - 17. 目录授权失效处理（不崩溃、不丢失已有待处理记录并给出恢复状态）

    @MainActor
    func testExpiredOrMissingFolderBookmarkDoesNotCrashAndPreservesPendingTasks() async throws {
        let img = makeDistinctPngData(seed: 901)
        let hash = VisionOcrEngine.computeImageHash(data: img)
        let ocr = OcrDocument(fullText: """
        微信支付
        支付成功
        便利蜂
        实付金额 ¥15.50
        支付时间 2026-12-25 15:00:00
        """)

        try await withEnvironment(ocrMap: [hash: ocr]) { _, _, _, _, bookmarks, coordinator, watchDir in
            try img.write(to: watchDir.appendingPathComponent("LiteLedger_20251225_150005_9999.png"))
            await coordinator.scanAndRecognizeNow(isManual: true)
            XCTAssertEqual(coordinator.pendingTasks.count, 1)

            // 模拟重启或 LiveContainer 切换实例导致书签失效
            bookmarks.mode = .expired
            await coordinator.scanAndRecognizeNow(isManual: true)
            XCTAssertEqual(coordinator.authorizationStatus, .authorizationExpired)
            // 已有待处理记录与暂存原图完好无损
            XCTAssertEqual(coordinator.pendingTasks.count, 1)
            XCTAssertNotNil(coordinator.loadTaskPreviewImage(for: coordinator.pendingTasks[0]))

            // 模拟目录被删除
            bookmarks.mode = .missing
            await coordinator.scanAndRecognizeNow(isManual: true)
            XCTAssertEqual(coordinator.authorizationStatus, .folderMissing)
            XCTAssertEqual(coordinator.pendingTasks.count, 1)
        }
    }

    // MARK: - 18. UI 图标符号合法性核验

    @MainActor
    func testAutoAccountingSymbolsExistOnDevice() {
        let symbols = [
            "viewfinder.circle.fill", "doc.viewfinder", "folder.badge.questionmark",
            "folder.badge.plus", "folder.badge.gearshape", "magnifyingglass.circle.fill",
            "command.square.fill", "book.pages", "questionmark.circle",
            "clock.badge.exclamationmark", "checkmark.seal", "photo.badge.minus",
            "photo.badge.exclamationmark", "sparkles.rectangle.stack"
        ]
        for name in symbols {
            XCTAssertNotNil(UIImage(systemName: name), "缺少 SF Symbol: \(name)")
        }
    }
}
