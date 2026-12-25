import SwiftUI

/// 首页明细列表顶部轻量级自动记账状态与待处理入口横幅（不阻塞主界面、不遮挡导航与快捷按钮）
struct AutoAccountingLedgerBanner: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors

    let coordinator: AutoAccountingCoordinator
    let preferences: PreferencesStore
    let onOpenBatchConfirm: () -> Void
    let onOpenAutoAccountingSettings: () -> Void

    private var readyAndReviewTasks: [AutoAccountingTask] {
        coordinator.pendingTasks.filter { $0.status != .failed }
    }

    private var failedCount: Int {
        coordinator.failedTasks.count
    }

    private var shouldDisplay: Bool {
        if coordinator.showProgressBanner && coordinator.progress.isActive {
            return true
        }
        if !coordinator.pendingTasks.isEmpty {
            return true
        }
        if coordinator.settings.isEnabled && coordinator.authorizationStatus.needsAttention {
            return true
        }
        return false
    }

    var body: some View {
        if shouldDisplay {
            VStack(spacing: 10) {
                if coordinator.showProgressBanner && coordinator.progress.isActive {
                    progressBannerView
                }

                if !coordinator.pendingTasks.isEmpty {
                    pendingEntryView
                }

                if coordinator.settings.isEnabled && coordinator.authorizationStatus.needsAttention {
                    authorizationAlertView
                }
            }
        }
    }

    // MARK: - 1. 后台识别进度条

    private var progressBannerView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(accent)

                Text(coordinator.progress.isScanning ? "正在扫描新增支付截图" : "正在识别支付截图")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 6)

                if coordinator.progress.totalCount > 0 {
                    Text("\(coordinator.progress.completedCount) / \(coordinator.progress.totalCount)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if coordinator.progress.totalCount > 0 {
                BudgetProgressBar(
                    progress: coordinator.progress.fraction,
                    tint: accent,
                    height: 5
                )
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 2. 稍后处理 / 待入账轻量入口

    private var pendingEntryView: some View {
        let count = readyAndReviewTasks.count
        let totalExpenseCents = readyAndReviewTasks.reduce(Int64(0)) { acc, task in
            guard let draft = task.draft, draft.type.cashFlowDirection == .out else { return acc }
            return acc + draft.amountCents
        }
        let hidden = preferences.privacyBlurEnabled

        let headline: String = {
            if count > 0 && failedCount > 0 {
                return "\(count) 笔待入账 · \(failedCount) 张需处理"
            } else if count > 0 {
                return "\(count) 笔待入账"
            } else {
                return "\(failedCount) 张截图未能自动识别"
            }
        }()

        let subtitle: String = {
            if count > 0 {
                if totalExpenseCents > 0 {
                    return "待确认支出 \(Formatters.formatCompactYuan(cents: totalExpenseCents, privacyBlur: hidden)) · 核对后统一入账"
                }
                return "点击查看识别结果并确认入账"
            }
            return "点击查看原图、重试或忽略"
        }()

        return Button(action: onOpenBatchConfirm) {
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "doc.viewfinder")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text("去确认")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(accent.opacity(0.11), in: Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. 目录授权失效轻量提示

    private var authorizationAlertView: some View {
        Button(action: onOpenAutoAccountingSettings) {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(financeColors.budgetWarning)
                    .frame(width: 28, height: 28)
                    .background(financeColors.budgetWarningContainer, in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text("自动记账目录\(coordinator.authorizationStatus.label)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("已有待处理账单不受影响，轻点前往重新授权")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
