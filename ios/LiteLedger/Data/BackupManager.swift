import Foundation
import SwiftData

struct BackupPreview: Sendable {
    let schemaVersion: Int
    let exportedAt: Date
    let transactionCount: Int
    let loanCount: Int
    let budgetCount: Int
    let recurringCount: Int
    let customCategoryCount: Int
    let legacyFoodCount: Int
    let legacyBankCardCount: Int
    let legacyWalletCount: Int

    var hasLegacyMappings: Bool {
        legacyFoodCount > 0 || legacyBankCardCount > 0 || legacyWalletCount > 0
    }
}

struct ImportedMigrationNotice: Identifiable, Sendable {
    let id = UUID()
    let transactionUid: String
    let title: String
    let amountCents: Int64
    let timestamp: Date
    let mappedCategoryId: String
    let mappedPaymentMethod: String
    let reasons: [String]
}

struct BackupImportResult: Sendable {
    let addedTransactions: Int
    let skippedTransactions: Int
    let addedLoans: Int
    let skippedLoans: Int
    let upsertedBudgets: Int
    let addedRecurringRules: Int
    let importedCustomCategories: [CustomCategoryDef]
    let importedPaymentMethods: [String]
    let importedQuickTemplates: [QuickTemplateDef]
    let migratedItems: [ImportedMigrationNotice]
}

enum BackupError: LocalizedError {
    case invalidFormat(String)

    var errorDescription: String? {
        switch self {
        case .invalidFormat(let msg): return msg
        }
    }
}

/// 兼容 Android 端 LiteLedger JSON Schema v4 的完整备份与幂等恢复管理器
enum BackupManager {
    static let schemaVersion = 4

    struct LegacyMappingOutcome: Sendable {
        let mappedValue: String
        let reason: String?
    }

    static func migrateLegacyCategoryId(_ raw: String) -> LegacyMappingOutcome {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch cleaned {
        case "food":
            return LegacyMappingOutcome(
                mappedValue: "food_takeout",
                reason: "原「餐饮」已默认归为「外购」，如为自己做饭可改为「自做」"
            )
        case "":
            return LegacyMappingOutcome(mappedValue: "other", reason: nil)
        default:
            return LegacyMappingOutcome(mappedValue: cleaned, reason: nil)
        }
    }

    static func migrateLegacyPaymentMethod(_ raw: String) -> LegacyMappingOutcome {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch cleaned {
        case "微信支付":
            return LegacyMappingOutcome(mappedValue: "零钱", reason: "原「微信支付」已映射为「零钱」")
        case "支付宝":
            return LegacyMappingOutcome(mappedValue: "余额宝", reason: "原「支付宝」已映射为「余额宝」")
        case "银行卡":
            return LegacyMappingOutcome(mappedValue: "储蓄卡", reason: "原「银行卡」已默认归为「储蓄卡」，若是信用卡请手动修改")
        default:
            return LegacyMappingOutcome(mappedValue: cleaned, reason: nil)
        }
    }

    // MARK: - Codable Payload (严格匹配 Android BackupManager.kt JSON 结构)

    private struct BackupPayload: Codable {
        let app: String
        let schemaVersion: Int
        let exportedAt: Int64
        let customCategories: [CustomCategoryDef]?
        let customPaymentMethods: [String]?
        let customTemplates: [QuickTemplateDef]?
        let loans: [LoanDTO]?
        let transactions: [TransactionDTO]?
        let budgets: [BudgetDTO]?
        let recurringRules: [RecurringRuleDTO]?
    }

    private struct LoanDTO: Codable {
        let uid: String?
        let direction: String?
        let counterparty: String?
        let principalCents: Int64?
        let remainingCents: Int64?
        let createdTimestamp: Int64?
        let dueTimestamp: Int64?
        let note: String?
        let paymentMethod: String?
        let linkedExpenseUid: String?
        let status: String?
    }

    private struct TransactionDTO: Codable {
        let uid: String?
        let type: String?
        let cashFlowDirection: String?
        let amountCents: Int64?
        let categoryId: String?
        let paymentMethod: String?
        let merchant: String?
        let merchantNote: String?
        let counterparty: String?
        let loanUid: String?
        let parentTransactionUid: String?
        let timestamp: Int64?
        let source: String?
        let externalDedupKey: String?
        let tags: [String]?
    }

    private struct BudgetDTO: Codable {
        let categoryId: String?
        let monthlyLimitCents: Int64?
        let monthKey: String?
    }

    private struct RecurringRuleDTO: Codable {
        let uid: String?
        let title: String?
        let amountCents: Int64?
        let categoryId: String?
        let paymentMethod: String?
        let dayOfMonth: Int?
        let isActive: Bool?
        let lastPostedMonth: String?
    }

    static func buildBackupJson(
        transactions: [TransactionSnapshot],
        loans: [LoanSnapshot],
        budgets: [BudgetSnapshot],
        recurringRules: [RecurringRuleSnapshot],
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        quickTemplates: [QuickTemplateDef],
        now: Date = Date()
    ) throws -> String {
        let payload = BackupPayload(
            app: "LiteLedger",
            schemaVersion: schemaVersion,
            exportedAt: toMillis(now),
            customCategories: customCategories,
            customPaymentMethods: paymentMethods,
            customTemplates: quickTemplates,
            loans: loans.map {
                LoanDTO(
                    uid: $0.uid,
                    direction: $0.direction.rawValue,
                    counterparty: $0.counterparty,
                    principalCents: $0.principalCents,
                    remainingCents: $0.remainingCents,
                    createdTimestamp: toMillis($0.createdAt),
                    dueTimestamp: $0.dueAt.map(toMillis),
                    note: $0.note,
                    paymentMethod: $0.paymentMethod,
                    linkedExpenseUid: $0.linkedExpenseUid,
                    status: $0.status.rawValue
                )
            },
            transactions: transactions.map {
                TransactionDTO(
                    uid: $0.uid,
                    type: $0.type.rawValue,
                    cashFlowDirection: $0.cashFlowDirection.rawValue,
                    amountCents: $0.amountCents,
                    categoryId: $0.categoryId,
                    paymentMethod: $0.paymentMethod,
                    merchant: $0.merchant.isEmpty ? nil : $0.merchant,
                    merchantNote: $0.merchantNote,
                    counterparty: $0.counterparty,
                    loanUid: $0.loanUid,
                    parentTransactionUid: $0.parentTransactionUid,
                    timestamp: toMillis($0.timestamp),
                    source: $0.source.rawValue,
                    externalDedupKey: $0.externalDedupKey,
                    tags: $0.tags.isEmpty ? nil : $0.tags
                )
            },
            budgets: budgets.map {
                BudgetDTO(
                    categoryId: $0.categoryId,
                    monthlyLimitCents: $0.monthlyLimitCents,
                    monthKey: $0.monthKey
                )
            },
            recurringRules: recurringRules.map {
                RecurringRuleDTO(
                    uid: $0.uid,
                    title: $0.title,
                    amountCents: $0.amountCents,
                    categoryId: $0.categoryId,
                    paymentMethod: $0.paymentMethod,
                    dayOfMonth: $0.dayOfMonth,
                    isActive: $0.isActive,
                    lastPostedMonth: $0.lastPostedMonth
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        guard let str = String(data: data, encoding: .utf8) else {
            throw BackupError.invalidFormat("JSON 编码失败")
        }
        return str
    }

    static func parsePreview(jsonText: String) throws -> BackupPreview {
        let payload = try decodePayload(jsonText)
        var legacyFood = 0
        var legacyBank = 0
        var legacyWallet = 0

        for tx in payload.transactions ?? [] {
            if tx.categoryId == "food" { legacyFood += 1 }
            switch tx.paymentMethod?.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "银行卡": legacyBank += 1
            case "微信支付", "支付宝": legacyWallet += 1
            default: break
            }
        }
        for b in payload.budgets ?? [] where b.categoryId == "food" {
            legacyFood += 1
        }
        for r in payload.recurringRules ?? [] {
            if r.categoryId == "food" { legacyFood += 1 }
            switch r.paymentMethod?.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "银行卡": legacyBank += 1
            case "微信支付", "支付宝": legacyWallet += 1
            default: break
            }
        }
        for l in payload.loans ?? [] {
            switch l.paymentMethod?.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "银行卡": legacyBank += 1
            case "微信支付", "支付宝": legacyWallet += 1
            default: break
            }
        }

        return BackupPreview(
            schemaVersion: payload.schemaVersion,
            exportedAt: fromMillis(payload.exportedAt),
            transactionCount: payload.transactions?.count ?? 0,
            loanCount: payload.loans?.count ?? 0,
            budgetCount: payload.budgets?.count ?? 0,
            recurringCount: payload.recurringRules?.count ?? 0,
            customCategoryCount: payload.customCategories?.count ?? 0,
            legacyFoodCount: legacyFood,
            legacyBankCardCount: legacyBank,
            legacyWalletCount: legacyWallet
        )
    }

    @MainActor
    static func importIdempotently(jsonText: String, into store: LedgerStore) throws -> BackupImportResult {
        let payload = try decodePayload(jsonText)

        let importedCats = payload.customCategories ?? []
        let importedPayMethods = payload.customPaymentMethods ?? []
        let importedTemplates = payload.customTemplates ?? []

        store.preferences.mergeCustomCategories(importedCats)
        store.preferences.mergePaymentMethods(importedPayMethods)
        store.preferences.mergeQuickTemplates(importedTemplates)

        var addedLoans = 0
        var skippedLoans = 0
        for dto in payload.loans ?? [] {
            let uid = (dto.uid?.isEmpty == false) ? dto.uid! : UUID().uuidString
            if store.fetchLoan(uid: uid) != nil {
                skippedLoans += 1
                continue
            }
            let pay = migrateLegacyPaymentMethod(dto.paymentMethod ?? "")
            let direction = LoanDirection(rawValue: dto.direction ?? "LEND") ?? .lend
            let status = LoanStatus(rawValue: dto.status ?? "OPEN") ?? .open
            let record = LoanRecord(
                uid: uid,
                direction: direction,
                counterparty: dto.counterparty ?? "未命名",
                principalCents: dto.principalCents ?? 0,
                remainingCents: dto.remainingCents ?? 0,
                createdAt: fromMillis(dto.createdTimestamp ?? toMillis(Date())),
                dueAt: dto.dueTimestamp.map(fromMillis),
                note: dto.note ?? "",
                paymentMethod: pay.mappedValue,
                linkedExpenseUid: dto.linkedExpenseUid,
                status: status
            )
            store.modelContext.insert(record)
            addedLoans += 1
        }

        var addedTx = 0
        var skippedTx = 0
        var notices: [ImportedMigrationNotice] = []

        let orderedTxs = (payload.transactions ?? []).sorted { lhs, rhs in
            let lChild = (lhs.parentTransactionUid?.isEmpty == false) ? 1 : 0
            let rChild = (rhs.parentTransactionUid?.isEmpty == false) ? 1 : 0
            return lChild < rChild
        }

        for dto in orderedTxs {
            let uid = (dto.uid?.isEmpty == false) ? dto.uid! : UUID().uuidString
            if store.fetchTransaction(uid: uid) != nil {
                skippedTx += 1
                continue
            }
            let rawType = dto.type ?? TransactionType.expense.rawValue
            if rawType == "TRANSFER" {
                skippedTx += 1
                continue
            }
            let normalizedType: TransactionType = rawType == "INVEST"
                ? .expense
                : (TransactionType(rawValue: rawType) ?? .expense)

            let cat = migrateLegacyCategoryId(dto.categoryId ?? "other")
            let pay = migrateLegacyPaymentMethod(dto.paymentMethod ?? "")
            let amount = dto.amountCents ?? 0
            let ts = fromMillis(dto.timestamp ?? toMillis(Date()))
            let note = dto.merchantNote ?? ""

            let record = TransactionRecord(
                uid: uid,
                type: normalizedType,
                cashFlowDirection: rawType == "INVEST" ? .out : (CashFlowDirection(rawValue: dto.cashFlowDirection ?? "") ?? normalizedType.cashFlowDirection),
                amountCents: amount,
                categoryId: cat.mappedValue,
                paymentMethod: pay.mappedValue,
                merchant: dto.merchant ?? "",
                merchantNote: note,
                counterparty: dto.counterparty ?? "",
                loanUid: dto.loanUid,
                parentTransactionUid: dto.parentTransactionUid,
                timestamp: ts,
                source: TransactionSource(rawValue: dto.source ?? "") ?? .import,
                externalDedupKey: dto.externalDedupKey,
                tags: dto.tags ?? []
            )
            store.modelContext.insert(record)
            addedTx += 1

            let reasons = [cat.reason, pay.reason].compactMap { $0 }
            if !reasons.isEmpty {
                let title = note.isEmpty ? CategoryCatalog.byId(cat.mappedValue, custom: store.preferences.customCategories).name : note
                notices.append(
                    ImportedMigrationNotice(
                        transactionUid: uid,
                        title: title,
                        amountCents: amount,
                        timestamp: ts,
                        mappedCategoryId: cat.mappedValue,
                        mappedPaymentMethod: pay.mappedValue,
                        reasons: reasons
                    )
                )
            }
        }

        var upsertedBudgets = 0
        let explicitFoodMonths = Set((payload.budgets ?? []).filter { $0.categoryId == "food_takeout" }.compactMap(\.monthKey))
        for dto in payload.budgets ?? [] {
            guard let monthKey = dto.monthKey, !monthKey.isEmpty,
                  let limit = dto.monthlyLimitCents, limit > 0 else { continue }
            if dto.categoryId == "food" && explicitFoodMonths.contains(monthKey) { continue }
            let mappedCat: String? = dto.categoryId.map { migrateLegacyCategoryId($0).mappedValue }
            let key = BudgetRecord.makeCompositeKey(monthKey: monthKey, categoryId: mappedCat)
            if let existing = store.fetchBudget(compositeKey: key) {
                existing.monthlyLimitCents = limit
            } else {
                store.modelContext.insert(BudgetRecord(monthKey: monthKey, categoryId: mappedCat, monthlyLimitCents: limit))
            }
            upsertedBudgets += 1
        }

        var addedRecurring = 0
        for dto in payload.recurringRules ?? [] {
            let uid = (dto.uid?.isEmpty == false) ? dto.uid! : UUID().uuidString
            if store.fetchRecurringRule(uid: uid) != nil { continue }
            let cat = migrateLegacyCategoryId(dto.categoryId ?? "other")
            let pay = migrateLegacyPaymentMethod(dto.paymentMethod ?? "")
            let rule = RecurringRuleRecord(
                uid: uid,
                title: dto.title ?? "周期账单",
                amountCents: dto.amountCents ?? 0,
                categoryId: cat.mappedValue,
                paymentMethod: pay.mappedValue,
                dayOfMonth: dto.dayOfMonth ?? 1,
                isActive: dto.isActive ?? true,
                lastPostedMonth: dto.lastPostedMonth
            )
            store.modelContext.insert(rule)
            addedRecurring += 1
        }

        store.saveAndRefresh()

        return BackupImportResult(
            addedTransactions: addedTx,
            skippedTransactions: skippedTx,
            addedLoans: addedLoans,
            skippedLoans: skippedLoans,
            upsertedBudgets: upsertedBudgets,
            addedRecurringRules: addedRecurring,
            importedCustomCategories: importedCats,
            importedPaymentMethods: importedPayMethods,
            importedQuickTemplates: importedTemplates,
            migratedItems: notices
        )
    }

    private static func decodePayload(_ jsonText: String) throws -> BackupPayload {
        guard let data = jsonText.data(using: .utf8) else {
            throw BackupError.invalidFormat("备份文件内容无法读取")
        }
        let payload: BackupPayload
        do {
            payload = try JSONDecoder().decode(BackupPayload.self, from: data)
        } catch {
            throw BackupError.invalidFormat("备份文件解析失败：JSON 格式错误")
        }
        guard payload.app == "LiteLedger" else {
            throw BackupError.invalidFormat("不是有效的轻记 LiteLedger JSON 备份文件")
        }
        return payload
    }

    private static func toMillis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    private static func fromMillis(_ ms: Int64) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }
}
