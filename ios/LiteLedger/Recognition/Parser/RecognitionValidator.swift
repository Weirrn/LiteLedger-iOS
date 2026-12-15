import Foundation

/// 识图结果一致性与完整性校验器
enum RecognitionValidator {

    static func validateAndNormalize(
        draft: RecognizedTransactionDraft,
        customCategories: [CustomCategoryDef] = []
    ) -> RecognizedTransactionDraft {
        var copy = draft
        var uncertain = Set(draft.uncertainFields)

        if copy.amountCents <= 0 || copy.amountCents > 100_000_000_00 {
            uncertain.insert("amount")
        }

        let cleanMerchant = copy.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.merchant = cleanMerchant
        if cleanMerchant.isEmpty {
            uncertain.insert("merchant")
        }

        if copy.transactionDate == nil {
            uncertain.insert("transactionTime")
        }

        let cat = CategoryCatalog.byId(copy.categoryId, custom: customCategories)
        copy.categoryId = cat.id
        copy.categoryName = cat.name

        copy.uncertainFields = Array(uncertain).sorted()
        copy.needsReview = copy.needsReview || !copy.uncertainFields.isEmpty || copy.amountCents <= 0
        return copy
    }

    static func computeReliabilityScore(drafts: [RecognizedTransactionDraft], isBill: Bool) -> Double {
        guard isBill, !drafts.isEmpty else { return 0.0 }
        let scores = drafts.map { d -> Double in
            var s = 0.0
            if d.amountCents > 0 { s += 0.45 }
            if !d.merchant.isEmpty { s += 0.25 }
            if d.categoryId != "other" { s += 0.15 }
            if d.transactionDate != nil { s += 0.10 }
            if !d.paymentMethod.isEmpty { s += 0.05 }
            return s
        }
        return scores.reduce(0, +) / Double(scores.count)
    }
}
