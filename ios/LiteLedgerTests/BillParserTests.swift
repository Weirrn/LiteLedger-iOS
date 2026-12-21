import XCTest
@testable import LiteLedger

final class BillParserTests: XCTestCase {

    func testStarbucksReceiptParsesActualAmountAndDiscount() {
        let preset = ReceiptSamplePreset.presets[0] // 星巴克
        let doc = OcrDocument(fullText: preset.sampleOcrText)
        let result = BillParser.parse(document: doc, imageHash: "hash_sbux")

        XCTAssertTrue(result.isBill)
        XCTAssertFalse(result.paymentFailedDetected)
        XCTAssertEqual(result.transactions.count, 1)
        let tx = result.transactions[0]
        XCTAssertEqual(tx.amountCents, 4200)
        XCTAssertEqual(tx.originalAmountCents, 4800)
        XCTAssertEqual(tx.discountCents, 600)
        XCTAssertEqual(tx.categoryId, "food_takeout")
        XCTAssertEqual(tx.paymentMethod, "微信支付")
        XCTAssertEqual(tx.fundingSource, "零钱")
    }

    func testPaymentFailureScreenshotIsBlocked() {
        let doc = OcrDocument(fullText: "微信支付\n支付失败\n余额不足\n¥199.00")
        let result = BillParser.parse(document: doc)

        XCTAssertFalse(result.isBill)
        XCTAssertTrue(result.paymentFailedDetected)
        XCTAssertTrue(result.transactions.isEmpty)
    }

    func testPrivacyMaskerStripsSensitiveIdentifiers() {
        let raw = """
        商户：星巴克
        手机号：13812345678
        银行卡号：6222021234567890123
        交易单号：42000021982026121599887766
        邮箱：test@example.com
        实付：¥42.00
        """
        let payload = PrivacyMasker.maskForCloudTextAnalysis(raw)
        XCTAssertFalse(payload.sanitizedText.contains("13812345678"))
        XCTAssertFalse(payload.sanitizedText.contains("6222021234567890123"))
        XCTAssertFalse(payload.sanitizedText.contains("42000021982026121599887766"))
        XCTAssertFalse(payload.sanitizedText.contains("test@example.com"))
        XCTAssertTrue(payload.sanitizedText.contains("¥42.00"))
        XCTAssertTrue(payload.maskedFields.contains("手机号"))
        XCTAssertTrue(payload.maskedFields.contains("银行卡号"))
        XCTAssertTrue(payload.maskedFields.contains("交易单号"))
        XCTAssertTrue(payload.maskedFields.contains("邮箱"))
    }

    func testDuplicateBillDetectorMatchesSameMerchantWithinTwoHours() {
        let now = Date()
        let existing = TransactionSnapshot(
            uid: "existing-1",
            type: .expense,
            cashFlowDirection: .out,
            amountCents: 4200,
            categoryId: "food_takeout",
            paymentMethod: "零钱",
            merchantNote: "星巴克咖啡(万象城店)",
            counterparty: "",
            loanUid: nil,
            parentTransactionUid: nil,
            timestamp: now.addingTimeInterval(-600),
            source: .manual,
            receiptLocalPath: nil,
            externalDedupKey: nil
        )
        let draft = RecognizedTransactionDraft(
            amountCents: 4200,
            type: .expense,
            merchant: "星巴克咖啡",
            categoryId: "food_takeout",
            categoryName: "外购",
            transactionDate: now
        )
        let matches = DuplicateBillDetector.detectDuplicates(
            draft: draft,
            imageHash: "new_hash",
            existingTransactions: [existing]
        )
        XCTAssertEqual(matches.count, 1)
        XCTAssertTrue(matches[0].isHighConfidenceDuplicate)
    }
}
