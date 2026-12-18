import Foundation

struct MerchantCategoryResolution: Sendable {
    let categoryId: String
    let categoryName: String
    let source: CategoryMatchSource
    let matchedByRule: Bool
}

/// 分级商户分类匹配器（第 1 级：用户自定义规则 → 第 2 级：历史已确认账单 → 第 3 级：本地关键词词典）
enum MerchantCategoryMatcher {

    /// 统一商户名归一化（去空白、标点、门店括号与常见公司后缀）
    static func normalizeMerchant(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return "" }
        // 去掉括号内的分店信息，例如 "星巴克(科技园店)" -> "星巴克"
        text = text.replacingOccurrences(of: #"[（(][^）)]{1,16}[）)]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[\s\-_·•,，.。:：/\\|]"#, with: "", options: .regularExpression)
        for suffix in ["旗舰店", "专营店", "官方店", "有限责任公司", "有限公司", "股份有限公司", "餐饮管理", "门店"] {
            text = text.replacingOccurrences(of: suffix, with: "")
        }
        return text
    }

    static func resolve(
        type: TransactionType,
        merchant: String,
        contextText: String,
        userRules: [MerchantCategoryRule],
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef]
    ) -> MerchantCategoryResolution {
        switch type {
        case .lend, .borrow, .lendRepay, .borrowRepay:
            return MerchantCategoryResolution(
                categoryId: "loan",
                categoryName: "借还",
                source: .localKeyword,
                matchedByRule: true
            )
        default:
            break
        }

        let effectiveType: TransactionType = type == .income ? .income : .expense
        let available = CategoryCatalog.forType(effectiveType, custom: customCategories)
        let availableIds = Set(available.map(\.id))
        let normalized = normalizeMerchant(merchant)

        // 第一级：用户自定义商户分类规则
        if normalized.count >= 2,
           let matchedRule = matchUserRule(
               normalizedMerchant: normalized,
               type: effectiveType,
               rules: userRules,
               validCategoryIds: availableIds
           ) {
            let cat = CategoryCatalog.byId(matchedRule.categoryId, custom: customCategories)
            return MerchantCategoryResolution(
                categoryId: cat.id,
                categoryName: cat.name,
                source: .userRule,
                matchedByRule: true
            )
        }

        // 第二级：历史已确认账单中的商户分类记录
        if normalized.count >= 2,
           let historyCatId = matchHistoryCategory(
               normalizedMerchant: normalized,
               type: effectiveType,
               transactions: existingTransactions,
               validCategoryIds: availableIds
           ) {
            let cat = CategoryCatalog.byId(historyCatId, custom: customCategories)
            return MerchantCategoryResolution(
                categoryId: cat.id,
                categoryName: cat.name,
                source: .historyRecord,
                matchedByRule: true
            )
        }

        // 第三级：本地关键词规则与支付页面模板
        let local = CategoryClassifier.classify(
            type: type,
            merchant: merchant,
            contextText: contextText,
            customCategories: customCategories
        )
        return MerchantCategoryResolution(
            categoryId: local.categoryId,
            categoryName: local.categoryName,
            source: local.matchedByRule ? .localKeyword : .fallback,
            matchedByRule: local.matchedByRule
        )
    }

    /// 仅匹配第一级用户规则（供 AI 返回结果二次校验，确保用户显式规则始终优先）
    static func matchUserRuleOnly(
        type: TransactionType,
        merchant: String,
        userRules: [MerchantCategoryRule],
        customCategories: [CustomCategoryDef]
    ) -> MerchantCategoryResolution? {
        guard type == .expense || type == .income || type == .refund else { return nil }
        let effectiveType: TransactionType = type == .income ? .income : .expense
        let availableIds = Set(CategoryCatalog.forType(effectiveType, custom: customCategories).map(\.id))
        let normalized = normalizeMerchant(merchant)
        guard normalized.count >= 2,
              let rule = matchUserRule(
                  normalizedMerchant: normalized,
                  type: effectiveType,
                  rules: userRules,
                  validCategoryIds: availableIds
              ) else {
            return nil
        }
        let cat = CategoryCatalog.byId(rule.categoryId, custom: customCategories)
        return MerchantCategoryResolution(
            categoryId: cat.id,
            categoryName: cat.name,
            source: .userRule,
            matchedByRule: true
        )
    }

    private static func matchUserRule(
        normalizedMerchant: String,
        type: TransactionType,
        rules: [MerchantCategoryRule],
        validCategoryIds: Set<String>
    ) -> MerchantCategoryRule? {
        let candidates = rules.filter {
            $0.transactionType == type && validCategoryIds.contains($0.categoryId)
        }
        // 1. 精确匹配优先
        if let exact = candidates.first(where: { $0.normalizedMerchant == normalizedMerchant }) {
            return exact
        }
        // 2. 包含匹配（优先最长规则名，避免短词误命中）
        return candidates
            .filter { $0.normalizedMerchant.count >= 2 && (normalizedMerchant.contains($0.normalizedMerchant) || $0.normalizedMerchant.contains(normalizedMerchant)) }
            .sorted { $0.normalizedMerchant.count > $1.normalizedMerchant.count }
            .first
    }

    private static func matchHistoryCategory(
        normalizedMerchant: String,
        type: TransactionType,
        transactions: [TransactionSnapshot],
        validCategoryIds: Set<String>
    ) -> String? {
        var counts: [String: (count: Int, latest: Date)] = [:]
        for tx in transactions {
            let txEffectiveType: TransactionType
            switch tx.type {
            case .income: txEffectiveType = .income
            case .expense, .refund: txEffectiveType = .expense
            default: continue
            }
            guard txEffectiveType == type,
                  validCategoryIds.contains(tx.categoryId),
                  tx.categoryId != "other" else { continue }

            let title = tx.merchant.isEmpty ? tx.merchantNote : tx.merchant
            let txNormalized = normalizeMerchant(title)
            guard txNormalized.count >= 2 else { continue }
            guard txNormalized == normalizedMerchant
                    || txNormalized.contains(normalizedMerchant)
                    || normalizedMerchant.contains(txNormalized) else {
                continue
            }

            if let prev = counts[tx.categoryId] {
                counts[tx.categoryId] = (prev.count + 1, max(prev.latest, tx.timestamp))
            } else {
                counts[tx.categoryId] = (1, tx.timestamp)
            }
        }

        return counts.max { lhs, rhs in
            if lhs.value.count != rhs.value.count {
                return lhs.value.count < rhs.value.count
            }
            return lhs.value.latest < rhs.value.latest
        }?.key
    }
}
