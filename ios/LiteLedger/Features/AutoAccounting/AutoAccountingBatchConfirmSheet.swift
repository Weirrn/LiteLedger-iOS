import SwiftUI
import UIKit

/// 统一智能记账批量入账确认面板（支持单笔紧凑布局与多笔分组批量确认）
struct AutoAccountingBatchConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let coordinator: AutoAccountingCoordinator
    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    let aiConfigStore: AiConfigStore
    let onOpenManualEntry: () -> Void
    let onOpenAiSettings: () -> Void

    @State private var editingTask: AutoAccountingTask?
    @State private var previewImagePayload: PreviewImagePayload?
    @State private var inspectingTransaction: TransactionSnapshot?
    @State private var selectAllTipMessage: String?
    @State private var commitAlertMessage: String?
    @State private var confirmFeedbackTrigger = false

    private struct PreviewImagePayload: Identifiable {
        let id = UUID()
        let image: UIImage
        let title: String
    }

    private var readyTasks: [AutoAccountingTask] {
        coordinator.pendingTasks.filter { $0.status == .readyToConfirm }
    }

    private var reviewTasks: [AutoAccountingTask] {
        coordinator.pendingTasks.filter { $0.status == .needsReview }
    }

    private var duplicateTasks: [AutoAccountingTask] {
        coordinator.pendingTasks.filter { $0.status == .suspectedDuplicate }
    }

    private var failedTasks: [AutoAccountingTask] {
        coordinator.pendingTasks.filter { $0.status == .failed }
    }

    private var recognizedTasksCount: Int {
        readyTasks.count + reviewTasks.count + duplicateTasks.count
    }

    private var selectedTasks: [AutoAccountingTask] {
        coordinator.pendingTasks.filter { $0.isSelectedForConfirm && $0.canBeSelectedByUser }
    }

    private var selectedExpenseCents: Int64 {
        selectedTasks.reduce(Int64(0)) { acc, task in
            guard let d = task.draft, d.type.cashFlowDirection == .out else { return acc }
            return acc + d.amountCents
        }
    }

    private var selectedIncomeCents: Int64 {
        selectedTasks.reduce(Int64(0)) { acc, task in
            guard let d = task.draft, d.type.cashFlowDirection == .in else { return acc }
            return acc + d.amountCents
        }
    }

    private var readyExpenseTotalCents: Int64 {
        readyTasks.reduce(Int64(0)) { acc, task in
            guard let d = task.draft, d.type.cashFlowDirection == .out else { return acc }
            return acc + d.amountCents
        }
    }

    private var allSafeSelected: Bool {
        !readyTasks.isEmpty && readyTasks.allSatisfy(\.isSelectedForConfirm)
    }

    private var isCompactSingleMode: Bool {
        coordinator.pendingTasks.count == 1 && failedTasks.isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if coordinator.pendingTasks.isEmpty {
                    emptyStateView
                } else if isCompactSingleMode, let single = coordinator.pendingTasks.first {
                    singleTaskCompactView(single)
                } else {
                    batchListView
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后处理") {
                        coordinator.deferBatchForLater()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("智能记账")
                            .font(.headline)
                        if recognizedTasksCount > 0 {
                            Text("识别到 \(recognizedTasksCount) 笔交易")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else if !failedTasks.isEmpty {
                            Text("\(failedTasks.count) 张待处理")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        coordinator.triggerManualScan(showFeedbackToast: true)
                    } label: {
                        if coordinator.progress.isActive {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(coordinator.progress.isActive)
                    .accessibilityLabel("刷新扫描目录")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if recognizedTasksCount > 0 {
                    stickyBottomBar
                }
            }
            .sheet(item: $editingTask) { task in
                AutoAccountingTaskEditSheet(
                    task: task,
                    coordinator: coordinator,
                    ledgerStore: ledgerStore,
                    preferences: preferences,
                    aiConfigStore: aiConfigStore,
                    onInspectExisting: { tx in
                        inspectingTransaction = tx
                    },
                    onOpenAiSettings: onOpenAiSettings
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $previewImagePayload) { payload in
                FullScreenReceiptViewer(image: payload.image, title: payload.title)
            }
            .sheet(item: $inspectingTransaction) { existing in
                TransactionDetailSheet(
                    ledgerStore: ledgerStore,
                    preferences: preferences,
                    transaction: existing,
                    initialEditing: false,
                    initialRefundMode: false,
                    autoAccountingCoordinator: coordinator
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .alert("部分账单未能入账", isPresented: Binding(
                get: { commitAlertMessage != nil },
                set: { if !$0 { commitAlertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(commitAlertMessage ?? "")
            }
            .sensoryFeedback(.success, trigger: confirmFeedbackTrigger)
            .onDisappear {
                // 下滑关闭同样保留全部待处理结果，避免短时间内对同一批数据反复自动弹出
                if !coordinator.pendingTasks.isEmpty {
                    coordinator.deferBatchForLater()
                } else {
                    coordinator.shouldAutoPresentBatchSheet = false
                }
            }
        }
    }

    // MARK: - 单笔紧凑布局

    private func singleTaskCompactView(_ task: AutoAccountingTask) -> some View {
        let draft = task.draft
        let category = CategoryCatalog.byId(draft?.categoryId ?? "other", custom: preferences.customCategories)
        let hidden = preferences.privacyBlurEnabled
        let preview = coordinator.loadTaskPreviewImage(for: task)

        return ScrollView {
            VStack(spacing: 14) {
                if !task.duplicateAlerts.isEmpty {
                    duplicateAlertBanner(for: task)
                }

                if let notice = buildSingleReviewNotice(task) {
                    warningStrip(text: notice)
                }

                // 主信息卡
                VStack(spacing: 14) {
                    HStack(spacing: 12) {
                        CategoryIconBadge(category: category, size: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(draft?.merchant.isEmpty == false ? draft!.merchant : "待补充商家")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text(singleMetaSubtitle(task: task, category: category))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if let draft {
                            Text(formattedSignedAmount(draft: draft, hidden: hidden))
                                .font(.system(.title2, design: .rounded).weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(amountColor(for: draft.type))
                        }
                    }

                    if let draft, draft.originalAmountCents > draft.amountCents && draft.discountCents > 0 && !hidden {
                        HStack {
                            Text("原价 \(Formatters.formatYuan(cents: draft.originalAmountCents)) · 已优惠 \(Formatters.formatYuan(cents: draft.discountCents))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }

                    Divider()

                    HStack(spacing: 12) {
                        Button {
                            editingTask = task
                        } label: {
                            Label("编辑信息", systemImage: "pencil")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            coordinator.ignoreTask(id: task.id)
                            if coordinator.pendingTasks.isEmpty { dismiss() }
                        } label: {
                            Label("忽略", systemImage: "xmark")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(16)
                .background {
                    SummaryBackground()
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }

                // 原始截图缩略图预览卡
                if let preview {
                    Button {
                        previewImagePayload = PreviewImagePayload(image: preview, title: "原始支付截图")
                    } label: {
                        HStack(spacing: 12) {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 64, height: 84)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("原始支付截图")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(coordinator.settings.attachVoucherToBill
                                     ? "确认入账后将关联为交易凭证（\(coordinator.settings.retentionPolicy.label)）"
                                     : "当前未开启凭证关联，确认后不保留截图")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("轻点全屏查看与双指缩放")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(accent)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                // 如果该单笔属于需核对或疑似重复，提供明确勾选开关
                if !task.isSelectedForConfirm && task.canBeSelectedByUser {
                    Button {
                        coordinator.toggleTaskSelection(id: task.id)
                    } label: {
                        Label("已人工核对无误，允许入账", systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(accent)
                }
            }
            .padding(16)
        }
    }

    // MARK: - 多笔分组批量列表

    private var batchListView: some View {
        List {
            // 汇总卡片
            Section {
                batchSummaryCard
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .listRowBackground(SummaryBackground())

            if let tip = selectAllTipMessage {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(financeColors.budgetWarning)
                        Text(tip)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            selectAllTipMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 1. 待入账（高可信且字段完整，默认勾选）
            if !readyTasks.isEmpty {
                Section {
                    ForEach(readyTasks) { task in
                        taskRow(task)
                    }
                } header: {
                    HStack {
                        Text("待入账 \(readyTasks.count) 笔")
                        Spacer()
                        if readyExpenseTotalCents > 0 {
                            Text(Formatters.formatYuan(cents: readyExpenseTotalCents, privacyBlur: preferences.privacyBlurEnabled))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .textCase(nil)
                }
            }

            // 2. 需要核对（默认不选中）
            if !reviewTasks.isEmpty {
                Section {
                    ForEach(reviewTasks) { task in
                        taskRow(task)
                    }
                } header: {
                    Text("需要核对 \(reviewTasks.count) 笔")
                        .textCase(nil)
                } footer: {
                    Text("缺少关键字段、交易类型需确认或使用采集时间回退的记录默认不勾选，轻点编辑核对后即可入账。")
                }
            }

            // 3. 疑似重复（默认不选中）
            if !duplicateTasks.isEmpty {
                Section {
                    ForEach(duplicateTasks) { task in
                        VStack(alignment: .leading, spacing: 8) {
                            taskRow(task)
                            duplicateInlineFooter(for: task)
                        }
                    }
                } header: {
                    Text("疑似重复 \(duplicateTasks.count) 笔")
                        .textCase(nil)
                } footer: {
                    Text("疑似重复记录默认不选中，可先查看已有账单对比后再决定忽略或仍然入账。")
                }
            }

            // 4. 识别失败 / 非支付截图
            if !failedTasks.isEmpty {
                Section {
                    ForEach(failedTasks) { task in
                        failedTaskRow(task)
                    }
                } header: {
                    Text("识别失败 / 非支付截图 \(failedTasks.count) 张")
                        .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
    }

    private var batchSummaryCard: some View {
        let hidden = preferences.privacyBlurEnabled
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已勾选 \(selectedTasks.count) 笔准备入账")
                        .font(.subheadline.weight(.semibold))
                    Text("所有账单均需你确认后才会正式写入账本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if coordinator.progress.downloadingICloudCount > 0 {
                    Label("\(coordinator.progress.downloadingICloudCount) 张下载中", systemImage: "icloud.and.arrow.down")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.blue)
                }
            }

            HStack(spacing: 0) {
                summaryMetric(
                    label: "勾选支出",
                    value: Formatters.formatYuan(cents: selectedExpenseCents, privacyBlur: hidden),
                    color: selectedExpenseCents > 0 ? financeColors.expense : .secondary
                )
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 0.5, height: 26)
                    .padding(.horizontal, 12)
                summaryMetric(
                    label: "勾选收入 / 退款",
                    value: Formatters.formatYuan(cents: selectedIncomeCents, privacyBlur: hidden),
                    color: selectedIncomeCents > 0 ? financeColors.income : .secondary
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func summaryMetric(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 列表单行

    private func taskRow(_ task: AutoAccountingTask) -> some View {
        let draft = task.draft
        let category = CategoryCatalog.byId(draft?.categoryId ?? "other", custom: preferences.customCategories)
        let hidden = preferences.privacyBlurEnabled
        let title = (draft?.merchant.isEmpty == false) ? draft!.merchant : "未识别商家"

        return HStack(spacing: 11) {
            // 复选框按钮
            Button {
                coordinator.toggleTaskSelection(id: task.id)
            } label: {
                Image(systemName: task.isSelectedForConfirm ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(
                        task.isSelectedForConfirm
                            ? accent
                            : (task.canBeSelectedByUser ? Color.secondary.opacity(0.55) : Color.secondary.opacity(0.25))
                    )
                    .frame(width: 28, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!task.canBeSelectedByUser)
            .accessibilityLabel(task.isSelectedForConfirm ? "取消勾选" : "勾选入账")

            // 点击主体进入单笔编辑
            Button {
                editingTask = task
            } label: {
                HStack(spacing: 10) {
                    CategoryIconBadge(category: category, size: 34)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(draft?.merchant.isEmpty == true ? financeColors.budgetWarning : .primary)
                                .lineLimit(1)

                            if let badge = draft?.type.shortBadge {
                                Text(badge)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(amountColor(for: draft?.type ?? .expense).opacity(0.13), in: Capsule())
                                    .foregroundStyle(amountColor(for: draft?.type ?? .expense))
                            }

                            Spacer(minLength: 4)

                            if let draft {
                                Text(formattedSignedAmount(draft: draft, hidden: hidden))
                                    .font(.system(.callout, design: .rounded).weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(amountColor(for: draft.type))
                            }
                        }

                        HStack(spacing: 6) {
                            Text(rowSubtitle(task: task, category: category))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let draft {
                                Text(Formatters.formatTime(date: draft.transactionDate))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        if let warning = compactRowWarning(for: task) {
                            Text(warning)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(financeColors.budgetWarning)
                                .lineLimit(2)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 原始截图快捷预览图标
            Button {
                if let img = coordinator.loadTaskPreviewImage(for: task) {
                    previewImagePayload = PreviewImagePayload(image: img, title: title)
                }
            } label: {
                Image(systemName: "photo")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 32)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看原始截图")
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                coordinator.ignoreTask(id: task.id)
            } label: {
                Label("忽略", systemImage: "xmark.circle")
            }
            Button {
                Task { await coordinator.retryRecognition(taskId: task.id) }
            } label: {
                Label("重识", systemImage: "arrow.clockwise")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button("编辑账单", systemImage: "pencil") { editingTask = task }
            Button("查看原始截图", systemImage: "photo") {
                if let img = coordinator.loadTaskPreviewImage(for: task) {
                    previewImagePayload = PreviewImagePayload(image: img, title: title)
                }
            }
            Button("重新识别", systemImage: "arrow.clockwise") {
                Task { await coordinator.retryRecognition(taskId: task.id) }
            }
            Button("忽略此记录", systemImage: "trash", role: .destructive) {
                coordinator.ignoreTask(id: task.id)
            }
        }
    }

    private func duplicateInlineFooter(for task: AutoAccountingTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(task.duplicateAlerts) { alert in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(financeColors.budgetWarning)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(alert.sourceKind.badgeLabel)：\(alert.reasons.joined(separator: "；"))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let uid = alert.relatedTransactionUid,
                       let existing = coordinator.findExistingTransaction(uid: uid) {
                        Button("查看已有") {
                            inspectingTransaction = existing
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
        }
        .padding(.leading, 38)
        .padding(.bottom, 2)
    }

    private func duplicateAlertBanner(for task: AutoAccountingTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("检测到疑似重复账单", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(financeColors.budgetWarning)

            ForEach(task.duplicateAlerts) { alert in
                HStack {
                    Text("• \(alert.reasons.joined(separator: "；"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let uid = alert.relatedTransactionUid,
                       let existing = coordinator.findExistingTransaction(uid: uid) {
                        Button("查看已有账单") {
                            inspectingTransaction = existing
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            }
        }
        .padding(14)
        .background(financeColors.budgetWarningContainer.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func failedTaskRow(_ task: AutoAccountingTask) -> some View {
        let thumb = coordinator.loadTaskPreviewImage(for: task)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let thumb {
                    Button {
                        previewImagePayload = PreviewImagePayload(image: thumb, title: task.sourceFileName)
                    } label: {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 54)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(task.sourceFileName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(task.failureReason ?? "未能提取有效交易信息")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    Task { await coordinator.retryRecognition(taskId: task.id) }
                } label: {
                    Label("重新识别", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    dismiss()
                    onOpenManualEntry()
                } label: {
                    Label("手动记账", systemImage: "pencil")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(role: .destructive) {
                    coordinator.ignoreTask(id: task.id)
                } label: {
                    Text("忽略")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 底部确认操作栏

    private var stickyBottomBar: some View {
        let count = selectedTasks.count
        let riskyCount = reviewTasks.count + duplicateTasks.count

        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if !isCompactSingleMode {
                    Button {
                        if allSafeSelected {
                            coordinator.deselectAllTasks()
                            selectAllTipMessage = nil
                        } else {
                            let res = coordinator.selectAllSafeTasks()
                            if res.skippedRiskyCount > 0 {
                                selectAllTipMessage = "已全选 \(res.selectedCount) 笔待入账；另有 \(res.skippedRiskyCount) 笔需核对或疑似重复项未自动勾选，请核对后手动选择。"
                            } else {
                                selectAllTipMessage = nil
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: allSafeSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(allSafeSelected ? accent : .secondary)
                            Text(allSafeSelected ? "取消全选" : (riskyCount > 0 ? "全选安全项" : "全选"))
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .disabled(readyTasks.isEmpty && count == 0)
                }

                Spacer(minLength: 4)

                Button {
                    performBatchCommit()
                } label: {
                    HStack(spacing: 8) {
                        if coordinator.isCommitting {
                            ProgressView().controlSize(.small)
                        }
                        Text(count == 1 && isCompactSingleMode ? "确认入账" : "确认入账 \(count) 笔")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(minWidth: isCompactSingleMode ? 220 : 156)
                }
                .ledgerAction()
                .controlSize(.large)
                .disabled(count == 0 || coordinator.isCommitting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("暂无待确认账单", systemImage: "checkmark.circle")
        } description: {
            Text("所有已识别的支付截图都已处理完毕。")
        } actions: {
            Button("完成") { dismiss() }
                .ledgerAction()
        }
    }

    private func warningStrip(text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(financeColors.budgetWarning)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(12)
        .background(financeColors.budgetWarningContainer.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 行为与文案辅助

    private func performBatchCommit() {
        let report = coordinator.commitSelectedTasks()
        if !report.confirmedTransactionUids.isEmpty {
            confirmFeedbackTrigger.toggle()
        }
        if !report.failedTaskIds.isEmpty {
            commitAlertMessage = "成功入账 \(report.confirmedTransactionUids.count) 笔，\(report.failedTaskIds.count) 笔失败（已保留原图待重试）：\n\(report.failureMessages.joined(separator: "\n"))"
        } else if coordinator.pendingTasks.isEmpty {
            dismiss()
        }
    }

    private func singleMetaSubtitle(task: AutoAccountingTask, category: LedgerCategory) -> String {
        guard let draft = task.draft else { return category.name }
        var parts = [category.name]
        if !draft.paymentMethod.isEmpty { parts.append(draft.paymentMethod) }
        if !draft.fundingSource.isEmpty && draft.fundingSource != draft.paymentMethod {
            parts.append(draft.fundingSource)
        }
        parts.append(Formatters.formatShortDateTime(date: draft.transactionDate))
        return parts.joined(separator: " · ")
    }

    private func rowSubtitle(task: AutoAccountingTask, category: LedgerCategory) -> String {
        guard let draft = task.draft else { return category.name }
        var parts = [category.name]
        if !draft.paymentMethod.isEmpty {
            parts.append(draft.paymentMethod)
        } else if draft.paymentPlatform != .unknown {
            parts.append(draft.paymentPlatform.displayName)
        }
        if !draft.fundingSource.isEmpty && draft.fundingSource != draft.paymentMethod {
            parts.append(draft.fundingSource)
        }
        return parts.joined(separator: " · ")
    }

    private func compactRowWarning(for task: AutoAccountingTask) -> String? {
        guard let draft = task.draft else { return task.failureReason }
        if let notice = draft.specialScenarioNotice, !notice.isEmpty {
            return notice
        }
        if draft.merchant.isEmpty {
            return "缺少商家名称，请轻点补充"
        }
        if draft.uncertainFields.contains("amount") {
            return "请核对实付金额"
        }
        if let hint = draft.timeSource.displayHint {
            return hint
        }
        return nil
    }

    private func buildSingleReviewNotice(_ task: AutoAccountingTask) -> String? {
        guard let draft = task.draft else { return task.failureReason }
        var notes: [String] = []
        if let special = draft.specialScenarioNotice, !special.isEmpty {
            notes.append(special)
        }
        if draft.merchant.isEmpty {
            notes.append("未识别到商家名称，建议补充")
        }
        if let timeHint = draft.timeSource.displayHint,
           !(draft.specialScenarioNotice?.contains("采集时间") == true) {
            notes.append(timeHint)
        }
        return notes.isEmpty ? nil : notes.joined(separator: "；")
    }

    private func formattedSignedAmount(draft: PersistedRecognizedDraft, hidden: Bool) -> String {
        if hidden { return "¥****" }
        let prefix: String
        switch draft.type.cashFlowDirection {
        case .out: prefix = "-"
        case .in: prefix = "+"
        case .internal: prefix = ""
        }
        return "\(prefix)\(Formatters.formatYuan(cents: draft.amountCents, includeSymbol: false))"
    }

    private func amountColor(for type: TransactionType) -> Color {
        switch type {
        case .expense: return .primary
        case .income: return financeColors.income
        case .refund: return financeColors.refund
        case .lend, .lendRepay, .borrow, .borrowRepay: return financeColors.loan
        }
    }
}
