import Compression
import XCTest
@testable import LiteLedger

final class ExternalBillImportTests: XCTestCase {
    func testAlipayTradeKeepsMerchantProductAndRemark() throws {
        let csv = """
        交易时间,交易分类,交易对方,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,备注
        2026-12-21 15:30:00,餐饮,瑞幸咖啡,生椰拿铁,支出,15.90,招商银行储蓄卡(1234),交易成功,123456789,使用了优惠券
        """
        let file = try ExternalBillParser.parse(data: Data(csv.utf8), fileName: "alipay.csv")
        let drafts = BillImportService.buildDrafts(
            from: [file], existingTransactions: [], customCategories: [],
            availablePaymentMethods: PaymentMethodDefaults.all
        )
        let draft = try XCTUnwrap(drafts.first)
        XCTAssertEqual(draft.paymentMethod, "支付宝")
        XCTAssertEqual(draft.fundingSource, "招商银行储蓄卡")
        XCTAssertEqual(draft.title, "瑞幸咖啡")
        XCTAssertEqual(draft.transactionContent, "生椰拿铁")
        XCTAssertEqual(draft.note, "使用了优惠券")
        XCTAssertEqual(draft.categoryId, "food_takeout")
    }


    func testAlipayCashbookGB18030CsvParsingAndCategoryCorrection() throws {
        let csvText = [
            "特别提示：",
            "1.本记账单内容可表明支付宝受理了相应记账明细申请；",
            "2.本明细仅供个人记账使用。",
            "",
            "记录时间,分类,收支类型,金额,备注,账户,来源,标签,",
            "2026-12-16 08:25:07,餐饮,支出,3.00,扫经营码付款-给蒸旺,余额宝,账单同步,,",
            "2026-12-14 08:33:16,生活服务,支出,1.80,美团-美团订单-美团骑行-单车-骑行费-2026-12-14 08:24:42,余额宝,账单同步,,",
            "2026-12-13 18:29:56,生活服务,支出,8.00,随用随充充值,余额宝,账单同步,,"
        ].joined(separator: "\r\n")
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        let data = try XCTUnwrap(csvText.data(using: gb18030))

        let parsed = try ExternalBillParser.parse(data: data, fileName: "cashbook_record_test.csv")
        XCTAssertEqual(parsed.summary.platform, .alipayCashbook)
        XCTAssertEqual(parsed.records.count, 3)

        let drafts = BillImportService.buildDrafts(
            from: [parsed],
            existingTransactions: [],
            customCategories: [],
            availablePaymentMethods: PaymentMethodDefaults.all
        )
        XCTAssertEqual(drafts.count, 3)

        // 第一条（按时间倒序）：蒸旺 -> 餐饮，清洗掉前缀
        XCTAssertEqual(drafts[0].title, "蒸旺")
        XCTAssertEqual(drafts[0].amountCents, 300)
        XCTAssertEqual(drafts[0].categoryId, "food_takeout")
        XCTAssertEqual(drafts[0].paymentMethod, "支付宝")
        XCTAssertEqual(drafts[0].fundingSource, "余额宝")
        XCTAssertTrue(drafts[0].isSelected)

        // 第二条：美团骑行原分类是“生活服务”，应自动纠偏为交通
        XCTAssertEqual(drafts[1].categoryId, "transport")
        XCTAssertEqual(drafts[1].amountCents, 180)
        XCTAssertFalse(drafts[1].title.contains("2026-12-14"))

        // 第三条：随用随充充值未命中强规则，归为 other 且标记 needsReview
        XCTAssertEqual(drafts[2].categoryId, "other")
        XCTAssertTrue(drafts[2].needsReview)
    }

    func testWechatXlsxParsingPaymentNormalizationAndExactDedup() throws {
        let sharedStringsXml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="12" uniqueCount="12">
          <si><t>微信支付账单明细</t></si>
          <si><t>交易时间</t></si>
          <si><t>交易类型</t></si>
          <si><t>交易对方</t></si>
          <si><t>商品</t></si>
          <si><t>收/支</t></si>
          <si><t>金额(元)</t></si>
          <si><t>支付方式</t></si>
          <si><t>当前状态</t></si>
          <si><t>交易单号</t></si>
          <si><t>商户单号</t></si>
          <si><t>备注</t></si>
        </sst>
        """

        let sheetXml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1" t="s"><v>0</v></c></row>
            <row r="2">
              <c r="A2" t="s"><v>1</v></c>
              <c r="B2" t="s"><v>2</v></c>
              <c r="C2" t="s"><v>3</v></c>
              <c r="D2" t="s"><v>4</v></c>
              <c r="E2" t="s"><v>5</v></c>
              <c r="F2" t="s"><v>6</v></c>
              <c r="G2" t="s"><v>7</v></c>
              <c r="H2" t="s"><v>8</v></c>
              <c r="I2" t="s"><v>9</v></c>
              <c r="J2" t="s"><v>10</v></c>
              <c r="K2" t="s"><v>11</v></c>
            </row>
            <row r="3">
              <c r="A3" s="1"><v>46371.65692129629</v></c>
              <c r="B3" t="inlineStr"><is><t>商户消费</t></is></c>
              <c r="C3" t="inlineStr"><is><t>拼多多平台商户</t></is></c>
              <c r="D3" t="inlineStr"><is><t>好友代付订单，商户单号XP19261215</t></is></c>
              <c r="E3" t="inlineStr"><is><t>支出</t></is></c>
              <c r="F3"><v>290</v></c>
              <c r="G3" t="inlineStr"><is><t>建设银行储蓄卡(4146)</t></is></c>
              <c r="H3" t="inlineStr"><is><t>支付成功</t></is></c>
              <c r="I3" t="inlineStr"><is><t>4500000610202612158928659030</t></is></c>
              <c r="J3" t="inlineStr"><is><t>XP19261215</t></is></c>
              <c r="K3" t="inlineStr"><is><t>/</t></is></c>
            </row>
            <row r="4">
              <c r="A4" t="inlineStr"><is><t>2026-12-12 13:22:40</t></is></c>
              <c r="B4" t="inlineStr"><is><t>扫二维码付款</t></is></c>
              <c r="C4" t="inlineStr"><is><t>潮味坊汤粉世家</t></is></c>
              <c r="D4" t="inlineStr"><is><t>收款方备注:二维码收款</t></is></c>
              <c r="E4" t="inlineStr"><is><t>支出</t></is></c>
              <c r="F4"><v>30</v></c>
              <c r="G4" t="inlineStr"><is><t>零钱</t></is></c>
              <c r="H4" t="inlineStr"><is><t>已转账</t></is></c>
              <c r="I4" t="inlineStr"><is><t>531100026382202026121203156250</t></is></c>
              <c r="J4" t="inlineStr"><is><t>1000107301</t></is></c>
              <c r="K4" t="inlineStr"><is><t>/</t></is></c>
            </row>
          </sheetData>
        </worksheet>
        """

        let xlsxData = try makeMinimalZip(entries: [
            ("xl/sharedStrings.xml", Data(sharedStringsXml.utf8), true),
            ("xl/worksheets/sheet1.xml", Data(sheetXml.utf8), true)
        ])

        let parsed = try ExternalBillParser.parse(data: xlsxData, fileName: "微信支付账单流水文件.xlsx")
        XCTAssertEqual(parsed.summary.platform, .wechat)
        XCTAssertEqual(parsed.records.count, 2)

        // 验证 Excel 序列日期 46371.65692129629 精确还原为 2026-12-15 15:45:58
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: parsed.records[0].timestamp)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 15)
        XCTAssertEqual(comps.hour, 15)
        XCTAssertEqual(comps.minute, 45)
        XCTAssertEqual(comps.second, 58)

        // 模拟第一笔已经导入过账本（按交易单号精确查重）
        let existing = TransactionSnapshot(
            uid: "tx-existing",
            type: .expense,
            cashFlowDirection: .out,
            amountCents: 29000,
            categoryId: "shopping",
            paymentMethod: "储蓄卡",
            merchantNote: "拼多多平台商户 · 好友代付",
            counterparty: "",
            loanUid: nil,
            parentTransactionUid: nil,
            timestamp: parsed.records[0].timestamp,
            source: .import,
            receiptLocalPath: nil,
            externalDedupKey: "txid:4500000610202612158928659030"
        )

        let drafts = BillImportService.buildDrafts(
            from: [parsed],
            existingTransactions: [existing],
            customCategories: [],
            availablePaymentMethods: PaymentMethodDefaults.all
        )
        XCTAssertEqual(drafts.count, 2)

        // 拼多多：已精确识别重复并默认取消勾选，保留银行和卡种
        XCTAssertEqual(drafts[0].paymentMethod, "微信支付")
        XCTAssertEqual(drafts[0].fundingSource, "建设银行储蓄卡")
        XCTAssertEqual(drafts[0].categoryId, "shopping")
        XCTAssertTrue(drafts[0].isDuplicate)
        XCTAssertFalse(drafts[0].isSelected)

        // 潮味坊汤粉世家：归入餐饮，未重复，默认勾选
        XCTAssertEqual(drafts[1].title, "潮味坊汤粉世家")
        XCTAssertEqual(drafts[1].amountCents, 3000)
        XCTAssertEqual(drafts[1].categoryId, "food_takeout")
        XCTAssertEqual(drafts[1].paymentMethod, "微信支付")
        XCTAssertEqual(drafts[1].fundingSource, "零钱")
        XCTAssertFalse(drafts[1].isDuplicate)
        XCTAssertTrue(drafts[1].isSelected)
    }

    func testNeutralTransactionsAreExcludedByDefault() throws {
        let csv = """
        交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注
        2026-12-10 10:00:00,零钱通转入,零钱通,零钱通转入,/,500.00,零钱,支付成功,9900000000001,/,/
        2026-12-10 11:00:00,商户消费,瑞幸咖啡,生椰拿铁,支出,9.90,零钱,支付成功,9900000000002,/,/
        """
        let parsed = try ExternalBillParser.parse(data: Data(csv.utf8), fileName: "wechat.csv")
        let drafts = BillImportService.buildDrafts(
            from: [parsed],
            existingTransactions: [],
            customCategories: [],
            availablePaymentMethods: PaymentMethodDefaults.all
        )
        XCTAssertEqual(drafts.count, 2)
        // 按时间倒序：瑞幸在前，零钱通在后
        XCTAssertTrue(drafts[0].isSelected)
        XCTAssertEqual(drafts[0].categoryId, "food_takeout")
        XCTAssertTrue(drafts[1].isNeutral)
        XCTAssertFalse(drafts[1].isSelected)
    }

    // MARK: - 测试用最小 ZIP 打包器（支持 Deflate 压缩）

    private func makeMinimalZip(entries: [(String, Data, Bool)]) throws -> Data {
        var archive = Data()
        var centralDir = Data()

        for (name, rawData, compress) in entries {
            let localOffset = UInt32(archive.count)
            let nameData = Data(name.utf8)
            let payload: Data
            let method: UInt16
            if compress {
                payload = try deflateRaw(rawData)
                method = 8
            } else {
                payload = rawData
                method = 0
            }

            // Local File Header
            archive.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            appendUInt16LE(&archive, 20)
            appendUInt16LE(&archive, 0)
            appendUInt16LE(&archive, method)
            appendUInt16LE(&archive, 0)
            appendUInt16LE(&archive, 0)
            appendUInt32LE(&archive, 0)
            appendUInt32LE(&archive, UInt32(payload.count))
            appendUInt32LE(&archive, UInt32(rawData.count))
            appendUInt16LE(&archive, UInt16(nameData.count))
            appendUInt16LE(&archive, 0)
            archive.append(nameData)
            archive.append(payload)

            // Central Directory Header
            centralDir.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            appendUInt16LE(&centralDir, 20)
            appendUInt16LE(&centralDir, 20)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, method)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt32LE(&centralDir, 0)
            appendUInt32LE(&centralDir, UInt32(payload.count))
            appendUInt32LE(&centralDir, UInt32(rawData.count))
            appendUInt16LE(&centralDir, UInt16(nameData.count))
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt32LE(&centralDir, 0)
            appendUInt32LE(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        // End of Central Directory
        archive.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        appendUInt16LE(&archive, 0)
        appendUInt16LE(&archive, 0)
        appendUInt16LE(&archive, UInt16(entries.count))
        appendUInt16LE(&archive, UInt16(entries.count))
        appendUInt32LE(&archive, cdSize)
        appendUInt32LE(&archive, cdOffset)
        appendUInt16LE(&archive, 0)

        return archive
    }

    private func deflateRaw(_ raw: Data) throws -> Data {
        let capacity = max(raw.count + 256, 512)
        var out = Data(count: capacity)
        let compressedSize: Int = out.withUnsafeMutableBytes { dst in
            raw.withUnsafeBytes { src in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(d, capacity, s, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertGreaterThan(compressedSize, 0)
        out.count = compressedSize
        return out
    }

    private func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
