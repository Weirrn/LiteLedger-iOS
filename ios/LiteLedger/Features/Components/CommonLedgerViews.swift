import SwiftUI
import UniformTypeIdentifiers

/// 分类圆形图标徽章（支持自定义 Emoji 与 SF Symbols）
struct CategoryIconBadge: View {
    let category: LedgerCategory
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            Circle()
                .fill(category.color.opacity(0.15))
                .frame(width: size, height: size)

            if let emoji = category.customEmoji {
                Text(emoji)
                    .font(.system(size: size * 0.48))
            } else {
                Image(systemName: category.sfSymbol)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(category.color)
            }
        }
        .accessibilityHidden(true)
    }
}

/// 单条流水行（用于明细、统计大额、搜索结果等）
struct TransactionRowView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.financeColors) private var financeColors
    let tx: TransactionSnapshot
    let category: LedgerCategory
    let privacyBlur: Bool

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

    private var amountLabel: some View {
        Text(signedAmountText)
            .font(.system(.body, design: .rounded).weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(amountColor)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }

    private var primaryTitle: String {
        tx.displayTitle(categoryName: category.name)
    }

    private var secondaryNotePreview: String? {
        guard !tx.merchant.isEmpty && !tx.merchantNote.isEmpty else { return nil }
        return tx.merchantNote
    }

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize { CategoryIconBadge(category: category, size: 40) }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(primaryTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if tx.receiptLocalPath != nil {
                        Image(systemName: "paperclip")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    if let badge = tx.type.shortBadge {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(amountColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(amountColor)
                    }
                }

                HStack(spacing: 6) {
                    Text(category.name)
                    if let note = secondaryNotePreview {
                        Text("·")
                        Text(note)
                    }
                    if !tx.paymentMethod.isEmpty {
                        Text("·")
                        Text(tx.paymentMethod)
                    }
                    Text("·")
                    Text(Formatters.formatTime(date: tx.timestamp))
                    if let sourceBadge = tx.source.badgeLabel {
                        Text("·")
                        Text(sourceBadge)
                            .foregroundStyle(.tint)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)

                if !tx.tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(tx.tags.prefix(3), id: \.self) { tagName in
                            Text("#\(tagName)")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.accentColor.opacity(0.1), in: Capsule())
                                .foregroundStyle(.tint)
                        }
                        if tx.tags.count > 3 {
                            Text("+\(tx.tags.count - 3)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 1)
                }

                if typeSize.isAccessibilitySize { amountLabel }
            }

            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 4)
                amountLabel
                    .layoutPriority(1)
            }
        }
        .padding(.vertical, 3)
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
