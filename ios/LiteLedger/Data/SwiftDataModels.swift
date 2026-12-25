import Foundation
import SwiftData

@Model
final class TransactionRecord {
    @Attribute(.unique) var uid: String
    var typeRaw: String
    var cashFlowDirectionRaw: String
    var amountCents: Int64
    var categoryId: String
    var paymentMethod: String
    var fundingSource: String?
    var transactionContent: String = ""
    var merchant: String = ""
    var merchantNote: String
    var counterparty: String
    var loanUid: String?
    var parentTransactionUid: String?
    var timestamp: Date
    var sourceRaw: String
    var receiptLocalPath: String?
    var receiptSha256: String?
    var externalDedupKey: String?
    var tagsRaw: String = ""

    // 云同步元字段（全部带默认值以支持 SwiftData 轻量级自动迁移）
    var syncCreatedAtMs: Int64 = 0
    var syncUpdatedAtMs: Int64 = 0
    var syncHlc: String = ""
    var syncRevision: Int64 = 0
    var syncUpdatedByDeviceId: String = ""
    var isSoftDeleted: Bool = false
    var deletedAtMs: Int64? = nil
    var isPurgedFromTrash: Bool = false

    init(
        uid: String = UUID().uuidString,
        type: TransactionType,
        cashFlowDirection: CashFlowDirection? = nil,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String = "",
        fundingSource: String? = nil,
        transactionContent: String = "",
        merchant: String = "",
        merchantNote: String = "",
        counterparty: String = "",
        loanUid: String? = nil,
        parentTransactionUid: String? = nil,
        timestamp: Date = Date(),
        source: TransactionSource = .manual,
        receiptLocalPath: String? = nil,
        receiptSha256: String? = nil,
        externalDedupKey: String? = nil,
        tags: [String] = []
    ) {
        self.uid = uid
        self.typeRaw = type.rawValue
        self.cashFlowDirectionRaw = (cashFlowDirection ?? type.cashFlowDirection).rawValue
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.paymentMethod = paymentMethod
        self.fundingSource = fundingSource
        self.transactionContent = transactionContent
        self.merchant = merchant
        self.merchantNote = merchantNote
        self.counterparty = counterparty
        self.loanUid = loanUid
        self.parentTransactionUid = parentTransactionUid
        self.timestamp = timestamp
        self.sourceRaw = source.rawValue
        self.receiptLocalPath = receiptLocalPath
        self.receiptSha256 = receiptSha256
        self.externalDedupKey = externalDedupKey
        self.tagsRaw = Self.encodeTags(tags)
    }

    var type: TransactionType {
        get { TransactionType(rawValue: typeRaw) ?? .expense }
        set {
            typeRaw = newValue.rawValue
            cashFlowDirectionRaw = newValue.cashFlowDirection.rawValue
        }
    }

    var cashFlowDirection: CashFlowDirection {
        get { CashFlowDirection(rawValue: cashFlowDirectionRaw) ?? type.cashFlowDirection }
        set { cashFlowDirectionRaw = newValue.rawValue }
    }

    var source: TransactionSource {
        get { TransactionSource(rawValue: sourceRaw) ?? .manual }
        set { sourceRaw = newValue.rawValue }
    }

    var tags: [String] {
        get { Self.decodeTags(tagsRaw) }
        set { tagsRaw = Self.encodeTags(newValue) }
    }

    static func encodeTags(_ tags: [String]) -> String {
        let cleaned = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty,
              let data = try? JSONEncoder().encode(cleaned),
              let json = String(data: data, encoding: .utf8)
        else { return "" }
        return json
    }

    static func decodeTags(_ raw: String) -> [String] {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return decoded
    }

    func toSnapshot() -> TransactionSnapshot {
        let payment = PaymentMethodDefaults.split(paymentMethod, source: fundingSource)
        return TransactionSnapshot(
            uid: uid,
            type: type,
            cashFlowDirection: cashFlowDirection,
            amountCents: amountCents,
            categoryId: categoryId,
            paymentMethod: payment.method,
            fundingSource: payment.source,
            transactionContent: transactionContent,
            merchant: merchant,
            merchantNote: merchantNote,
            counterparty: counterparty,
            loanUid: loanUid,
            parentTransactionUid: parentTransactionUid,
            timestamp: timestamp,
            source: source,
            receiptLocalPath: receiptLocalPath,
            receiptSha256: receiptSha256,
            externalDedupKey: externalDedupKey,
            tags: tags
        )
    }
}

@Model
final class BudgetRecord {
    @Attribute(.unique) var compositeKey: String
    var monthKey: String
    var categoryId: String?
    var monthlyLimitCents: Int64

    // 云同步元字段
    var syncCreatedAtMs: Int64 = 0
    var syncUpdatedAtMs: Int64 = 0
    var syncHlc: String = ""
    var syncRevision: Int64 = 0
    var syncUpdatedByDeviceId: String = ""
    var isSoftDeleted: Bool = false
    var deletedAtMs: Int64? = nil

    init(monthKey: String, categoryId: String?, monthlyLimitCents: Int64) {
        self.monthKey = monthKey
        self.categoryId = categoryId
        self.monthlyLimitCents = monthlyLimitCents
        self.compositeKey = BudgetRecord.makeCompositeKey(monthKey: monthKey, categoryId: categoryId)
    }

    static func makeCompositeKey(monthKey: String, categoryId: String?) -> String {
        "\(monthKey)::\(categoryId ?? "ALL")"
    }

    func toSnapshot() -> BudgetSnapshot {
        BudgetSnapshot(
            compositeKey: compositeKey,
            monthKey: monthKey,
            categoryId: categoryId,
            monthlyLimitCents: monthlyLimitCents
        )
    }
}

@Model
final class LoanRecord {
    @Attribute(.unique) var uid: String
    var directionRaw: String
    var counterparty: String
    var principalCents: Int64
    var remainingCents: Int64
    var createdAt: Date
    var dueAt: Date?
    var note: String
    var paymentMethod: String
    var linkedExpenseUid: String?
    var statusRaw: String

    // 云同步元字段
    var syncCreatedAtMs: Int64 = 0
    var syncUpdatedAtMs: Int64 = 0
    var syncHlc: String = ""
    var syncRevision: Int64 = 0
    var syncUpdatedByDeviceId: String = ""
    var isSoftDeleted: Bool = false
    var deletedAtMs: Int64? = nil

    init(
        uid: String = UUID().uuidString,
        direction: LoanDirection,
        counterparty: String,
        principalCents: Int64,
        remainingCents: Int64? = nil,
        createdAt: Date = Date(),
        dueAt: Date? = nil,
        note: String = "",
        paymentMethod: String = "",
        linkedExpenseUid: String? = nil,
        status: LoanStatus = .open
    ) {
        self.uid = uid
        self.directionRaw = direction.rawValue
        self.counterparty = counterparty
        self.principalCents = principalCents
        self.remainingCents = remainingCents ?? principalCents
        self.createdAt = createdAt
        self.dueAt = dueAt
        self.note = note
        self.paymentMethod = paymentMethod
        self.linkedExpenseUid = linkedExpenseUid
        self.statusRaw = status.rawValue
    }

    var direction: LoanDirection {
        get { LoanDirection(rawValue: directionRaw) ?? .lend }
        set { directionRaw = newValue.rawValue }
    }

    var status: LoanStatus {
        get { LoanStatus(rawValue: statusRaw) ?? .open }
        set { statusRaw = newValue.rawValue }
    }

    func toSnapshot() -> LoanSnapshot {
        LoanSnapshot(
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
    }
}

@Model
final class RecurringRuleRecord {
    @Attribute(.unique) var uid: String
    var title: String
    var amountCents: Int64
    var categoryId: String
    var paymentMethod: String
    var fundingSource: String? = nil
    var note: String = ""
    var cycleRaw: String = "MONTHLY"
    var dayOfMonth: Int
    var anchorMonth: Int = 1
    var anchorWeekday: Int = 2
    var autoPostModeRaw: String = "CONFIRM"
    var reminderDaysBefore: Int = 1
    var isActive: Bool
    var lastPostedMonth: String?
    var lastHandledPeriodKey: String? = nil

    // 云同步元字段
    var syncCreatedAtMs: Int64 = 0
    var syncUpdatedAtMs: Int64 = 0
    var syncHlc: String = ""
    var syncRevision: Int64 = 0
    var syncUpdatedByDeviceId: String = ""
    var isSoftDeleted: Bool = false
    var deletedAtMs: Int64? = nil

    init(
        uid: String = UUID().uuidString,
        title: String,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String = "",
        fundingSource: String? = nil,
        note: String = "",
        cycle: RecurringCycle = .monthly,
        dayOfMonth: Int = 1,
        anchorMonth: Int = 1,
        anchorWeekday: Int = 2,
        autoPostMode: RecurringAutoPostMode = .confirm,
        reminderDaysBefore: Int = 1,
        isActive: Bool = true,
        lastPostedMonth: String? = nil,
        lastHandledPeriodKey: String? = nil
    ) {
        self.uid = uid
        self.title = title
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.paymentMethod = paymentMethod
        self.fundingSource = fundingSource
        self.note = note
        self.cycleRaw = cycle.rawValue
        self.dayOfMonth = min(max(dayOfMonth, 1), 31)
        self.anchorMonth = min(max(anchorMonth, 1), 12)
        self.anchorWeekday = min(max(anchorWeekday, 1), 7)
        self.autoPostModeRaw = autoPostMode.rawValue
        self.reminderDaysBefore = reminderDaysBefore
        self.isActive = isActive
        self.lastPostedMonth = lastPostedMonth
        self.lastHandledPeriodKey = lastHandledPeriodKey ?? lastPostedMonth
    }

    var cycle: RecurringCycle {
        get { RecurringCycle(rawValue: cycleRaw) ?? .monthly }
        set { cycleRaw = newValue.rawValue }
    }

    var autoPostMode: RecurringAutoPostMode {
        get { RecurringAutoPostMode(rawValue: autoPostModeRaw) ?? .confirm }
        set { autoPostModeRaw = newValue.rawValue }
    }

    func toSnapshot() -> RecurringRuleSnapshot {
        let payment = PaymentMethodDefaults.split(paymentMethod, source: fundingSource)
        return RecurringRuleSnapshot(
            uid: uid,
            title: title,
            amountCents: amountCents,
            categoryId: categoryId,
            paymentMethod: payment.method,
            fundingSource: payment.source,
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
    }
}

/// 到期自动生成的周期账单待确认记录（独立于正式流水表，未确认前不计入预算与统计）
@Model
final class PendingRecurringRecord {
    @Attribute(.unique) var uid: String
    var ruleUid: String
    var periodKey: String
    var scheduledDate: Date
    var title: String
    var amountCents: Int64
    var categoryId: String
    var paymentMethod: String
    var fundingSource: String? = nil
    var note: String = ""
    var cycleRaw: String = "MONTHLY"
    var statusRaw: String = "PENDING"
    var postedTransactionUid: String? = nil
    var createdAt: Date = Date()

    init(
        ruleUid: String,
        periodKey: String,
        scheduledDate: Date,
        title: String,
        amountCents: Int64,
        categoryId: String,
        paymentMethod: String = "",
        fundingSource: String? = nil,
        note: String = "",
        cycle: RecurringCycle = .monthly,
        status: PendingRecurringStatus = .pending,
        postedTransactionUid: String? = nil,
        createdAt: Date = Date()
    ) {
        self.uid = Self.makeUid(ruleUid: ruleUid, periodKey: periodKey)
        self.ruleUid = ruleUid
        self.periodKey = periodKey
        self.scheduledDate = scheduledDate
        self.title = title
        self.amountCents = amountCents
        self.categoryId = categoryId
        self.paymentMethod = paymentMethod
        self.fundingSource = fundingSource
        self.note = note
        self.cycleRaw = cycle.rawValue
        self.statusRaw = status.rawValue
        self.postedTransactionUid = postedTransactionUid
        self.createdAt = createdAt
    }

    static func makeUid(ruleUid: String, periodKey: String) -> String {
        "\(ruleUid)::\(periodKey)"
    }

    var cycle: RecurringCycle {
        get { RecurringCycle(rawValue: cycleRaw) ?? .monthly }
        set { cycleRaw = newValue.rawValue }
    }

    var status: PendingRecurringStatus {
        get { PendingRecurringStatus(rawValue: statusRaw) ?? .pending }
        set { statusRaw = newValue.rawValue }
    }

    func toSnapshot() -> PendingRecurringSnapshot {
        let payment = PaymentMethodDefaults.split(paymentMethod, source: fundingSource)
        return PendingRecurringSnapshot(
            uid: uid,
            ruleUid: ruleUid,
            periodKey: periodKey,
            scheduledDate: scheduledDate,
            title: title,
            amountCents: amountCents,
            categoryId: categoryId,
            paymentMethod: payment.method,
            fundingSource: payment.source,
            note: note,
            cycle: cycle,
            status: status,
            postedTransactionUid: postedTransactionUid,
            createdAt: createdAt
        )
    }
}
