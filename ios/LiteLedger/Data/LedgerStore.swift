import Foundation
import Observation
import SwiftData
import WidgetKit

enum LedgerStoreError: LocalizedError {
    case invalidAmount
    case recordNotFound(String)
    case refundNotAllowed
    case refundExceedsLimit(remainingCents: Int64)
    case repaymentExceedsLimit(direction: LoanDirection, remainingCents: Int64)
    case cannotDeleteExpenseWithRefunds(count: Int)
    case cannotDeleteLoanWithRepayments
    case recurringAlreadyPosted(title: String, monthKey: String)
    case cannotRestoreRepaymentWithoutLoan

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            return "金额必须大于 0"
        case .recordNotFound(let name):
            return "未找到\(name)"
        case .refundNotAllowed:
            return "仅消费账单支持添加退款"
        case .refundExceedsLimit(let remaining):
            return "累计退款不能超过原消费金额（当前最多可退 \(Formatters.formatYuan(cents: remaining))）"
        case .repaymentExceedsLimit(let dir, let remaining):
            let verb = dir == .lend ? "收回" : "归还"
            return "超出当前未结金额，最多可\(verb) \(Formatters.formatYuan(cents: remaining))"
        case .cannotDeleteExpenseWithRefunds(let count):
            return "该消费存在 \(count) 笔关联退款，请先删除对应退款记录。"
        case .cannotDeleteLoanWithRepayments:
            return "该借款已有归还记录，不能直接删除。请先撤销对应的归还流水。"
        case .recurringAlreadyPosted(let title, let monthKey):
            return "「\(title)」本期（\(monthKey)）已入账，无需重复记录"
        case .cannotRestoreRepaymentWithoutLoan:
            return "原借还记录已不存在或未恢复，无法恢复该归还流水"
        }
    }
}

struct TrashRestoreReport: Equatable, Sendable {
    let restoredCount: Int
    let alsoRestoredParentsCount: Int
    let detachedOrphanRefundsCount: Int
    let skippedCount: Int
}

struct ToastUndoMessage: Identifiable, Equatable {
    let id = UUID()
    let message: String
    enum Undo: Equatable {
        case restore(TransactionSnapshot)
        case remove(TransactionSnapshot)
        case removeBatch([TransactionSnapshot])
    }

    let undo: Undo?
}

/// 主业务数据仓储（@MainActor + SwiftData + 软删除 + 原子同步 Outbox + 实时同步 Widget 快照）
@MainActor
@Observable
final class LedgerStore {
    let modelContext: ModelContext
    let preferences: PreferencesStore

    static let trashRetentionDays: Int = 30

    var transactions: [TransactionSnapshot] = []
    var trashedTransactions: [TrashedTransactionItem] = []
    var budgets: [BudgetSnapshot] = []
    var loans: [LoanSnapshot] = []
    var recurringRules: [RecurringRuleSnapshot] = []
    var pendingRecurringItems: [PendingRecurringSnapshot] = []

    var toastMessage: ToastUndoMessage?

    /// 远端同步写入保护标志（为 true 时禁止产生 Outbox 与触发本地变更回调，杜绝循环同步）
    private(set) var isApplyingRemoteSync: Bool = false
    /// 本地业务数据提交成功后的调度通知钩子（供 SyncScheduler 订阅）
    var onLocalDataMutated: (() -> Void)?
    /// 当用户通过 Toast 撤销刚入账的账单时的回调（用于自动记账任务恢复待确认态）
    var onUndoRemovedTransactions: (([String]) -> Void)?

    /// 检测当前容器是否注册了云同步元表（兼容仅注册 4 张业务表的历史内存单测）
    var supportsSyncMetadata: Bool {
        modelContext.container.schema.entities.contains { $0.name == "SyncPendingChangeRecord" }
    }

    /// 检测当前容器是否注册了待确认周期账单表（兼容仅注册 4 张业务表的历史内存单测）
    var supportsPendingRecurringTable: Bool {
        modelContext.container.schema.entities.contains { $0.name == "PendingRecurringRecord" }
    }

    init(modelContext: ModelContext, preferences: PreferencesStore) {
        self.modelContext = modelContext
        self.preferences = preferences
        refreshAll()
    }

    func refreshAll() {
        do {
            let txDesc = FetchDescriptor<TransactionRecord>(
                predicate: #Predicate<TransactionRecord> { !$0.isSoftDeleted },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
            )
            let trashedDesc = FetchDescriptor<TransactionRecord>(
                predicate: #Predicate<TransactionRecord> { $0.isSoftDeleted && !$0.isPurgedFromTrash }
            )
            let budgetDesc = FetchDescriptor<BudgetRecord>(
                predicate: #Predicate<BudgetRecord> { !$0.isSoftDeleted }
            )
            let loanDesc = FetchDescriptor<LoanRecord>(
                predicate: #Predicate<LoanRecord> { !$0.isSoftDeleted },
                sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
            )
            let recDesc = FetchDescriptor<RecurringRuleRecord>(
                predicate: #Predicate<RecurringRuleRecord> { !$0.isSoftDeleted },
                sortBy: [SortDescriptor(\.dayOfMonth, order: .forward)]
            )

            transactions = try modelContext.fetch(txDesc).map { record in
                var snapshot = record.toSnapshot()
                snapshot.merchantName = preferences.merchantName(for: snapshot.merchantName)
                return snapshot
            }

            let now = Date()
            let nowMs = SyncFileNaming.currentUtcMillis(now)
            let retentionMs = Int64(Self.trashRetentionDays) * 86_400_000
            trashedTransactions = try modelContext.fetch(trashedDesc).compactMap { record in
                let deletedMs = record.deletedAtMs ?? (record.syncUpdatedAtMs > 0 ? record.syncUpdatedAtMs : nowMs)
                let elapsedMs = max(0, nowMs - deletedMs)
                guard elapsedMs < retentionMs else { return nil }
                let remainingMs = retentionMs - elapsedMs
                let daysRemaining = max(1, Int(ceil(Double(remainingMs) / 86_400_000.0)))
                var snapshot = record.toSnapshot()
                snapshot.merchantName = preferences.merchantName(for: snapshot.merchantName)
                return TrashedTransactionItem(
                    transaction: snapshot,
                    deletedAt: Date(timeIntervalSince1970: Double(deletedMs) / 1000.0),
                    daysRemaining: daysRemaining
                )
            }
            .sorted { $0.deletedAt > $1.deletedAt }

            budgets = try modelContext.fetch(budgetDesc).map { $0.toSnapshot() }
            loans = try modelContext.fetch(loanDesc)
                .map { $0.toSnapshot() }
                .sorted { lhs, rhs in
                    if lhs.status != rhs.status { return lhs.status == .open }
                    return lhs.createdAt > rhs.createdAt
                }
            recurringRules = try modelContext.fetch(recDesc).map { $0.toSnapshot() }

            if supportsPendingRecurringTable {
                let pendingRaw = PendingRecurringStatus.pending.rawValue
                let pendingDesc = FetchDescriptor<PendingRecurringRecord>(
                    predicate: #Predicate<PendingRecurringRecord> { $0.statusRaw == pendingRaw },
                    sortBy: [SortDescriptor(\.scheduledDate, order: .forward)]
                )
                pendingRecurringItems = try modelContext.fetch(pendingDesc).map { $0.toSnapshot() }
            } else {
                pendingRecurringItems = []
            }
            syncWidgetSnapshot()
        } catch {
            showToast("数据读取失败：\(error.localizedDescription)")
        }
    }

    func showToast(_ message: String, undo: ToastUndoMessage.Undo? = nil) {
        toastMessage = ToastUndoMessage(message: message, undo: undo)
    }

    /// 远端同步受控写入通道：屏蔽本地 Outbox 记录与变更通知，防循环同步
    func performRemoteSyncMutation(_ work: () throws -> Void) throws {
        let previous = isApplyingRemoteSync
        isApplyingRemoteSync = true
        defer { isApplyingRemoteSync = previous }
        var thrownError: Error?
        preferences.performWithoutSyncNotification {
            do {
                try work()
            } catch {
                thrownError = error
            }
        }
        if let thrownError {
            modelContext.rollback()
            throw thrownError
        }
        try commitChanges(notifyLocalMutation: false)
    }

    // MARK: - 记账与编辑

    @discardableResult
    func saveManualTransaction(
        type: TransactionType,
        amountCents: Int64,
        advanceCents: Int64 = 0,
        advanceCounterparty: String = "",
        categoryId: String,
        paymentMethod: String,
        fundingSource: String? = nil,
        transactionContent: String = "",
        merchant: String = "",
        merchantNote: String,
        timestamp: Date,
        source: TransactionSource = .manual,
        receiptLocalPath: String? = nil,
        externalDedupKey: String? = nil,
        tags: [String] = []
    ) throws -> String {
        guard amountCents > 0 else { throw LedgerStoreError.invalidAmount }
        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = merchantNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let sha256 = ReceiptPhotoStore.isAutoAccountingVoucher(receiptLocalPath)
            ? nil
            : ReceiptPhotoStore.sha256Hex(for: receiptLocalPath)

        if type == .expense && advanceCents > 0 && advanceCents <= amountCents {
            let personalCents = amountCents - advanceCents
            var expenseUid: String?
            if personalCents > 0 {
                let expense = TransactionRecord(
                    type: .expense,
                    amountCents: personalCents,
                    categoryId: categoryId,
                    paymentMethod: paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines),
                    fundingSource: fundingSource?.trimmingCharacters(in: .whitespacesAndNewlines),
                    transactionContent: transactionContent.trimmingCharacters(in: .whitespacesAndNewlines),
                    merchant: cleanMerchant,
                    merchantNote: cleanNote,
                    counterparty: advanceCounterparty.trimmingCharacters(in: .whitespacesAndNewlines),
                    timestamp: timestamp,
                    source: source,
                    receiptLocalPath: receiptLocalPath,
                    receiptSha256: sha256,
                    externalDedupKey: externalDedupKey,
                    tags: tags
                )
                modelContext.insert(expense)
                trackLocalChange(for: expense, isDeleted: false)
                expenseUid = expense.uid
            }
            let baseDesc = !cleanMerchant.isEmpty ? cleanMerchant : cleanNote
            let advNote = baseDesc.isEmpty
                ? "替\(advanceCounterparty.trimmingCharacters(in: .whitespacesAndNewlines))垫付"
                : "\(baseDesc)（垫付）"
            preferences.lastExpenseCategoryId = categoryId
            _ = try createLoan(
                direction: .lend,
                counterparty: advanceCounterparty.isEmpty ? "他人" : advanceCounterparty,
                amountCents: advanceCents,
                createdAt: timestamp,
                dueAt: nil,
                note: advNote,
                paymentMethod: paymentMethod,
                fundingSource: fundingSource,
                transactionContent: transactionContent,
                linkedExpenseUid: expenseUid
            )
            return expenseUid ?? ""
        }

        let record = TransactionRecord(
            type: type,
            amountCents: amountCents,
            categoryId: categoryId,
            paymentMethod: paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines),
            fundingSource: fundingSource?.trimmingCharacters(in: .whitespacesAndNewlines),
            transactionContent: transactionContent.trimmingCharacters(in: .whitespacesAndNewlines),
            merchant: cleanMerchant,
            merchantNote: cleanNote,
            counterparty: advanceCounterparty.trimmingCharacters(in: .whitespacesAndNewlines),
            timestamp: timestamp,
            source: source,
            receiptLocalPath: receiptLocalPath,
            receiptSha256: sha256,
            externalDedupKey: externalDedupKey,
            tags: tags
        )
        modelContext.insert(record)
        trackLocalChange(for: record, isDeleted: false)
        if type == .income {
            preferences.lastIncomeCategoryId = categoryId
        } else if type == .expense {
            preferences.lastExpenseCategoryId = categoryId
        }
        try commitChanges(notifyLocalMutation: true)
        return record.uid
    }

    @discardableResult
    func importBillDrafts(_ drafts: [ImportedBillDraft]) -> [String] {
        var insertedUids: [String] = []
        for draft in drafts where draft.amountCents > 0 {
            let record = TransactionRecord(
                type: draft.type,
                amountCents: draft.amountCents,
                categoryId: draft.categoryId,
                paymentMethod: draft.paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines),
                fundingSource: draft.fundingSource.trimmingCharacters(in: .whitespacesAndNewlines),
                transactionContent: draft.transactionContent.trimmingCharacters(in: .whitespacesAndNewlines),
                merchant: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
                merchantNote: draft.note.trimmingCharacters(in: .whitespacesAndNewlines),
                timestamp: draft.timestamp,
                source: .import,
                externalDedupKey: draft.externalDedupKey,
                tags: draft.tags
            )
            modelContext.insert(record)
            trackLocalChange(for: record, isDeleted: false)
            insertedUids.append(record.uid)
        }
        if !insertedUids.isEmpty {
            saveAndRefresh()
        }
        return insertedUids
    }

    func deleteTransactions(uids: [String]) {
        guard !uids.isEmpty else { return }
        var deletedCount = 0
        for uid in uids {
            if let existing = fetchTransaction(uid: uid) {
                trackLocalChange(for: existing, isDeleted: true)
                deletedCount += 1
            }
        }
        if deletedCount > 0 {
            saveAndRefresh()
        }
    }

    func updateTransaction(
        uid: String,
        amountCents: Int64,
        categoryId: String,
        timestamp: Date,
        paymentMethod: String,
        fundingSource: String? = nil,
        transactionContent: String = "",
        merchant: String = "",
        merchantNote: String,
        counterparty: String? = nil,
        tags: [String] = [],
        receiptLocalPath: String? = nil
    ) throws {
        guard amountCents > 0 else { throw LedgerStoreError.invalidAmount }
        guard let target = fetchTransaction(uid: uid) else {
            throw LedgerStoreError.recordNotFound("账单")
        }
        target.amountCents = amountCents
        target.categoryId = categoryId
        target.timestamp = timestamp
        target.paymentMethod = paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        target.fundingSource = fundingSource?.trimmingCharacters(in: .whitespacesAndNewlines)
        target.transactionContent = transactionContent.trimmingCharacters(in: .whitespacesAndNewlines)
        target.merchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        target.merchantNote = merchantNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if let counterparty {
            target.counterparty = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        target.tags = tags
        target.receiptLocalPath = receiptLocalPath
        target.receiptSha256 = ReceiptPhotoStore.isAutoAccountingVoucher(receiptLocalPath)
            ? nil
            : ReceiptPhotoStore.sha256Hex(for: receiptLocalPath)
        trackLocalChange(for: target, isDeleted: false)
        try commitChanges(notifyLocalMutation: true)
    }

    // MARK: - 退款

    func refunds(for parentUid: String) -> [TransactionSnapshot] {
        transactions.filter { $0.parentTransactionUid == parentUid && $0.type == .refund }
    }

    @discardableResult
    func recordRefund(
        parentExpenseUid: String,
        refundCents: Int64,
        timestamp: Date = Date(),
        note: String = ""
    ) throws -> String {
        guard refundCents > 0 else { throw LedgerStoreError.invalidAmount }
        guard let parent = fetchTransaction(uid: parentExpenseUid) else {
            throw LedgerStoreError.recordNotFound("原消费账单")
        }
        guard parent.type == .expense else { throw LedgerStoreError.refundNotAllowed }

        let refunded = refunds(for: parentExpenseUid).reduce(Int64(0)) { $0 + $1.amountCents }
        let remaining = parent.amountCents - refunded
        guard refundCents <= remaining else {
            throw LedgerStoreError.refundExceedsLimit(remainingCents: remaining)
        }

        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultNote = parent.merchantNote.isEmpty ? "商家退款" : "\(parent.merchantNote) · 退款"
        let refundRecord = TransactionRecord(
            type: .refund,
            amountCents: refundCents,
            categoryId: parent.categoryId,
            paymentMethod: parent.paymentMethod,
            fundingSource: parent.fundingSource,
            transactionContent: parent.transactionContent,
            merchant: parent.merchant,
            merchantNote: trimmedNote.isEmpty ? defaultNote : trimmedNote,
            counterparty: parent.counterparty,
            parentTransactionUid: parent.uid,
            timestamp: timestamp,
            source: .manual
        )
        modelContext.insert(refundRecord)
        trackLocalChange(for: refundRecord, isDeleted: false)
        try commitChanges(notifyLocalMutation: true)
        return refundRecord.uid
    }

    // MARK: - 借还台账与分笔核销

    @discardableResult
    func createLoan(
        direction: LoanDirection,
        counterparty: String,
        amountCents: Int64,
        createdAt: Date = Date(),
        dueAt: Date? = nil,
        note: String = "",
        paymentMethod: String = "",
        fundingSource: String? = nil,
        transactionContent: String = "",
        linkedExpenseUid: String? = nil
    ) throws -> String {
        guard amountCents > 0 else { throw LedgerStoreError.invalidAmount }
        let cleanPerson = counterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名对象" : counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPay = paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)

        let loan = LoanRecord(
            direction: direction,
            counterparty: cleanPerson,
            principalCents: amountCents,
            remainingCents: amountCents,
            createdAt: createdAt,
            dueAt: dueAt,
            note: cleanNote,
            paymentMethod: cleanPay,
            linkedExpenseUid: linkedExpenseUid,
            status: .open
        )
        modelContext.insert(loan)
        trackLocalChange(for: loan, isDeleted: false)

        let txType: TransactionType = direction == .lend ? .lend : .borrow
        let defaultNote: String
        if direction == .lend {
            defaultNote = linkedExpenseUid != nil ? "替\(cleanPerson)垫付" : "借给\(cleanPerson)"
        } else {
            defaultNote = "向\(cleanPerson)借款"
        }

        let initialTx = TransactionRecord(
            type: txType,
            amountCents: amountCents,
            categoryId: "loan",
            paymentMethod: cleanPay,
            fundingSource: fundingSource,
            transactionContent: transactionContent,
            merchantNote: cleanNote.isEmpty ? defaultNote : cleanNote,
            counterparty: cleanPerson,
            loanUid: loan.uid,
            parentTransactionUid: linkedExpenseUid,
            timestamp: createdAt,
            source: .manual
        )
        modelContext.insert(initialTx)
        trackLocalChange(for: initialTx, isDeleted: false)
        try commitChanges(notifyLocalMutation: true)
        return loan.uid
    }

    func recordLoanRepayment(
        loanUid: String,
        repayCents: Int64,
        timestamp: Date = Date(),
        paymentMethod: String = "",
        note: String = ""
    ) throws {
        guard repayCents > 0 else { throw LedgerStoreError.invalidAmount }
        guard let loan = fetchLoan(uid: loanUid) else {
            throw LedgerStoreError.recordNotFound("借款记录")
        }
        guard repayCents <= loan.remainingCents else {
            throw LedgerStoreError.repaymentExceedsLimit(direction: loan.direction, remainingCents: loan.remainingCents)
        }

        loan.remainingCents -= repayCents
        loan.status = loan.remainingCents == 0 ? .settled : .open
        trackLocalChange(for: loan, isDeleted: false)

        let txType: TransactionType = loan.direction == .lend ? .lendRepay : .borrowRepay
        let defaultNote = loan.direction == .lend ? "\(loan.counterparty)归还借款" : "归还\(loan.counterparty)借款"
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        let repayTx = TransactionRecord(
            type: txType,
            amountCents: repayCents,
            categoryId: "loan",
            paymentMethod: paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines),
            merchantNote: cleanNote.isEmpty ? defaultNote : cleanNote,
            counterparty: loan.counterparty,
            loanUid: loan.uid,
            timestamp: timestamp,
            source: .manual
        )
        modelContext.insert(repayTx)
        trackLocalChange(for: repayTx, isDeleted: false)
        try commitChanges(notifyLocalMutation: true)
    }

    func repayments(for loanUid: String) -> [TransactionSnapshot] {
        transactions.filter { $0.loanUid == loanUid && ($0.type == .lendRepay || $0.type == .borrowRepay) }
    }

    /// 更新借还往来的对方称呼、约定还款日与备注（同步更新关联初始流水称呼并触发云同步）
    func updateLoanMetadata(
        loanUid: String,
        counterparty: String,
        dueAt: Date?,
        note: String
    ) throws {
        guard let loan = fetchLoan(uid: loanUid) else {
            throw LedgerStoreError.recordNotFound("借还记录")
        }
        let cleanPerson = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalPerson = cleanPerson.isEmpty ? "未命名对象" : cleanPerson
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        loan.counterparty = finalPerson
        loan.dueAt = dueAt
        loan.note = cleanNote
        trackLocalChange(for: loan, isDeleted: false)

        // 同步更新关联的借还与归还流水的对方称呼，确保明细页搜索与展示一致
        let targetLoanUid: String? = loanUid
        let txDesc = FetchDescriptor<TransactionRecord>(
            predicate: #Predicate<TransactionRecord> { $0.loanUid == targetLoanUid && !$0.isSoftDeleted }
        )
        if let relatedTxs = try? modelContext.fetch(txDesc) {
            for tx in relatedTxs {
                var changed = false
                if tx.counterparty != finalPerson {
                    tx.counterparty = finalPerson
                    changed = true
                }
                if (tx.type == .lend || tx.type == .borrow) && !cleanNote.isEmpty && tx.merchantNote != cleanNote {
                    tx.merchantNote = cleanNote
                    changed = true
                }
                if changed {
                    trackLocalChange(for: tx, isDeleted: false)
                }
            }
        }
        try commitChanges(notifyLocalMutation: true)
    }

    /// 一键全额结清剩余未结金额
    func settleLoanFully(
        loanUid: String,
        paymentMethod: String? = nil,
        timestamp: Date = Date(),
        note: String = ""
    ) throws {
        guard let loan = fetchLoan(uid: loanUid) else {
            throw LedgerStoreError.recordNotFound("借还记录")
        }
        guard loan.status == .open, loan.remainingCents > 0 else { return }
        let method = paymentMethod ?? loan.paymentMethod
        let defaultNote = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (loan.direction == .lend ? "\(loan.counterparty)已全额还清" : "已全额还清\(loan.counterparty)")
            : note
        try recordLoanRepayment(
            loanUid: loanUid,
            repayCents: loan.remainingCents,
            timestamp: timestamp,
            paymentMethod: method,
            note: defaultNote
        )
    }

    /// 安全删除整笔借还记录（存在归还流水时拦截提示；无归还时将原借还流水移入回收站并软删借还台账）
    func deleteLoanSafely(loanUid: String) throws {
        guard let loan = fetchLoan(uid: loanUid) else {
            throw LedgerStoreError.recordNotFound("借还记录")
        }
        if !repayments(for: loanUid).isEmpty {
            throw LedgerStoreError.cannotDeleteLoanWithRepayments
        }
        let targetLoanUid: String? = loanUid
        let txDesc = FetchDescriptor<TransactionRecord>(
            predicate: #Predicate<TransactionRecord> { $0.loanUid == targetLoanUid && !$0.isSoftDeleted }
        )
        let relatedTxs = (try? modelContext.fetch(txDesc)) ?? []
        for tx in relatedTxs {
            trackLocalChange(for: tx, isDeleted: true)
        }
        trackLocalChange(for: loan, isDeleted: true)
        try commitChanges(notifyLocalMutation: true)
        showToast("已移入回收站")
    }

    // MARK: - 安全删除与撤销（全部采用软删除以支持跨设备删除传播）

    func deleteTransactionSafely(uid: String, allowUndoToast: Bool = true) throws {
        guard let tx = fetchTransaction(uid: uid) else { return }
        let snapshot = tx.toSnapshot()

        switch tx.type {
        case .lendRepay, .borrowRepay:
            let loanUid = tx.loanUid
            let amount = tx.amountCents
            trackLocalChange(for: tx, isDeleted: true)
            if let loanUid, let loan = fetchLoan(uid: loanUid) {
                let restored = min(loan.principalCents, loan.remainingCents + amount)
                loan.remainingCents = restored
                loan.status = restored == 0 ? .settled : .open
                trackLocalChange(for: loan, isDeleted: false)
            }
            try commitChanges(notifyLocalMutation: true)
            if allowUndoToast { showToast("已撤销归还记录") }

        case .lend, .borrow:
            if let loanUid = tx.loanUid, !repayments(for: loanUid).isEmpty {
                throw LedgerStoreError.cannotDeleteLoanWithRepayments
            }
            let loanUid = tx.loanUid
            trackLocalChange(for: tx, isDeleted: true)
            if let loanUid, let loan = fetchLoan(uid: loanUid) {
                trackLocalChange(for: loan, isDeleted: true)
            }
            try commitChanges(notifyLocalMutation: true)
            if allowUndoToast { showToast("已删除借还记录") }

        case .expense:
            let linkedRefunds = refunds(for: uid)
            if !linkedRefunds.isEmpty {
                throw LedgerStoreError.cannotDeleteExpenseWithRefunds(count: linkedRefunds.count)
            }
            trackLocalChange(for: tx, isDeleted: true)
            try commitChanges(notifyLocalMutation: true)
            if allowUndoToast { showToast("已移入回收站", undo: .restore(snapshot)) }

        default:
            trackLocalChange(for: tx, isDeleted: true)
            try commitChanges(notifyLocalMutation: true)
            if allowUndoToast { showToast("已移入回收站", undo: .restore(snapshot)) }
        }
    }

    // MARK: - 账单回收站（30 天暂存、关联安全恢复与防多端复活彻底删除）

    /// 启动时自动清理超过 30 天的回收站账单（同步模式下保留轻量墓碑防止多端复活）
    @discardableResult
    func purgeExpiredTrashIfNeeded(now: Date = Date()) -> Int {
        let nowMs = SyncFileNaming.currentUtcMillis(now)
        let cutoffMs = nowMs - Int64(Self.trashRetentionDays) * 86_400_000
        let desc = FetchDescriptor<TransactionRecord>(
            predicate: #Predicate<TransactionRecord> { $0.isSoftDeleted && !$0.isPurgedFromTrash }
        )
        guard let candidates = try? modelContext.fetch(desc) else { return 0 }
        let expiredUids = candidates.compactMap { record -> String? in
            let delMs = record.deletedAtMs ?? record.syncUpdatedAtMs
            guard delMs > 0, delMs <= cutoffMs else { return nil }
            return record.uid
        }
        guard !expiredUids.isEmpty else { return 0 }
        try? permanentlyDeleteFromTrash(uids: expiredUids)
        return expiredUids.count
    }

    /// 从回收站批量恢复账单（自动安全处理关联原支出、借还本金与余额重算）
    @discardableResult
    func restoreFromTrash(uids: [String]) throws -> TrashRestoreReport {
        let uniqueUids = Array(NSOrderedSet(array: uids)) as? [String] ?? uids
        var restored = 0
        var alsoRestoredParents = 0
        var detachedOrphanRefunds = 0
        var skipped = 0
        var touchedLoanUids = Set<String>()

        for uid in uniqueUids {
            guard let record = fetchTransaction(uid: uid, includeDeleted: true),
                  record.isSoftDeleted,
                  !record.isPurgedFromTrash else {
                skipped += 1
                continue
            }

            switch record.type {
            case .refund:
                if let parentUid = record.parentTransactionUid, !parentUid.isEmpty {
                    if let parent = fetchTransaction(uid: parentUid, includeDeleted: true) {
                        if parent.isSoftDeleted {
                            if parent.isPurgedFromTrash {
                                record.parentTransactionUid = nil
                                detachedOrphanRefunds += 1
                            } else {
                                trackLocalChange(for: parent, isDeleted: false)
                                alsoRestoredParents += 1
                            }
                        }
                    } else {
                        record.parentTransactionUid = nil
                        detachedOrphanRefunds += 1
                    }
                }
                trackLocalChange(for: record, isDeleted: false)
                restored += 1

            case .lend, .borrow:
                if let loanUid = record.loanUid,
                   let loan = fetchLoan(uid: loanUid, includeDeleted: true),
                   loan.isSoftDeleted {
                    trackLocalChange(for: loan, isDeleted: false)
                    touchedLoanUids.insert(loanUid)
                }
                trackLocalChange(for: record, isDeleted: false)
                restored += 1

            case .lendRepay, .borrowRepay:
                guard let loanUid = record.loanUid,
                      let loan = fetchLoan(uid: loanUid, includeDeleted: true) else {
                    if uniqueUids.count == 1 {
                        throw LedgerStoreError.cannotRestoreRepaymentWithoutLoan
                    }
                    skipped += 1
                    continue
                }
                if loan.isSoftDeleted {
                    trackLocalChange(for: loan, isDeleted: false)
                }
                trackLocalChange(for: record, isDeleted: false)
                touchedLoanUids.insert(loanUid)
                restored += 1

            default:
                trackLocalChange(for: record, isDeleted: false)
                restored += 1
            }
        }

        // 对涉及借还恢复的记录按活跃归还流水重算剩余未结与状态
        if !touchedLoanUids.isEmpty {
            let activeRepayDesc = FetchDescriptor<TransactionRecord>(
                predicate: #Predicate<TransactionRecord> { !$0.isSoftDeleted }
            )
            let activeTxs = (try? modelContext.fetch(activeRepayDesc)) ?? []
            for loanUid in touchedLoanUids {
                guard let loan = fetchLoan(uid: loanUid) else { continue }
                let repaid = activeTxs
                    .filter { $0.loanUid == loanUid && ($0.type == .lendRepay || $0.type == .borrowRepay) }
                    .reduce(Int64(0)) { $0 + $1.amountCents }
                let rem = max(0, loan.principalCents - repaid)
                loan.remainingCents = rem
                loan.status = rem == 0 ? .settled : .open
                trackLocalChange(for: loan, isDeleted: false)
            }
        }

        if restored > 0 || alsoRestoredParents > 0 {
            try commitChanges(notifyLocalMutation: true)
        }

        return TrashRestoreReport(
            restoredCount: restored,
            alsoRestoredParentsCount: alsoRestoredParents,
            detachedOrphanRefundsCount: detachedOrphanRefunds,
            skippedCount: skipped
        )
    }

    /// 从回收站彻底删除：删除本地票据图；云同步开启时保留脱敏墓碑（isPurgedFromTrash=true）防止多端复活
    func permanentlyDeleteFromTrash(uids: [String]) throws {
        let keepSyncTombstone = supportsSyncMetadata && (ensureSyncState()?.isSyncEnabled ?? false)
        var changed = false

        for uid in uids {
            guard let record = fetchTransaction(uid: uid, includeDeleted: true),
                  record.isSoftDeleted else { continue }
            if let localPath = record.receiptLocalPath {
                ReceiptPhotoStore.deleteImage(for: localPath)
            }
            if keepSyncTombstone {
                record.isPurgedFromTrash = true
                record.merchant = ""
                record.transactionContent = ""
                record.merchantNote = ""
                record.counterparty = ""
                record.receiptLocalPath = nil
                record.receiptSha256 = nil
                record.tagsRaw = ""
            } else {
                modelContext.delete(record)
            }
            changed = true
        }

        if changed {
            try commitChanges(notifyLocalMutation: false)
        }
    }

    func emptyTrash() throws {
        let uids = trashedTransactions.map(\.id)
        try permanentlyDeleteFromTrash(uids: uids)
    }

    func undoToast(id: UUID) {
        guard let toast = toastMessage, toast.id == id, let undo = toast.undo else { return }
        toastMessage = nil
        switch undo {
        case .restore(let snapshot):
            guard fetchTransaction(uid: snapshot.uid) == nil else { return }
            restoreDeletedTransaction(snapshot)
        case .remove(var snapshot):
            snapshot.merchantName = snapshot.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
            guard fetchTransaction(uid: snapshot.uid)?.toSnapshot() == snapshot,
                  !loans.contains(where: { $0.linkedExpenseUid == snapshot.uid }) else {
                showToast("账单已变化，无法撤销")
                return
            }
            do {
                try deleteTransactionSafely(uid: snapshot.uid, allowUndoToast: false)
                onUndoRemovedTransactions?([snapshot.uid])
                showToast("已撤销记账")
            } catch {
                showToast(error.localizedDescription)
            }
        case .removeBatch(let snapshots):
            var removedUids: [String] = []
            for item in snapshots {
                var normalized = item
                normalized.merchantName = item.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
                guard fetchTransaction(uid: item.uid)?.toSnapshot() == normalized,
                      !loans.contains(where: { $0.linkedExpenseUid == item.uid }) else {
                    continue
                }
                if (try? deleteTransactionSafely(uid: item.uid, allowUndoToast: false)) != nil {
                    removedUids.append(item.uid)
                }
            }
            if !removedUids.isEmpty {
                onUndoRemovedTransactions?(removedUids)
                showToast("已撤销 \(removedUids.count) 笔入账")
            } else {
                showToast("账单已变化，无法撤销")
            }
        }
    }

    /// 仅解绑本机交易凭证路径（用于自动记账截图按保留策略到期清理，不改动账单金额/统计，也不触发云同步）
    func detachLocalReceiptPathWithoutSync(uid: String) {
        guard let record = fetchTransaction(uid: uid, includeDeleted: true),
              let previousPath = record.receiptLocalPath, !previousPath.isEmpty else { return }
        record.receiptLocalPath = nil
        if ReceiptPhotoStore.isAutoAccountingVoucher(previousPath) {
            record.receiptSha256 = nil
        }
        try? commitChanges(notifyLocalMutation: false)
    }

    private func restoreDeletedTransaction(_ snapshot: TransactionSnapshot) {
        let sha256 = ReceiptPhotoStore.isAutoAccountingVoucher(snapshot.receiptLocalPath)
            ? nil
            : ReceiptPhotoStore.sha256Hex(for: snapshot.receiptLocalPath)
        if let existing = fetchTransaction(uid: snapshot.uid, includeDeleted: true) {
            existing.type = snapshot.type
            existing.cashFlowDirection = snapshot.cashFlowDirection
            existing.amountCents = snapshot.amountCents
            existing.categoryId = snapshot.categoryId
            existing.paymentMethod = snapshot.paymentMethod
            existing.fundingSource = snapshot.fundingSource
            existing.transactionContent = snapshot.transactionContent
            existing.merchant = snapshot.merchant
            existing.merchantNote = snapshot.merchantNote
            existing.counterparty = snapshot.counterparty
            existing.loanUid = snapshot.loanUid
            existing.parentTransactionUid = snapshot.parentTransactionUid
            existing.timestamp = snapshot.timestamp
            existing.source = snapshot.source
            existing.receiptLocalPath = snapshot.receiptLocalPath
            existing.receiptSha256 = sha256
            existing.externalDedupKey = snapshot.externalDedupKey
            existing.tags = snapshot.tags
            trackLocalChange(for: existing, isDeleted: false)
        } else {
            let record = TransactionRecord(
                uid: snapshot.uid,
                type: snapshot.type,
                cashFlowDirection: snapshot.cashFlowDirection,
                amountCents: snapshot.amountCents,
                categoryId: snapshot.categoryId,
                paymentMethod: snapshot.paymentMethod,
                fundingSource: snapshot.fundingSource,
                transactionContent: snapshot.transactionContent,
                merchant: snapshot.merchant,
                merchantNote: snapshot.merchantNote,
                counterparty: snapshot.counterparty,
                loanUid: snapshot.loanUid,
                parentTransactionUid: snapshot.parentTransactionUid,
                timestamp: snapshot.timestamp,
                source: snapshot.source,
                receiptLocalPath: snapshot.receiptLocalPath,
                receiptSha256: sha256,
                externalDedupKey: snapshot.externalDedupKey,
                tags: snapshot.tags
            )
            modelContext.insert(record)
            trackLocalChange(for: record, isDeleted: false)
        }
        saveAndRefresh()
        showToast("已恢复账单")
    }

    // MARK: - 预算管理

    func upsertBudget(monthKey: String, categoryId: String?, monthlyLimitCents: Int64) {
        let key = BudgetRecord.makeCompositeKey(monthKey: monthKey, categoryId: categoryId)
        if monthlyLimitCents <= 0 {
            if let existing = fetchBudget(compositeKey: key) {
                existing.monthlyLimitCents = 0
                trackLocalChange(for: existing, isDeleted: true)
                saveAndRefresh()
            }
            return
        }
        if let existing = fetchBudget(compositeKey: key, includeDeleted: true) {
            existing.monthlyLimitCents = monthlyLimitCents
            trackLocalChange(for: existing, isDeleted: false)
        } else {
            let created = BudgetRecord(monthKey: monthKey, categoryId: categoryId, monthlyLimitCents: monthlyLimitCents)
            modelContext.insert(created)
            trackLocalChange(for: created, isDeleted: false)
        }
        saveAndRefresh()
    }

    func previousMonthKey(forYear targetYear: Int, month targetMonth: Int) -> String? {
        let cal = Calendar.current
        guard let targetDate = cal.date(from: DateComponents(year: targetYear, month: targetMonth, day: 1)),
              let prevDate = cal.date(byAdding: .month, value: -1, to: targetDate) else { return nil }
        return Formatters.formatMonthKey(date: prevDate, calendar: cal)
    }

    func previousMonthBudgets(targetYear: Int, targetMonth: Int) -> [BudgetSnapshot] {
        guard let prevKey = previousMonthKey(forYear: targetYear, month: targetMonth) else { return [] }
        return budgets.filter { $0.monthKey == prevKey && $0.monthlyLimitCents > 0 }
    }

    func previousMonthBudgetLimit(targetYear: Int, targetMonth: Int, categoryId: String?) -> Int64? {
        guard let prevKey = previousMonthKey(forYear: targetYear, month: targetMonth) else { return nil }
        return budgets.first(where: { $0.monthKey == prevKey && $0.categoryId == categoryId && $0.monthlyLimitCents > 0 })?.monthlyLimitCents
    }

    func previousMonthNetSpent(targetYear: Int, targetMonth: Int, categoryId: String?) -> Int64 {
        guard let prevKey = previousMonthKey(forYear: targetYear, month: targetMonth) else { return 0 }
        let cal = Calendar.current
        let prevTxs = transactions.filter { tx in
            guard Formatters.formatMonthKey(date: tx.timestamp, calendar: cal) == prevKey else { return false }
            if let categoryId { return tx.categoryId == categoryId }
            return true
        }
        let gross = prevTxs.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
        let refund = prevTxs.filter { $0.type == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        return max(0, gross - refund)
    }

    func copyBudgetsFromPreviousMonth(targetYear: Int, targetMonth: Int) -> Int {
        let prevBudgets = previousMonthBudgets(targetYear: targetYear, targetMonth: targetMonth)
        guard !prevBudgets.isEmpty else { return 0 }
        let targetKey = Formatters.formatMonthKey(year: targetYear, month: targetMonth)
        for item in prevBudgets {
            let key = BudgetRecord.makeCompositeKey(monthKey: targetKey, categoryId: item.categoryId)
            if let existing = fetchBudget(compositeKey: key, includeDeleted: true) {
                existing.monthlyLimitCents = item.monthlyLimitCents
                trackLocalChange(for: existing, isDeleted: false)
            } else {
                let created = BudgetRecord(monthKey: targetKey, categoryId: item.categoryId, monthlyLimitCents: item.monthlyLimitCents)
                modelContext.insert(created)
                trackLocalChange(for: created, isDeleted: false)
            }
        }
        saveAndRefresh()
        return prevBudgets.count
    }

    func copyCategoryBudgetsFromPreviousMonth(
        targetYear: Int,
        targetMonth: Int,
        overwriteExisting: Bool
    ) -> Int {
        let prevCategoryBudgets = previousMonthBudgets(targetYear: targetYear, targetMonth: targetMonth)
            .filter { $0.categoryId != nil }
        guard !prevCategoryBudgets.isEmpty else { return 0 }

        let targetKey = Formatters.formatMonthKey(year: targetYear, month: targetMonth)
        var appliedCount = 0
        for item in prevCategoryBudgets {
            let key = BudgetRecord.makeCompositeKey(monthKey: targetKey, categoryId: item.categoryId)
            if let existing = fetchBudget(compositeKey: key, includeDeleted: true) {
                if existing.isSoftDeleted || (overwriteExisting && existing.monthlyLimitCents != item.monthlyLimitCents) {
                    existing.monthlyLimitCents = item.monthlyLimitCents
                    trackLocalChange(for: existing, isDeleted: false)
                    appliedCount += 1
                } else if !overwriteExisting && existing.monthlyLimitCents <= 0 {
                    existing.monthlyLimitCents = item.monthlyLimitCents
                    trackLocalChange(for: existing, isDeleted: false)
                    appliedCount += 1
                }
            } else {
                let created = BudgetRecord(monthKey: targetKey, categoryId: item.categoryId, monthlyLimitCents: item.monthlyLimitCents)
                modelContext.insert(created)
                trackLocalChange(for: created, isDeleted: false)
                appliedCount += 1
            }
        }
        if appliedCount > 0 {
            saveAndRefresh()
        }
        return appliedCount
    }

    // MARK: - 周期账单与待确认队列

    func upsertRecurringRule(
        uid: String? = nil,
        title: String,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String,
        fundingSource: String = "",
        note: String = "",
        cycle: RecurringCycle = .monthly,
        dayOfMonth: Int,
        anchorMonth: Int = 1,
        anchorWeekday: Int = 2,
        autoPostMode: RecurringAutoPostMode = .confirm,
        reminderDaysBefore: Int = 1,
        isActive: Bool = true
    ) throws {
        guard amountCents > 0 else { throw LedgerStoreError.invalidAmount }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPay = paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSource = fundingSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeDay = min(max(dayOfMonth, 1), 31)
        let safeMonth = min(max(anchorMonth, 1), 12)
        let safeWeekday = min(max(anchorWeekday, 1), 7)

        if let uid, let existing = fetchRecurringRule(uid: uid, includeDeleted: true) {
            existing.title = cleanTitle
            existing.amountCents = amountCents
            existing.categoryId = categoryId
            existing.paymentMethod = cleanPay
            existing.fundingSource = cleanSource.isEmpty ? nil : cleanSource
            existing.note = cleanNote
            existing.cycle = cycle
            existing.dayOfMonth = safeDay
            existing.anchorMonth = safeMonth
            existing.anchorWeekday = safeWeekday
            existing.autoPostMode = autoPostMode
            existing.reminderDaysBefore = reminderDaysBefore
            existing.isActive = isActive
            trackLocalChange(for: existing, isDeleted: false)
        } else {
            let rule = RecurringRuleRecord(
                title: cleanTitle,
                amountCents: amountCents,
                categoryId: categoryId,
                paymentMethod: cleanPay,
                fundingSource: cleanSource.isEmpty ? nil : cleanSource,
                note: cleanNote,
                cycle: cycle,
                dayOfMonth: safeDay,
                anchorMonth: safeMonth,
                anchorWeekday: safeWeekday,
                autoPostMode: autoPostMode,
                reminderDaysBefore: reminderDaysBefore,
                isActive: isActive
            )
            modelContext.insert(rule)
            trackLocalChange(for: rule, isDeleted: false)
        }
        try commitChanges(notifyLocalMutation: true)
    }

    func deleteRecurringRule(uid: String) {
        if let existing = fetchRecurringRule(uid: uid) {
            trackLocalChange(for: existing, isDeleted: true)
            if supportsPendingRecurringTable {
                let targetRuleUid = uid
                let pendingRaw = PendingRecurringStatus.pending.rawValue
                let desc = FetchDescriptor<PendingRecurringRecord>(
                    predicate: #Predicate<PendingRecurringRecord> {
                        $0.ruleUid == targetRuleUid && $0.statusRaw == pendingRaw
                    }
                )
                if let items = try? modelContext.fetch(desc) {
                    for item in items { modelContext.delete(item) }
                }
            }
            saveAndRefresh()
        }
    }

    func toggleRecurringRule(uid: String, isActive: Bool) {
        if let existing = fetchRecurringRule(uid: uid) {
            existing.isActive = isActive
            trackLocalChange(for: existing, isDeleted: false)
            saveAndRefresh()
        }
    }

    func postRecurringRule(
        uid: String,
        now: Date = Date(),
        overrideAmountCents: Int64? = nil,
        periodKeyOverride: String? = nil
    ) throws {
        guard let rule = fetchRecurringRule(uid: uid) else {
            throw LedgerStoreError.recordNotFound("周期账单规则")
        }
        let amount = overrideAmountCents ?? rule.amountCents
        guard amount > 0 else { throw LedgerStoreError.invalidAmount }

        let snap = rule.toSnapshot()
        let schedule = RecurringScheduleEngine.currentPeriodSchedule(for: snap, reference: now)
        let periodKey = periodKeyOverride ?? schedule.periodKey
        let dedupKey = "recurring:\(rule.uid):\(periodKey)"

        if snap.effectiveLastHandledKey == periodKey || transactions.contains(where: { $0.externalDedupKey == dedupKey }) {
            throw LedgerStoreError.recurringAlreadyPosted(title: rule.title, monthKey: periodKey)
        }
        let tx = TransactionRecord(
            type: .expense,
            amountCents: amount,
            categoryId: rule.categoryId,
            paymentMethod: rule.paymentMethod,
            fundingSource: rule.fundingSource,
            transactionContent: rule.title,
            merchant: rule.title,
            merchantNote: rule.note,
            timestamp: now,
            source: .recurring,
            externalDedupKey: dedupKey
        )
        modelContext.insert(tx)
        trackLocalChange(for: tx, isDeleted: false)
        rule.lastHandledPeriodKey = periodKey
        if rule.cycle == .monthly {
            rule.lastPostedMonth = periodKey
        }
        trackLocalChange(for: rule, isDeleted: false)

        // 若本期存在对应的待确认记录，同步标记为已确认
        if supportsPendingRecurringTable,
           let pending = fetchPendingRecurring(uid: PendingRecurringRecord.makeUid(ruleUid: rule.uid, periodKey: periodKey)) {
            pending.status = .confirmed
            pending.postedTransactionUid = tx.uid
        }
        try commitChanges(notifyLocalMutation: true)
    }

    /// 扫描所有到期且未处理的周期账单：默认生成待确认记录，设为自动入账的规则直接入账
    @discardableResult
    func processDueRecurringRulesIfNeeded(now: Date = Date()) -> (autoPosted: Int, generatedPending: Int) {
        var autoPosted = 0
        var generatedPending = 0
        var insertedPendingAny = false

        for rule in recurringRules {
            guard let due = RecurringScheduleEngine.duePeriodIfUnprocessed(for: rule, now: now) else { continue }
            let dedupKey = "recurring:\(rule.uid):\(due.periodKey)"
            if transactions.contains(where: { $0.externalDedupKey == dedupKey }) {
                continue
            }

            if rule.autoPostMode == .autoPost {
                if (try? postRecurringRule(uid: rule.uid, now: now, periodKeyOverride: due.periodKey)) != nil {
                    autoPosted += 1
                }
            } else if supportsPendingRecurringTable {
                let pendingUid = PendingRecurringRecord.makeUid(ruleUid: rule.uid, periodKey: due.periodKey)
                // 若本期已生成（无论仍在 pending、已确认还是已跳过），幂等跳过不重复创建
                guard fetchPendingRecurring(uid: pendingUid) == nil else { continue }
                let pending = PendingRecurringRecord(
                    ruleUid: rule.uid,
                    periodKey: due.periodKey,
                    scheduledDate: due.date,
                    title: rule.title,
                    amountCents: rule.amountCents,
                    categoryId: rule.categoryId,
                    paymentMethod: rule.paymentMethod,
                    fundingSource: rule.fundingSource.isEmpty ? nil : rule.fundingSource,
                    note: rule.note,
                    cycle: rule.cycle,
                    status: .pending,
                    createdAt: now
                )
                modelContext.insert(pending)
                insertedPendingAny = true
                generatedPending += 1
            }
        }

        if insertedPendingAny {
            try? commitChanges(notifyLocalMutation: false)
        }
        if autoPosted > 0 {
            showToast("已自动入账 \(autoPosted) 笔到期周期账单")
        }
        return (autoPosted, generatedPending)
    }

    func autoPostDueRecurringRulesIfNeeded(now: Date = Date()) {
        _ = processDueRecurringRulesIfNeeded(now: now)
    }

    /// 确认一条待确认周期账单（支持修改本次实付金额、实际日期及可选同步更新规则默认金额）
    func confirmPendingRecurring(
        uid: String,
        overrideAmountCents: Int64? = nil,
        updateRuleDefaultAmount: Bool = false,
        actualDate: Date? = nil
    ) throws {
        guard supportsPendingRecurringTable,
              let pending = fetchPendingRecurring(uid: uid),
              pending.status == .pending else {
            throw LedgerStoreError.recordNotFound("待确认周期账单")
        }
        let finalAmount = overrideAmountCents ?? pending.amountCents
        guard finalAmount > 0 else { throw LedgerStoreError.invalidAmount }

        let dedupKey = "recurring:\(pending.ruleUid):\(pending.periodKey)"
        let tx = TransactionRecord(
            type: .expense,
            amountCents: finalAmount,
            categoryId: pending.categoryId,
            paymentMethod: pending.paymentMethod,
            fundingSource: pending.fundingSource,
            transactionContent: pending.title,
            merchant: pending.title,
            merchantNote: pending.note,
            timestamp: actualDate ?? Date(),
            source: .recurring,
            externalDedupKey: dedupKey
        )
        modelContext.insert(tx)
        trackLocalChange(for: tx, isDeleted: false)

        pending.status = .confirmed
        pending.amountCents = finalAmount
        pending.postedTransactionUid = tx.uid

        if let rule = fetchRecurringRule(uid: pending.ruleUid) {
            rule.lastHandledPeriodKey = pending.periodKey
            if rule.cycle == .monthly {
                rule.lastPostedMonth = pending.periodKey
            }
            if updateRuleDefaultAmount {
                rule.amountCents = finalAmount
            }
            trackLocalChange(for: rule, isDeleted: false)
        }
        try commitChanges(notifyLocalMutation: true)
    }

    @discardableResult
    func confirmAllPendingRecurring(now: Date = Date()) throws -> Int {
        guard supportsPendingRecurringTable else { return 0 }
        let items = pendingRecurringItems
        var count = 0
        for item in items {
            guard let pending = fetchPendingRecurring(uid: item.uid),
                  pending.status == .pending else { continue }
            let dedupKey = "recurring:\(pending.ruleUid):\(pending.periodKey)"
            let tx = TransactionRecord(
                type: .expense,
                amountCents: pending.amountCents,
                categoryId: pending.categoryId,
                paymentMethod: pending.paymentMethod,
                fundingSource: pending.fundingSource,
                transactionContent: pending.title,
                merchant: pending.title,
                merchantNote: pending.note,
                timestamp: now,
                source: .recurring,
                externalDedupKey: dedupKey
            )
            modelContext.insert(tx)
            trackLocalChange(for: tx, isDeleted: false)
            pending.status = .confirmed
            pending.postedTransactionUid = tx.uid
            if let rule = fetchRecurringRule(uid: pending.ruleUid) {
                rule.lastHandledPeriodKey = pending.periodKey
                if rule.cycle == .monthly {
                    rule.lastPostedMonth = pending.periodKey
                }
                trackLocalChange(for: rule, isDeleted: false)
            }
            count += 1
        }
        if count > 0 {
            try commitChanges(notifyLocalMutation: true)
        }
        return count
    }

    /// 跳过本期周期账单（不记入明细，同时标记本期已处理，下周期照常生效）
    func skipPendingRecurring(uid: String) throws {
        guard supportsPendingRecurringTable,
              let pending = fetchPendingRecurring(uid: uid),
              pending.status == .pending else {
            throw LedgerStoreError.recordNotFound("待确认周期账单")
        }
        pending.status = .skipped
        if let rule = fetchRecurringRule(uid: pending.ruleUid) {
            rule.lastHandledPeriodKey = pending.periodKey
            if rule.cycle == .monthly {
                rule.lastPostedMonth = pending.periodKey
            }
            trackLocalChange(for: rule, isDeleted: false)
        }
        try commitChanges(notifyLocalMutation: true)
    }

    func fetchPendingRecurring(uid: String) -> PendingRecurringRecord? {
        guard supportsPendingRecurringTable else { return nil }
        let predicate = #Predicate<PendingRecurringRecord> { $0.uid == uid }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    // MARK: - 统一备份导入收口（禁止外部绕过 LedgerStore 直接写 ModelContext）

    @discardableResult
    func importLoanFromBackup(
        uid: String,
        direction: LoanDirection,
        counterparty: String,
        principalCents: Int64,
        remainingCents: Int64,
        createdAt: Date,
        dueAt: Date?,
        note: String,
        paymentMethod: String,
        linkedExpenseUid: String?,
        status: LoanStatus
    ) -> Bool {
        if let existing = fetchLoan(uid: uid, includeDeleted: true) {
            guard existing.isSoftDeleted else { return false }
            existing.direction = direction
            existing.counterparty = counterparty
            existing.principalCents = principalCents
            existing.remainingCents = remainingCents
            existing.createdAt = createdAt
            existing.dueAt = dueAt
            existing.note = note
            existing.paymentMethod = paymentMethod
            existing.linkedExpenseUid = linkedExpenseUid
            existing.status = status
            trackLocalChange(for: existing, isDeleted: false)
            return true
        }
        let record = LoanRecord(
            uid: uid,
            direction: direction,
            counterparty: counterparty,
            principalCents: principalCents,
            remainingCents: remainingCents,
            createdAt: createdAt,
            dueAt: dueAt,
            note: note,
            paymentMethod: paymentMethod,
            linkedExpenseUid: linkedExpenseUid,
            status: status
        )
        modelContext.insert(record)
        trackLocalChange(for: record, isDeleted: false)
        return true
    }

    @discardableResult
    func importTransactionFromBackup(
        uid: String,
        type: TransactionType,
        cashFlowDirection: CashFlowDirection,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String,
        fundingSource: String?,
        transactionContent: String,
        merchant: String,
        merchantNote: String,
        counterparty: String,
        loanUid: String?,
        parentTransactionUid: String?,
        timestamp: Date,
        source: TransactionSource,
        externalDedupKey: String?,
        tags: [String]
    ) -> Bool {
        if let existing = fetchTransaction(uid: uid, includeDeleted: true) {
            guard existing.isSoftDeleted else { return false }
            existing.type = type
            existing.cashFlowDirection = cashFlowDirection
            existing.amountCents = amountCents
            existing.categoryId = categoryId
            existing.paymentMethod = paymentMethod
            existing.fundingSource = fundingSource
            existing.transactionContent = transactionContent
            existing.merchant = merchant
            existing.merchantNote = merchantNote
            existing.counterparty = counterparty
            existing.loanUid = loanUid
            existing.parentTransactionUid = parentTransactionUid
            existing.timestamp = timestamp
            existing.source = source
            existing.externalDedupKey = externalDedupKey
            existing.tags = tags
            trackLocalChange(for: existing, isDeleted: false)
            return true
        }
        let record = TransactionRecord(
            uid: uid,
            type: type,
            cashFlowDirection: cashFlowDirection,
            amountCents: amountCents,
            categoryId: categoryId,
            paymentMethod: paymentMethod,
            fundingSource: fundingSource,
            transactionContent: transactionContent,
            merchant: merchant,
            merchantNote: merchantNote,
            counterparty: counterparty,
            loanUid: loanUid,
            parentTransactionUid: parentTransactionUid,
            timestamp: timestamp,
            source: source,
            externalDedupKey: externalDedupKey,
            tags: tags
        )
        modelContext.insert(record)
        trackLocalChange(for: record, isDeleted: false)
        return true
    }

    func upsertBudgetFromBackup(monthKey: String, categoryId: String?, monthlyLimitCents: Int64) {
        let key = BudgetRecord.makeCompositeKey(monthKey: monthKey, categoryId: categoryId)
        if let existing = fetchBudget(compositeKey: key, includeDeleted: true) {
            existing.monthlyLimitCents = monthlyLimitCents
            trackLocalChange(for: existing, isDeleted: false)
        } else {
            let created = BudgetRecord(monthKey: monthKey, categoryId: categoryId, monthlyLimitCents: monthlyLimitCents)
            modelContext.insert(created)
            trackLocalChange(for: created, isDeleted: false)
        }
    }

    @discardableResult
    func importRecurringRuleFromBackup(
        uid: String,
        title: String,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String,
        fundingSource: String? = nil,
        note: String = "",
        cycle: RecurringCycle = .monthly,
        dayOfMonth: Int,
        anchorMonth: Int = 1,
        anchorWeekday: Int = 2,
        autoPostMode: RecurringAutoPostMode = .confirm,
        reminderDaysBefore: Int = 1,
        isActive: Bool,
        lastPostedMonth: String?,
        lastHandledPeriodKey: String? = nil
    ) -> Bool {
        if let existing = fetchRecurringRule(uid: uid, includeDeleted: true) {
            guard existing.isSoftDeleted else { return false }
            existing.title = title
            existing.amountCents = amountCents
            existing.categoryId = categoryId
            existing.paymentMethod = paymentMethod
            existing.fundingSource = fundingSource
            existing.note = note
            existing.cycle = cycle
            existing.dayOfMonth = min(max(dayOfMonth, 1), 31)
            existing.anchorMonth = min(max(anchorMonth, 1), 12)
            existing.anchorWeekday = min(max(anchorWeekday, 1), 7)
            existing.autoPostMode = autoPostMode
            existing.reminderDaysBefore = reminderDaysBefore
            existing.isActive = isActive
            existing.lastPostedMonth = lastPostedMonth
            existing.lastHandledPeriodKey = lastHandledPeriodKey ?? lastPostedMonth
            trackLocalChange(for: existing, isDeleted: false)
            return true
        }
        let rule = RecurringRuleRecord(
            uid: uid,
            title: title,
            amountCents: amountCents,
            categoryId: categoryId,
            paymentMethod: paymentMethod,
            fundingSource: fundingSource,
            note: note,
            cycle: cycle,
            dayOfMonth: dayOfMonth,
            anchorMonth: anchorMonth,
            anchorWeekday: anchorWeekday,
            autoPostMode: autoPostMode,
            reminderDaysBefore: reminderDaysBefore,
            isActive: isActive,
            lastPostedMonth: lastPostedMonth,
            lastHandledPeriodKey: lastHandledPeriodKey ?? lastPostedMonth
        )
        modelContext.insert(rule)
        trackLocalChange(for: rule, isDeleted: false)
        return true
    }

    // MARK: - 演示数据与清空

    func loadDemoData() {
        SeedData.populate(into: self)
        showToast("已导入演示数据")
    }

    func clearAllData() {
        do {
            let activeTxs = try modelContext.fetch(
                FetchDescriptor<TransactionRecord>(predicate: #Predicate { !$0.isSoftDeleted })
            )
            for item in activeTxs {
                item.isPurgedFromTrash = true
                trackLocalChange(for: item, isDeleted: true)
            }
            let trashedTxs = try modelContext.fetch(
                FetchDescriptor<TransactionRecord>(predicate: #Predicate { $0.isSoftDeleted && !$0.isPurgedFromTrash })
            )
            for item in trashedTxs {
                if let p = item.receiptLocalPath { ReceiptPhotoStore.deleteImage(for: p) }
                item.isPurgedFromTrash = true
            }

            let activeBudgets = try modelContext.fetch(
                FetchDescriptor<BudgetRecord>(predicate: #Predicate { !$0.isSoftDeleted })
            )
            for item in activeBudgets {
                item.monthlyLimitCents = 0
                trackLocalChange(for: item, isDeleted: true)
            }

            let activeLoans = try modelContext.fetch(
                FetchDescriptor<LoanRecord>(predicate: #Predicate { !$0.isSoftDeleted })
            )
            for item in activeLoans { trackLocalChange(for: item, isDeleted: true) }

            let activeRules = try modelContext.fetch(
                FetchDescriptor<RecurringRuleRecord>(predicate: #Predicate { !$0.isSoftDeleted })
            )
            for item in activeRules { trackLocalChange(for: item, isDeleted: true) }

            if supportsPendingRecurringTable {
                try modelContext.delete(model: PendingRecurringRecord.self)
            }

            try commitChanges(notifyLocalMutation: true)
            showToast("已清空全部账本数据")
        } catch {
            modelContext.rollback()
            showToast("清空失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 同步桌面小组件快照

    func syncWidgetSnapshot(now: Date = Date()) {
        // 内存账本仅用于测试，避免覆盖共享组件的真实快照。
        guard !modelContext.container.configurations.allSatisfy({ $0.isStoredInMemoryOnly }) else { return }
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: now)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let summary = LedgerCalculator.computeMonthSummary(
            transactions: transactions,
            budgets: budgets,
            year: year,
            month: month,
            now: now,
            calendar: cal
        )
        let snapshot = WidgetBudgetSnapshot(
            month: month,
            totalBudgetLimitCents: summary.totalBudgetLimitCents,
            budgetRemainingCents: summary.budgetRemainingCents,
            budgetRatio: summary.budgetRatio,
            todayExpenseCents: summary.todayExpenseCents,
            dailyAvailableCents: summary.dailyAvailableCents,
            daysRemaining: summary.daysRemainingIncludingToday,
            privacyBlurEnabled: preferences.privacyBlurEnabled,
            updatedAt: now
        )
        WidgetSnapshotStore.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - 同步元数据原子追踪（同事务写入 Outbox）

    func ensureSyncState() -> SyncStateRecord? {
        guard supportsSyncMetadata else { return nil }
        let predicate = #Predicate<SyncStateRecord> { $0.id == "default" }
        if let existing = try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first {
            if existing.localDeviceId.isEmpty {
                existing.localDeviceId = SyncDeviceIdentity.generate(platform: "ios")
            }
            return existing
        }
        let created = SyncStateRecord()
        modelContext.insert(created)
        return created
    }

    func fetchPendingChanges() -> [SyncPendingChangeRecord] {
        guard supportsSyncMetadata else { return [] }
        let desc = FetchDescriptor<SyncPendingChangeRecord>(sortBy: [SortDescriptor(\.enqueuedAtMs, order: .forward)])
        return (try? modelContext.fetch(desc)) ?? []
    }

    private func nextLocalClock(nowMs: Int64) -> (hlc: String, deviceId: String) {
        if let state = ensureSyncState() {
            let last = HybridLogicalClock.parse(state.lastHlc)
            let next = HybridLogicalClock.tick(nowMs: nowMs, last: last, deviceId: state.localDeviceId)
            state.lastHlc = next.formatted
            return (next.formatted, state.localDeviceId)
        }
        let fallbackDev = "ios_local"
        let next = HybridLogicalClock.tick(nowMs: nowMs, last: nil, deviceId: fallbackDev)
        return (next.formatted, fallbackDev)
    }

    private func upsertOutboxEntry(
        entityType: SyncEntityType,
        entityId: String,
        hlc: String,
        revision: Int64,
        baseRevision: Int64,
        isDeleted: Bool,
        nowMs: Int64
    ) {
        guard supportsSyncMetadata, !isApplyingRemoteSync else { return }
        let key = SyncPendingChangeRecord.makeKey(entityTypeRaw: entityType.rawValue, entityId: entityId)
        let predicate = #Predicate<SyncPendingChangeRecord> { $0.changeKey == key }
        if let existing = try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first {
            existing.hlc = hlc
            existing.revision = revision
            existing.isTombstone = isDeleted
            existing.enqueuedAtMs = nowMs
        } else {
            let entry = SyncPendingChangeRecord(
                entityTypeRaw: entityType.rawValue,
                entityId: entityId,
                hlc: hlc,
                revision: revision,
                baseRevision: baseRevision,
                isTombstone: isDeleted,
                enqueuedAtMs: nowMs
            )
            modelContext.insert(entry)
        }
    }

    private func trackLocalChange(for record: TransactionRecord, isDeleted: Bool) {
        let nowMs = SyncFileNaming.currentUtcMillis()
        let baseRev = record.syncRevision
        let clock = nextLocalClock(nowMs: nowMs)
        if record.syncCreatedAtMs == 0 { record.syncCreatedAtMs = nowMs }
        record.syncUpdatedAtMs = nowMs
        record.syncHlc = clock.hlc
        record.syncRevision = baseRev + 1
        record.syncUpdatedByDeviceId = clock.deviceId
        record.isSoftDeleted = isDeleted
        record.deletedAtMs = isDeleted ? nowMs : nil
        if !isDeleted {
            record.isPurgedFromTrash = false
        }
        upsertOutboxEntry(
            entityType: .transaction,
            entityId: record.uid,
            hlc: clock.hlc,
            revision: record.syncRevision,
            baseRevision: baseRev,
            isDeleted: isDeleted,
            nowMs: nowMs
        )
    }

    private func trackLocalChange(for record: BudgetRecord, isDeleted: Bool) {
        let nowMs = SyncFileNaming.currentUtcMillis()
        let baseRev = record.syncRevision
        let clock = nextLocalClock(nowMs: nowMs)
        if record.syncCreatedAtMs == 0 { record.syncCreatedAtMs = nowMs }
        record.syncUpdatedAtMs = nowMs
        record.syncHlc = clock.hlc
        record.syncRevision = baseRev + 1
        record.syncUpdatedByDeviceId = clock.deviceId
        record.isSoftDeleted = isDeleted
        record.deletedAtMs = isDeleted ? nowMs : nil
        upsertOutboxEntry(
            entityType: .budget,
            entityId: record.compositeKey,
            hlc: clock.hlc,
            revision: record.syncRevision,
            baseRevision: baseRev,
            isDeleted: isDeleted,
            nowMs: nowMs
        )
    }

    private func trackLocalChange(for record: LoanRecord, isDeleted: Bool) {
        let nowMs = SyncFileNaming.currentUtcMillis()
        let baseRev = record.syncRevision
        let clock = nextLocalClock(nowMs: nowMs)
        if record.syncCreatedAtMs == 0 { record.syncCreatedAtMs = nowMs }
        record.syncUpdatedAtMs = nowMs
        record.syncHlc = clock.hlc
        record.syncRevision = baseRev + 1
        record.syncUpdatedByDeviceId = clock.deviceId
        record.isSoftDeleted = isDeleted
        record.deletedAtMs = isDeleted ? nowMs : nil
        upsertOutboxEntry(
            entityType: .loan,
            entityId: record.uid,
            hlc: clock.hlc,
            revision: record.syncRevision,
            baseRevision: baseRev,
            isDeleted: isDeleted,
            nowMs: nowMs
        )
    }

    private func trackLocalChange(for record: RecurringRuleRecord, isDeleted: Bool) {
        let nowMs = SyncFileNaming.currentUtcMillis()
        let baseRev = record.syncRevision
        let clock = nextLocalClock(nowMs: nowMs)
        if record.syncCreatedAtMs == 0 { record.syncCreatedAtMs = nowMs }
        record.syncUpdatedAtMs = nowMs
        record.syncHlc = clock.hlc
        record.syncRevision = baseRev + 1
        record.syncUpdatedByDeviceId = clock.deviceId
        record.isSoftDeleted = isDeleted
        record.deletedAtMs = isDeleted ? nowMs : nil
        upsertOutboxEntry(
            entityType: .recurringRule,
            entityId: record.uid,
            hlc: clock.hlc,
            revision: record.syncRevision,
            baseRevision: baseRev,
            isDeleted: isDeleted,
            nowMs: nowMs
        )
    }

    // MARK: - 事务提交与查询

    func commitChanges(notifyLocalMutation: Bool) throws {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        refreshAll()
        if notifyLocalMutation && !isApplyingRemoteSync {
            onLocalDataMutated?()
        }
    }

    func saveAndRefresh() {
        do {
            try commitChanges(notifyLocalMutation: true)
        } catch {
            showToast("数据保存失败：\(error.localizedDescription)")
        }
    }

    func fetchTransaction(uid: String, includeDeleted: Bool = false) -> TransactionRecord? {
        if includeDeleted {
            let predicate = #Predicate<TransactionRecord> { $0.uid == uid }
            return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
        }
        let predicate = #Predicate<TransactionRecord> { $0.uid == uid && !$0.isSoftDeleted }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    func fetchLoan(uid: String, includeDeleted: Bool = false) -> LoanRecord? {
        if includeDeleted {
            let predicate = #Predicate<LoanRecord> { $0.uid == uid }
            return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
        }
        let predicate = #Predicate<LoanRecord> { $0.uid == uid && !$0.isSoftDeleted }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    func fetchBudget(compositeKey: String, includeDeleted: Bool = false) -> BudgetRecord? {
        if includeDeleted {
            let predicate = #Predicate<BudgetRecord> { $0.compositeKey == compositeKey }
            return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
        }
        let predicate = #Predicate<BudgetRecord> { $0.compositeKey == compositeKey && !$0.isSoftDeleted }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    func fetchRecurringRule(uid: String, includeDeleted: Bool = false) -> RecurringRuleRecord? {
        if includeDeleted {
            let predicate = #Predicate<RecurringRuleRecord> { $0.uid == uid }
            return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
        }
        let predicate = #Predicate<RecurringRuleRecord> { $0.uid == uid && !$0.isSoftDeleted }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }
}
