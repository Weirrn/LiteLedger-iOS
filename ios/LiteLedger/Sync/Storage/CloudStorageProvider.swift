import Foundation

/// 预设 WebDAV 服务商（默认坚果云，同时开放自定义任意标准 WebDAV）
enum WebDAVServerPreset: String, CaseIterable, Identifiable, Sendable {
    case nutstore = "nutstore"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nutstore: return "坚果云"
        case .custom: return "自定义 WebDAV"
        }
    }

    var defaultBaseUrl: String {
        switch self {
        case .nutstore: return "https://dav.jianguoyun.com/dav/"
        case .custom: return "https://"
        }
    }
}

/// WebDAV 连接配置（不含密码明文；密码仅保存在 KeychainStore.syncShared）
struct CloudStorageConfig: Equatable, Sendable {
    static let passwordKeychainAccount = "webdav_app_password"

    let baseUrl: String
    let remoteRootPath: String
    let username: String
    let allowInsecureLocalHTTP: Bool

    init(
        baseUrl: String = WebDAVServerPreset.nutstore.defaultBaseUrl,
        remoteRootPath: String = "LiteLedger",
        username: String,
        allowInsecureLocalHTTP: Bool = false
    ) {
        self.baseUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remoteRootPath = remoteRootPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.allowInsecureLocalHTTP = allowInsecureLocalHTTP
    }

    var isNutstore: Bool {
        baseUrl.lowercased().contains("jianguoyun.com")
    }
}

/// 远端目录列表条目
struct CloudRemoteEntry: Equatable, Sendable {
    let name: String
    let relativePath: String
    let isDirectory: Bool
    let contentLength: Int64?
    let etag: String?
    let lastModified: Date?
}

/// 统一云存储语义错误（屏蔽底层 HTTP 细节，避免泄露敏感信息）
enum CloudStorageError: LocalizedError, Equatable, Sendable {
    case invalidConfiguration(String)
    case insecureUrlNotAllowed
    case unauthorized
    case forbidden(String?)
    case notFound(String)
    case preconditionFailed
    case rateLimited(retryAfterSeconds: Int?)
    case insufficientStorage
    case serverError(statusCode: Int)
    case networkFailure(String)
    case xmlParseFailed

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let msg):
            return "WebDAV 配置无效：\(msg)"
        case .insecureUrlNotAllowed:
            return "为保障账单数据安全，仅允许使用 HTTPS 连接 WebDAV 服务器"
        case .unauthorized:
            return "WebDAV 账号或应用专用密码无效，请重新核对"
        case .forbidden(let detail):
            return detail ?? "服务器拒绝访问该同步目录，请检查权限或目录设置"
        case .notFound(let path):
            return "远端路径不存在：\(path)"
        case .preconditionFailed:
            return "远端文件版本已变化"
        case .rateLimited(let seconds):
            if let seconds, seconds > 0 {
                return "请求过于频繁，请约 \(max(1, seconds / 60)) 分钟后重试"
            }
            return "触发服务器访问频率限制，已自动暂停同步稍后重试"
        case .insufficientStorage:
            return "云端存储空间或流量配额不足，请检查云盘账户"
        case .serverError(let code):
            return "WebDAV 服务器返回异常（HTTP \(code)），请稍后重试"
        case .networkFailure(let reason):
            return "网络连接异常：\(reason)"
        case .xmlParseFailed:
            return "无法解析服务器返回的目录列表"
        }
    }

    var isTransient: Bool {
        switch self {
        case .rateLimited, .serverError, .networkFailure:
            return true
        default:
            return false
        }
    }
}

/// 云存储抽象协议（未来可扩展 iCloud Drive / S3 / 其他后端，业务同步引擎不感知底层协议）
protocol CloudStorageProvider: Sendable {
    /// 校验凭据并确保同步根目录可读写
    func testConnection() async throws
    /// 逐级确保相对目录存在（例如 "ops"、"attachments/ab"）
    func ensureDirectory(_ relativePath: String) async throws
    /// 列举相对目录下的直接子项（Depth: 1），目录不存在时返回 `CloudStorageError.notFound`
    func listDirectory(_ relativePath: String) async throws -> [CloudRemoteEntry]
    /// 下载文件完整字节
    func download(_ relativePath: String) async throws -> Data
    /// 下载文件前 `maxBytes` 字节（用于 .llbak 摘要头快速预览，服务端不支持 Range 时自动回退完整下载）
    func downloadPrefix(_ relativePath: String, maxBytes: Int) async throws -> Data
    /// 上传或写入文件（若目标已存在则覆盖；同步协议通过不可变文件名避免并发覆盖）
    func upload(_ relativePath: String, data: Data) async throws
    /// 删除文件或目录（404 视为幂等成功）
    func delete(_ relativePath: String) async throws
}

extension CloudStorageProvider {
    func downloadPrefix(_ relativePath: String, maxBytes: Int) async throws -> Data {
        let full = try await download(relativePath)
        return full.count > maxBytes ? full.prefix(maxBytes) : full
    }
}
