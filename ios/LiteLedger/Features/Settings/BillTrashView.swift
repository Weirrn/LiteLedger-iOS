import SwiftUI

/// 账单回收站（最近删除）：30 天暂存、倒计时微胶囊、单笔/批量安全恢复与防多端复活彻底删除
struct BillTrashView: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.financeColors) private var financeColors
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore
    var isPresentedInSheet: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var isSelecting = false
    @State private var selectedUids: Set<String> = []
    @State private var previewItem: TrashedTransactionItem?
    @State private var pendingPermanentDeleteUids: [String] = []
    @State private var showEmptyTrashConfirm = false

    private var items: [TrashedTransactionItem] {
        ledgerStore.trashedTransactions
    }

    private var totalAmountCents: Int64 {
        items.reduce(Int64(0)) { $0 + $1.transaction.amountCents }
    }

    var body: some View {
        List {
            // 1. 顶部总览卡（对齐明细页与预算页三层视觉家族）
            Section {
                trashHeroCard
            }
            .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .listRowBackground(SummaryBackground())

            // 2. 已删除账单列表 / 空状态
            if items.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("回收站为空", systemImage: "trash.slash")
                    } description: {
                        Text("删除的账单会在这里暂存 \(LedgerStore.trashRetentionDays) 天，方便误删后随时一键找回。")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                Section {
                    ForEach(items) { item in
                        trashRow(item)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                if !isSelecting {
                                    Button {
                                        restoreItems([item.id])
                                    } label: {
                                        Label("恢复", systemImage: "arrow.uturn.backward")
                                    }
                                    .tint(financeColors.income)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !isSelecting {
                                    Button(role: .destructive) {
                                        pendingPermanentDeleteUids = [item.id]
                                    } label: {
                                        Label("彻底删除", systemImage: "trash.slash")
                                    }
                                }
                            }
                    }
                } header: {
                    HStack {
                        Text("已删除账单")
                        Spacer()
                        Text("右滑恢复 · 左滑彻底删除")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .observeBottomBarScroll(for: .settings)
        .toolbar(isPresentedInSheet ? .visible : .hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("最近删除")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isPresentedInSheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            if !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSelecting ? "完成" : "选择") {
                        toggleSelectionMode()
                    }
                    .fontWeight(isSelecting ? .semibold : .regular)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting && !items.isEmpty {
                batchActionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(item: $previewItem) { item in
            TrashItemDetailSheet(
                item: item,
                preferences: preferences,
                onRestore: {
                    previewItem = nil
                    restoreItems([item.id])
                },
                onPermanentDelete: {
                    previewItem = nil
                    pendingPermanentDeleteUids = [item.id]
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            pendingPermanentDeleteUids.count > 1
                ? "彻底删除所选 \(pendingPermanentDeleteUids.count) 笔账单？"
                : "彻底删除这笔账单？",
            isPresented: Binding(
                get: { !pendingPermanentDeleteUids.isEmpty },
                set: { if !$0 { pendingPermanentDeleteUids = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button("彻底删除", role: .destructive) {
                let uids = pendingPermanentDeleteUids
                pendingPermanentDeleteUids = []
                permanentlyDelete(uids)
            }
            Button("取消", role: .cancel) {
                pendingPermanentDeleteUids = []
            }
        } message: {
            Text("彻底删除后将无法再恢复，关联的本地票据照片也会一并清除。")
        }
        .confirmationDialog("清空回收站？", isPresented: $showEmptyTrashConfirm, titleVisibility: .visible) {
            Button("全部彻底删除（\(items.count) 笔）", role: .destructive) {
                emptyAllTrash()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将永久清除回收站内的全部 \(items.count) 笔账单与本地票据图片，此操作不可撤销。")
        }
        .onAppear {
            _ = ledgerStore.purgeExpiredTrashIfNeeded()
        }
    }

    // MARK: - 顶部总览卡

    private var trashHeroCard: some View {
        let hidden = preferences.privacyBlurEnabled
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.14))
                        .frame(width: 40, height: 40)
                        .overlay {
                            Circle()
                                .strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.5)
                        }
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("最近删除")
                        .font(.headline)
                    Text("删除的账单保留 \(LedgerStore.trashRetentionDays) 天，到期自动清除")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if !items.isEmpty && !isSelecting {
                    Button {
                        showEmptyTrashConfirm = true
                    } label: {
                        Text("清空")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(financeColors.budgetExceeded)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(financeColors.budgetExceeded.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if !items.isEmpty {
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 10) {
                            metricCell(title: "待清理账单", value: "\(items.count) 笔")
                            Divider().opacity(0.6)
                            metricCell(
                                title: "涉及金额",
                                value: Formatters.formatCompactYuan(cents: totalAmountCents, privacyBlur: hidden)
                            )
                        }
                    } else {
                        HStack(spacing: 0) {
                            metricCell(title: "待清理账单", value: "\(items.count) 笔")
                            Rectangle()
                                .fill(Color.primary.opacity(0.08))
                                .frame(width: 0.5, height: 26)
                                .padding(.horizontal, 12)
                                .accessibilityHidden(true)
                            metricCell(
                                title: "涉及金额",
                                value: Formatters.formatCompactYuan(cents: totalAmountCents, privacyBlur: hidden)
                            )
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 回收站列表行

    private func trashRow(_ item: TrashedTransactionItem) -> some View {
        let tx = item.transaction
        let cat = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories)
        let hidden = preferences.privacyBlurEnabled
        let selected = selectedUids.contains(item.id)
        let countdownColor: Color = {
            if item.daysRemaining <= 1 { return financeColors.budgetExceeded }
            if item.daysRemaining <= 3 { return financeColors.budgetWarning }
            return .secondary
        }()
        let countdownBg: Color = {
            if item.daysRemaining <= 1 { return financeColors.budgetExceeded.opacity(0.11) }
            if item.daysRemaining <= 3 { return financeColors.budgetWarning.opacity(0.12) }
            return Color.primary.opacity(0.055)
        }()

        return Button {
            if isSelecting {
                if selected {
                    selectedUids.remove(item.id)
                } else {
                    selectedUids.insert(item.id)
                }
            } else {
                previewItem = item
            }
        } label: {
            HStack(spacing: 11) {
                if isSelecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? accent : Color.secondary.opacity(0.55))
                        .frame(width: 24)
                }

                if !typeSize.isAccessibilitySize {
                    CategoryIconBadge(category: cat, size: 36)
                        .opacity(0.88)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(tx.displayTitle(categoryName: cat.name))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let badge = tx.type.shortBadge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 6)

                        Text(signedAmount(for: tx, hidden: hidden))
                            .font(.system(.callout, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(amountColor(for: tx))
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Text("\(cat.name) · 原记于 \(Formatters.formatShortDateTime(date: tx.timestamp))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        Text(item.daysRemaining <= 1 ? "即将清除" : "剩 \(item.daysRemaining) 天")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(countdownColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(countdownBg, in: Capsule())
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 批量底部操作条

    private var batchActionBar: some View {
        let allSelected = !items.isEmpty && selectedUids.count == items.count
        return HStack(spacing: 10) {
            Button(allSelected ? "取消全选" : "全选") {
                if allSelected {
                    selectedUids.removeAll()
                } else {
                    selectedUids = Set(items.map(\.id))
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(accent)

            Spacer()

            Button {
                let uids = Array(selectedUids)
                restoreItems(uids)
                exitSelectionMode()
            } label: {
                Label("恢复(\(selectedUids.count))", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.semibold))
            }
            .ledgerAction()
            .disabled(selectedUids.isEmpty)

            Button(role: .destructive) {
                pendingPermanentDeleteUids = Array(selectedUids)
            } label: {
                Text("彻底删除")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(selectedUids.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: - 操作逻辑

    private func toggleSelectionMode() {
        let action = {
            isSelecting.toggle()
            if !isSelecting { selectedUids.removeAll() }
        }
        if reduceMotion { action() } else { withAnimation(.snappy(duration: 0.22), action) }
    }

    private func exitSelectionMode() {
        let action = {
            isSelecting = false
            selectedUids.removeAll()
        }
        if reduceMotion { action() } else { withAnimation(.snappy(duration: 0.22), action) }
    }

    private func restoreItems(_ uids: [String]) {
        do {
            let report = try ledgerStore.restoreFromTrash(uids: uids)
            if report.restoredCount == 0 {
                ledgerStore.showToast("没有可恢复的账单")
                return
            }
            var msg = "已恢复 \(report.restoredCount) 笔账单"
            if report.alsoRestoredParentsCount > 0 {
                msg += "（同时恢复 \(report.alsoRestoredParentsCount) 笔关联原支出）"
            } else if report.detachedOrphanRefundsCount > 0 {
                msg += "（原支出已清除，退款已转为独立记录）"
            }
            ledgerStore.showToast(msg)
        } catch {
            ledgerStore.showToast(error.localizedDescription)
        }
    }

    private func permanentlyDelete(_ uids: [String]) {
        do {
            try ledgerStore.permanentlyDeleteFromTrash(uids: uids)
            selectedUids.subtract(uids)
            if items.isEmpty { exitSelectionMode() }
            ledgerStore.showToast("已彻底删除 \(uids.count) 笔账单")
        } catch {
            ledgerStore.showToast("删除失败：\(error.localizedDescription)")
        }
    }

    private func emptyAllTrash() {
        do {
            try ledgerStore.emptyTrash()
            exitSelectionMode()
            ledgerStore.showToast("已清空回收站")
        } catch {
            ledgerStore.showToast("清空失败：\(error.localizedDescription)")
        }
    }

    private func signedAmount(for tx: TransactionSnapshot, hidden: Bool) -> String {
        if hidden { return "¥****" }
        let prefix: String
        switch tx.cashFlowDirection {
        case .out: prefix = "-"
        case .in: prefix = "+"
        case .internal: prefix = ""
        }
        return "\(prefix)\(Formatters.formatYuan(cents: tx.amountCents))"
    }

    private func amountColor(for tx: TransactionSnapshot) -> Color {
        switch tx.type {
        case .expense: return .primary
        case .income: return financeColors.income
        case .refund: return financeColors.refund
        case .lend, .lendRepay, .borrow, .borrowRepay: return financeColors.loan
        }
    }
}

// MARK: - 单笔回收站账单详情预览 Sheet

private struct TrashItemDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.financeColors) private var financeColors

    let item: TrashedTransactionItem
    let preferences: PreferencesStore
    let onRestore: () -> Void
    let onPermanentDelete: () -> Void

    var body: some View {
        let tx = item.transaction
        let cat = CategoryCatalog.byId(tx.categoryId, custom: preferences.customCategories)
        let hidden = preferences.privacyBlurEnabled
        let paymentDisplay: String = {
            if !tx.paymentMethod.isEmpty && !tx.fundingSource.isEmpty && tx.paymentMethod != tx.fundingSource {
                return "\(tx.paymentMethod) · \(tx.fundingSource)"
            }
            return !tx.paymentMethod.isEmpty ? tx.paymentMethod : tx.fundingSource
        }()

        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        CategoryIconBadge(category: cat, size: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tx.displayTitle(categoryName: cat.name))
                                .font(.headline)
                            Text("\(cat.name) · \(tx.type.displayLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Formatters.formatYuan(cents: tx.amountCents, privacyBlur: hidden))
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)
                }

                Section("账单信息") {
                    LabeledContent("消费时间", value: Formatters.formatFullDateTime(date: tx.timestamp))
                    LabeledContent("删除时间", value: Formatters.formatFullDateTime(date: item.deletedAt))
                    LabeledContent("自动清除", value: item.daysRemaining <= 1 ? "24 小时内清除" : "\(item.daysRemaining) 天后自动清除")
                    if !paymentDisplay.isEmpty {
                        LabeledContent("支付方式", value: paymentDisplay)
                    }
                    if !tx.merchantNote.isEmpty {
                        LabeledContent("备注", value: tx.merchantNote)
                    }
                }
                .font(.subheadline)

                Section {
                    Button {
                        onRestore()
                    } label: {
                        HStack {
                            Spacer()
                            Label("恢复到账单明细", systemImage: "arrow.uturn.backward")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                    }
                    .tint(financeColors.income)

                    Button(role: .destructive) {
                        onPermanentDelete()
                    } label: {
                        HStack {
                            Spacer()
                            Label("彻底删除", systemImage: "trash.slash")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("已删除账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
