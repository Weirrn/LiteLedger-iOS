import Foundation
import Observation

/// 快捷记账会话状态（所有草稿严格隔离于内存，确认前绝不写入 SwiftData）
struct CaptureSession: Identifiable, Sendable {
    let id: UUID
    let input: CaptureInput
    var isProcessing: Bool
    var stage: RecognitionStage
    var result: BillRecognitionResult?
    var primaryDraft: RecognizedTransactionDraft?
    var errorMessage: String?
    var keyRequiredNotice: String?

    init(
        id: UUID = UUID(),
        input: CaptureInput,
        isProcessing: Bool = true,
        stage: RecognitionStage = .localParsing,
        result: BillRecognitionResult? = nil,
        primaryDraft: RecognizedTransactionDraft? = nil,
        errorMessage: String? = nil,
        keyRequiredNotice: String? = nil
    ) {
        self.id = id
        self.input = input
        self.isProcessing = isProcessing
        self.stage = stage
        self.result = result
        self.primaryDraft = primaryDraft
        self.errorMessage = errorMessage
        self.keyRequiredNotice = keyRequiredNotice
    }
}

enum CaptureCommitOutcome: Equatable, Sendable {
    case saved(transactionUid: String, toastMessage: String)
    case ignoredBecauseAlreadySaving
    case validationFailed(String)
    case duplicateBlocked(DuplicateMatchInfo)
    case storageFailed(String)
}

/// 快捷记账全流程协调器（处理冷/热启动入口、并发表单保护、幂等保存锁与临时数据清理）
@MainActor
@Observable
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    let router = CaptureRouter()

    /// 当前正在识别或待确认的会话
    var activeSession: CaptureSession?

    /// 并发保护队列：当用户正在手动记账或已有未确认会话时，新请求暂存于此，绝不覆盖当前表单
    var queuedInput: CaptureInput?

    /// 路由拒绝或轻量错误提示
    var routeBannerMessage: String?

    /// 幂等保存锁：防止连续快速点击「确认记账」生成重复账单
    private(set) var isSaving: Bool = false

    private var activeTask: Task<Void, Never>?
    private var orchestrator: RecognitionOrchestrator?

    init() {}

    /// 入口 1：接收外部 URL（`liteledger://capture?...`）
    @discardableResult
    func handleIncomingURL(
        _ url: URL,
        isAnotherSheetPresented: Bool,
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        aiConfigStore: AiConfigStore,
        now: Date = Date()
    ) -> Bool {
        let outcome = router.route(url: url, now: now)
        switch outcome {
        case .notCaptureRoute:
            return false
        case .duplicateIgnored:
            return true
        case .rejected(let reason):
            routeBannerMessage = reason
            ledgerStore.showToast(reason)
            return true
        case .capture(let input):
            submit(
                input: input,
                isAnotherSheetPresented: isAnotherSheetPresented,
                ledgerStore: ledgerStore,
                preferences: preferences,
                aiConfigStore: aiConfigStore
            )
            return true
        }
    }

    /// 入口 2：直接投递结构化输入（App Intent / 剪贴板导入 / 设置页测试样本）
    func submit(
        input: CaptureInput,
        isAnotherSheetPresented: Bool,
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        aiConfigStore: AiConfigStore
    ) {
        routeBannerMessage = nil

        // 并发冲突保护：正在编辑其他表单或已有未确认的快捷记账会话时，严禁静默覆盖
        let hasBusySession = activeSession != nil && !isAwaitingClipboardOnly
        if isAnotherSheetPresented || hasBusySession {
            if isSamePendingContent(input) {
                return
            }
            queuedInput = input
            return
        }

        startSession(
            for: input,
            ledgerStore: ledgerStore,
            preferences: preferences,
            aiConfigStore: aiConfigStore
        )
    }

    /// 当用户主动选择处理排队中的新快捷记账时调用
    func acceptQueuedInput(
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        aiConfigStore: AiConfigStore
    ) {
        guard let next = queuedInput else { return }
        queuedInput = nil
        startSession(
            for: next,
            ledgerStore: ledgerStore,
            preferences: preferences,
            aiConfigStore: aiConfigStore
        )
    }

    func dismissQueuedInput() {
        queuedInput = nil
    }

    /// 在剪贴板导入态下，由用户显式点击原生 PasteButton 后触发解析
    func submitPastedText(
        _ text: String,
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        aiConfigStore: AiConfigStore
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activeSession?.errorMessage = "剪贴板内容为空，请先运行快捷指令或复制支付页面文字。"
            return
        }
        let input = CaptureInput.text(
            rawText: String(trimmed.prefix(CaptureRouter.maxUrlTextLength)),
            source: .clipboard,
            platformHint: nil,
            requestId: activeSession?.input.requestId,
            wasTruncated: trimmed.count > CaptureRouter.maxUrlTextLength
        )
        startSession(
            for: input,
            ledgerStore: ledgerStore,
            preferences: preferences,
            aiConfigStore: aiConfigStore
        )
    }

    /// 正式确认记账（全流程唯一允许落库的出口，受幂等锁与二次实时去重保护）
    func confirmAndSave(
        draft: RecognizedTransactionDraft,
        rememberMerchantCategory: Bool,
        allowDuplicateOverride: Bool,
        ledgerStore: LedgerStore,
        preferences: PreferencesStore
    ) -> CaptureCommitOutcome {
        guard !isSaving else {
            return .ignoredBecauseAlreadySaving
        }
        guard draft.amountCents > 0 else {
            return .validationFailed("请输入大于 0 的有效金额")
        }

        let currentSession = activeSession
        let imageHash = currentSession?.result?.imageHash ?? ""
        let textFingerprint = currentSession?.result?.textFingerprint ?? ""
        let requestId = currentSession?.input.requestId

        // 写入前再次执行实时去重检查
        if !allowDuplicateOverride {
            let liveDupes = DuplicateBillDetector.detectDuplicates(
                draft: draft,
                imageHash: imageHash,
                textFingerprint: textFingerprint,
                requestId: requestId,
                existingTransactions: ledgerStore.transactions
            )
            if let confirmedDup = liveDupes.first(where: { $0.isHighConfidenceDuplicate }) {
                if var session = activeSession {
                    var updatedDraft = draft
                    updatedDraft.duplicateMatches = liveDupes
                    session.primaryDraft = updatedDraft
                    activeSession = session
                }
                return .duplicateBlocked(confirmedDup)
            }
        }

        isSaving = true
        defer { isSaving = false }

        let dedupKey = DuplicateBillDetector.buildDedupKey(
            imageHash: imageHash,
            textFingerprint: textFingerprint,
            platform: draft.paymentPlatform,
            transactionId: draft.transactionId,
            requestId: requestId
        )

        let cleanMerchant = draft.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRemark = draft.remark.trimmingCharacters(in: .whitespacesAndNewlines)
        let txDate = draft.transactionDate ?? Date()

        do {
            let savedUid: String
            let toastText: String

            if draft.type == .lend || draft.type == .borrow {
                let direction: LoanDirection = draft.type == .lend ? .lend : .borrow
                let counterparty = !draft.counterparty.isEmpty ? draft.counterparty : (!cleanMerchant.isEmpty ? cleanMerchant : "对方")
                savedUid = try ledgerStore.createLoan(
                    direction: direction,
                    counterparty: counterparty,
                    amountCents: draft.amountCents,
                    createdAt: txDate,
                    dueAt: nil,
                    note: cleanRemark.isEmpty ? cleanMerchant : cleanRemark,
                    paymentMethod: draft.paymentMethod,
                    fundingSource: draft.fundingSource,
                    transactionContent: draft.transactionContent
                )
                let amountLabel = Formatters.formatYuan(cents: draft.amountCents, privacyBlur: preferences.privacyBlurEnabled)
                toastText = "已记录 \(amountLabel) · \(direction.displayLabel)"
                ledgerStore.showToast(toastText)
            } else {
                let cat = CategoryCatalog.byId(draft.categoryId, custom: preferences.customCategories)
                savedUid = try ledgerStore.saveManualTransaction(
                    type: draft.type,
                    amountCents: draft.amountCents,
                    categoryId: cat.id,
                    paymentMethod: draft.paymentMethod,
                    fundingSource: draft.fundingSource,
                    transactionContent: draft.transactionContent,
                    merchant: cleanMerchant,
                    merchantNote: cleanRemark,
                    timestamp: txDate,
                    source: .ocr,
                    externalDedupKey: dedupKey,
                    tags: draft.tags
                )

                // 仅在用户确认入账后才保存「记住该商户的分类」规则
                if rememberMerchantCategory,
                   !cleanMerchant.isEmpty,
                   (draft.type == .expense || draft.type == .income) {
                    preferences.upsertMerchantCategoryRule(
                        merchant: cleanMerchant,
                        type: draft.type,
                        categoryId: cat.id
                    )
                }

                let amountLabel = Formatters.formatYuan(cents: draft.amountCents, privacyBlur: preferences.privacyBlurEnabled)
                toastText = "已记录 \(amountLabel) · \(cat.name)"
                if let savedSnapshot = ledgerStore.transactions.first(where: { $0.uid == savedUid }) {
                    ledgerStore.showToast(toastText, undo: .remove(savedSnapshot))
                } else {
                    ledgerStore.showToast(toastText)
                }
            }

            clearActiveSession()
            return .saved(transactionUid: savedUid, toastMessage: toastText)
        } catch {
            return .storageFailed("保存账单失败：\(error.localizedDescription)")
        }
    }

    /// 取消或关闭确认面板：不写入数据库、不保存规则、清理临时识别数据
    func cancelAndCleanup() {
        clearActiveSession()
    }

    /// 构建当前会话对应的去重键（供「编辑更多信息」跳转至 RecordEntrySheet 时延续防重）
    func currentSessionDedupKey(for draft: RecognizedTransactionDraft) -> String? {
        DuplicateBillDetector.buildDedupKey(
            imageHash: activeSession?.result?.imageHash ?? "",
            textFingerprint: activeSession?.result?.textFingerprint ?? "",
            platform: draft.paymentPlatform,
            transactionId: draft.transactionId,
            requestId: activeSession?.input.requestId
        )
    }

    func clearActiveSession() {
        activeTask?.cancel()
        activeTask = nil
        activeSession = nil
    }

    private var isAwaitingClipboardOnly: Bool {
        if case .clipboardPrompt = activeSession?.input {
            return activeSession?.primaryDraft == nil && activeSession?.isProcessing == false
        }
        return false
    }

    private func isSamePendingContent(_ incoming: CaptureInput) -> Bool {
        guard let current = activeSession?.input else { return false }
        if let reqA = current.requestId, let reqB = incoming.requestId, !reqA.isEmpty, reqA == reqB {
            return true
        }
        switch (current, incoming) {
        case (.text(let a, _, _, _, _), .text(let b, _, _, _, _)):
            return TextNormalizer.computeTextFingerprint(a) == TextNormalizer.computeTextFingerprint(b)
        default:
            return false
        }
    }

    private func startSession(
        for input: CaptureInput,
        ledgerStore: LedgerStore,
        preferences: PreferencesStore,
        aiConfigStore: AiConfigStore
    ) {
        activeTask?.cancel()

        if case .clipboardPrompt = input {
            activeSession = CaptureSession(
                input: input,
                isProcessing: false,
                stage: .localParsing
            )
            return
        }

        let sessionId = UUID()
        let initialStage: RecognitionStage = {
            if case .image = input { return .localOcr }
            return .localParsing
        }()
        activeSession = CaptureSession(
            id: sessionId,
            input: input,
            isProcessing: true,
            stage: initialStage
        )

        let engine = orchestrator ?? RecognitionOrchestrator(aiConfigStore: aiConfigStore)
        orchestrator = engine

        let existingTransactions = ledgerStore.transactions
        let customCategories = preferences.customCategories
        let paymentMethods = preferences.paymentMethods
        let merchantRules = preferences.merchantCategoryRules

        activeTask = Task { [weak self] in
            do {
                let outcome = try await engine.recognize(
                    input: input,
                    existingTransactions: existingTransactions,
                    customCategories: customCategories,
                    paymentMethods: paymentMethods,
                    merchantRules: merchantRules,
                    forceCloudAi: false,
                    onStageChanged: { stage in
                        guard let self, self.activeSession?.id == sessionId else { return }
                        self.activeSession?.stage = stage
                    }
                )
                guard let self, !Task.isCancelled, self.activeSession?.id == sessionId else { return }
                switch outcome {
                case .completed(let result):
                    self.activeSession?.result = result
                    self.activeSession?.primaryDraft = result.transactions.first
                    self.activeSession?.keyRequiredNotice = nil
                    self.activeSession?.errorMessage = nil
                case .cloudKeyRequired(let localResult, _, let reason):
                    self.activeSession?.result = localResult
                    self.activeSession?.primaryDraft = localResult.transactions.first
                    self.activeSession?.keyRequiredNotice = reason
                    self.activeSession?.errorMessage = nil
                }
                self.activeSession?.isProcessing = false
            } catch {
                guard let self, !Task.isCancelled, self.activeSession?.id == sessionId else { return }
                self.activeSession?.errorMessage = error.localizedDescription
                self.activeSession?.isProcessing = false
            }
        }
    }
}
