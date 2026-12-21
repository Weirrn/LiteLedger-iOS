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

/// 主业务数据仓储（@MainActor + SwiftData + 实时同步 Widget 快照）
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

    init(modelContext: ModelContext, preferences: PreferencesStore) {
        self.modelContext = modelContext
        self.preferences = preferences
        refreshAll()
    }

    func refreshAll() {
        do {
            let txDesc = FetchDescriptor<TransactionRecord>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
            let budgetDesc = FetchDescriptor<BudgetRecord>()
            let loanDesc = FetchDescriptor<LoanRecord>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
            let recDesc = FetchDescriptor<RecurringRuleRecord>(sortBy: [SortDescriptor(\.dayOfMonth, order: .forward)])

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
                    externalDedupKey: externalDedupKey,
                    tags: tags
                )
                modelContext.insert(expense)
                expenseUid = expense.uid
            }
            let baseDesc = !cleanMerchant.isEmpty ? cleanMerchant : cleanNote
            let advNote = baseDesc.isEmpty
                ? "替\(advanceCounterparty.trimmingCharacters(in: .whitespacesAndNewlines))垫付"
                : "\(baseDesc)（垫付）"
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
            preferences.lastExpenseCategoryId = categoryId
            saveAndRefresh()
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
            externalDedupKey: externalDedupKey,
            tags: tags
        )
        modelContext.insert(record)
        if type == .income {
            preferences.lastIncomeCategoryId = categoryId
        } else if type == .expense {
            preferences.lastExpenseCategoryId = categoryId
        }
        saveAndRefresh()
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
                modelContext.delete(existing)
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
        saveAndRefresh()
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
        saveAndRefresh()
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
        saveAndRefresh()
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
        saveAndRefresh()
    }

    func repayments(for loanUid: String) -> [TransactionSnapshot] {
        transactions.filter { $0.loanUid == loanUid && ($0.type == .lendRepay || $0.type == .borrowRepay) }
    }

    // MARK: - 安全删除与撤销

    func deleteTransactionSafely(uid: String, allowUndoToast: Bool = true) throws {
        guard let tx = fetchTransaction(uid: uid) else { return }
        let snapshot = tx.toSnapshot()

        switch tx.type {
        case .lendRepay, .borrowRepay:
            let loanUid = tx.loanUid
            let amount = tx.amountCents
            modelContext.delete(tx)
            if let loanUid, let loan = fetchLoan(uid: loanUid) {
                let restored = min(loan.principalCents, loan.remainingCents + amount)
                loan.remainingCents = restored
                loan.status = restored == 0 ? .settled : .open
            }
            saveAndRefresh()
            if allowUndoToast { showToast("已撤销归还记录") }

        case .lend, .borrow:
            if let loanUid = tx.loanUid, !repayments(for: loanUid).isEmpty {
                throw LedgerStoreError.cannotDeleteLoanWithRepayments
            }
            let loanUid = tx.loanUid
            modelContext.delete(tx)
            if let loanUid, let loan = fetchLoan(uid: loanUid) {
                modelContext.delete(loan)
            }
            saveAndRefresh()
            if allowUndoToast { showToast("已删除借还记录") }

        case .expense:
            let linkedRefunds = refunds(for: uid)
            if !linkedRefunds.isEmpty {
                throw LedgerStoreError.cannotDeleteExpenseWithRefunds(count: linkedRefunds.count)
            }
            modelContext.delete(tx)
            saveAndRefresh()
            if allowUndoToast { showToast("已删除账单", undo: .restore(snapshot)) }

        default:
            modelContext.delete(tx)
            saveAndRefresh()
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
            externalDedupKey: snapshot.externalDedupKey,
            tags: snapshot.tags
        )
        modelContext.insert(record)
        saveAndRefresh()
        showToast("已恢复账单")
    }

    // MARK: - 预算管理

    func upsertBudget(monthKey: String, categoryId: String?, monthlyLimitCents: Int64) {
        let key = BudgetRecord.makeCompositeKey(monthKey: monthKey, categoryId: categoryId)
        if monthlyLimitCents <= 0 {
            if let existing = fetchBudget(compositeKey: key) {
                modelContext.delete(existing)
                saveAndRefresh()
            }
            return
        }
        if let existing = fetchBudget(compositeKey: key) {
            existing.monthlyLimitCents = monthlyLimitCents
        } else {
            modelContext.insert(BudgetRecord(monthKey: monthKey, categoryId: categoryId, monthlyLimitCents: monthlyLimitCents))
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
            if let existing = fetchBudget(compositeKey: key) {
                existing.monthlyLimitCents = item.monthlyLimitCents
            } else {
                modelContext.insert(BudgetRecord(monthKey: targetKey, categoryId: item.categoryId, monthlyLimitCents: item.monthlyLimitCents))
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
            if let existing = fetchBudget(compositeKey: key) {
                if overwriteExisting && existing.monthlyLimitCents != item.monthlyLimitCents {
                    existing.monthlyLimitCents = item.monthlyLimitCents
                    appliedCount += 1
                } else if !overwriteExisting && existing.monthlyLimitCents <= 0 {
                    existing.monthlyLimitCents = item.monthlyLimitCents
                    appliedCount += 1
                }
            } else {
                modelContext.insert(BudgetRecord(monthKey: targetKey, categoryId: item.categoryId, monthlyLimitCents: item.monthlyLimitCents))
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
        if let uid, let existing = fetchRecurringRule(uid: uid) {
            existing.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.amountCents = amountCents
            existing.categoryId = categoryId
            existing.paymentMethod = paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.dayOfMonth = min(max(dayOfMonth, 1), 28)
            existing.isActive = isActive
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
        }
        saveAndRefresh()
    }

    func deleteRecurringRule(uid: String) {
        if let existing = fetchRecurringRule(uid: uid) {
            modelContext.delete(existing)
            saveAndRefresh()
        }
    }

    func toggleRecurringRule(uid: String, isActive: Bool) {
        if let existing = fetchRecurringRule(uid: uid) {
            existing.isActive = isActive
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
        rule.lastPostedMonth = monthKey
        saveAndRefresh()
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

    // MARK: - 演示数据与清空

    func loadDemoData() {
        SeedData.populate(into: self)
        showToast("已导入演示数据")
    }

    func clearAllData() {
        do {
            try modelContext.delete(model: TransactionRecord.self)
            try modelContext.delete(model: BudgetRecord.self)
            try modelContext.delete(model: LoanRecord.self)
            try modelContext.delete(model: RecurringRuleRecord.self)
            saveAndRefresh()
            showToast("已清空全部账本数据")
        } catch {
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

    // MARK: - Private Fetch Helpers

    func saveAndRefresh() {
        try? modelContext.save()
        refreshAll()
    }

    func fetchTransaction(uid: String) -> TransactionRecord? {
        let predicate = #Predicate<TransactionRecord> { $0.uid == uid }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    func fetchLoan(uid: String) -> LoanRecord? {
        let predicate = #Predicate<LoanRecord> { $0.uid == uid }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    func fetchBudget(compositeKey: String) -> BudgetRecord? {
        let predicate = #Predicate<BudgetRecord> { $0.compositeKey == compositeKey }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }

    func fetchRecurringRule(uid: String) -> RecurringRuleRecord? {
        let predicate = #Predicate<RecurringRuleRecord> { $0.uid == uid }
        return try? modelContext.fetch(FetchDescriptor(predicate: predicate)).first
    }
}
