import CryptoKit
import Foundation

/// 扫描发现的单张候选截图元数据
struct ScannedScreenshotCandidate: Equatable, Sendable {
    let url: URL
    let relativePath: String
    let fileName: String
    let fileSizeBytes: Int64
    let fileContentSha256: String
    let capturedAt: Date?
    let capturedTimeSource: TransactionTimeSource
    let modificationDate: Date?
}

/// 单次目录扫描汇总结果
struct ScreenshotScanOutput: Equatable, Sendable {
    let newCandidates: [ScannedScreenshotCandidate]
    let skippedKnownCount: Int
    let skippedUnsupportedCount: Int
    let skippedWritingCount: Int
    let triggeredICloudDownloadCount: Int
    let truncatedBySafetyCap: Bool
}

/// 支付截图目录扫描器（支持 PNG / JPG / JPEG / HEIC、写入稳定性检测、iCloud 下载触发、流式哈希与采集时间解析）
enum ScreenshotFileScanner {
    static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
    static let maxSingleFileSizeBytes: Int64 = 40 * 1024 * 1024 // 40 MB 防护
    static let defaultMaxFilesPerScan: Int = 60
    static let defaultWriteStabilitySeconds: TimeInterval = 1.5

    /// 扫描单个授权目录（仅扫描顶层文件，自动忽略「已处理」子目录、隐藏文件、临时文件与非图片文件）
    static func scanDirectory(
        at folderURL: URL,
        knownSha256Set: Set<String>,
        maxFilesPerScan: Int = defaultMaxFilesPerScan,
        writeStabilitySeconds: TimeInterval = defaultWriteStabilitySeconds,
        now: Date = Date()
    ) throws -> ScreenshotScanOutput {
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey,
            .fileSizeKey,
            .creationDateKey,
            .contentModificationDateKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]

        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var listError: Error?
        var entries: [URL] = []

        coordinator.coordinate(readingItemAt: folderURL, options: .withoutChanges, error: &coordError) { coordURL in
            do {
                entries = try FileManager.default.contentsOfDirectory(
                    at: coordURL,
                    includingPropertiesForKeys: Array(resourceKeys),
                    options: []
                )
            } catch {
                listError = error
            }
        }
        if let coordError { throw coordError }
        if let listError { throw listError }

        var skippedKnown = 0
        var skippedUnsupported = 0
        var skippedWriting = 0
        var triggeredICloud = 0

        struct PreCandidate {
            let url: URL
            let fileName: String
            let fileSize: Int64
            let capturedAt: Date?
            let timeSource: TransactionTimeSource
            let modDate: Date?
        }

        var preCandidates: [PreCandidate] = []

        for itemURL in entries {
            let fileName = itemURL.lastPathComponent
            // 1. 忽略隐藏文件、系统元数据及临时文件
            if isIgnoredFileName(fileName) {
                // 检查是否为 iCloud 占位文件（例如 .LiteLedger_xxx.png.icloud）
                if fileName.hasPrefix(".") && fileName.hasSuffix(".icloud") {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: itemURL)
                    triggeredICloud += 1
                } else {
                    skippedUnsupported += 1
                }
                continue
            }

            let values = try? itemURL.resourceValues(forKeys: resourceKeys)

            // 2. 跳过子目录（包括「已处理」子目录）
            if values?.isDirectory == true {
                continue
            }
            if values?.isHidden == true {
                skippedUnsupported += 1
                continue
            }

            // 3. 仅处理 PNG / JPG / JPEG / HEIC
            let ext = itemURL.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else {
                skippedUnsupported += 1
                continue
            }

            // 4. iCloud Drive 未下载完成的文件：触发后台下载并延后到下次扫描，绝不阻塞主线程
            if values?.isUbiquitousItem == true,
               let status = values?.ubiquitousItemDownloadingStatus,
               status == .notDownloaded {
                try? FileManager.default.startDownloadingUbiquitousItem(at: itemURL)
                triggeredICloud += 1
                continue
            }

            // 5. 文件大小与写入完成检查（过滤 0 字节、超大异常文件和正在写入中的文件）
            let size = Int64(values?.fileSize ?? 0)
            guard size > 0 && size <= maxSingleFileSizeBytes else {
                skippedWriting += 1
                continue
            }

            let modDate = values?.contentModificationDate
            if writeStabilitySeconds > 0, let modDate {
                let age = now.timeIntervalSince(modDate)
                if age >= 0 && age < writeStabilitySeconds {
                    skippedWriting += 1
                    continue
                }
            }

            let (capturedDate, timeSource) = resolveCaptureTimestamp(
                fileName: fileName,
                creationDate: values?.creationDate,
                modificationDate: modDate,
                now: now
            )

            preCandidates.append(
                PreCandidate(
                    url: itemURL,
                    fileName: fileName,
                    fileSize: size,
                    capturedAt: capturedDate,
                    timeSource: timeSource,
                    modDate: modDate
                )
            )
        }

        // 按采集时间升序排序（同时间戳按文件名稳定排序）
        preCandidates.sort { lhs, rhs in
            let lt = lhs.capturedAt ?? Date.distantPast
            let rt = rhs.capturedAt ?? Date.distantPast
            if lt != rt { return lt < rt }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }

        // 流式计算内容指纹并执行第一层去重 + 单次上限保护（防止误选大型目录造成卡顿或内存压力）
        var newCandidates: [ScannedScreenshotCandidate] = []
        var seenInThisScan = Set<String>()
        var truncated = false

        for item in preCandidates {
            if newCandidates.count >= maxFilesPerScan {
                truncated = true
                break
            }

            let hash: String
            do {
                hash = try streamSha256(of: item.url)
            } catch {
                skippedWriting += 1
                continue
            }

            if knownSha256Set.contains(hash) || !seenInThisScan.insert(hash).inserted {
                skippedKnown += 1
                continue
            }

            newCandidates.append(
                ScannedScreenshotCandidate(
                    url: item.url,
                    relativePath: item.fileName,
                    fileName: item.fileName,
                    fileSizeBytes: item.fileSize,
                    fileContentSha256: hash,
                    capturedAt: item.capturedAt,
                    capturedTimeSource: item.timeSource,
                    modificationDate: item.modDate
                )
            )
        }

        return ScreenshotScanOutput(
            newCandidates: newCandidates,
            skippedKnownCount: skippedKnown,
            skippedUnsupportedCount: skippedUnsupported,
            skippedWritingCount: skippedWriting,
            triggeredICloudDownloadCount: triggeredICloud,
            truncatedBySafetyCap: truncated
        )
    }

    /// 流式分块计算文件 SHA-256（每次仅占用 64 KB 缓冲区，避免整图读入内存）
    static func streamSha256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 校验图片魔数头是否合法（PNG / JPEG / HEIC），过滤损坏或伪装后缀的文件
    static func isValidImageHeader(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let bytes = [UInt8](data.prefix(12))
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return true
        }
        // JPEG: FF D8 FF
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return true
        }
        // HEIC / HEIF (ISO BMFF `ftyp` box at offset 4..8)
        if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            return true
        }
        return false
    }

    /// 按「文件名采集时间 → 可信文件创建时间 → 可信修改时间」依次提取截图时间
    static func resolveCaptureTimestamp(
        fileName: String,
        creationDate: Date?,
        modificationDate: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (date: Date?, source: TransactionTimeSource) {
        if let fromName = parseCaptureDateFromFilename(fileName, now: now, calendar: calendar) {
            return (fromName, .filenameTimestamp)
        }
        if let creationDate, isTrustedTimestamp(creationDate, now: now) {
            return (creationDate, .fileCreationDate)
        }
        if let modificationDate, isTrustedTimestamp(modificationDate, now: now) {
            return (modificationDate, .fileCreationDate)
        }
        return (nil, .fallbackCurrentTime)
    }

    /// 解析文件名中的截图采集时间：
    /// 支持 `LiteLedger_20261225_143215_A1B2.png`、`2026-12-25_14-32-15.png`、`Screenshot_20261225-143215.jpg` 等
    static func parseCaptureDateFromFilename(
        _ fileName: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        let patterns = [
            #"(20\d{2})(\d{2})(\d{2})[_-](\d{2})(\d{2})(\d{2})"#,
            #"(20\d{2})[-.](\d{1,2})[-.](\d{1,2})[_\sT-](\d{1,2})[-:.](\d{2})(?:[-:.](\d{2}))?"#
        ]
        let ns = fileName as NSString

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: fileName, range: NSRange(location: 0, length: ns.length)) else {
                continue
            }
            var comps = DateComponents()
            comps.year = Int(ns.substring(with: match.range(at: 1)))
            comps.month = Int(ns.substring(with: match.range(at: 2)))
            comps.day = Int(ns.substring(with: match.range(at: 3)))
            comps.hour = Int(ns.substring(with: match.range(at: 4)))
            comps.minute = Int(ns.substring(with: match.range(at: 5)))
            if match.numberOfRanges > 6 && match.range(at: 6).location != NSNotFound {
                comps.second = Int(ns.substring(with: match.range(at: 6)))
            } else {
                comps.second = 0
            }
            if let date = calendar.date(from: comps), isTrustedTimestamp(date, now: now) {
                return date
            }
        }
        return nil
    }

    private static func isIgnoredFileName(_ name: String) -> Bool {
        if name.isEmpty || name.hasPrefix(".") || name.hasPrefix("~") { return true }
        let lower = name.lowercased()
        if lower.hasSuffix(".tmp") || lower.hasSuffix(".part") || lower.hasSuffix(".download") || lower.hasSuffix(".crdownload") {
            return true
        }
        return false
    }

    private static func isTrustedTimestamp(_ date: Date, now: Date) -> Bool {
        // 合法范围：2020-01-01 至 当前时间 + 1 天（排除异常 Unix 0 / 2099 时间戳）
        let earliest = Date(timeIntervalSince1970: 1_577_836_800) // 2020-01-01 UTC
        let latest = now.addingTimeInterval(86_400)
        return date >= earliest && date <= latest
    }
}
