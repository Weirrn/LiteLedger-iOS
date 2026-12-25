import AppIntents
import Foundation
import Observation

/// 全局导航路由，供 App Intents（操作按钮 / 快捷指令 / Siri）与 DeepLink 共同驱动
@MainActor
@Observable
final class AppNavigationRouter {
    static let shared = AppNavigationRouter()

    enum PendingRoute: Equatable {
        case quickRecord
        case quickScan
        case quickCapture(CaptureInput)
        case budget
        case loans
        case templates
        case recurring
    }

    var pendingRoute: PendingRoute?

    private init() {}

    func trigger(_ route: PendingRoute) {
        pendingRoute = route
    }

    func consume() -> PendingRoute? {
        defer { pendingRoute = nil }
        return pendingRoute
    }
}

/// 快捷指令：「轻记 · 记一笔」（支持绑定 iPhone 17 操作按钮或轻点背面）
struct QuickRecordIntent: AppIntent {
    static let title: LocalizedStringResource = "记一笔"
    static let description = IntentDescription("快速打开轻记并弹出记账面板。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppNavigationRouter.shared.trigger(.quickRecord)
        return .result()
    }
}

/// 快捷指令：「轻记 · 识图记账」（支持绑定 iPhone 17 操作按钮或截屏后快捷调用）
struct QuickScanIntent: AppIntent {
    static let title: LocalizedStringResource = "识图记账"
    static let description = IntentDescription("快速打开轻记的本地 OCR 与 AI 账单识图页面。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppNavigationRouter.shared.trigger(.quickScan)
        return .result()
    }
}

/// 快捷指令：「查看本月预算」
struct OpenBudgetIntent: AppIntent {
    static let title: LocalizedStringResource = "查看本月预算"
    static let description = IntentDescription("直接打开轻记的月度预算与消费节奏页面。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppNavigationRouter.shared.trigger(.budget)
        return .result()
    }
}

/// 快捷指令（独立安装版扩展 · 方案 C）：直接接收系统 OCR 文字并拉起轻记确认面板（严禁静默入账）
struct CapturePaymentTextIntent: AppIntent {
    static let title: LocalizedStringResource = "识别账单文字"
    static let description = IntentDescription("接收快捷指令从截屏提取的支付文字，打开轻记并展示确认记账面板（人工确认后才入账）。")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "支付页面文字")
    var paymentText: String

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = paymentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let input: CaptureInput
        if trimmed.isEmpty {
            input = .clipboardPrompt(requestId: UUID().uuidString)
        } else {
            let truncated = trimmed.count > CaptureRouter.maxUrlTextLength
            input = .text(
                rawText: String(trimmed.prefix(CaptureRouter.maxUrlTextLength)),
                source: .appIntent,
                platformHint: nil,
                requestId: UUID().uuidString,
                wasTruncated: truncated
            )
        }
        AppNavigationRouter.shared.trigger(.quickCapture(input))
        return .result()
    }
}

struct LiteLedgerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: QuickRecordIntent(),
            phrases: [
                "用\(.applicationName)记一笔",
                "打开\(.applicationName)记账"
            ],
            shortTitle: "记一笔",
            systemImageName: "plus.circle.fill"
        )
        AppShortcut(
            intent: QuickScanIntent(),
            phrases: [
                "用\(.applicationName)识图记账",
                "用\(.applicationName)扫描小票"
            ],
            shortTitle: "识图记账",
            systemImageName: "doc.text.viewfinder"
        )
        AppShortcut(
            intent: OpenBudgetIntent(),
            phrases: [
                "查看\(.applicationName)本月预算"
            ],
            shortTitle: "本月预算",
            systemImageName: "chart.pie.fill"
        )
    }
}
