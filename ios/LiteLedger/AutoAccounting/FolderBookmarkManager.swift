import CryptoKit
import Foundation

// MARK: - 文件夹授权与安全作用域访问结果

struct FolderAuthorizationInfo: Equatable, Sendable {
    let folderName: String
    let displayHint: String
    let isUbiquitous: Bool
    let verifiedAt: Date
}

enum FolderAccessResult<T> {
    case success(T)
    case notConfigured
    case authorizationExpired(String)
    case folderMissing(String)
    case accessDenied(String)
    case ioFailure(String)

    var status: FolderAuthorizationStatus {
        switch self {
        case .success: return .authorized
        case .notConfigured: return .notConfigured
        case .authorizationExpired: return .authorizationExpired
        case .folderMissing: return .folderMissing
        case .accessDenied: return .accessDenied
        case .ioFailure: return .accessDenied
        }
    }
}

extension FolderAccessResult: Sendable where T: Sendable {}

enum FolderBookmarkError: LocalizedError, Sendable {
    case securityScopeUnavailable
    case notADirectory
    case bookmarkCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case .securityScopeUnavailable:
            return "系统未能授予该文件夹的安全访问权限，请重新在「文件」中选择文件夹。"
        case .notADirectory:
            return "所选路径不是有效文件夹，请重新选择目录。"
        case .bookmarkCreationFailed(let detail):
            return "无法保存目录授权信息：\(detail)"
        }
    }
}

/// 文件夹安全作用域书签管理接口（便于在单元测试中模拟目录授权正常、过期、缺失与拒绝场景）
protocol FolderBookmarkManaging: Sendable {
    func hasSavedBookmark() -> Bool
    func authorizeFolder(url: URL) throws -> FolderAuthorizationInfo
    func clearAuthorization()
    func probeAuthorizationStatus() -> FolderAuthorizationStatus
    func withAuthorizedFolder<T>(_ operation: (URL) throws -> T) -> FolderAccessResult<T>
    func moveExternalFileToProcessedSubfolder(relativePath: String, expectedSha256: String) -> FolderAccessResult<String>
    func deleteExternalFileIfHashMatches(relativePath: String, expectedSha256: String) -> FolderAccessResult<Bool>
}

/// iOS 沙盒文件夹安全作用域书签管理器
/// - 兼容常规独立安装与 LiveContainer：
///   - 使用 iOS SDK 支持的 `.minimalBookmark`（非 macOS 专属 `.withSecurityScope`）
///   - 所有外部访问均成对调用 `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`
///   - 读写/移动/删除均通过 `NSFileCoordinator` 协调，并在移动/删除前强制核验文件 SHA-256 指纹
final class FolderBookmarkManager: FolderBookmarkManaging, @unchecked Sendable {
    static let processedSubfolderName = "已处理"

    private let bookmarkFileURL: URL
    private let defaultsSuiteName: String?
    private let defaultsBookmarkKey: String
    private let lock = NSLock()

    init(
        storageDirectory: URL? = nil,
        defaultsSuiteName: String? = nil,
        defaultsBookmarkKey: String = "auto_accounting_folder_bookmark_v1"
    ) {
        let baseDir = storageDirectory ?? Self.defaultStorageDirectory()
        self.bookmarkFileURL = baseDir.appendingPathComponent("folder.bookmark")
        self.defaultsSuiteName = defaultsSuiteName
        self.defaultsBookmarkKey = defaultsBookmarkKey
    }

    static func defaultStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("LiteLedgerAutoAccounting", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func resolveDefaults() -> UserDefaults {
        if let suite = defaultsSuiteName, let custom = UserDefaults(suiteName: suite) {
            return custom
        }
        return .standard
    }

    func hasSavedBookmark() -> Bool {
        loadBookmarkData() != nil
    }

    func authorizeFolder(url: URL) throws -> FolderAuthorizationInfo {
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started { url.stopAccessingSecurityScopedResource() }
        }

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        guard exists && isDir.boolValue else {
            if !started {
                throw FolderBookmarkError.securityScopeUnavailable
            }
            throw FolderBookmarkError.notADirectory
        }

        // 验证确实能列举目录，尽早暴露不可读目录
        do {
            _ = try coordinatedListDirectory(at: url)
        } catch {
            if !started {
                throw FolderBookmarkError.securityScopeUnavailable
            }
            throw FolderBookmarkError.bookmarkCreationFailed(error.localizedDescription)
        }

        let bookmarkData: Data
        do {
            // 注意：iOS 上禁止使用 macOS 专属的 `.withSecurityScope`，应使用 `.minimalBookmark`
            bookmarkData = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw FolderBookmarkError.bookmarkCreationFailed(error.localizedDescription)
        }

        saveBookmarkData(bookmarkData)

        let isUbiquitous = Self.detectIsUbiquitous(url)
        let folderName = url.lastPathComponent.isEmpty ? "识别目录" : url.lastPathComponent
        let hint = Self.buildSafeDisplayHint(for: url, isUbiquitous: isUbiquitous)
        return FolderAuthorizationInfo(
            folderName: folderName,
            displayHint: hint,
            isUbiquitous: isUbiquitous,
            verifiedAt: Date()
        )
    }

    func clearAuthorization() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: bookmarkFileURL)
        resolveDefaults().removeObject(forKey: defaultsBookmarkKey)
    }

    func probeAuthorizationStatus() -> FolderAuthorizationStatus {
        let result: FolderAccessResult<Int> = withAuthorizedFolder { folderURL in
            let entries = try coordinatedListDirectory(at: folderURL)
            return entries.count
        }
        return result.status
    }

    func withAuthorizedFolder<T>(_ operation: (URL) throws -> T) -> FolderAccessResult<T> {
        guard let bookmarkData = loadBookmarkData() else {
            return .notConfigured
        }

        var isStale = false
        let resolvedURL: URL
        do {
            resolvedURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            return classifyResolveError(error)
        }

        let started = resolvedURL.startAccessingSecurityScopedResource()
        defer {
            if started {
                resolvedURL.stopAccessingSecurityScopedResource()
            }
        }

        // 先检查目录存在性（若未成功开启安全作用域且沙盒内不可读，则视为授权失效）
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir)
        if !exists {
            if !started {
                return .authorizationExpired("目录书签权限已失效，请重新选择识别文件夹。")
            }
            return .folderMissing("识别目录可能已被移动或删除，请重新选择。")
        }
        if !isDir.boolValue {
            return .folderMissing("原授权路径已不再是文件夹，请重新选择。")
        }

        // 书签陈旧时自动静默刷新
        if isStale, started,
           let refreshed = try? resolvedURL.bookmarkData(
               options: .minimalBookmark,
               includingResourceValuesForKeys: nil,
               relativeTo: nil
           ) {
            saveBookmarkData(refreshed)
        }

        do {
            let value = try operation(resolvedURL)
            return .success(value)
        } catch {
            return classifyOperationError(error, hadSecurityScope: started)
        }
    }

    /// 将已确认且已安全复制的外部原图移动到授权目录内的「已处理」子目录（强制校验 SHA-256 一致）
    func moveExternalFileToProcessedSubfolder(relativePath: String, expectedSha256: String) -> FolderAccessResult<String> {
        guard let cleanRel = Self.sanitizeRelativePath(relativePath) else {
            return .ioFailure("无效的相对路径")
        }
        return withAuthorizedFolder { folderURL in
            let sourceURL = folderURL.appendingPathComponent(cleanRel)
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                // 用户可能已手动移走或删除，不视为致命错误
                return cleanRel
            }
            // 安全守卫：绝不仅凭文件名操作，必须核验内容指纹
            let actualHash = try ScreenshotFileScanner.streamSha256(of: sourceURL)
            guard actualHash.caseInsensitiveCompare(expectedSha256) == .orderedSame else {
                throw NSError(
                    domain: "AutoAccounting.FolderBookmark",
                    code: 409,
                    userInfo: [NSLocalizedDescriptionKey: "外部文件内容已变化，已跳过移动操作。"]
                )
            }

            let processedDir = folderURL.appendingPathComponent(Self.processedSubfolderName, isDirectory: true)
            let coordinator = NSFileCoordinator()
            var coordErr: NSError?
            var opErr: Error?
            var finalRelativePath = "\(Self.processedSubfolderName)/\(sourceURL.lastPathComponent)"

            coordinator.coordinate(
                writingItemAt: sourceURL,
                options: .forMoving,
                writingItemAt: processedDir,
                options: .forMerging,
                error: &coordErr
            ) { src, dstDir in
                do {
                    if !FileManager.default.fileExists(atPath: dstDir.path) {
                        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
                    }
                    var targetURL = dstDir.appendingPathComponent(src.lastPathComponent)
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        let base = src.deletingPathExtension().lastPathComponent
                        let ext = src.pathExtension
                        let suffix = String(UUID().uuidString.prefix(6))
                        let newName = ext.isEmpty ? "\(base)_\(suffix)" : "\(base)_\(suffix).\(ext)"
                        targetURL = dstDir.appendingPathComponent(newName)
                        finalRelativePath = "\(Self.processedSubfolderName)/\(newName)"
                    }
                    try FileManager.default.moveItem(at: src, to: targetURL)
                } catch {
                    opErr = error
                }
            }

            if let coordErr { throw coordErr }
            if let opErr { throw opErr }
            return finalRelativePath
        }
    }

    /// 在核验 SHA-256 与本功能记录完全一致后，安全删除外部目录内对应截图
    func deleteExternalFileIfHashMatches(relativePath: String, expectedSha256: String) -> FolderAccessResult<Bool> {
        guard let cleanRel = Self.sanitizeRelativePath(relativePath) else {
            return .ioFailure("无效的相对路径")
        }
        return withAuthorizedFolder { folderURL in
            let targetURL = folderURL.appendingPathComponent(cleanRel)
            guard FileManager.default.fileExists(atPath: targetURL.path) else {
                return false
            }
            // 安全守卫：必须核验内容 SHA-256 完全匹配，严禁仅按文件名删除用户文件
            let actualHash = try ScreenshotFileScanner.streamSha256(of: targetURL)
            guard actualHash.caseInsensitiveCompare(expectedSha256) == .orderedSame else {
                return false
            }

            let coordinator = NSFileCoordinator()
            var coordErr: NSError?
            var opErr: Error?
            coordinator.coordinate(writingItemAt: targetURL, options: .forDeleting, error: &coordErr) { url in
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    opErr = error
                }
            }
            if let coordErr { throw coordErr }
            if let opErr { throw opErr }
            return true
        }
    }

    // MARK: - 内部持久化与辅助方法

    private func coordinatedListDirectory(at url: URL) throws -> [URL] {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var listError: Error?
        var urls: [URL] = []

        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { coordURL in
            do {
                urls = try FileManager.default.contentsOfDirectory(
                    at: coordURL,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                listError = error
            }
        }

        if let coordError { throw coordError }
        if let listError { throw listError }
        return urls
    }

    private func loadBookmarkData() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if let fileData = try? Data(contentsOf: bookmarkFileURL), !fileData.isEmpty {
            return fileData
        }
        if let fallback = resolveDefaults().data(forKey: defaultsBookmarkKey), !fallback.isEmpty {
            return fallback
        }
        return nil
    }

    private func saveBookmarkData(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        let dir = bookmarkFileURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try? data.write(to: bookmarkFileURL, options: .atomic)
        resolveDefaults().set(data, forKey: defaultsBookmarkKey)
    }

    private func classifyResolveError<T>(_ error: Error) -> FolderAccessResult<T> {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return .folderMissing("原识别目录已不存在，请重新选择文件夹。")
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return .authorizationExpired("目录访问授权已失效，请重新授权文件夹。")
            default:
                break
            }
        }
        return .authorizationExpired("目录书签无法恢复，请重新授权该文件夹。")
    }

    private func classifyOperationError<T>(_ error: Error, hadSecurityScope: Bool) -> FolderAccessResult<T> {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return .folderMissing("识别目录或文件已不存在。")
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return hadSecurityScope
                    ? .accessDenied("缺少该目录的读写权限，请重新授权。")
                    : .authorizationExpired("目录授权已失效，请重新授权。")
            default:
                break
            }
        }
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EACCES) || ns.code == Int(EPERM)) {
            return hadSecurityScope
                ? .accessDenied("系统拒绝访问该目录，请重新授权。")
                : .authorizationExpired("目录授权已失效，请重新授权。")
        }
        return .ioFailure(error.localizedDescription)
    }

    static func sanitizeRelativePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains("..") else {
            return nil
        }
        return trimmed
    }

    static func detectIsUbiquitous(_ url: URL) -> Bool {
        if FileManager.default.isUbiquitousItem(at: url) {
            return true
        }
        let path = url.path
        return path.contains("Mobile Documents") || path.contains("com~apple~CloudDocs")
    }

    /// 构造友好的脱敏路径提示（避免暴露容器绝对路径和 UUID）
    static func buildSafeDisplayHint(for url: URL, isUbiquitous: Bool) -> String {
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let tail = components.suffix(2).filter { part in
            // 过滤系统容器名与 UUID 段
            part.count < 32
                && part != "Documents"
                && part != "File Provider Storage"
                && !part.contains("~")
        }
        let prefix = isUbiquitous ? "iCloud 云盘" : "我的 iPhone"
        if tail.isEmpty {
            let name = url.lastPathComponent.isEmpty ? "识别目录" : url.lastPathComponent
            return "\(prefix) / \(name)"
        }
        return "\(prefix) / \(tail.joined(separator: " / "))"
    }
}
