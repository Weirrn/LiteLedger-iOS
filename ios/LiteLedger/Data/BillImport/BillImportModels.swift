import Foundation
import SwiftUI

enum BillPlatform: String, CaseIterable, Identifiable, Sendable {
    case wechat = "WECHAT"
    case alipayCashbook = "ALIPAY_CASHBOOK"
    case alipayTrade = "ALIPAY_TRADE"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wechat: return "微信支付账单"
        case .alipayCashbook: return "支付宝记账本"
        case .alipayTrade: return "支付宝交易明细"
        }
    }

    var shortName: String {
        switch self {
        case .wechat: return "微信"
        case .alipayCashbook, .alipayTrade: return "支付宝"
        }
    }

    var sfSymbol: String {
        switch self {
        case .wechat: return "message.fill"
        case .alipayCashbook, .alipayTrade: return "creditcard.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .wechat: return Color(red: 0.03, green: 0.72, blue: 0.35)
        case .alipayCashbook, .alipayTrade: return Color(red: 0.09, green: 0.48, blue: 0.96)
        }
    }
}

struct BillRawField: Identifiable, Hashable, Sendable {
    let key: String
    let value: String
    var id: String { "\(key)::\(value)" }
}

struct ParsedBillRecord: Sendable {
    let platform: BillPlatform
    let sourceFileName: String
    let timestamp: Date
    let type: TransactionType
    let amountCents: Int64
    let rawCategory: String
    let rawMerchant: String
    let cleanedTitle: String
    let note: String
    let rawPaymentMethod: String
    let transactionId: String?
    let isNeutral: Bool
    let isRefund: Bool
    let stableFingerprint: String
    let rawFields: [BillRawField]
}

struct BillImportFileSummary: Identifiable, Sendable {
    let id = UUID()
    let fileName: String
    let platform: BillPlatform
    let recordCount: Int
    let startDate: Date?
    let endDate: Date?
}

struct ImportedBillDraft: Identifiable, Sendable {
    let id: UUID
    let platform: BillPlatform
    let sourceFileName: String
    var timestamp: Date
    var type: TransactionType
    var amountCents: Int64
    var categoryId: String
    var paymentMethod: String
    let rawPaymentMethod: String
    var title: String
    let merchantGroupKey: String
    var note: String
    let rawCategory: String
    let transactionId: String?
    let externalDedupKey: String?
    let isNeutral: Bool
    let isRefund: Bool
    var duplicateMatches: [DuplicateMatchInfo]
    var isDuplicateWithinBatch: Bool
    var isSelected: Bool
    var categoryMatchedByRule: Bool
    let rawFields: [BillRawField]

    var isDuplicate: Bool {
        !duplicateMatches.isEmpty || isDuplicateWithinBatch
    }

    var needsReview: Bool {
        guard !isNeutral && !isDuplicate else { return false }
        return !categoryMatchedByRule || categoryId == "other" || isRefund
    }

    var merchantNoteForSaving: String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty { return cleanNote }
        if cleanNote.isEmpty || cleanNote == cleanTitle { return cleanTitle }
        return "\(cleanTitle) · \(cleanNote)"
    }
}

enum BillImportFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "ALL"
    case needsReview = "REVIEW"
    case duplicates = "DUPLICATES"
    case neutral = "NEUTRAL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .needsReview: return "待确认"
        case .duplicates: return "重复"
        case .neutral: return "不计收支"
        }
    }
}

struct BillImportCategoryBreakdown: Identifiable, Sendable {
    let categoryId: String
    let categoryName: String
    let amountCents: Int64
    let count: Int
    var id: String { categoryId }
}

struct BillImportResult: Sendable {
    let insertedUids: [String]
    let importedCount: Int
    let expenseCents: Int64
    let incomeCents: Int64
    let skippedDuplicateCount: Int
    let skippedNeutralCount: Int
    let unselectedCount: Int
    let topCategories: [BillImportCategoryBreakdown]
}
