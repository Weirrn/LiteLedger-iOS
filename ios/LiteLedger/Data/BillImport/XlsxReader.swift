import Compression
import Foundation

enum XlsxReaderError: LocalizedError, Sendable {
    case invalidZipArchive
    case missingWorksheet
    case decompressionFailed(String)
    case malformedXml(String)

    var errorDescription: String? {
        switch self {
        case .invalidZipArchive:
            return "无法识别该 .xlsx 文件，请确认文件完整且未加密。"
        case .missingWorksheet:
            return "表格中未找到有效的工作表数据。"
        case .decompressionFailed(let entry):
            return "解压表格内容失败（\(entry)）。"
        case .malformedXml(let entry):
            return "解析表格结构失败（\(entry)）。"
        }
    }
}

/// 零第三方依赖的轻量 .xlsx 读取器（基于 ZIP 中央目录 + Compression raw deflate + XMLParser）
enum XlsxReader {
    static func readFirstSheetRows(from data: Data) throws -> [[String]] {
        let entries = try parseZipEntries(data: data)
        guard !entries.isEmpty else { throw XlsxReaderError.invalidZipArchive }

        var sharedStrings: [String] = []
        if let sharedEntry = entries["xl/sharedStrings.xml"] {
            let xmlData = try extractEntry(sharedEntry, from: data)
            sharedStrings = try parseSharedStrings(xmlData: xmlData)
        }

        let sheetPath = resolveFirstWorksheetPath(entries: entries, archiveData: data)
        guard let targetPath = sheetPath, let sheetEntry = entries[targetPath] else {
            throw XlsxReaderError.missingWorksheet
        }

        let sheetXml = try extractEntry(sheetEntry, from: data)
        return try parseWorksheet(xmlData: sheetXml, sharedStrings: sharedStrings)
    }

    // MARK: - Minimal ZIP Central Directory Parser

    private struct ZipEntry: Sendable {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private static func parseZipEntries(data: Data) throws -> [String: ZipEntry] {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count >= 22 else { throw XlsxReaderError.invalidZipArchive }

        // 查找 End of Central Directory (PK\x05\x06)，最多回溯 65557 字节
        let minOffset = max(0, count - 65_557)
        var eocdOffset: Int?
        var idx = count - 22
        while idx >= minOffset {
            if bytes[idx] == 0x50 && bytes[idx + 1] == 0x4B && bytes[idx + 2] == 0x05 && bytes[idx + 3] == 0x06 {
                eocdOffset = idx
                break
            }
            idx -= 1
        }
        guard let eocd = eocdOffset else { throw XlsxReaderError.invalidZipArchive }

        let totalEntries = Int(readUInt16LE(bytes, at: eocd + 10))
        let cdOffset = Int(readUInt32LE(bytes, at: eocd + 16))
        guard cdOffset >= 0, cdOffset < count else { throw XlsxReaderError.invalidZipArchive }

        var entries: [String: ZipEntry] = [:]
        var cursor = cdOffset

        for _ in 0..<totalEntries {
            guard cursor + 46 <= count,
                  bytes[cursor] == 0x50,
                  bytes[cursor + 1] == 0x4B,
                  bytes[cursor + 2] == 0x01,
                  bytes[cursor + 3] == 0x02
            else {
                break
            }

            let method = readUInt16LE(bytes, at: cursor + 10)
            let compSize = Int(readUInt32LE(bytes, at: cursor + 20))
            let uncompSize = Int(readUInt32LE(bytes, at: cursor + 24))
            let nameLen = Int(readUInt16LE(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16LE(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16LE(bytes, at: cursor + 32))
            let localOffset = Int(readUInt32LE(bytes, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= count else { throw XlsxReaderError.invalidZipArchive }

            let name = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8) ?? ""
            if !name.isEmpty {
                entries[name] = ZipEntry(
                    name: name,
                    compressionMethod: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                )
            }
            cursor = nameEnd + extraLen + commentLen
        }

        return entries
    }

    private static func extractEntry(_ entry: ZipEntry, from data: Data) throws -> Data {
        let bytes = [UInt8](data)
        let offset = entry.localHeaderOffset
        guard offset + 30 <= bytes.count,
              bytes[offset] == 0x50,
              bytes[offset + 1] == 0x4B,
              bytes[offset + 2] == 0x03,
              bytes[offset + 3] == 0x04
        else {
            throw XlsxReaderError.invalidZipArchive
        }

        let nameLen = Int(readUInt16LE(bytes, at: offset + 26))
        let extraLen = Int(readUInt16LE(bytes, at: offset + 28))
        let dataStart = offset + 30 + nameLen + extraLen
        let dataEnd = dataStart + entry.compressedSize
        guard dataStart >= 0, dataEnd <= bytes.count else {
            throw XlsxReaderError.invalidZipArchive
        }

        let slice = data.subdata(in: dataStart..<dataEnd)
        switch entry.compressionMethod {
        case 0:
            return slice
        case 8:
            return try inflateRawDeflate(slice, expectedSize: entry.uncompressedSize, entryName: entry.name)
        default:
            throw XlsxReaderError.decompressionFailed(entry.name)
        }
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int, entryName: String) throws -> Data {
        if expectedSize == 0 && compressed.isEmpty { return Data() }

        let initialCapacity = max(expectedSize + 1024, compressed.count * 4, 4096)
        var capacity = initialCapacity

        // 最多扩容 4 次，应对部分文件 uncompressedSize 为 0 或偏小的情况
        for _ in 0..<5 {
            var output = Data(count: capacity)
            let decodedCount: Int = output.withUnsafeMutableBytes { dstBuffer in
                compressed.withUnsafeBytes { srcBuffer in
                    guard let dstPtr = dstBuffer.bindMemory(to: UInt8.self).baseAddress,
                          let srcPtr = srcBuffer.bindMemory(to: UInt8.self).baseAddress
                    else { return 0 }
                    return compression_decode_buffer(
                        dstPtr,
                        capacity,
                        srcPtr,
                        compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decodedCount > 0 && decodedCount < capacity {
                output.count = decodedCount
                return output
            }
            if decodedCount > 0 && expectedSize > 0 && decodedCount == expectedSize {
                output.count = decodedCount
                return output
            }
            capacity *= 2
        }

        throw XlsxReaderError.decompressionFailed(entryName)
    }

    private static func resolveFirstWorksheetPath(entries: [String: ZipEntry], archiveData: Data) -> String? {
        if entries["xl/worksheets/sheet1.xml"] != nil {
            return "xl/worksheets/sheet1.xml"
        }
        let sortedSheets = entries.keys
            .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
            .sorted()
        if let first = sortedSheets.first {
            return first
        }
        // 回退检查 workbook.xml.rels
        if let relsEntry = entries["xl/_rels/workbook.xml.rels"],
           let relsData = try? extractEntry(relsEntry, from: archiveData),
           let relsText = String(data: relsData, encoding: .utf8),
           let range = relsText.range(of: #"Target="(worksheets/[^"]+\.xml)""#, options: .regularExpression) {
            let match = String(relsText[range])
            let target = match
                .replacingOccurrences(of: "Target=\"", with: "")
                .replacingOccurrences(of: "\"", with: "")
            let full = "xl/\(target)"
            if entries[full] != nil { return full }
        }
        return nil
    }

    private static func readUInt16LE(_ bytes: [UInt8], at index: Int) -> UInt16 {
        UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at index: Int) -> UInt32 {
        UInt32(bytes[index])
            | (UInt32(bytes[index + 1]) << 8)
            | (UInt32(bytes[index + 2]) << 16)
            | (UInt32(bytes[index + 3]) << 24)
    }

    // MARK: - XML Parsers

    private static func parseSharedStrings(xmlData: Data) throws -> [String] {
        let delegate = SharedStringsXMLDelegate()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        guard parser.parse() else {
            throw XlsxReaderError.malformedXml("xl/sharedStrings.xml")
        }
        return delegate.strings
    }

    private static func parseWorksheet(xmlData: Data, sharedStrings: [String]) throws -> [[String]] {
        let delegate = WorksheetXMLDelegate(sharedStrings: sharedStrings)
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        guard parser.parse() else {
            throw XlsxReaderError.malformedXml("xl/worksheets/sheet1.xml")
        }
        return delegate.rows
    }
}

private final class SharedStringsXMLDelegate: NSObject, XMLParserDelegate {
    var strings: [String] = []
    private var inSI = false
    private var inText = false
    private var currentItem = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if local == "si" {
            inSI = true
            currentItem = ""
        } else if inSI && local == "t" {
            inText = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inSI && inText {
            currentItem.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if local == "t" {
            inText = false
        } else if local == "si" {
            strings.append(currentItem)
            inSI = false
            currentItem = ""
        }
    }
}

private final class WorksheetXMLDelegate: NSObject, XMLParserDelegate {
    let sharedStrings: [String]
    var rows: [[String]] = []

    private var currentRow: [Int: String] = [:]
    private var maxColIndex = -1
    private var currentColIndex = 0
    private var currentCellType: String?
    private var inValue = false
    private var inInlineText = false
    private var currentBuffer = ""

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch local {
        case "row":
            currentRow = [:]
            maxColIndex = -1
            currentColIndex = 0
        case "c":
            currentCellType = attributeDict["t"]
            if let ref = attributeDict["r"], let col = Self.columnIndex(fromCellRef: ref) {
                currentColIndex = col
            }
            currentBuffer = ""
        case "v":
            inValue = true
            currentBuffer = ""
        case "t":
            inInlineText = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue || inInlineText {
            currentBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch local {
        case "v":
            inValue = false
        case "t":
            inInlineText = false
        case "c":
            let resolvedValue: String
            if currentCellType == "s", let idx = Int(currentBuffer.trimmingCharacters(in: .whitespacesAndNewlines)),
               idx >= 0 && idx < sharedStrings.count {
                resolvedValue = sharedStrings[idx]
            } else {
                resolvedValue = currentBuffer
            }
            currentRow[currentColIndex] = resolvedValue
            if currentColIndex > maxColIndex {
                maxColIndex = currentColIndex
            }
            currentColIndex += 1
            currentCellType = nil
            currentBuffer = ""
        case "row":
            if maxColIndex >= 0 {
                var rowArray = Array(repeating: "", count: maxColIndex + 1)
                for (col, val) in currentRow {
                    rowArray[col] = val
                }
                rows.append(rowArray)
            }
        default:
            break
        }
    }

    /// 将 Excel 单元格坐标（如 "A1", "K18", "AA5"）转换为 0-based 列索引
    private static func columnIndex(fromCellRef ref: String) -> Int? {
        var result = 0
        var hasLetters = false
        for scalar in ref.unicodeScalars {
            let val = scalar.value
            if val >= 65 && val <= 90 { // A-Z
                hasLetters = true
                result = result * 26 + Int(val - 64)
            } else if val >= 97 && val <= 122 { // a-z
                hasLetters = true
                result = result * 26 + Int(val - 96)
            } else {
                break
            }
        }
        return hasLetters ? (result - 1) : nil
    }
}
