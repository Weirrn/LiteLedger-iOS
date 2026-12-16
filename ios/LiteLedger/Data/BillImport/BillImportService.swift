import Foundation

/// 账单导入业务服务：智能分类、支付方式归一、两级查重与批次入库
enum BillImportService {
    private static let extraTakeoutKeywords = [
        "猪脚饭", "螺蛳粉", "汤粉", "肠粉", "拌粉", "米线", "蒸旺", "零食有鸣",
        "堂食", "鲜享家", "烧腊", "煲仔饭", "茶餐厅", "饺子", "包子", "豆浆",
        "粥", "烤鱼", "牛排", "披萨", "炸鸡", "糖水", "饮品", "奶茶", "烧仙草", "零食"
    ]

    private static let extraTransportKeywords = [
        "单车", "骑行", "车费", "乘车", "出行", "打车", "高速费", "过路费", "停车", "加油", "充电"
    ]

    private static let extraShoppingKeywords = [
        "商店", "超惠", "小卖部", "拼多多", "百货", "日用", "服饰", "穿搭", "美容", "美妆", "商城"
    ]

    static func buildDrafts(
        from files: [ParsedBillFile],
        existingTransactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef],
        availablePaymentMethods: [String]
    ) -> [ImportedBillDraft] {
        let existingDedupKeys = Set(existingTransactions.compactMap(\.externalDedupKey))
        var seenBatchKeys: Set<String> = []
        var drafts: [ImportedBillDraft] = []

        let allRecords = files
            .flatMap(\.records)
            .sorted { $0.timestamp > $1.timestamp }

        for record in allRecords {
            let dedupKey = buildDedupKey(for: record)
            let categoryResult = resolveCategory(for: record, customCategories: customCategories)
            let normalizedPay = normalizePaymentMethod(
                record.rawPaymentMethod,
                available: availablePaymentMethods
            )

            // 1. 精确 dedupKey 查重 + 模糊多信号查重
            var matches: [DuplicateMatchInfo] = []
            if let dedupKey, existingDedupKeys.contains(dedupKey),
               let exact = existingTransactions.first(where: { $0.externalDedupKey == dedupKey }) {
                matches.append(
                    DuplicateMatchInfo(
                        existingTransaction: exact,
                        matchReasons: [record.transactionId != nil ? "交易单号已导入过" : "同一条账单记录已导入过"],
                        isHighConfidenceDuplicate: true
                    )
                )
            } else {
                let probe = RecognizedTransactionDraft(
                    amountCents: record.amountCents,
                    type: record.type,
                    merchant: record.cleanedTitle,
                    categoryId: categoryResult.categoryId,
                    categoryName: categoryResult.categoryName,
                    paymentMethod: normalizedPay,
                    transactionDate: record.timestamp,
                    remark: record.note,
                    transactionId: record.transactionId
                )
                matches = DuplicateBillDetector.detectDuplicates(
                    draft: probe,
                    imageHash: "",
                    existingTransactions: existingTransactions
                )
            }

            // 2. 同一批次多文件间去重
            var duplicateWithinBatch = false
            if let dedupKey {
                if seenBatchKeys.contains(dedupKey) {
                    duplicateWithinBatch = true
                } else {
                    seenBatchKeys.insert(dedupKey)
                }
            }

            let isDuplicate = !matches.isEmpty || duplicateWithinBatch
            let defaultSelected = !record.isNeutral && !isDuplicate

            let groupKey = normalizeMerchantGroupKey(record.cleanedTitle)

            drafts.append(
                ImportedBillDraft(
                    id: UUID(),
                    platform: record.platform,
                    sourceFileName: record.sourceFileName,
                    timestamp: record.timestamp,
                    type: record.type,
                    amountCents: record.amountCents,
                    categoryId: categoryResult.categoryId,
                    paymentMethod: normalizedPay,
                    rawPaymentMethod: record.rawPaymentMethod,
                    title: record.cleanedTitle,
                    merchantGroupKey: groupKey,
                    note: record.note,
                    rawCategory: record.rawCategory,
                    transactionId: record.transactionId,
                    externalDedupKey: dedupKey,
                    isNeutral: record.isNeutral,
                    isRefund: record.isRefund,
                    duplicateMatches: matches,
                    isDuplicateWithinBatch: duplicateWithinBatch,
                    isSelected: defaultSelected,
                    categoryMatchedByRule: categoryResult.matchedByRule,
                    rawFields: record.rawFields
                )
            )
        }

        return drafts
    }

    static func buildDedupKey(for record: ParsedBillRecord) -> String? {
        if let txId = record.transactionId?.trimmingCharacters(in: .whitespacesAndNewlines), txId.count >= 6 {
            return "txid:\(txId)"
        }
        return record.stableFingerprint.isEmpty ? nil : record.stableFingerprint
    }

    static func resolveCategory(
        for record: ParsedBillRecord,
        customCategories: [CustomCategoryDef]
    ) -> CategoryMatch {
        if record.type == .refund {
            return CategoryMatch(categoryId: CategoryCatalog.refundCategory.id, categoryName: CategoryCatalog.refundCategory.name, matchedByRule: true)
        }

        let context = "\(record.rawMerchant) \(record.cleanedTitle) \(record.note) \(record.rawCategory)".lowercased()

        // 1. 强特征关键词优先纠偏（例如支付宝把“美团骑行”归入“生活服务”）
        if record.type == .expense {
            if extraTransportKeywords.contains(where: { context.contains($0) }) {
                let cat = CategoryCatalog.byId("transport", custom: customCategories)
                return CategoryMatch(categoryId: cat.id, categoryName: cat.name, matchedByRule: true)
            }
            if extraTakeoutKeywords.contains(where: { context.contains($0) }) {
                let cat = CategoryCatalog.byId("food_takeout", custom: customCategories)
                return CategoryMatch(categoryId: cat.id, categoryName: cat.name, matchedByRule: true)
            }
        }

        // 2. 尝试既有分类器（先看商户/备注词典 + 自定义分类）
        // 避免泛“充值”（如“随用随充充值”）被娱乐词典中的“充值”误判为娱乐
        let isGenericRecharge = context.contains("充值")
            && !["游戏", "王者", "原神", "steam", "点券", "vip", "会员", "视频", "音乐", "话费", "电费", "水费", "燃气"].contains(where: { context.contains($0) })
        if !isGenericRecharge {
            let classifierMatch = CategoryClassifier.classify(
                type: record.type,
                merchant: record.cleanedTitle,
                contextText: "\(record.rawMerchant) \(record.note)",
                customCategories: customCategories
            )
            if classifierMatch.matchedByRule {
                return classifierMatch
            }
        }

        // 3. 补充日常购物关键词
        if record.type == .expense && extraShoppingKeywords.contains(where: { context.contains($0) }) {
            let cat = CategoryCatalog.byId("shopping", custom: customCategories)
            return CategoryMatch(categoryId: cat.id, categoryName: cat.name, matchedByRule: true)
        }

        // 4. 平台原生大类映射（支付宝记账本 / 交易明细自带分类）
        let rawCat = record.rawCategory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawCat.isEmpty {
            if let mappedId = mapExternalCategoryName(rawCat, type: record.type) {
                let cat = CategoryCatalog.byId(mappedId, custom: customCategories)
                return CategoryMatch(categoryId: cat.id, categoryName: cat.name, matchedByRule: true)
            }
            if !isGenericRecharge {
                let resolved = CategoryClassifier.resolveExistingCategory(
                    type: record.type,
                    aiCategory: rawCat,
                    aiSubCategory: nil,
                    merchant: record.cleanedTitle,
                    remark: record.note,
                    customCategories: customCategories
                )
                if resolved.matchedByRule {
                    return resolved
                }
            }
        }

        // 5. 未命中时保留默认分类，但标记 matchedByRule = false 以便进入“待确认”
        let fallbackId = record.type == .income ? "salary" : "other"
        let fallback = CategoryCatalog.byId(fallbackId, custom: customCategories)
        return CategoryMatch(categoryId: fallback.id, categoryName: fallback.name, matchedByRule: false)
    }

    private static func mapExternalCategoryName(_ raw: String, type: TransactionType) -> String? {
        guard type == .expense else { return nil }
        if raw.contains("餐饮") || raw.contains("美食") || raw.contains("饮食") { return "food_takeout" }
        if raw.contains("交通") || raw.contains("出行") { return "transport" }
        if raw.contains("日用") || raw.contains("购物") || raw.contains("穿搭") || raw.contains("美容") || raw.contains("服饰") || raw.contains("数码") {
            return "shopping"
        }
        if raw.contains("居住") || raw.contains("住房") || raw.contains("水电") || raw.contains("物业") || raw.contains("通讯") {
            return "housing"
        }
        if raw.contains("娱乐") || raw.contains("运动") || raw.contains("休闲") || raw.contains("旅行") || raw.contains("酒店") {
            return "entertainment"
        }
        if raw.contains("医疗") || raw.contains("健康") { return "medical" }
        if raw.contains("教育") || raw.contains("学习") || raw.contains("书籍") { return "education" }
        return nil
    }

    static func normalizePaymentMethod(_ raw: String, available: [String]) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return available.first ?? "零钱"
        }

        // 先精确匹配用户已有支付方式
        if let exact = available.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }

        // 常见渠道归一
        if trimmed.contains("余额宝") {
            return available.first(where: { $0.contains("余额宝") }) ?? "余额宝"
        }
        if trimmed.contains("零钱") {
            return available.first(where: { $0.contains("零钱") }) ?? "零钱"
        }
        if trimmed.contains("信用卡") || trimmed.contains("花呗") || trimmed.contains("白条") {
            return available.first(where: { $0.contains("信用卡") }) ?? "信用卡"
        }
        if trimmed.contains("储蓄卡") || trimmed.contains("借记卡") || trimmed.contains("银行") {
            return available.first(where: { $0.contains("储蓄卡") }) ?? "储蓄卡"
        }
        if trimmed.contains("现金") {
            return available.first(where: { $0.contains("现金") }) ?? "现金"
        }

        // 去掉括号中的卡号尾号
        let stripped = trimmed
            .replacingOccurrences(of: #"[（(]\d+[)）]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? (available.first ?? "零钱") : stripped
    }

    static func normalizeMerchantGroupKey(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: #"[\s()（）\-_·•,，.。:：]"#, with: "", options: .regularExpression)
    }

    @MainActor
    static func commitImport(
        drafts: [ImportedBillDraft],
        into ledgerStore: LedgerStore,
        customCategories: [CustomCategoryDef]
    ) -> BillImportResult {
        let selected = drafts.filter(\.isSelected)
        let insertedUids = ledgerStore.importBillDrafts(selected)

        var expenseCents: Int64 = 0
        var incomeCents: Int64 = 0
        var categoryBuckets: [String: (cents: Int64, count: Int)] = [:]

        for item in selected {
            switch item.type {
            case .expense:
                expenseCents += item.amountCents
                let current = categoryBuckets[item.categoryId] ?? (0, 0)
                categoryBuckets[item.categoryId] = (current.cents + item.amountCents, current.count + 1)
            case .income:
                incomeCents += item.amountCents
            case .refund:
                expenseCents = max(0, expenseCents - item.amountCents)
            default:
                break
            }
        }

        let topCategories = categoryBuckets
            .map { key, val -> BillImportCategoryBreakdown in
                let cat = CategoryCatalog.byId(key, custom: customCategories)
                return BillImportCategoryBreakdown(
                    categoryId: key,
                    categoryName: cat.name,
                    amountCents: val.cents,
                    count: val.count
                )
            }
            .sorted { $0.amountCents > $1.amountCents }
            .prefix(4)

        let skippedDuplicate = drafts.filter { !$0.isSelected && $0.isDuplicate }.count
        let skippedNeutral = drafts.filter { !$0.isSelected && !$0.isDuplicate && $0.isNeutral }.count
        let unselected = drafts.filter { !$0.isSelected && !$0.isDuplicate && !$0.isNeutral }.count

        return BillImportResult(
            insertedUids: insertedUids,
            importedCount: insertedUids.count,
            expenseCents: expenseCents,
            incomeCents: incomeCents,
            skippedDuplicateCount: skippedDuplicate,
            skippedNeutralCount: skippedNeutral,
            unselectedCount: unselected,
            topCategories: Array(topCategories)
        )
    }
}
