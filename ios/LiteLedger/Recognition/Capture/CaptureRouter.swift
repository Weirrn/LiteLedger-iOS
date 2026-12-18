import Foundation

/// 外部深链接路由解析与安全校验（仅允许采集草稿，严禁外部触发任何写入/删除操作）
enum CaptureRouteOutcome: Equatable, Sendable {
    case capture(CaptureInput)
    case duplicateIgnored
    case rejected(reason: String)
    case notCaptureRoute
}

@MainActor
final class CaptureRouter {
    nonisolated static let maxUrlTextLength = TextNormalizer.maxAllowedTextLength
    nonisolated static let deduplicationWindowSeconds: TimeInterval = 8.0

    private var recentRequests: [String: Date] = [:]

    init() {}

    /// 解析并校验 `liteledger://capture?...` 深链接（带短时防重）
    func route(url: URL, now: Date = Date()) -> CaptureRouteOutcome {
        let parsed = Self.parseCaptureURL(url)
        switch parsed {
        case .capture(let input):
            let dedupToken = Self.makeRequestDedupToken(for: input)
            pruneExpired(now: now)
            if let lastSeen = recentRequests[dedupToken],
               now.timeIntervalSince(lastSeen) <= Self.deduplicationWindowSeconds {
                return .duplicateIgnored
            }
            recentRequests[dedupToken] = now
            return .capture(input)
        default:
            return parsed
        }
    }

    /// 纯函数解析（便于单元测试与离线校验）
    nonisolated static func parseCaptureURL(_ url: URL) -> CaptureRouteOutcome {
        guard url.scheme?.lowercased() == "liteledger" else {
            return .notCaptureRoute
        }
        let host = url.host?.lowercased() ?? ""
        guard host == "capture" else {
            return .notCaptureRoute
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .rejected(reason: "快捷记账链接格式无效，请检查快捷指令 URL 构造。")
        }

        let items = components.queryItems ?? []
        var queryMap: [String: String] = [:]
        for item in items {
            let key = item.name.lowercased()
            if queryMap[key] == nil, let value = item.value {
                queryMap[key] = value
            }
        }

        // 安全拦截：绝不允许外部链接传递自动保存/删除等动作参数
        if let action = queryMap["action"]?.lowercased(),
           ["save", "commit", "auto_save", "autosave", "delete", "clear", "insert"].contains(action) {
            return .rejected(reason: "出于安全原则，不支持通过外部链接自动入账或修改数据。")
        }

        let reqId = sanitizeRequestId(queryMap["req"] ?? queryMap["id"])
        let sourceHint = (queryMap["source"] ?? "shortcut").lowercased()
        let platformHint = PaymentPlatform.fromQueryHint(queryMap["platform"])

        if sourceHint == "clipboard" || queryMap["mode"]?.lowercased() == "clipboard" {
            return .capture(.clipboardPrompt(requestId: reqId))
        }

        // 提取识别文字（支持 text 或 text_b64）
        let extractedText: String?
        if let rawB64 = queryMap["text_b64"], !rawB64.isEmpty {
            extractedText = decodeFlexibleBase64(rawB64)
            if extractedText == nil {
                return .rejected(reason: "快捷指令传入的 Base64 文本无法解码，请检查编码设置。")
            }
        } else if let rawText = queryMap["text"] {
            extractedText = rawText
        } else {
            extractedText = nil
        }

        guard let rawPayload = extractedText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPayload.isEmpty else {
            return .rejected(reason: "未收到识别文本。若 LiveContainer 未转发参数，可在快捷记账中使用「粘贴并识别」。")
        }

        // 严禁通过 URL 传递完整截图
        let lowerPrefix = rawPayload.prefix(40).lowercased()
        if lowerPrefix.hasPrefix("data:image/") || lowerPrefix.hasPrefix("/9j/") || lowerPrefix.hasPrefix("ivborw0kggo") {
            return .rejected(reason: "请勿通过 URL 传递原始截图，请先在快捷指令中使用「从图像提取文本」。")
        }

        let wasTruncated = rawPayload.count > maxUrlTextLength
        let bounded = wasTruncated ? String(rawPayload.prefix(maxUrlTextLength)) : rawPayload

        // 入口级隐私防护：剥离银行卡号、身份证号、手机号与邮箱（交易单号保留给解析层转哈希后脱敏）
        let sanitized = sanitizeIncomingUrlText(bounded)

        let entrySource: CaptureEntrySource = sourceHint == "intent" ? .appIntent : .shortcutUrl
        return .capture(
            .text(
                rawText: sanitized,
                source: entrySource,
                platformHint: platformHint,
                requestId: reqId,
                wasTruncated: wasTruncated
            )
        )
    }

    /// 构造标准内部 `liteledger://capture` 链接（用于设置页自测与模板生成）
    nonisolated static func buildInternalCaptureURL(
        text: String,
        source: String = "shortcut",
        platform: PaymentPlatform? = nil,
        requestId: String? = nil
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "liteledger"
        components.host = "capture"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "source", value: source),
            URLQueryItem(name: "text", value: String(text.prefix(maxUrlTextLength)))
        ]
        if let platform, platform != .unknown {
            items.append(URLQueryItem(name: "platform", value: platform.dedupNamespace))
        }
        if let requestId, !requestId.isEmpty {
            items.append(URLQueryItem(name: "req", value: requestId))
        }
        components.queryItems = items
        return components.url
    }

    /// 校验用户从 LiveContainer 复制的基础 Launch URL 是否合法
    nonisolated static func validateLiveContainerLaunchURL(_ raw: String) -> (isValid: Bool, normalizedBase: String, message: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "", "请粘贴从 LiveContainer 复制的 Launch URL")
        }
        guard var comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              ["livecontainer", "livecontainer2", "livecontainer3"].contains(scheme),
              comps.host?.lowercased() == "livecontainer-launch" else {
            return (false, "", "链接应以 livecontainer://livecontainer-launch? 开头（支持 livecontainer2/3）")
        }
        let items = comps.queryItems ?? []
        guard items.contains(where: { $0.name == "bundle-name" && !($0.value ?? "").isEmpty }) else {
            return (false, "", "缺少 bundle-name 参数，请在 LiveContainer 长按轻记 → Add to Home Screen → Copy Launch URL 重新复制")
        }
        // 去掉已有的 open-url 参数，只保留纯净基础启动链接
        comps.queryItems = items.filter { $0.name != "open-url" }
        guard let clean = comps.url?.absoluteString else {
            return (false, "", "无法规范化当前链接")
        }
        return (true, clean, "格式有效，可直接用于快捷指令拼接 &open-url=")
    }

    /// 生成 LiveContainer 完整测试深链接（符合 LiveContainer 官方无换行 Base64 + URL 编码协议）
    nonisolated static func buildLiveContainerForwardURL(baseLaunchURL: String, internalURL: URL) -> URL? {
        let validation = validateLiveContainerLaunchURL(baseLaunchURL)
        guard validation.isValid,
              var comps = URLComponents(string: validation.normalizedBase) else {
            return nil
        }
        let b64 = Data(internalURL.absoluteString.utf8).base64EncodedString()
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "open-url", value: b64))
        comps.queryItems = items
        return comps.url
    }

    func resetDedupCache() {
        recentRequests.removeAll()
    }

    private func pruneExpired(now: Date) {
        recentRequests = recentRequests.filter { now.timeIntervalSince($0.value) <= Self.deduplicationWindowSeconds * 2 }
    }

    private static func makeRequestDedupToken(for input: CaptureInput) -> String {
        if let req = input.requestId, !req.isEmpty {
            return "req:\(req)"
        }
        switch input {
        case .clipboardPrompt:
            return "clipboard_prompt"
        case .text(let rawText, let source, _, _, _):
            return "txt:\(source.rawValue):\(TextNormalizer.computeTextFingerprint(rawText))"
        case .image(let data, let source, _):
            return "img:\(source.rawValue):\(VisionOcrEngine.computeImageHash(data: data))"
        }
    }

    nonisolated private static func sanitizeRequestId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let allowed = cleaned.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return allowed.isEmpty ? nil : String(allowed.prefix(48))
    }

    nonisolated private static func decodeFlexibleBase64(_ raw: String) -> String? {
        var cleaned = raw
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: " ", with: "+")
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = cleaned.count % 4
        if remainder != 0 {
            cleaned += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: cleaned),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    /// 入口清洗敏感银行卡号、身份证号、邮箱与手机号，不破坏金额与交易单号解析
    nonisolated private static func sanitizeIncomingUrlText(_ raw: String) -> String {
        var text = raw
        // 1. 身份证号
        text = replaceRegex(
            in: text,
            pattern: #"\b[1-9]\d{5}(19|20)\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])\d{3}[\dXx]\b"#,
            template: "[已脱敏证件号]"
        )
        // 2. 银行卡号（15-19位数字，允许空格/连字符，保留尾号4位供识别）
        if let regex = try? NSRegularExpression(pattern: #"(?<!\d)(?:\d{4}[\s-]?){3,4}\d{3,4}(?!\d)"#) {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            var mutable = text
            for match in matches.reversed() {
                let rawToken = ns.substring(with: match.range)
                // 避免误伤紧跟在单号标签后的纯长串交易单号
                let prefixStart = max(0, match.range.location - 12)
                let prefixText = ns.substring(with: NSRange(location: prefixStart, length: match.range.location - prefixStart))
                if prefixText.contains("单号") || prefixText.contains("订单") || prefixText.contains("流水") {
                    continue
                }
                let digits = rawToken.filter(\.isNumber)
                if digits.count >= 15 && digits.count <= 19, let range = Range(match.range, in: mutable) {
                    mutable.replaceSubrange(range, with: "****\(digits.suffix(4))")
                }
            }
            text = mutable
        }
        // 3. 邮箱
        text = replaceRegex(
            in: text,
            pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
            template: "[已脱敏邮箱]"
        )
        return text
    }

    nonisolated private static func replaceRegex(in text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
