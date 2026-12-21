import Foundation

/// 账单 CSV 导出器（附带 UTF-8 BOM 以确保 Excel 正确识别中文，保留原列顺序，末尾追加扩展字段）
enum CsvExporter {
    static func buildCsvData(
        transactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef] = []
    ) -> Data {
        var lines: [String] = []
        lines.reserveCapacity(transactions.count + 1)
        lines.append("日期,时间,账务类型,资金方向,分类,金额(元),支付方式,支付对象,备注,标签,记账方式,资金来源,交易内容,统一商家名")

        for tx in transactions {
            let date = Formatters.formatDateKey(date: tx.timestamp)
            let time = Formatters.formatTime(date: tx.timestamp)
            let typeLabel = tx.type.displayLabel
            let dirLabel = tx.cashFlowDirection.displayLabel
            let catName = CategoryCatalog.byId(tx.categoryId, custom: customCategories).name
            let amountStr = Formatters.formatYuan(cents: tx.amountCents, includeSymbol: false).replacingOccurrences(of: ",", with: "")
            let pay = tx.paymentMethod.isEmpty ? "未填" : tx.paymentMethod
            let merchant = csvEscape(tx.merchant)
            let note = csvEscape(tx.merchantNote)
            let tags = csvEscape(tx.tags.joined(separator: " / "))
            let source = tx.source.displayLabel
            lines.append("\(date),\(time),\(typeLabel),\(dirLabel),\(catName),\(amountStr),\(csvEscape(pay)),\(merchant),\(note),\(tags),\(source),\(csvEscape(tx.fundingSource)),\(csvEscape(tx.transactionContent)),\(csvEscape(tx.merchantName))")
        }

        let content = lines.joined(separator: "\n") + "\n"
        var data = Data([0xEF, 0xBB, 0xBF]) // UTF-8 BOM
        if let body = content.data(using: .utf8) {
            data.append(body)
        }
        return data
    }

    static func writeTempCsvFile(
        transactions: [TransactionSnapshot],
        customCategories: [CustomCategoryDef] = []
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
        let fileName = "LiteLedger_账单_\(Formatters.formatDateKey(date: Date())).csv"
        let url = dir.appendingPathComponent(fileName)
        let data = buildCsvData(transactions: transactions, customCategories: customCategories)
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func csvEscape(_ raw: String) -> String {
        let escaped = raw.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
