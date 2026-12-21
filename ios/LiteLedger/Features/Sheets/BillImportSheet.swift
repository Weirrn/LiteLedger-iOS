import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 微信支付（.xlsx / .csv）与支付宝（.csv）三步向导式账单导入工作台
struct BillImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.financeColors) private var financeColors
    @Environment(\.accessibilityReduceTransparency) private var opaque

    let ledgerStore: LedgerStore
    let preferences: PreferencesStore

    private enum Stage {
        case pickFiles
        case review
        case completed(BillImportResult)
    }

    private struct BatchCategoryPrompt: Identifiable, Equatable {
        let id = UUID()
        let merchantGroupKey: String
        let sampleTitle: String
        let targetCategoryId: String
        let targetCategoryName: String
        let remainingCount: Int
    }

    @State private var stage: Stage = .pickFiles
    @State private var showFileImporter = false
    @State private var isParsing = false
    @State private var errorMessage: String?
    @State private var showGuide = false

    @State private var fileSummaries: [BillImportFileSummary] = []
    @State private var drafts: [ImportedBillDraft] = []
    @State private var activeFilter: BillImportFilter = .all
    @State private var editingDraftId: UUID?
    @State private var batchPrompt: BatchCategoryPrompt?
    @State private var hasUndoneBatch = false

    private static var supportedFileTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText]
        if let xlsx = UTType(filenameExtension: "xlsx") {
            types.append(xlsx)
        } else if let ooxml = UTType("org.openxmlformats.spreadsheetml.sheet") {
            types.append(ooxml)
        }
        types.append(.spreadsheet)
        types.append(.plainText)
        types.append(.item)
        return types
    }

    // MARK: - 统计衍生属性

    private var selectedDrafts: [ImportedBillDraft] {
        drafts.filter(\.isSelected)
    }

    private var selectedExpenseCents: Int64 {
        selectedDrafts.reduce(Int64(0)) { acc, item in
            switch item.type {
            case .expense: return acc + item.amountCents
            case .refund: return max(0, acc - item.amountCents)
            default: return acc
            }
        }
    }

    private var selectedIncomeCents: Int64 {
        selectedDrafts.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }
    }

    private var needsReviewCount: Int {
        drafts.filter(\.needsReview).count
    }

    private var duplicateCount: Int {
        drafts.filter(\.isDuplicate).count
    }

    private var neutralCount: Int {
        drafts.filter(\.isNeutral).count
    }

    private var filteredDrafts: [ImportedBillDraft] {
        switch activeFilter {
        case .all:
            return drafts
        case .needsReview:
            return drafts.filter(\.needsReview)
        case .duplicates:
            return drafts.filter(\.isDuplicate)
        case .neutral:
            return drafts.filter(\.isNeutral)
        }
    }

    private var groupedByDay: [(dateKey: String, date: Date, items: [ImportedBillDraft])] {
        let grouped = Dictionary(grouping: filteredDrafts) { Formatters.formatDateKey(date: $0.timestamp) }
        return grouped.compactMap { key, list -> (String, Date, [ImportedBillDraft])? in
            guard let first = list.first else { return nil }
            return (key, first.timestamp, list.sorted { $0.timestamp > $1.timestamp })
        }
        .sorted { $0.dateKey > $1.dateKey }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                switch stage {
                case .pickFiles:
                    pickFilesView
                case .review:
                    reviewWorkspaceView
                case .completed(let result):
                    completedReceiptView(result)
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .review = stage {
                        Button("重选") {
                            resetToPickFiles()
                        }
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }

                if case .review = stage {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                showFileImporter = true
                            } label: {
                                Label("追加其他账单文件", systemImage: "doc.badge.plus")
                            }
                            Divider()
                            Button {
                                selectAllEligible()
                            } label: {
                                Label("全选正常收支", systemImage: "checkmark.circle")
                            }
                            Button {
                                deselectAll()
                            } label: {
                                Label("全部取消勾选", systemImage: "circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("更多导入选项")
                    }
                }
            }
            .sheet(isPresented: $showFileImporter) {
                BillDocumentPicker(
                    contentTypes: Self.supportedFileTypes,
                    onPickedFiles: { files in
                        showFileImporter = false
                        handlePickedFiles(files)
                    },
                    onError: { message in
                        showFileImporter = false
                        errorMessage = message
                    },
                    onCancel: {
                        showFileImporter = false
                    }
                )
                .ignoresSafeArea()
            }
        }
        .sheet(item: editingBinding) { draft in
            ImportedDraftEditorSheet(
                draft: draft,
                customCategories: preferences.customCategories,
                paymentMethods: preferences.paymentMethods,
                fundingSources: preferences.fundingSources,
                privacyBlur: preferences.privacyBlurEnabled
            ) { updated in
                applyEditedDraft(updated)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var navigationTitle: String {
        switch stage {
        case .pickFiles: return "导入外部账单"
        case .review: return "核对导入明细"
        case .completed: return "导入完成"
        }
    }

    private var editingBinding: Binding<ImportedBillDraft?> {
        Binding(
            get: {
                guard let id = editingDraftId else { return nil }
                return drafts.first(where: { $0.id == id })
            },
            set: { newValue in
                editingDraftId = newValue?.id
            }
        )
    }

    // MARK: - Step 1: 选文件 & 导出引导

    private var pickFilesView: some View {
        ScrollView {
            VStack(spacing: 20) {
                // 顶部欢迎卡片
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 68, height: 68)
                        Image(systemName: "tray.and.arrow.down.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.tint)
                    }

                    Text("导入微信 / 支付宝账单")
                        .font(.title3.weight(.bold))

                    Text("自动识别文件格式与编码，智能归类、过滤中性交易并检测重复账单。导入前可逐笔核对与批量修改。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        platformTag(platform: .wechat, subtitle: ".xlsx / .csv")
                        platformTag(platform: .alipayCashbook, subtitle: "记账本 / 明细 .csv")
                    }
                    .padding(.top, 2)
                }
                .padding(22)
                .frame(maxWidth: .infinity)
                .background {
                    SummaryBackground()
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }

                if let errorMessage {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                // 主操作按钮
                Button {
                    errorMessage = nil
                    showFileImporter = true
                } label: {
                    HStack(spacing: 8) {
                        if isParsing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "folder.badge.plus")
                        }
                        Text(isParsing ? "正在解析账单..." : "从「文件」选择账单（支持多选）")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .ledgerAction(prominent: true)
                .disabled(isParsing)

                // 可折叠导出引导
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.snappy) {
                            showGuide.toggle()
                        }
                    } label: {
                        HStack {
                            Label("如何从微信 / 支付宝导出账单？", systemImage: "questionmark.circle")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: showGuide ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showGuide {
                        Divider().padding(.horizontal, 16)
                        VStack(alignment: .leading, spacing: 14) {
                            guideRow(
                                color: BillPlatform.wechat.badgeColor,
                                title: "微信支付账单（.xlsx）",
                                steps: "我 → 服务 → 钱包 → 右上角账单 → 常见问题 → 下载账单 → 用于个人对账 → 选择时间范围发送至邮箱，保存到手机「文件」即可。"
                            )
                            guideRow(
                                color: BillPlatform.alipayCashbook.badgeColor,
                                title: "支付宝账单（.csv）",
                                steps: "我的 → 账单（或记账本）→ 右上角「...」→ 开具交易流水证明 / 导出 CSV → 解压后保存到手机「文件」即可。"
                            )
                        }
                        .padding(16)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Text("全部解析均在本地离线完成，账单文件不会上传至任何服务器。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func platformTag(platform: BillPlatform, subtitle: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(platform.badgeColor)
                .frame(width: 8, height: 8)
            Text("\(platform.shortName) \(subtitle)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
    }

    private func guideRow(color: Color, title: String, steps: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            Text(steps)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Step 2: 审核工作台

    private var reviewWorkspaceView: some View {
        List {
            // 顶部汇总卡
            Section {
                reviewSummaryCard
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            // 分段筛选胶囊
            Section {
                filterBar
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            // 按日期分组明细
            if groupedByDay.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label(emptyFilterTitle, systemImage: "checkmark.seal")
                    } description: {
                        Text(emptyFilterSubtitle)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                ForEach(groupedByDay, id: \.dateKey) { group in
                    Section {
                        ForEach(group.items) { item in
                            draftRow(item)
                        }
                    } header: {
                        HStack {
                            Text(Formatters.formatDayHeader(date: group.date))
                            Spacer()
                            let dayOut = group.items
                                .filter { $0.isSelected && $0.type == .expense }
                                .reduce(Int64(0)) { $0 + $1.amountCents }
                            if dayOut > 0 {
                                Text("支出 \(Formatters.formatYuan(cents: dayOut, privacyBlur: preferences.privacyBlurEnabled))")
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let prompt = batchPrompt {
                    batchCategoryBanner(prompt)
                        .padding(.horizontal, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                reviewBottomBar
            }
        }
        .animation(.snappy, value: batchPrompt?.id)
    }

    private var reviewSummaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 文件平台徽章
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(fileSummaries) { file in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(file.platform.badgeColor)
                                .frame(width: 8, height: 8)
                            Text("\(file.platform.displayName) · \(file.recordCount) 笔")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                    }
                }
            }

            // 三个核心指标
            HStack(spacing: 12) {
                summaryMetric(
                    title: "将导入",
                    value: "\(selectedDrafts.count) 笔",
                    color: .primary
                )
                Divider().frame(height: 30)
                summaryMetric(
                    title: "预计支出",
                    value: Formatters.formatYuan(cents: selectedExpenseCents, privacyBlur: preferences.privacyBlurEnabled),
                    color: financeColors.expense
                )
                if selectedIncomeCents > 0 {
                    Divider().frame(height: 30)
                    summaryMetric(
                        title: "预计收入",
                        value: Formatters.formatYuan(cents: selectedIncomeCents, privacyBlur: preferences.privacyBlurEnabled),
                        color: financeColors.income
                    )
                }
            }

            // 智能诊断胶囊行
            if needsReviewCount > 0 || duplicateCount > 0 || neutralCount > 0 {
                HStack(spacing: 8) {
                    if needsReviewCount > 0 {
                        diagnosticChip(
                            icon: "sparkles",
                            text: "\(needsReviewCount) 笔待确认分类",
                            tint: .orange
                        ) {
                            activeFilter = .needsReview
                        }
                    }
                    if duplicateCount > 0 {
                        diagnosticChip(
                            icon: "doc.on.doc",
                            text: "跳过 \(duplicateCount) 笔重复",
                            tint: .secondary
                        ) {
                            activeFilter = .duplicates
                        }
                    }
                    if neutralCount > 0 {
                        diagnosticChip(
                            icon: "arrow.left.arrow.right",
                            text: "\(neutralCount) 笔中性",
                            tint: .secondary
                        ) {
                            activeFilter = .neutral
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            SummaryBackground()
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func summaryMetric(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.headline, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func diagnosticChip(icon: String, text: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
                Text(text)
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BillImportFilter.allCases) { filter in
                    let count = filterCount(for: filter)
                    let isSelected = activeFilter == filter
                    Button {
                        activeFilter = filter
                    } label: {
                        HStack(spacing: 5) {
                            Text(filter.label)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.caption2.weight(.bold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(
                                        isSelected ? Color.white.opacity(0.25) : Color.secondary.opacity(0.15),
                                        in: Capsule()
                                    )
                            }
                        }
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func filterCount(for filter: BillImportFilter) -> Int {
        switch filter {
        case .all: return drafts.count
        case .needsReview: return needsReviewCount
        case .duplicates: return duplicateCount
        case .neutral: return neutralCount
        }
    }

    private func draftRow(_ item: ImportedBillDraft) -> some View {
        let category = CategoryCatalog.byId(item.categoryId, custom: preferences.customCategories)
        let amountColor: Color = {
            switch item.type {
            case .expense: return financeColors.expense
            case .income: return financeColors.income
            case .refund: return financeColors.refund
            default: return financeColors.loan
            }
        }()

        return HStack(spacing: 10) {
            // 勾选框
            Button {
                toggleSelection(for: item.id)
            } label: {
                Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
                    .frame(width: 28, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isSelected ? "取消导入此笔" : "勾选导入此笔")

            // 分类图标（点图标直接快改分类！）
            Menu {
                let options = CategoryCatalog.forType(
                    item.type == .income ? .income : .expense,
                    custom: preferences.customCategories
                )
                ForEach(options) { cat in
                    Button {
                        quickUpdateCategory(draftId: item.id, newCategory: cat)
                    } label: {
                        Label(cat.name, systemImage: cat.sfSymbol)
                    }
                }
            } label: {
                CategoryIconBadge(category: category, size: 38)
                    .overlay(alignment: .bottomTrailing) {
                        if item.needsReview {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 10, height: 10)
                                .overlay(Circle().stroke(Color(.secondarySystemGroupedBackground), lineWidth: 1.5))
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("快速修改分类，当前为\(category.name)")

            // 主体内容（点击打开详情编辑）
            Button {
                editingDraftId = item.id
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.title.isEmpty ? (item.note.isEmpty ? category.name : item.note) : item.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(item.isSelected ? .primary : .secondary)
                                .lineLimit(1)

                            if item.isDuplicate {
                                statusBadge("重复", color: .secondary)
                            } else if item.isNeutral {
                                statusBadge("不计收支", color: .secondary)
                            } else if item.isRefund {
                                statusBadge("退款", color: financeColors.refund)
                            } else if item.needsReview {
                                statusBadge("待确认", color: .orange)
                            }
                        }

                        if !item.transactionContent.isEmpty {
                            Text(item.transactionContent).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        HStack(spacing: 5) {
                            Text(category.name)
                            Text("·")
                            Text(item.paymentMethod).foregroundStyle(item.platform.badgeColor)
                            if !item.fundingSource.isEmpty {
                                Text("·")
                                Text(item.fundingSource)
                            }
                            Text("·")
                            Text(Formatters.formatTime(date: item.timestamp))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(signedAmount(for: item))
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(item.isSelected ? amountColor : .secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
        .opacity(item.isSelected ? 1.0 : 0.65)
    }

    private func statusBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func signedAmount(for item: ImportedBillDraft) -> String {
        if preferences.privacyBlurEnabled { return "¥****" }
        let prefix = item.type.cashFlowDirection == .in ? "+" : "-"
        return "\(prefix)\(Formatters.formatYuan(cents: item.amountCents))"
    }

    private func batchCategoryBanner(_ prompt: BatchCategoryPrompt) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(.tint)
            Text("还有 \(prompt.remainingCount) 笔「\(prompt.sampleTitle)」，全部改为「\(prompt.targetCategoryName)」？")
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("全部应用") {
                applyBatchCategory(prompt)
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                batchPrompt = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .toastSurface(opaque: opaque)
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }

    private var reviewBottomBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("已勾选 \(selectedDrafts.count) / \(drafts.count) 笔")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("支出 \(Formatters.formatYuan(cents: selectedExpenseCents, privacyBlur: preferences.privacyBlurEnabled))")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }

            Spacer()

            Button {
                commitSelectedDrafts()
            } label: {
                Text("确认导入 \(selectedDrafts.count) 笔")
                    .font(.headline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            .ledgerAction(prominent: true)
            .disabled(selectedDrafts.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var emptyFilterTitle: String {
        switch activeFilter {
        case .needsReview: return "所有记录已归类清晰"
        case .duplicates: return "没有重复账单"
        case .neutral: return "没有不计收支记录"
        case .all: return "暂无流水记录"
        }
    }

    private var emptyFilterSubtitle: String {
        switch activeFilter {
        case .needsReview: return "可以切换回「全部」确认后一键导入。"
        case .duplicates: return "本次导入的记录与现有账本均不冲突。"
        case .neutral: return "未检测到充值、提现或内部转账。"
        case .all: return "请重新选择账单文件。"
        }
    }

    // MARK: - Step 3: 导入回执 & 批次撤销

    private func completedReceiptView(_ result: BillImportResult) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    Image(systemName: hasUndoneBatch ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(hasUndoneBatch ? Color.orange : financeColors.income)

                    Text(hasUndoneBatch ? "已撤销本次导入" : "成功导入 \(result.importedCount) 笔账单")
                        .font(.title3.weight(.bold))

                    Text(hasUndoneBatch
                         ? "刚刚导入的 \(result.importedCount) 笔记录已全部从账本中移除。"
                         : "账本明细、统计与预算已实时更新。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 16)

                // 回执汇总卡
                VStack(spacing: 12) {
                    receiptRow("成功写入", "\(result.importedCount) 笔")
                    if result.expenseCents > 0 {
                        receiptRow("净支出合计", Formatters.formatYuan(cents: result.expenseCents, privacyBlur: preferences.privacyBlurEnabled), valueColor: financeColors.expense)
                    }
                    if result.incomeCents > 0 {
                        receiptRow("收入合计", Formatters.formatYuan(cents: result.incomeCents, privacyBlur: preferences.privacyBlurEnabled), valueColor: financeColors.income)
                    }
                    if result.skippedDuplicateCount > 0 {
                        receiptRow("自动跳过重复", "\(result.skippedDuplicateCount) 笔", valueColor: .secondary)
                    }
                    if result.skippedNeutralCount > 0 {
                        receiptRow("排除不计收支", "\(result.skippedNeutralCount) 笔", valueColor: .secondary)
                    }
                    if result.unselectedCount > 0 {
                        receiptRow("手动取消勾选", "\(result.unselectedCount) 笔", valueColor: .secondary)
                    }
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // 支出分类 Top 占比
                if !hasUndoneBatch && !result.topCategories.isEmpty && result.expenseCents > 0 {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("本次支出分类分布")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ForEach(result.topCategories) { item in
                            let cat = CategoryCatalog.byId(item.categoryId, custom: preferences.customCategories)
                            let ratio = min(1.0, Double(item.amountCents) / Double(max(result.expenseCents, 1)))
                            VStack(spacing: 6) {
                                HStack {
                                    HStack(spacing: 8) {
                                        CategoryIconBadge(category: cat, size: 26)
                                        Text(item.categoryName)
                                            .font(.subheadline.weight(.medium))
                                        Text("\(item.count) 笔")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Formatters.formatYuan(cents: item.amountCents, privacyBlur: preferences.privacyBlurEnabled))
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.secondary.opacity(0.14))
                                        Capsule()
                                            .fill(cat.color)
                                            .frame(width: max(6, geo.size.width * ratio))
                                    }
                                }
                                .frame(height: 6)
                            }
                        }
                    }
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                VStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Text("完成并返回账本")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .ledgerAction(prominent: true)

                    if !hasUndoneBatch && !result.insertedUids.isEmpty {
                        Button(role: .destructive) {
                            ledgerStore.deleteTransactions(uids: result.insertedUids)
                            hasUndoneBatch = true
                        } label: {
                            Label("撤销本次导入（移除这 \(result.importedCount) 笔）", systemImage: "arrow.uturn.backward")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func receiptRow(_ label: String, _ value: String, valueColor: Color = .primary) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
        }
    }

    // MARK: - 交互逻辑

    private func handlePickedFiles(_ files: [(fileName: String, data: Data)]) {
        guard !files.isEmpty else { return }
        isParsing = true
        errorMessage = nil

        var parsedFiles: [ParsedBillFile] = []
        var errors: [String] = []

        for file in files {
            do {
                let parsed = try ExternalBillParser.parse(data: file.data, fileName: file.fileName)
                parsedFiles.append(parsed)
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        isParsing = false

        guard !parsedFiles.isEmpty else {
            errorMessage = errors.joined(separator: "\n")
            return
        }

        let newDrafts = BillImportService.buildDrafts(
            from: parsedFiles,
            existingTransactions: ledgerStore.transactions,
            customCategories: preferences.customCategories,
            availablePaymentMethods: preferences.paymentMethods
        )

        if case .review = stage {
            fileSummaries.append(contentsOf: parsedFiles.map(\.summary))
            drafts = (drafts + newDrafts).sorted { $0.timestamp > $1.timestamp }
        } else {
            fileSummaries = parsedFiles.map(\.summary)
            drafts = newDrafts
            activeFilter = .all
            stage = .review
        }

        if !errors.isEmpty {
            errorMessage = errors.joined(separator: "\n")
        }
    }

    private func toggleSelection(for id: UUID) {
        guard let idx = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[idx].isSelected.toggle()
    }

    private func quickUpdateCategory(draftId: UUID, newCategory: LedgerCategory) {
        guard let idx = drafts.firstIndex(where: { $0.id == draftId }) else { return }
        drafts[idx].categoryId = newCategory.id
        drafts[idx].categoryMatchedByRule = true

        let groupKey = drafts[idx].merchantGroupKey
        let sampleTitle = drafts[idx].title
        let sameMerchantOthers = drafts.filter {
            $0.id != draftId
            && !$0.merchantGroupKey.isEmpty
            && $0.merchantGroupKey == groupKey
            && $0.categoryId != newCategory.id
            && $0.type == drafts[idx].type
        }

        if !sameMerchantOthers.isEmpty {
            batchPrompt = BatchCategoryPrompt(
                merchantGroupKey: groupKey,
                sampleTitle: sampleTitle,
                targetCategoryId: newCategory.id,
                targetCategoryName: newCategory.name,
                remainingCount: sameMerchantOthers.count
            )
        } else {
            batchPrompt = nil
        }
    }

    private func applyBatchCategory(_ prompt: BatchCategoryPrompt) {
        for i in drafts.indices {
            if drafts[i].merchantGroupKey == prompt.merchantGroupKey {
                drafts[i].categoryId = prompt.targetCategoryId
                drafts[i].categoryMatchedByRule = true
            }
        }
        batchPrompt = nil
    }

    private func applyEditedDraft(_ updated: ImportedBillDraft) {
        guard let idx = drafts.firstIndex(where: { $0.id == updated.id }) else { return }
        let oldCat = drafts[idx].categoryId
        drafts[idx] = updated
        if oldCat != updated.categoryId {
            let cat = CategoryCatalog.byId(updated.categoryId, custom: preferences.customCategories)
            quickUpdateCategory(draftId: updated.id, newCategory: cat)
        }
    }

    private func selectAllEligible() {
        for i in drafts.indices {
            if !drafts[i].isDuplicate && !drafts[i].isNeutral {
                drafts[i].isSelected = true
            }
        }
    }

    private func deselectAll() {
        for i in drafts.indices {
            drafts[i].isSelected = false
        }
    }

    private func commitSelectedDrafts() {
        let result = BillImportService.commitImport(
            drafts: drafts,
            into: ledgerStore,
            customCategories: preferences.customCategories
        )
        hasUndoneBatch = false
        batchPrompt = nil
        stage = .completed(result)
    }

    private func resetToPickFiles() {
        fileSummaries = []
        drafts = []
        activeFilter = .all
        batchPrompt = nil
        errorMessage = nil
        stage = .pickFiles
    }
}

// MARK: - 单笔导入草稿轻编辑 & 账单原文/查重对比 Sheet

private struct ImportedDraftEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ImportedBillDraft
    let customCategories: [CustomCategoryDef]
    let paymentMethods: [String]
    let fundingSources: [String]
    let privacyBlur: Bool
    let onSave: (ImportedBillDraft) -> Void

    init(
        draft: ImportedBillDraft,
        customCategories: [CustomCategoryDef],
        paymentMethods: [String],
        fundingSources: [String],
        privacyBlur: Bool,
        onSave: @escaping (ImportedBillDraft) -> Void
    ) {
        self._draft = State(initialValue: draft)
        self.customCategories = customCategories
        self.paymentMethods = paymentMethods
        self.fundingSources = fundingSources
        self.privacyBlur = privacyBlur
        self.onSave = onSave
    }

    private var availableCategories: [LedgerCategory] {
        CategoryCatalog.forType(draft.type == .income ? .income : .expense, custom: customCategories)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本核对") {
                    Toggle("导入此笔记录", isOn: $draft.isSelected)

                    Picker("类型", selection: $draft.type) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("商家退款").tag(TransactionType.refund)
                    }
                    .onChange(of: draft.type) { _, newType in
                        let validIds = Set(CategoryCatalog.forType(newType == .income ? .income : .expense, custom: customCategories).map(\.id))
                        if !validIds.contains(draft.categoryId) {
                            draft.categoryId = newType == .income ? "salary" : "other"
                        }
                    }

                    HStack {
                        Text("金额")
                        Spacer()
                        Text(Formatters.formatYuan(cents: draft.amountCents, privacyBlur: privacyBlur))
                            .font(.headline.monospacedDigit())
                    }

                    Picker("分类", selection: $draft.categoryId) {
                        ForEach(availableCategories) { cat in
                            Text(cat.name).tag(cat.id)
                        }
                    }

                    Picker("支付方式", selection: $draft.paymentMethod) {
                        let methods = paymentMethods.contains(draft.paymentMethod)
                            ? paymentMethods
                            : ([draft.paymentMethod] + paymentMethods)
                        ForEach(methods, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    FundingSourceField(selection: $draft.fundingSource, sources: fundingSources)
                }

                Section("交易信息") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("商家（可选）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("商户或收付款方", text: $draft.title, axis: .vertical)
                            .lineLimit(1...3)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("交易内容").font(.caption).foregroundStyle(.secondary)
                        TextField("商品或服务", text: $draft.transactionContent, axis: .vertical)
                            .lineLimit(1...4)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注（可选）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("补充说明", text: $draft.note, axis: .vertical)
                            .lineLimit(2...4)
                    }
                    .padding(.vertical, 2)
                }

                if !draft.duplicateMatches.isEmpty {
                    Section("检测到疑似重复的已有账单") {
                        ForEach(draft.duplicateMatches) { match in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(match.existingTransaction.merchantNote.isEmpty ? "已有记录" : match.existingTransaction.merchantNote)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(Formatters.formatYuan(cents: match.existingTransaction.amountCents, privacyBlur: privacyBlur))
                                        .font(.subheadline.monospacedDigit())
                                }
                                Text(match.matchReasons.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }

                if !draft.rawFields.isEmpty {
                    Section("账单原始字段（\(draft.platform.displayName)）") {
                        ForEach(draft.rawFields) { field in
                            HStack(alignment: .top) {
                                Text(field.key)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 12)
                                Text(field.value)
                                    .font(.caption)
                                    .multilineTextAlignment(.trailing)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("核对单笔明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var updated = draft
                        updated.categoryMatchedByRule = true
                        onSave(updated)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - 原生文档选择器（asCopy: true，兼容 LiveContainer 与侧载容器沙盒）

private struct BillDocumentPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPickedFiles: ([(fileName: String, data: Data)]) -> Void
    let onError: (String) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onPickedFiles: onPickedFiles,
            onError: onError,
            onCancel: onCancel
        )
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPickedFiles: ([(fileName: String, data: Data)]) -> Void
        let onError: (String) -> Void
        let onCancel: () -> Void

        init(
            onPickedFiles: @escaping ([(fileName: String, data: Data)]) -> Void,
            onError: @escaping (String) -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.onPickedFiles = onPickedFiles
            self.onError = onError
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            var loaded: [(fileName: String, data: Data)] = []
            var readErrors: [String] = []

            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    loaded.append((fileName: url.lastPathComponent, data: data))
                } catch {
                    readErrors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }

            if !loaded.isEmpty {
                onPickedFiles(loaded)
            } else if !readErrors.isEmpty {
                onError("读取文件失败：\(readErrors.joined(separator: "；"))")
            } else {
                onCancel()
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
