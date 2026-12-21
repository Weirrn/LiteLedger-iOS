import SwiftData
import XCTest
@testable import LiteLedger

final class QuickCaptureTests: XCTestCase {

    @MainActor
    private func withEnvironment(
        _ test: (LedgerStore, PreferencesStore, AiConfigStore, CaptureCoordinator) async throws -> Void
    ) async throws {
        let schema = Schema([TransactionRecord.self, BudgetRecord.self, LoanRecord.self, RecurringRuleRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let suite = "QuickCaptureTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = PreferencesStore(defaults: defaults)
        let aiConfig = AiConfigStore(defaults: defaults)
        aiConfig.config.recognitionMode = .offlineOnly
        aiConfig.config.cloudAiEnabled = false
        let store = LedgerStore(modelContext: container.mainContext, preferences: preferences)
        let coordinator = CaptureCoordinator()
        try await test(store, preferences, aiConfig, coordinator)
    }

    // MARK: - 1. 微信 / 支付宝 / 优惠券 / 退款 / 特殊类型解析

    func testWechatStandardPaymentParsesCoreFields() {
        let sample = QuickCaptureTestSample.samples[0] // 微信 · 瑞幸咖啡 ¥19.90
        let result = BillParser.parse(
            document: OcrDocument(fullText: sample.ocrText),
            entrySource: .shortcutUrl
        )

        XCTAssertTrue(result.isBill)
        XCTAssertEqual(result.paymentPlatform, .wechat)
        XCTAssertEqual(result.transactions.count, 1)
        let draft = result.transactions[0]
        XCTAssertEqual(draft.amountCents, 1990)
        XCTAssertEqual(draft.type, .expense)
        XCTAssertEqual(draft.merchant, "瑞幸咖啡(科技园店)")
        XCTAssertEqual(draft.categoryId, "food_takeout")
        XCTAssertEqual(draft.paymentMethod, "微信支付")
        XCTAssertEqual(draft.fundingSource, "零钱")
        XCTAssertEqual(draft.transactionContent, "生椰拿铁 大杯")
        XCTAssertTrue(draft.remark.isEmpty)
        XCTAssertNotNil(draft.transactionId)
    }

    func testAlipayCardAndMissingSource() {
        XCTAssertEqual(BillParser.extractFundingSource("支付宝\n付款方式：招商银行储蓄卡(1234)"), "招商银行储蓄卡")
        XCTAssertEqual(BillParser.extractFundingSource("支付宝\n支付成功"), "")
    }

    func testAlipayCouponPaymentSelectsActualAmountNotOriginal() {
        let sample = QuickCaptureTestSample.samples[1] // 商品 ¥35 - 优惠 ¥7 = 实付 ¥28
        let result = BillParser.parse(
            document: OcrDocument(fullText: sample.ocrText),
            entrySource: .shortcutUrl
        )

        XCTAssertTrue(result.isBill)
        XCTAssertEqual(result.paymentPlatform, .alipay)
        XCTAssertEqual(result.transactions.count, 1)
        let draft = result.transactions[0]
        XCTAssertEqual(draft.amountCents, 2800)
        XCTAssertEqual(draft.originalAmountCents, 3500)
        XCTAssertEqual(draft.discountCents, 700)
        XCTAssertEqual(draft.merchant, "麦当劳餐厅")
        XCTAssertEqual(draft.paymentMethod, "支付宝")
        XCTAssertEqual(draft.fundingSource, "余额宝")
        XCTAssertFalse(draft.uncertainFields.contains("amount"))
    }

    func testRefundIsDistinguishedFromIncome() {
        let sample = QuickCaptureTestSample.samples[2] // 商家退款 ¥89.00
        let result = BillParser.parse(
            document: OcrDocument(fullText: sample.ocrText),
            entrySource: .shortcutUrl
        )

        XCTAssertTrue(result.isBill)
        XCTAssertEqual(result.transactions.count, 1)
        let draft = result.transactions[0]
        XCTAssertEqual(draft.type, .refund)
        XCTAssertEqual(draft.amountCents, 8900)
        XCTAssertEqual(draft.merchant, "京东自营")
    }

    func testIncomeTransferAndCreditRepaymentScenarios() {
        let incomeText = """
        微信支付
        收款成功
        二维码收款
        收款金额：¥120.00
        已存入零钱
        2026-12-18 11:00:00
        """
        let incomeRes = BillParser.parse(document: OcrDocument(fullText: incomeText), entrySource: .shortcutUrl)
        XCTAssertTrue(incomeRes.isBill)
        XCTAssertEqual(incomeRes.transactions.first?.type, .income)
        XCTAssertEqual(incomeRes.transactions.first?.amountCents, 12000)

        let transferText = QuickCaptureTestSample.samples[3].ocrText
        let transferRes = BillParser.parse(document: OcrDocument(fullText: transferText), entrySource: .shortcutUrl)
        XCTAssertTrue(transferRes.isBill)
        XCTAssertEqual(transferRes.transactions.first?.amountCents, 20000)
        XCTAssertTrue(transferRes.transactions.first?.uncertainFields.contains("type") == true)
        XCTAssertTrue(transferRes.transactions.first?.needsReview == true)

        let creditText = """
        支付宝
        信用卡还款
        招商银行信用卡
        还款金额：¥3200.00
        付款方式：储蓄卡
        2026-12-18 10:00:00
        """
        let creditRes = BillParser.parse(document: OcrDocument(fullText: creditText), entrySource: .shortcutUrl)
        XCTAssertTrue(creditRes.isBill)
        XCTAssertEqual(creditRes.transactions.first?.amountCents, 320000)
        XCTAssertTrue(creditRes.transactions.first?.uncertainFields.contains("type") == true)
        XCTAssertTrue(creditRes.transactions.first?.specialScenarioNotice?.contains("信用还款") == true)
    }

    func testPendingFailedAndNonBillPagesAreBlocked() {
        let failedRes = BillParser.parse(document: OcrDocument(fullText: QuickCaptureTestSample.samples[5].ocrText))
        XCTAssertFalse(failedRes.isBill)
        XCTAssertTrue(failedRes.paymentFailedDetected)
        XCTAssertEqual(failedRes.statusHint, .failedOrClosed)

        let pendingText = """
        支付宝
        等待买家付款
        收款方：示例商户
        应付金额：¥56.00
        请在 15 分钟内完成支付
        """
        let pendingRes = BillParser.parse(document: OcrDocument(fullText: pendingText))
        XCTAssertFalse(pendingRes.isBill)
        XCTAssertEqual(pendingRes.statusHint, .pendingPayment)
        XCTAssertTrue(pendingRes.transactions.isEmpty)

        let randomChat = """
        今天天气不错
        晚上一起去散步吧
        好的，七点半楼下见
        """
        let nonBillRes = BillParser.parse(document: OcrDocument(fullText: randomChat))
        XCTAssertFalse(nonBillRes.isBill)
        XCTAssertTrue(nonBillRes.transactions.isEmpty)
    }

    func testMultipleUnanchoredAmountsFlagUncertainInsteadOfBlindMax() throws {
        let sample = QuickCaptureTestSample.samples[4] // ¥68.00 与 ¥45.50 无实付锚点
        let result = BillParser.parse(document: OcrDocument(fullText: sample.ocrText), entrySource: .shortcutUrl)

        XCTAssertTrue(result.isBill)
        let draft = try XCTUnwrap(result.transactions.first)
        XCTAssertTrue(draft.uncertainFields.contains("amount"))
        XCTAssertTrue(draft.needsReview)
        XCTAssertTrue(draft.specialScenarioNotice?.contains("多个金额") == true)
    }

    // MARK: - 2. 四级智能分类优先级

    func testFourTierCategoryPriorityUserRuleBeatsHistoryAndKeyword() {
        let now = Date()
        // 历史账单中「瑞幸咖啡」曾被记为「购物」
        let historyTx = TransactionSnapshot(
            uid: "hist-1",
            type: .expense,
            cashFlowDirection: .out,
            amountCents: 1800,
            categoryId: "shopping",
            paymentMethod: "零钱",
            merchant: "瑞幸咖啡(南山店)",
            merchantNote: "",
            counterparty: "",
            loanUid: nil,
            parentTransactionUid: nil,
            timestamp: now,
            source: .manual,
            receiptLocalPath: nil,
            externalDedupKey: nil
        )

        // 无用户规则时：第 2 级历史账单优先于第 3 级本地关键词（默认会归为 food_takeout）
        let tier2 = MerchantCategoryMatcher.resolve(
            type: .expense,
            merchant: "瑞幸咖啡(科技园店)",
            contextText: "",
            userRules: [],
            existingTransactions: [historyTx],
            customCategories: []
        )
        XCTAssertEqual(tier2.categoryId, "shopping")
        XCTAssertEqual(tier2.source, .historyRecord)

        // 有第 1 级用户自定义商户规则时：用户规则优先级最高（改为 entertainment）
        let userRule = MerchantCategoryRule(
            normalizedMerchant: MerchantCategoryMatcher.normalizeMerchant("瑞幸咖啡"),
            displayMerchant: "瑞幸咖啡",
            transactionType: .expense,
            categoryId: "entertainment"
        )
        let tier1 = MerchantCategoryMatcher.resolve(
            type: .expense,
            merchant: "瑞幸咖啡(科技园店)",
            contextText: "",
            userRules: [userRule],
            existingTransactions: [historyTx],
            customCategories: []
        )
        XCTAssertEqual(tier1.categoryId, "entertainment")
        XCTAssertEqual(tier1.source, .userRule)
    }

    // MARK: - 3. 重复账单检测（同单号/同指纹确定重复；同金额不同商户绝不误报）

    func testSameAmountDifferentMerchantIsNotFlaggedAsDuplicate() {
        let now = Date()
        let existing = TransactionSnapshot(
            uid: "tx-starbucks",
            type: .expense,
            cashFlowDirection: .out,
            amountCents: 2800,
            categoryId: "food_takeout",
            paymentMethod: "零钱",
            merchant: "星巴克咖啡",
            merchantNote: "拿铁",
            counterparty: "",
            loanUid: nil,
            parentTransactionUid: nil,
            timestamp: now.addingTimeInterval(-300),
            source: .ocr,
            receiptLocalPath: nil,
            externalDedupKey: nil
        )
        let newDraft = RecognizedTransactionDraft(
            amountCents: 2800,
            type: .expense,
            merchant: "麦当劳餐厅",
            categoryId: "food_takeout",
            categoryName: "外购",
            paymentMethod: "零钱",
            transactionDate: now,
            paymentPlatform: .wechat
        )

        let matches = DuplicateBillDetector.detectDuplicates(
            draft: newDraft,
            imageHash: "",
            textFingerprint: "fp_mcdonalds",
            existingTransactions: [existing]
        )
        XCTAssertTrue(matches.isEmpty, "相同金额但不同商户的交易不得判定为重复")
    }

    func testSamePlatformTransactionIdHashAndTextFingerprintDetectConfirmedDuplicate() {
        let now = Date()
        let rawTxId = "42000024992026121800112233"
        let dedupKey = DuplicateBillDetector.buildDedupKey(
            textFingerprint: "fp_same_page",
            platform: .wechat,
            transactionId: rawTxId
        )
        // 验证落库去重键不包含明文完整交易单号
        XCTAssertNotNil(dedupKey)
        XCTAssertFalse(dedupKey?.contains(rawTxId) == true)

        let existing = TransactionSnapshot(
            uid: "tx-existing",
            type: .expense,
            cashFlowDirection: .out,
            amountCents: 1990,
            categoryId: "food_takeout",
            paymentMethod: "零钱",
            merchant: "瑞幸咖啡",
            merchantNote: "",
            counterparty: "",
            loanUid: nil,
            parentTransactionUid: nil,
            timestamp: now.addingTimeInterval(-60),
            source: .ocr,
            receiptLocalPath: nil,
            externalDedupKey: dedupKey
        )
        let retryDraft = RecognizedTransactionDraft(
            amountCents: 1990,
            type: .expense,
            merchant: "瑞幸咖啡",
            categoryId: "food_takeout",
            categoryName: "外购",
            paymentMethod: "零钱",
            transactionDate: now,
            transactionId: rawTxId,
            paymentPlatform: .wechat
        )

        let matches = DuplicateBillDetector.detectDuplicates(
            draft: retryDraft,
            imageHash: "",
            textFingerprint: "fp_same_page",
            existingTransactions: [existing]
        )
        XCTAssertEqual(matches.count, 1)
        XCTAssertTrue(matches[0].isHighConfidenceDuplicate)
    }

    // MARK: - 4. 深链接路由、编码、安全校验与 LiveContainer 协议构造

    @MainActor
    func testCaptureRouterSecurityEncodingAndDeduplication() throws {
        let router = CaptureRouter()

        // 1. 中文、换行、金额符号 URL 编码与解码
        let chineseText = "微信支付\n支付成功\n瑞幸咖啡\n¥19.90\n银行卡 6222021234567890123"
        let url = try XCTUnwrap(CaptureRouter.buildInternalCaptureURL(text: chineseText, source: "shortcut", platform: .wechat, requestId: "req-1"))
        let now = Date()
        let first = router.route(url: url, now: now)
        if case .capture(.text(let sanitized, let source, let platform, let reqId, let truncated)) = first {
            XCTAssertEqual(source, .shortcutUrl)
            XCTAssertEqual(platform, .wechat)
            XCTAssertEqual(reqId, "req-1")
            XCTAssertFalse(truncated)
            XCTAssertTrue(sanitized.contains("¥19.90"))
            XCTAssertFalse(sanitized.contains("6222021234567890123"), "银行卡号应在入口脱敏")
        } else {
            XCTFail("期望成功解析 capture URL")
        }

        // 2. 同一请求 8 秒内重复到达自动防重
        XCTAssertEqual(router.route(url: url, now: now.addingTimeInterval(2)), .duplicateIgnored)

        // 3. 禁止外部链接执行 save / delete 写操作
        let malicious = try XCTUnwrap(URL(string: "liteledger://capture?action=save&text=%C2%A510.00"))
        if case .rejected = CaptureRouter.parseCaptureURL(malicious) {
            // pass
        } else {
            XCTFail("必须拒绝外部写操作指令")
        }

        // 4. 禁止通过 URL 传递截图数据
        let imageDataUrl = try XCTUnwrap(CaptureRouter.buildInternalCaptureURL(text: "data:image/jpeg;base64,/9j/4AAQ"))
        if case .rejected = CaptureRouter.parseCaptureURL(imageDataUrl) {
            // pass
        } else {
            XCTFail("必须拒绝 URL 传递截图")
        }

        // 5. 超长文本截断保护（模拟外部快捷指令直接传入超长原始参数）
        let huge = String(repeating: "A", count: CaptureRouter.maxUrlTextLength + 500)
        var hugeComps = URLComponents()
        hugeComps.scheme = "liteledger"
        hugeComps.host = "capture"
        hugeComps.queryItems = [
            URLQueryItem(name: "source", value: "shortcut"),
            URLQueryItem(name: "text", value: huge)
        ]
        let hugeUrl = try XCTUnwrap(hugeComps.url)
        if case .capture(.text(let text, _, _, _, let wasTruncated)) = CaptureRouter.parseCaptureURL(hugeUrl) {
            XCTAssertTrue(wasTruncated)
            XCTAssertEqual(text.count, CaptureRouter.maxUrlTextLength)
        } else {
            XCTFail("超长文本应安全截断")
        }

        // 6. LiveContainer Launch URL 校验与无换行 Base64 构造
        let baseLC = "livecontainer://livecontainer-launch?bundle-name=com.liteledger.ios.app&container-folder-name=UUID-1234"
        let check = CaptureRouter.validateLiveContainerLaunchURL(baseLC)
        XCTAssertTrue(check.isValid)
        let forwarded = try XCTUnwrap(CaptureRouter.buildLiveContainerForwardURL(baseLaunchURL: baseLC, internalURL: url))
        let comps = try XCTUnwrap(URLComponents(url: forwarded, resolvingAgainstBaseURL: false))
        let openUrlParam = try XCTUnwrap(comps.queryItems?.first(where: { $0.name == "open-url" })?.value)
        XCTAssertFalse(openUrlParam.contains("\n"), "LiveContainer 要求 Base64 无换行")
        let decoded = try XCTUnwrap(Data(base64Encoded: openUrlParam).flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertEqual(decoded, url.absoluteString)
    }

    // MARK: - 5. 协调器端到端：未确认零写入、取消不入账、确认与撤销、并发保护

    @MainActor
    func testCoordinatorUnconfirmedZeroMutationCancelAndConfirmWithUndo() async throws {
        try await withEnvironment { store, preferences, aiConfig, coordinator in
            let now = Date()
            let cal = Calendar.current
            let year = cal.component(.year, from: now)
            let month = cal.component(.month, from: now)
            store.upsertBudget(monthKey: Formatters.formatMonthKey(year: year, month: month), categoryId: nil, monthlyLimitCents: 100_000)

            let beforeSummary = LedgerCalculator.computeMonthSummary(
                transactions: store.transactions,
                budgets: store.budgets,
                year: year,
                month: month,
                now: now
            )

            // 投递快捷记账（仅解析进入确认态，不得修改账本）
            let sample = QuickCaptureTestSample.samples[1] // ¥28.00 麦当劳
            let url = try XCTUnwrap(CaptureRouter.buildInternalCaptureURL(text: sample.ocrText, requestId: "req-e2e-1"))
            XCTAssertTrue(coordinator.handleIncomingURL(
                url,
                isAnotherSheetPresented: false,
                ledgerStore: store,
                preferences: preferences,
                aiConfigStore: aiConfig
            ))

            // 等待本地解析任务完成
            for _ in 0..<20 where coordinator.activeSession?.isProcessing == true {
                try await Task.sleep(for: .milliseconds(25))
            }

            // 确认前：流水、预算、统计必须完全不变
            XCTAssertTrue(store.transactions.isEmpty)
            let duringSummary = LedgerCalculator.computeMonthSummary(
                transactions: store.transactions,
                budgets: store.budgets,
                year: year,
                month: month,
                now: now
            )
            XCTAssertEqual(duringSummary.netExpenseCents, beforeSummary.netExpenseCents)
            XCTAssertEqual(duringSummary.budgetRemainingCents, beforeSummary.budgetRemainingCents)

            // 场景 A：取消确认 → 数据库零新增、无商户规则、会话已清理
            coordinator.cancelAndCleanup()
            XCTAssertNil(coordinator.activeSession)
            XCTAssertTrue(store.transactions.isEmpty)
            XCTAssertTrue(preferences.merchantCategoryRules.isEmpty)

            // 场景 B：重新投递，修改金额与分类并勾选记住规则后确认入账
            coordinator.submit(
                input: .text(rawText: sample.ocrText, source: .shortcutUrl, platformHint: .alipay, requestId: "req-e2e-2"),
                isAnotherSheetPresented: false,
                ledgerStore: store,
                preferences: preferences,
                aiConfigStore: aiConfig
            )
            for _ in 0..<20 where coordinator.activeSession?.isProcessing == true {
                try await Task.sleep(for: .milliseconds(25))
            }
            var draft = try XCTUnwrap(coordinator.activeSession?.primaryDraft)
            draft.amountCents = 2950
            draft.tags = ["下午茶", "非刚需"]
            draft.transactionContent = "生椰拿铁"
            draft.fundingSource = "招商银行储蓄卡"
            draft.remark = "使用了优惠券"
            draft.categoryId = "entertainment"
            draft.categoryName = "娱乐"

            let outcome = coordinator.confirmAndSave(
                draft: draft,
                rememberMerchantCategory: true,
                allowDuplicateOverride: false,
                ledgerStore: store,
                preferences: preferences
            )
            if case .saved(let uid, let toast) = outcome {
                XCTAssertFalse(uid.isEmpty)
                XCTAssertTrue(toast.contains("已记录"))
                XCTAssertTrue(toast.contains("娱乐"))
            } else {
                XCTFail("期望保存成功，实际结果：\(outcome)")
            }

            XCTAssertEqual(store.transactions.count, 1)
            XCTAssertEqual(store.transactions[0].amountCents, 2950)
            XCTAssertEqual(store.transactions[0].tags, draft.tags)
            XCTAssertEqual(store.transactions[0].fundingSource, draft.fundingSource)
            XCTAssertEqual(store.transactions[0].transactionContent, draft.transactionContent)
            XCTAssertEqual(store.transactions[0].merchantNote, draft.remark)
            XCTAssertEqual(store.transactions[0].categoryId, "entertainment")
            XCTAssertEqual(preferences.merchantCategoryRules.count, 1)
            XCTAssertEqual(preferences.merchantCategoryRules[0].categoryId, "entertainment")

            // 再次提交完全相同的草稿应被确定重复拦截（防止重复落库）
            let secondOutcome = coordinator.confirmAndSave(
                draft: draft,
                rememberMerchantCategory: false,
                allowDuplicateOverride: false,
                ledgerStore: store,
                preferences: preferences
            )
            if case .duplicateBlocked = secondOutcome {
                XCTAssertEqual(store.transactions.count, 1)
            } else {
                XCTFail("重复确认应被确定重复机制拦截")
            }

            // 撤销 Toast 应完整回滚该笔流水
            let toastId = try XCTUnwrap(store.toastMessage?.id)
            store.undoToast(id: toastId)
            XCTAssertTrue(store.transactions.isEmpty)
        }
    }

    @MainActor
    func testConcurrentCaptureQueuesWithoutOverwritingActiveForm() async throws {
        try await withEnvironment { store, preferences, aiConfig, coordinator in
            let sample = QuickCaptureTestSample.samples[0]
            let input = CaptureInput.text(rawText: sample.ocrText, source: .shortcutUrl, requestId: "req-busy-1")

            // 模拟用户正在手动记账（isAnotherSheetPresented = true）
            coordinator.submit(
                input: input,
                isAnotherSheetPresented: true,
                ledgerStore: store,
                preferences: preferences,
                aiConfigStore: aiConfig
            )

            XCTAssertNil(coordinator.activeSession, "正在编辑其他表单时不得强行启动覆盖")
            XCTAssertEqual(coordinator.queuedInput, input)

            // 用户关闭手动表单后承接排队任务
            coordinator.acceptQueuedInput(ledgerStore: store, preferences: preferences, aiConfigStore: aiConfig)
            XCTAssertNil(coordinator.queuedInput)
            XCTAssertNotNil(coordinator.activeSession)
        }
    }
}
