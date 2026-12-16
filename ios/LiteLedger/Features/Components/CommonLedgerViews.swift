import SwiftUI
import UniformTypeIdentifiers

/// 分类圆形图标徽章（支持自定义 Emoji 与 SF Symbols）
struct CategoryIconBadge: View {
    let category: LedgerCategory
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            Circle()
                .fill(category.color.opacity(0.14))
                .frame(width: size, height: size)
                .overlay {
                    Circle()
                        .strokeBorder(category.color.opacity(0.22), lineWidth: 0.5)
                }

            if let emoji = category.customEmoji {
                Text(emoji)
                    .font(.system(size: size * 0.48))
            } else {
                Image(systemName: category.sfSymbol)
                    .font(.system(size: size * 0.43, weight: .semibold))
                    .foregroundStyle(category.color)
            }
        }
        .accessibilityHidden(true)
    }
}

/// 金融大号金额排版（整数突出、小数微缩，严格遵循隐私模糊与等宽数字）
struct HeroAmountText: View {
    let cents: Int64
    let privacyBlur: Bool
    var prefixSign: String = ""
    var wholeFont: Font = .system(size: 34, weight: .bold, design: .rounded)
    var symbolFont: Font = .system(size: 22, weight: .semibold, design: .rounded)
    var fractionFont: Font = .system(size: 20, weight: .semibold, design: .rounded)
    var color: Color = .primary

    var body: some View {
        Group {
            if privacyBlur {
                Text("¥****")
                    .font(wholeFont)
                    .foregroundStyle(color)
            } else {
                let parts = Formatters.splitYuanParts(cents: cents)
                let sign = prefixSign.isEmpty ? parts.sign : prefixSign
                let symbolText = Text("\(sign)¥")
                    .font(symbolFont)
                    .foregroundStyle(color.opacity(0.82))
                let wholeText = Text(parts.whole)
                    .font(wholeFont)
                    .foregroundStyle(color)
                let fractionText = Text(parts.fraction)
                    .font(fractionFont)
                    .foregroundStyle(color.opacity(0.68))
                Text("\(symbolText)\(wholeText)\(fractionText)")
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.55)
        .allowsTightening(true)
    }
}

/// 带可选时间进度刻度的圆润渐变进度条
struct BudgetProgressBar: View {
    let progress: Double
    let tint: Color
    var timeMarker: Double? = nil
    var height: CGFloat = 7

    private var clampedProgress: Double {
        min(max(progress, 0), 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fillWidth = width * clampedProgress
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.quaternarySystemFill))
                    .frame(height: height)

                if clampedProgress > 0 {
                    Capsule()
                        .fill(tint.gradient)
                        .frame(width: max(height, fillWidth), height: height)
                }

                if let marker = timeMarker, marker > 0.03, marker < 0.97 {
                    let xOffset = width * marker - 1
                    Capsule()
                        .fill(Color(.label).opacity(0.42))
                        .frame(width: 2, height: height + 4)
                        .offset(x: xOffset)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: timeMarker != nil ? height + 4 : height)
    }
}

/// 统一的轻量圆点标签胶囊（用于明细项与详情页）
struct TagChipView: View {
    let name: String
    let color: Color
    var compact: Bool = true

    var body: some View {
        HStack(spacing: compact ? 4 : 5) {
            Circle()
                .fill(color)
                .frame(width: compact ? 5 : 6, height: compact ? 5 : 6)
            Text(name)
                .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 2 : 4)
        .background(color.opacity(0.11), in: Capsule())
        .foregroundStyle(color)
    }
}

/// 单条流水行（用于明细、统计大额、搜索结果等）
struct TransactionRowView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.financeColors) private var financeColors
    let tx: TransactionSnapshot
    let category: LedgerCategory
    let privacyBlur: Bool
    var tagColor: (String) -> Color = { _ in .accentColor }
    var showDate: Bool = false

    private var amountColor: Color {
        switch tx.type {
        case .expense: return financeColors.expense
        case .income: return financeColors.income
        case .refund: return financeColors.refund
        case .lend, .lendRepay, .borrow, .borrowRepay: return financeColors.loan
        }
    }

    private var signedAmountText: String {
        if privacyBlur { return "¥****" }
        let prefix: String
        switch tx.cashFlowDirection {
        case .out: prefix = "-"
        case .in: prefix = "+"
        case .internal: prefix = ""
        }
        return "\(prefix)\(Formatters.formatYuan(cents: tx.amountCents))"
    }

    private var primaryTitle: String {
        tx.displayTitle(categoryName: category.name)
    }

    /// 仅当支付对象与备注同时存在时，备注独立占据第 2 行
    private var independentNote: String? {
        guard !tx.merchant.isEmpty && !tx.merchantNote.isEmpty else { return nil }
        return tx.merchantNote
    }

    /// 分类 + 支付方式组合文案（避免与主标题重复分类名）
    private var contextText: String {
        var parts: [String] = []
        if primaryTitle != category.name {
            parts.append(category.name)
        }
        if !tx.paymentMethod.isEmpty {
            parts.append(tx.paymentMethod)
        }
        return parts.joined(separator: " · ")
    }

    private var timeText: String {
        showDate
            ? Formatters.formatShortDateTime(date: tx.timestamp)
            : Formatters.formatTime(date: tx.timestamp)
    }

    private var hasThirdMetaRow: Bool {
        let demotedContext = independentNote != nil && !contextText.isEmpty
        return demotedContext || tx.source.badgeLabel != nil || !tx.tags.isEmpty
    }

    private var visibleTagLimit: Int {
        let hasPrefixChip = (independentNote != nil && !contextText.isEmpty) || tx.source.badgeLabel != nil
        return hasPrefixChip ? 2 : 3
    }

    var body: some View {
        HStack(alignment: hasThirdMetaRow ? .top : .center, spacing: 12) {
            if !typeSize.isAccessibilitySize {
                CategoryIconBadge(category: category, size: 40)
                    .padding(.top, hasThirdMetaRow ? 1 : 0)
            }

            VStack(alignment: .leading, spacing: 4) {
                // 第 1 行：主标题 + 特殊类型微标（左） / 金额（右）
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    HStack(spacing: 5) {
                        Text(primaryTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let badge = tx.type.shortBadge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(amountColor.opacity(0.13), in: Capsule())
                                .foregroundStyle(amountColor)
                                .fixedSize()
                        }
                    }

                    if !typeSize.isAccessibilitySize {
                        Spacer(minLength: 6)
                        Text(signedAmountText)
                            .font(.system(.callout, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(amountColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                    }
                }

                // 第 2 行：备注或分类支付方式（左） / 附件标记 + 时间（右）
                HStack(alignment: .center, spacing: 8) {
                    if let note = independentNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.tail)
                    } else if !contextText.isEmpty {
                        Text(contextText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 3) {
                        if tx.receiptLocalPath != nil {
                            Image(systemName: "paperclip")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Text(timeText)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                    .fixedSize()
                }

                // 第 3 行（按需显示）：下沉的分类支付方式 / 非手动来源微标 / 轻量圆点标签
                if hasThirdMetaRow {
                    HStack(spacing: 5) {
                        if independentNote != nil && !contextText.isEmpty {
                            Text(contextText)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(.quaternarySystemFill), in: Capsule())
                        }

                        if let sourceBadge = tx.source.badgeLabel {
                            HStack(spacing: 2.5) {
                                Image(systemName: tx.source.sfSymbol)
                                    .font(.system(size: 9, weight: .semibold))
                                Text(sourceBadge)
                                    .font(.caption2.weight(.medium))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.10), in: Capsule())
                            .foregroundStyle(.tint)
                            .fixedSize()
                        }

                        if !tx.tags.isEmpty {
                            let limit = visibleTagLimit
                            ForEach(tx.tags.prefix(limit), id: \.self) { name in
                                TagChipView(name: name, color: tagColor(name), compact: true)
                            }
                            if tx.tags.count > limit {
                                Text("+\(tx.tags.count - limit)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.tertiary)
                                    .fixedSize()
                            }
                        }
                    }
                    .padding(.top, 1)
                }

                if typeSize.isAccessibilitySize {
                    Text(signedAmountText)
                        .font(.system(.callout, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(amountColor)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// 导航栏右上角原生记账入口（轻点记一笔，菜单提供识图/导入账单/模板/借还/周期）
struct QuickRecordToolbarMenu: ToolbarContent {
    let onQuickRecord: () -> Void
    let onScanReceipt: () -> Void
    let onImportBills: () -> Void
    let onOpenTemplates: () -> Void
    let onRecordLoan: () -> Void
    let onOpenRecurring: () -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Button(action: onScanReceipt) {
                    Label("拍照 / 截图识图", systemImage: "doc.text.viewfinder")
                }
                Button(action: onImportBills) {
                    Label("导入微信 / 支付宝账单", systemImage: "tray.and.arrow.down")
                }
                Button(action: onOpenTemplates) {
                    Label("高频模板快记", systemImage: "bolt.fill")
                }
                Button(action: onRecordLoan) {
                    Label("记借还往来", systemImage: "arrow.left.arrow.right")
                }
                Divider()
                Button(action: onOpenRecurring) {
                    Label("周期账单管理", systemImage: "calendar.badge.clock")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body)
            }
            .accessibilityLabel("更多记账方式")

            Button(action: onQuickRecord) {
                Image(systemName: "plus")
            }
            .accessibilityLabel("记一笔")
        }
    }
}

/// 撤销提示跟随标签栏安全区。
struct UndoToastOverlay: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    let toast: ToastUndoMessage
    let onUndo: (TransactionSnapshot) -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)

            Spacer(minLength: 4)

            if let snap = toast.undoSnapshot {
                Button {
                    onUndo(snap)
                    onDismiss()
                } label: {
                    Text("撤销").frame(minWidth: 44, minHeight: 44)
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .toastSurface(opaque: opaque)
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .transition(reduceMotion ? AnyTransition.opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}

/// 用于原生 .fileExporter 导出 JSON / CSV 的 Sendable FileDocument
struct LedgerExportDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText, .plainText] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
