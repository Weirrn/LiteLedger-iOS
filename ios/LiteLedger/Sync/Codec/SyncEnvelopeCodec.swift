import CryptoKit
import Foundation

enum SyncEnvelopeError: LocalizedError, Equatable, Sendable {
    case invalidMagic
    case truncatedHeader
    case unsupportedFormatVersion(UInt8)
    case encryptedPayloadUnsupported
    case checksumMismatch
    case compressionFailed
    case decompressionFailed
    case payloadTooLarge(limitBytes: Int)
    case invalidBackupHeader

    var errorDescription: String? {
        switch self {
        case .invalidMagic: return "云端同步文件标识无效"
        case .truncatedHeader: return "云端同步文件不完整（头部截断）"
        case .unsupportedFormatVersion(let v): return "不支持的同步信封版本 v\(v)，请升级轻记 App"
        case .encryptedPayloadUnsupported: return "云端文件已加密，当前版本需开启解密支持后读取"
        case .checksumMismatch: return "云端文件校验失败，可能上传中断或已损坏"
        case .compressionFailed: return "同步数据压缩失败"
        case .decompressionFailed: return "同步数据解压失败，文件可能已损坏"
        case .payloadTooLarge(let limit): return "同步文件超出安全大小限制（上限 \(limit / 1024 / 1024) MB）"
        case .invalidBackupHeader: return "云备份摘要头格式无效"
        }
    }
}

/// 跨平台 `LLSY` 二进制信封编解码器（RFC 1952 Gzip + SHA-256 校验，预留 AES-256-GCM 扩展位）
/// 以及独立 `.llbak`（`LLBK` 明文摘要头 + `LLSY` 信封体）编解码器。
enum SyncEnvelopeCodec {
    static let llsyMagic: [UInt8] = [0x4C, 0x4C, 0x53, 0x59] // "LLSY"
    static let llbkMagic: [UInt8] = [0x4C, 0x4C, 0x42, 0x4B] // "LLBK"
    static let formatVersion: UInt8 = 1
    static let flagCompressed: UInt8 = 0x01
    static let flagEncrypted: UInt8 = 0x02

    static let plainHeaderLength: Int = 40 // 4 Magic + 1 Ver + 1 Flags + 2 KeyVer + 32 SHA256
    static let maxDecodedPayloadBytes: Int = 32 * 1024 * 1024 // 32 MB 防 Gzip 炸弹上限
    static let maxBackupHeaderBytes: Int = 64 * 1024          // 64 KB 摘要头上限

    // MARK: - LLSY Envelope

    static func encode(_ plainData: Data, compress: Bool = true) throws -> Data {
        guard plainData.count <= maxDecodedPayloadBytes else {
            throw SyncEnvelopeError.payloadTooLarge(limitBytes: maxDecodedPayloadBytes)
        }
        let body: Data
        let flags: UInt8
        if compress {
            body = try gzipCompress(plainData)
            flags = flagCompressed
        } else {
            body = plainData
            flags = 0x00
        }

        let digest = Data(SHA256.hash(data: body))
        var out = Data(capacity: plainHeaderLength + body.count)
        out.append(contentsOf: llsyMagic)
        out.append(formatVersion)
        out.append(flags)
        out.append(0x00) // KeyVer high byte (0 = unencrypted)
        out.append(0x00) // KeyVer low byte
        out.append(digest)
        out.append(body)
        return out
    }

    static func decode(_ rawEnvelopeData: Data) throws -> Data {
        let envelopeData = rawEnvelopeData.startIndex == 0 ? rawEnvelopeData : Data(rawEnvelopeData)
        guard envelopeData.count >= plainHeaderLength else {
            throw SyncEnvelopeError.truncatedHeader
        }
        let bytes = [UInt8](envelopeData.prefix(8))
        guard Array(bytes[0..<4]) == llsyMagic else {
            throw SyncEnvelopeError.invalidMagic
        }
        let version = bytes[4]
        guard version == formatVersion else {
            throw SyncEnvelopeError.unsupportedFormatVersion(version)
        }
        let flags = bytes[5]
        if (flags & flagEncrypted) != 0 {
            throw SyncEnvelopeError.encryptedPayloadUnsupported
        }

        let expectedChecksum = envelopeData.subdata(in: 8..<40)
        let body = envelopeData.subdata(in: 40..<envelopeData.count)
        let actualChecksum = Data(SHA256.hash(data: body))
        guard actualChecksum == expectedChecksum else {
            throw SyncEnvelopeError.checksumMismatch
        }

        if (flags & flagCompressed) != 0 {
            let plain = try gzipDecompress(body)
            guard plain.count <= maxDecodedPayloadBytes else {
                throw SyncEnvelopeError.payloadTooLarge(limitBytes: maxDecodedPayloadBytes)
            }
            return plain
        }
        guard body.count <= maxDecodedPayloadBytes else {
            throw SyncEnvelopeError.payloadTooLarge(limitBytes: maxDecodedPayloadBytes)
        }
        return body
    }

    static func encodeJSON<T: Encodable>(_ value: T, compress: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let raw = try encoder.encode(value)
        return try encode(raw, compress: compress)
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from envelopeData: Data) throws -> T {
        let raw = try decode(envelopeData)
        return try JSONDecoder().decode(type, from: raw)
    }

    // MARK: - LLBK Cloud Backup File

    static func encodeBackup(header: SyncBackupHeader, payloadJsonData: Data, compress: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let headerData = try encoder.encode(header)
        guard headerData.count <= maxBackupHeaderBytes else {
            throw SyncEnvelopeError.invalidBackupHeader
        }
        let envelope = try encode(payloadJsonData, compress: compress)

        var headerLenBE = UInt32(headerData.count).bigEndian
        let lenData = withUnsafeBytes(of: &headerLenBE) { Data($0) }

        var out = Data(capacity: 8 + headerData.count + envelope.count)
        out.append(contentsOf: llbkMagic)
        out.append(lenData)
        out.append(headerData)
        out.append(envelope)
        return out
    }

    static func decodeBackupHeader(from rawData: Data) throws -> SyncBackupHeader {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        guard data.count >= 8 else { throw SyncEnvelopeError.invalidBackupHeader }
        let magic = [UInt8](data.prefix(4))
        guard magic == llbkMagic else { throw SyncEnvelopeError.invalidMagic }
        let len = readUInt32BigEndian(data, offset: 4)
        guard len > 0, len <= UInt32(maxBackupHeaderBytes), data.count >= 8 + Int(len) else {
            throw SyncEnvelopeError.invalidBackupHeader
        }
        let headerSlice = data.subdata(in: 8..<(8 + Int(len)))
        do {
            return try JSONDecoder().decode(SyncBackupHeader.self, from: headerSlice)
        } catch {
            throw SyncEnvelopeError.invalidBackupHeader
        }
    }

    static func decodeBackup(from rawData: Data) throws -> (header: SyncBackupHeader, payloadJsonData: Data) {
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        let header = try decodeBackupHeader(from: data)
        let headerLen = Int(readUInt32BigEndian(data, offset: 4))
        let envelopeSlice = data.subdata(in: (8 + headerLen)..<data.count)
        let payload = try decode(envelopeSlice)
        return (header, payload)
    }

    // MARK: - Standard RFC 1952 Gzip (基于 Apple 原生 raw deflate，与 Android GZIPOutputStream 字节互通)

    static func gzipCompress(_ input: Data) throws -> Data {
        let rawDeflate: Data
        if input.isEmpty {
            // RFC 1951 空块（final stored block: 0x03 0x00）
            rawDeflate = Data([0x03, 0x00])
        } else {
            do {
                rawDeflate = try (input as NSData).compressed(using: .zlib) as Data
            } catch {
                throw SyncEnvelopeError.compressionFailed
            }
        }

        var out = Data(capacity: 10 + rawDeflate.count + 8)
        // RFC 1952 固定 10 字节头: ID1=0x1f, ID2=0x8b, CM=8(deflate), FLG=0, MTIME=0, XFL=0, OS=3(Unix)
        out.append(contentsOf: [0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
        out.append(rawDeflate)
        appendUInt32LittleEndian(crc32(input), to: &out)
        appendUInt32LittleEndian(UInt32(truncatingIfNeeded: input.count), to: &out)
        return out
    }

    static func gzipDecompress(_ rawInput: Data) throws -> Data {
        let input = rawInput.startIndex == 0 ? rawInput : Data(rawInput)
        guard input.count >= 18 else { throw SyncEnvelopeError.decompressionFailed }
        let bytes = [UInt8](input)
        guard bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else {
            throw SyncEnvelopeError.decompressionFailed
        }

        let flg = bytes[3]
        var cursor = 10

        // 跳过可选 RFC 1952 头字段（完全兼容 Android / Python / gzip CLI 产出）
        if (flg & 0x04) != 0 { // FEXTRA
            guard cursor + 2 <= bytes.count - 8 else { throw SyncEnvelopeError.decompressionFailed }
            let xlen = Int(bytes[cursor]) | (Int(bytes[cursor + 1]) << 8)
            cursor += 2 + xlen
        }
        if (flg & 0x08) != 0 { // FNAME
            while cursor < bytes.count - 8 && bytes[cursor] != 0 { cursor += 1 }
            cursor += 1
        }
        if (flg & 0x10) != 0 { // FCOMMENT
            while cursor < bytes.count - 8 && bytes[cursor] != 0 { cursor += 1 }
            cursor += 1
        }
        if (flg & 0x02) != 0 { // FHCRC
            cursor += 2
        }

        let trailerStart = bytes.count - 8
        guard cursor <= trailerStart else { throw SyncEnvelopeError.decompressionFailed }

        let expectedCrc = readUInt32LittleEndian(bytes, offset: trailerStart)
        let expectedSize = readUInt32LittleEndian(bytes, offset: trailerStart + 4)

        let deflateSlice = input.subdata(in: cursor..<trailerStart)
        let plain: Data
        if expectedSize == 0 && (deflateSlice == Data([0x03, 0x00]) || deflateSlice.isEmpty) {
            plain = Data()
        } else {
            do {
                plain = try (deflateSlice as NSData).decompressed(using: .zlib) as Data
            } catch {
                throw SyncEnvelopeError.decompressionFailed
            }
        }

        guard crc32(plain) == expectedCrc,
              UInt32(truncatingIfNeeded: plain.count) == expectedSize else {
            throw SyncEnvelopeError.decompressionFailed
        }
        return plain
    }

    // MARK: - CRC32 (IEEE 802.3) & 字节序工具

    private static let crc32Table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func appendUInt32LittleEndian(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func readUInt32LittleEndian(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt32BigEndian(_ data: Data, offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1])
        let b2 = UInt32(data[data.startIndex + offset + 2])
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }
}
