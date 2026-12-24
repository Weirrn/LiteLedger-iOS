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
            return "「\(title)」本月（\(monthKey)）已入账，无需重复记录"
        }
    }
}

struct ToastUndoMessage: Identifiable, Equatable {
    let id = UUID()
    let message: String
    enum Undo: Equatable {
        case restore(TransactionSnapshot)
        case remove(TransactionSnapshot)
    }

    let undo: Undo?
}

/// 主业务数据仓储（@MainActor + SwiftData + 软删除 + 原子同步 Outbox + 实时同步 Widget 快照）
@MainActor
@Observable
final class LedgerStore {
    let modelContext: ModelContext
    let preferences: PreferencesStore

    var transactions: [TransactionSnapshot] = []
    var budgets: [BudgetSnapshot] = []
    var loans: [LoanSnapshot] = []
    var recurringRules: [RecurringRuleSnapshot] = []

    var toastMessage: ToastUndoMessage?

    /// 远端同步写入保护标志（为 true 时禁止产生 Outbox 与触发本地变更回调，杜绝循环同步）
    private(set) var isApplyingRemoteSync: Bool = false
    /// 本地业务数据提交成功后的调度通知钩子（供 SyncScheduler 订阅）
    var onLocalDataMutated: (() -> Void)?

    /// 检测当前容器是否注册了云同步元表（兼容仅注册 4 张业务表的历史内存单测）
    var supportsSyncMetadata: Bool {
        modelContext.container.schema.entities.contains { $0.name == "SyncPendingChangeRecord" }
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
            budgets = try modelContext.fetch(budgetDesc).map { $0.toSnapshot() }
            loans = try modelContext.fetch(loanDesc)
                .map { $0.toSnapshot() }
                .sorted { lhs, rhs in
                    if lhs.status != rhs.status { return lhs.status == .open }
                    return lhs.createdAt > rhs.createdAt
                }
            recurringRules = try modelContext.fetch(recDesc).map { $0.toSnapshot() }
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
        let sha256 = ReceiptPhotoStore.sha256Hex(for: receiptLocalPath)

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
        target.receiptSha256 = ReceiptPhotoStore.sha256Hex(for: receiptLocalPath)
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
            if allowUndoToast { showToast("已删除账单", undo: .restore(snapshot)) }

        default:
            trackLocalChange(for: tx, isDeleted: true)
            try commitChanges(notifyLocalMutation: true)
            if allowUndoToast { showToast("已删除账单", undo: .restore(snapshot)) }
        }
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
                showToast("已撤销记账")
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    private func restoreDeletedTransaction(_ snapshot: TransactionSnapshot) {
        let sha256 = ReceiptPhotoStore.sha256Hex(for: snapshot.receiptLocalPath)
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

    // MARK: - 周期账单

    func upsertRecurringRule(
        uid: String? = nil,
        title: String,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String,
        dayOfMonth: Int,
        isActive: Bool = true
    ) throws {
        guard amountCents > 0 else { throw LedgerStoreError.invalidAmount }
        if let uid, let existing = fetchRecurringRule(uid: uid, includeDeleted: true) {
            existing.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.amountCents = amountCents
            existing.categoryId = categoryId
            existing.paymentMethod = paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.dayOfMonth = min(max(dayOfMonth, 1), 28)
            existing.isActive = isActive
            trackLocalChange(for: existing, isDeleted: false)
        } else {
            let rule = RecurringRuleRecord(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                amountCents: amountCents,
                categoryId: categoryId,
                paymentMethod: paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines),
                dayOfMonth: dayOfMonth,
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

    func postRecurringRule(uid: String, now: Date = Date()) throws {
        guard let rule = fetchRecurringRule(uid: uid) else {
            throw LedgerStoreError.recordNotFound("周期账单规则")
        }
        let monthKey = Formatters.formatMonthKey(date: now)
        let dedupKey = "recurring:\(rule.uid):\(monthKey)"
        if rule.lastPostedMonth == monthKey || transactions.contains(where: { $0.externalDedupKey == dedupKey }) {
            throw LedgerStoreError.recurringAlreadyPosted(title: rule.title, monthKey: monthKey)
        }
        let tx = TransactionRecord(
            type: .expense,
            amountCents: rule.amountCents,
            categoryId: rule.categoryId,
            paymentMethod: rule.paymentMethod,
            transactionContent: rule.title,
            merchantNote: "",
            timestamp: now,
            source: .recurring,
            externalDedupKey: dedupKey
        )
        modelContext.insert(tx)
        trackLocalChange(for: tx, isDeleted: false)
        rule.lastPostedMonth = monthKey
        trackLocalChange(for: rule, isDeleted: false)
        try commitChanges(notifyLocalMutation: true)
    }

    func autoPostDueRecurringRulesIfNeeded(now: Date = Date()) {
        guard preferences.recurringAutoPost else { return }
        let cal = Calendar.current
        let todayDay = cal.component(.day, from: now)
        let monthKey = Formatters.formatMonthKey(date: now, calendar: cal)
        var postedCount = 0
        for rule in recurringRules where rule.isActive && rule.dayOfMonth <= todayDay && rule.lastPostedMonth != monthKey {
            if (try? postRecurringRule(uid: rule.uid, now: now)) != nil {
                postedCount += 1
            }
        }
        if postedCount > 0 {
            showToast("已自动入账 \(postedCount) 笔到期周期账单")
        }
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
        dayOfMonth: Int,
        isActive: Bool,
        lastPostedMonth: String?
    ) -> Bool {
        if let existing = fetchRecurringRule(uid: uid, includeDeleted: true) {
            guard existing.isSoftDeleted else { return false }
            existing.title = title
            existing.amountCents = amountCents
            existing.categoryId = categoryId
            existing.paymentMethod = paymentMethod
            existing.dayOfMonth = min(max(dayOfMonth, 1), 28)
            existing.isActive = isActive
            existing.lastPostedMonth = lastPostedMonth
            trackLocalChange(for: existing, isDeleted: false)
            return true
        }
        let rule = RecurringRuleRecord(
            uid: uid,
            title: title,
            amountCents: amountCents,
            categoryId: categoryId,
            paymentMethod: paymentMethod,
            dayOfMonth: dayOfMonth,
            isActive: isActive,
            lastPostedMonth: lastPostedMonth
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
            for item in activeTxs { trackLocalChange(for: item, isDeleted: true) }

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
