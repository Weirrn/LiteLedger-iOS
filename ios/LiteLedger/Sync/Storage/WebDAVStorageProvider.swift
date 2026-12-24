import Foundation

/// 基于标准 RFC 4918 WebDAV 的串行云存储实现（原生支持坚果云及 Nextcloud / Alist / 群晖 NAS 等通用 WebDAV）
/// - 使用 Swift `actor` 强制单设备串行请求（并发度 = 1），并内置请求最小间隔守卫，远离坚果云 600 次/30 分钟频限。
actor WebDAVStorageProvider: CloudStorageProvider {
    private let config: CloudStorageConfig
    private let authHeaderValue: String
    private let session: URLSession
    private let minRequestIntervalNanoseconds: UInt64
    private var lastRequestCompletedAt: ContinuousClock.Instant?

    private static let propfindBody = Data(
        """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:resourcetype/>
            <d:getcontentlength/>
            <d:getetag/>
            <d:getlastmodified/>
          </d:prop>
        </d:propfind>
        """.utf8
    )

    init(
        config: CloudStorageConfig,
        password: String,
        session: URLSession = .shared,
        minRequestIntervalMs: UInt64? = nil
    ) throws {
        let validatedUrl = try Self.validateBaseUrl(config.baseUrl, allowInsecureLocal: config.allowInsecureLocalHTTP)
        _ = validatedUrl
        guard !config.username.isEmpty else {
            throw CloudStorageError.invalidConfiguration("账号不能为空")
        }
        let cleanPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPassword.isEmpty else {
            throw CloudStorageError.invalidConfiguration("应用专用密码不能为空")
        }
        guard !config.remoteRootPath.isEmpty,
              !config.remoteRootPath.contains("..") else {
            throw CloudStorageError.invalidConfiguration("同步目录名无效")
        }

        self.config = config
        let rawCred = "\(config.username):\(cleanPassword)"
        let encoded = Data(rawCred.utf8).base64EncodedString()
        self.authHeaderValue = "Basic \(encoded)"
        self.session = session
        // 坚果云默认加 150ms 请求节流防风控突刺，自建服务器默认 30ms
        let intervalMs = minRequestIntervalMs ?? (config.isNutstore ? 150 : 30)
        self.minRequestIntervalNanoseconds = intervalMs * 1_000_000
    }

    // MARK: - CloudStorageProvider

    func testConnection() async throws {
        // 1. 先检查根 WebDAV 入口鉴权是否有效
        let rootUrl = try buildUrl(relativePath: "", includeRemoteRoot: false, isDirectory: true)
        let (_, response) = try await performRequest(
            method: "PROPFIND",
            url: rootUrl,
            headers: ["Depth": "0", "Content-Type": "application/xml; charset=utf-8"],
            body: Self.propfindBody
        )
        try validateStatus(response, path: "/", allowed: [200, 207])

        // 2. 确保同步根目录存在且可列举
        try await ensureDirectory("")
        _ = try await listDirectory("")
    }

    func ensureDirectory(_ relativePath: String) async throws {
        // 先用 1 次轻量 PROPFIND Depth:0 快速检测目标目录是否已存在，避免重复 MKCOL 消耗请求或触发部分服务端 403/405
        let targetUrl = try buildUrl(relativePath: relativePath, includeRemoteRoot: true, isDirectory: true)
        let (_, probeResp) = try await performRequest(
            method: "PROPFIND",
            url: targetUrl,
            headers: ["Depth": "0", "Content-Type": "application/xml; charset=utf-8"],
            body: Self.propfindBody
        )
        if [200, 207].contains(probeResp.statusCode) {
            return
        }

        let segments = normalizedSegments(for: relativePath)
        var accumulated: [String] = []
        let allSegments = config.remoteRootPath
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty } + segments

        for seg in allSegments {
            accumulated.append(seg)
            let url = try buildUrlFromAbsoluteSegments(accumulated, isDirectory: true)
            let (_, response) = try await performRequest(method: "MKCOL", url: url)
            // 201=新建成功; 405/301/200/204=目录已存在
            if [200, 201, 204, 301, 405].contains(response.statusCode) {
                continue
            }
            try validateStatus(response, path: accumulated.joined(separator: "/"), allowed: [201])
        }
    }

    func listDirectory(_ relativePath: String) async throws -> [CloudRemoteEntry] {
        let url = try buildUrl(relativePath: relativePath, includeRemoteRoot: true, isDirectory: true)
        let (data, response) = try await performRequest(
            method: "PROPFIND",
            url: url,
            headers: ["Depth": "1", "Content-Type": "application/xml; charset=utf-8"],
            body: Self.propfindBody
        )
        try validateStatus(response, path: relativePath, allowed: [200, 207])
        return try WebDAVMultistatusParser.parse(
            xmlData: data,
            requestedDirectoryPath: url.path,
            relativeBase: normalizedRelativeString(relativePath)
        )
    }

    func download(_ relativePath: String) async throws -> Data {
        let url = try buildUrl(relativePath: relativePath, includeRemoteRoot: true, isDirectory: false)
        let (data, response) = try await performRequest(method: "GET", url: url)
        try validateStatus(response, path: relativePath, allowed: [200])
        return data
    }

    func downloadPrefix(_ relativePath: String, maxBytes: Int) async throws -> Data {
        guard maxBytes > 0 else { return Data() }
        let url = try buildUrl(relativePath: relativePath, includeRemoteRoot: true, isDirectory: false)
        let (data, response) = try await performRequest(
            method: "GET",
            url: url,
            headers: ["Range": "bytes=0-\(maxBytes - 1)"]
        )
        try validateStatus(response, path: relativePath, allowed: [200, 206])
        return data
    }

    func upload(_ relativePath: String, data: Data) async throws {
        let url = try buildUrl(relativePath: relativePath, includeRemoteRoot: true, isDirectory: false)
        let (_, response) = try await performRequest(
            method: "PUT",
            url: url,
            headers: ["Content-Type": "application/octet-stream"],
            body: data
        )
        try validateStatus(response, path: relativePath, allowed: [200, 201, 204])
    }

    func delete(_ relativePath: String) async throws {
        let url = try buildUrl(relativePath: relativePath, includeRemoteRoot: true, isDirectory: false)
        let (_, response) = try await performRequest(method: "DELETE", url: url)
        // 404 视为幂等删除成功
        try validateStatus(response, path: relativePath, allowed: [200, 202, 204, 404])
    }

    // MARK: - 请求执行与限流守卫

    private func performRequest(
        method: String,
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        await throttleIfNeeded()

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(authHeaderValue, forHTTPHeaderField: "Authorization")
        request.setValue("LiteLedger-iOS/1.0", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = body

        let data: Data
        let rawResponse: URLResponse
        do {
            (data, rawResponse) = try await session.data(for: request)
        } catch let err as URLError {
            lastRequestCompletedAt = ContinuousClock.now
            throw CloudStorageError.networkFailure(err.localizedDescription)
        } catch {
            lastRequestCompletedAt = ContinuousClock.now
            throw CloudStorageError.networkFailure(error.localizedDescription)
        }

        lastRequestCompletedAt = ContinuousClock.now
        guard let http = rawResponse as? HTTPURLResponse else {
            throw CloudStorageError.networkFailure("无效的服务器响应")
        }
        return (data, http)
    }

    private func throttleIfNeeded() async {
        guard minRequestIntervalNanoseconds > 0, let last = lastRequestCompletedAt else { return }
        let elapsed = last.duration(to: .now)
        let minDur = Duration.nanoseconds(minRequestIntervalNanoseconds)
        if elapsed < minDur {
            let remaining = minDur - elapsed
            try? await Task.sleep(for: remaining)
        }
    }

    private func validateStatus(_ response: HTTPURLResponse, path: String, allowed: [Int]) throws {
        let code = response.statusCode
        if allowed.contains(code) { return }
        switch code {
        case 401:
            throw CloudStorageError.unauthorized
        case 403:
            throw CloudStorageError.forbidden(nil)
        case 404:
            throw CloudStorageError.notFound(path)
        case 412:
            throw CloudStorageError.preconditionFailed
        case 429, 503:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            throw CloudStorageError.rateLimited(retryAfterSeconds: retryAfter)
        case 507:
            throw CloudStorageError.insufficientStorage
        default:
            throw CloudStorageError.serverError(statusCode: code)
        }
    }

    // MARK: - URL 与路径安全构造

    static func validateBaseUrl(_ raw: String, allowInsecureLocal: Bool) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else {
            throw CloudStorageError.invalidConfiguration("服务器地址格式不正确")
        }
        if scheme == "https" {
            return url
        }
        if scheme == "http" && allowInsecureLocal && isLocalHost(host) {
            return url
        }
        throw CloudStorageError.insecureUrlNotAllowed
    }

    private static func isLocalHost(_ host: String) -> Bool {
        host == "localhost"
            || host == "127.0.0.1"
            || host == "::1"
            || host.hasPrefix("192.168.")
            || host.hasPrefix("10.")
            || host.hasSuffix(".local")
    }

    private func normalizedSegments(for relativePath: String) -> [String] {
        relativePath
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func normalizedRelativeString(_ relativePath: String) -> String {
        normalizedSegments(for: relativePath).joined(separator: "/")
    }

    private func buildUrl(relativePath: String, includeRemoteRoot: Bool, isDirectory: Bool) throws -> URL {
        var segs: [String] = []
        if includeRemoteRoot {
            segs += normalizedSegments(for: config.remoteRootPath)
        }
        segs += normalizedSegments(for: relativePath)
        return try buildUrlFromAbsoluteSegments(segs, isDirectory: isDirectory)
    }

    private func buildUrlFromAbsoluteSegments(_ segments: [String], isDirectory: Bool) throws -> URL {
        var url = try Self.validateBaseUrl(config.baseUrl, allowInsecureLocal: config.allowInsecureLocalHTTP)
        for seg in segments {
            url.appendPathComponent(seg, isDirectory: false)
        }
        if isDirectory && !url.absoluteString.hasSuffix("/") {
            guard let dirUrl = URL(string: url.absoluteString + "/") else {
                throw CloudStorageError.invalidConfiguration("无法构造目录路径")
            }
            return dirUrl
        }
        return url
    }
}

// MARK: - WebDAV PROPFIND XML Multistatus 解析器（兼容任意命名空间前缀）

enum WebDAVMultistatusParser {
    static func parse(
        xmlData: Data,
        requestedDirectoryPath: String,
        relativeBase: String
    ) throws -> [CloudRemoteEntry] {
        let delegate = ParserDelegate()
        let parser = XMLParser(data: xmlData)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse() else {
            throw CloudStorageError.xmlParseFailed
        }

        let normalizedReqPath = normalizePath(requestedDirectoryPath)
        var entries: [CloudRemoteEntry] = []

        for raw in delegate.items {
            guard !raw.href.isEmpty else { continue }
            let decodedHref = raw.href.removingPercentEncoding ?? raw.href
            let hrefPath: String
            if let asUrl = URL(string: raw.href), !asUrl.path.isEmpty {
                hrefPath = asUrl.path
            } else {
                hrefPath = decodedHref
            }
            let normalizedHrefPath = normalizePath(hrefPath)

            // 过滤掉被查询目录本身
            if normalizedHrefPath == normalizedReqPath {
                continue
            }

            let name = normalizedHrefPath.split(separator: "/").last.map(String.init) ?? ""
            guard !name.isEmpty else { continue }
            let relPath = relativeBase.isEmpty ? name : "\(relativeBase)/\(name)"

            entries.append(
                CloudRemoteEntry(
                    name: name,
                    relativePath: relPath,
                    isDirectory: raw.isCollection,
                    contentLength: raw.contentLength,
                    etag: cleanEtag(raw.etag),
                    lastModified: parseHttpDate(raw.lastModified)
                )
            )
        }

        return entries.sorted { $0.name < $1.name }
    }

    private static func normalizePath(_ path: String) -> String {
        let decoded = path.removingPercentEncoding ?? path
        let trimmed = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "/\(trimmed)"
    }

    private static func cleanEtag(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseHttpDate(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: raw) { return d }

        let rfc1123 = DateFormatter()
        rfc1123.locale = Locale(identifier: "en_US_POSIX")
        rfc1123.timeZone = TimeZone(secondsFromGMT: 0)
        rfc1123.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return rfc1123.date(from: raw)
    }

    private struct RawItem {
        var href: String = ""
        var isCollection: Bool = false
        var contentLength: Int64? = nil
        var etag: String? = nil
        var lastModified: String? = nil
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        var items: [RawItem] = []
        private var currentItem: RawItem?
        private var currentElement: String = ""
        private var currentBuffer: String = ""
        private var inResourceType = false

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = localName(elementName)
            currentElement = local
            currentBuffer = ""
            if local == "response" {
                currentItem = RawItem()
            } else if local == "resourcetype" {
                inResourceType = true
            } else if local == "collection" && inResourceType {
                currentItem?.isCollection = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentBuffer += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = localName(elementName)
            let text = currentBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            switch local {
            case "href":
                if currentItem?.href.isEmpty == true {
                    currentItem?.href = text
                }
            case "getcontentlength":
                currentItem?.contentLength = Int64(text)
            case "getetag":
                currentItem?.etag = text
            case "getlastmodified":
                currentItem?.lastModified = text
            case "resourcetype":
                inResourceType = false
            case "response":
                if let finished = currentItem {
                    items.append(finished)
                }
                currentItem = nil
            default:
                break
            }
            currentBuffer = ""
            currentElement = ""
        }

        private func localName(_ raw: String) -> String {
            if let colon = raw.lastIndex(of: ":") {
                return String(raw[raw.index(after: colon)...]).lowercased()
            }
            return raw.lowercased()
        }
    }
}
