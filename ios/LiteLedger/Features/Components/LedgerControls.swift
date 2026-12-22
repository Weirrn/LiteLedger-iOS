import SwiftUI

extension EnvironmentValues {
    @Entry var ledgerAccent: Color = .accentColor
}

private struct LedgerActionStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !opaque {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func ledgerAction(prominent: Bool = true) -> some View {
        modifier(LedgerActionStyle(prominent: prominent))
    }

    @ViewBuilder
    func ledgerTabBehavior(reduceMotion: Bool) -> some View {
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior(reduceMotion ? .never : .onScrollDown)
        } else {
            self
        }
    }

    @ViewBuilder
    func toastSurface(opaque: Bool) -> some View {
        if opaque {
            background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
        } else if #available(iOS 26.0, *) {
            glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
    }

    @ViewBuilder
    func groupedLedgerActions() -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 8) { self }
        } else {
            self
        }
    }

    func ledgerAmount() -> some View {
        self.font(.system(.largeTitle, design: .rounded, weight: .bold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .allowsTightening(true)
    }
}

/// 内容层只使用轻微的主题色渐变，玻璃留给交互控件。
struct SummaryBackground: View {
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color(.secondarySystemGroupedBackground)
            .overlay {
                if contrast == .standard {
                    LinearGradient(colors: [accent.opacity(0.14), .clear],
                                   startPoint: .topTrailing, endPoint: .bottomLeading)
                }
            }
            .accessibilityHidden(true)
    }
}

enum LedgerBarLayout {
    static let controlVisual: CGFloat = 36
    static let hitHeight: CGFloat = 44
    static let height: CGFloat = 52
    static let inset: CGFloat = 16
    static let itemSpacing: CGFloat = 8
    static let actionGroupWidth: CGFloat = 68
    static let topEntryWidth: CGFloat = 72
    static let bottomEntryWidth: CGFloat = 96

    /// 明细页留给标题与紧凑金额的可用净宽。
    static func ledgerTitleWidth(in totalWidth: CGFloat, topEntry: Bool) -> CGFloat {
        let reserved = 2 * inset
            + controlVisual + itemSpacing
            + actionGroupWidth + itemSpacing
            + (topEntry ? topEntryWidth + itemSpacing : 0)
        return max(0, totalWidth - reserved)
    }
}

/// 顶栏滚动偏移状态机：带滞回区间防抖，驱动渐隐遮罩与单行紧凑汇总。
struct HeaderScrollState: Equatable, Sendable {
    var isScrolled: Bool = false
    var isCompact: Bool = false

    mutating func update(offsetY: CGFloat, enterCompact: CGFloat = 112, exitCompact: CGFloat = 72) {
        isScrolled = offsetY > 6
        if !isCompact && offsetY >= enterCompact {
            isCompact = true
        } else if isCompact && offsetY <= exitCompact {
            isCompact = false
        }
    }

    mutating func reset() {
        isScrolled = false
        isCompact = false
    }
}

/// 组合在液态玻璃胶囊内的中性图标按钮标签。
struct LedgerGlassBarIcon: View {
    let symbol: String
    var weight: Font.Weight = .medium
    var tint: Color? = nil

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 15.5, weight: weight))
            .foregroundStyle(tint ?? Color.primary)
            .frame(width: 32, height: LedgerBarLayout.controlVisual)
            .contentShape(Rectangle())
    }
}

/// 独立的 36 pt 液态玻璃圆钮（用于隐私、关闭搜索、二级返回）。
struct LedgerGlassCircleButton: View {
    let symbol: String
    var weight: Font.Weight = .medium
    var active: Bool = false
    let accessibilityLabel: String
    let action: () -> Void

    @Environment(\.ledgerAccent) private var accent
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: 15.5, weight: active ? .semibold : weight))
                .foregroundStyle(active ? accent : Color.primary)
                .frame(width: LedgerBarLayout.controlVisual, height: LedgerBarLayout.controlVisual)
                .ledgerGlassSurface(shape: Circle(), opaque: opaque, interactive: true, tint: active ? accent : nil)
                .frame(width: LedgerBarLayout.controlVisual, height: LedgerBarLayout.hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 将相邻辅助操作收进同一枚 36 pt 液态玻璃胶囊。
struct LedgerGlassCapsuleGroup<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        HStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 2)
        .frame(height: LedgerBarLayout.controlVisual)
        .ledgerGlassSurface(shape: Capsule(), opaque: opaque, interactive: true)
        .frame(height: LedgerBarLayout.hitHeight)
    }
}

/// 主页悬浮液态玻璃工具栏：背景渐隐完整覆盖顶部状态栏，避免滚动穿透撞字。
private struct AdaptiveHeader<Controls: View>: ViewModifier {
    @Environment(\.quickEntryActions) private var actions
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scrolled: Bool
    let hideQuickEntry: Bool
    let controls: () -> Controls

    private var showTopEntry: Bool {
        actions?.position == .top && !hideQuickEntry
    }

    private var backdropGradient: LinearGradient {
        let base = Color(.systemGroupedBackground)
        return LinearGradient(
            stops: [
                .init(color: base, location: 0.0),
                .init(color: base, location: 0.58),
                .init(color: base.opacity(opaque ? 0.98 : (scrolled ? 0.88 : 0.96)), location: 0.78),
                .init(color: base.opacity(opaque ? 0.92 : (scrolled ? 0.42 : 0.55)), location: 0.93),
                .init(color: base.opacity(0.0), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private func headerGlassContainer<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        if #available(iOS 26.0, *), !opaque {
            GlassEffectContainer(spacing: LedgerBarLayout.itemSpacing) {
                inner()
            }
        } else {
            inner()
        }
    }

    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                headerGlassContainer {
                    HStack(alignment: .center, spacing: LedgerBarLayout.itemSpacing) {
                        controls()
                        if showTopEntry, let actions {
                            QuickEntryBar(actions: actions, width: LedgerBarLayout.topEntryWidth)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .scale(scale: 0.88, anchor: .trailing))
                                )
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, LedgerBarLayout.inset)
                .frame(maxWidth: .infinity)
                .frame(height: LedgerBarLayout.height)
                .background(backdropGradient, ignoresSafeAreaEdges: .top)
                .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: showTopEntry)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: scrolled)
            }
    }
}

private struct HeaderScrollObserverModifier: ViewModifier {
    @Binding var state: HeaderScrollState
    let enterCompact: CGFloat
    let exitCompact: CGFloat

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                (geometry.contentOffset.y + geometry.contentInsets.top).rounded()
            } action: { _, offsetY in
                var next = state
                next.update(offsetY: offsetY, enterCompact: enterCompact, exitCompact: exitCompact)
                if next != state {
                    state = next
                }
            }
    }
}

extension View {
    func adaptiveHeader<Controls: View>(
        scrolled: Bool = false,
        hideQuickEntry: Bool = false,
        @ViewBuilder _ controls: @escaping () -> Controls
    ) -> some View {
        modifier(AdaptiveHeader(scrolled: scrolled, hideQuickEntry: hideQuickEntry, controls: controls))
    }

    /// 按真实滚动偏移驱动顶栏渐隐与紧凑单行切换，带滞回防抖。
    func observeHeaderScroll(
        _ state: Binding<HeaderScrollState>,
        enterCompact: CGFloat = 112,
        exitCompact: CGFloat = 72
    ) -> some View {
        modifier(HeaderScrollObserverModifier(state: state, enterCompact: enterCompact, exitCompact: exitCompact))
    }
}

struct PeriodSummary: Equatable, Sendable {
    let label: String
    let cents: Int64
    let hidden: Bool
    var isAlert: Bool = false
}

struct PeriodHeading: View {
    let title: String
    let shortTitle: String
    let summary: PeriodSummary?
    @Environment(\.financeColors) private var financeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let summary {
                let amount = Formatters.formatCompactYuan(cents: summary.cents, privacyBlur: summary.hidden)
                let showAlert = summary.isAlert && !summary.hidden
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(summary.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(showAlert ? financeColors.budgetExceeded.opacity(0.86) : Color.secondary)
                        .fixedSize()
                    ViewThatFits(in: .horizontal) {
                        Text(amount).fixedSize()
                        if !summary.hidden {
                            Text("¥" + (Double(summary.cents) / 100).formatted(.number.notation(.compactName).precision(.significantDigits(1...4))))
                                .fixedSize()
                        }
                    }
                    .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(showAlert ? financeColors.budgetExceeded : Color.primary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3 }
                }
                .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title)，\(summary.label)，\(amount)")
            } else {
                HStack(spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        Text(title).fixedSize()
                        Text(shortTitle).fixedSize()
                    }
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .frame(maxWidth: .infinity, minHeight: LedgerBarLayout.hitHeight, alignment: .leading)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: summary != nil)
    }
}

struct MonthNavigator: View {
    @Binding var year: Int
    @Binding var month: Int
    var summary: PeriodSummary? = nil
    @State private var showPicker = false
    @State private var pickerYear = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button {
            pickerYear = year
            showPicker = true
        } label: {
            PeriodHeading(title: Formatters.formatMonthTitle(year: year, month: month),
                          shortTitle: "\(String(year))/\(month)", summary: summary)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { gesture in
            let delta = gesture.translation
            guard abs(delta.width) > abs(delta.height) * 2 else { return }
            step(delta.width < 0 ? 1 : -1)
        })
        .accessibilityAction(named: "上个月") { step(-1) }
        .accessibilityAction(named: "下个月") { step(1) }
        .sheet(isPresented: $showPicker) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        Stepper("\(String(pickerYear))年", value: $pickerYear, in: 1...9999)
                            .font(.title3.bold())
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 120 : 76))], spacing: 12) {
                            ForEach(1...12, id: \.self) { number in
                                let selected = pickerYear == year && number == month
                                Button {
                                    year = pickerYear
                                    month = number
                                    showPicker = false
                                } label: {
                                    Text("\(number)月")
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear, in: Capsule())
                                        .contentShape(Rectangle())
                                }
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        Button("回到本月") {
                            let now = Date()
                            year = Calendar.current.component(.year, from: now)
                            month = Calendar.current.component(.month, from: now)
                            showPicker = false
                        }
                        .ledgerAction(prominent: false)
                    }
                    .padding()
                }
                .navigationTitle("选择月份")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showPicker = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func step(_ delta: Int) {
        let calendar = Calendar.current
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let next = calendar.date(byAdding: .month, value: delta, to: date),
              (1...9999).contains(calendar.component(.year, from: next)),
              calendar.component(.era, from: next) == calendar.component(.era, from: date) else { return }
        year = calendar.component(.year, from: next)
        month = calendar.component(.month, from: next)
    }
}

// 每张表单只安装一条键盘工具栏，避免列表中的输入框重复创建按钮。
extension View {
    func ledgerKeyboard<Field: Hashable>(
        _ focus: FocusState<Field?>.Binding, order: [Field] = []
    ) -> some View {
        scrollDismissesKeyboard(.immediately)
            .submitLabel(.done)
            .onSubmit { focus.wrappedValue = nil }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if order.count > 1 {
                        let index = focus.wrappedValue.flatMap { order.firstIndex(of: $0) }
                        Button {
                            if let index, index > 0 { focus.wrappedValue = order[index - 1] }
                        } label: {
                            Label("上一项", systemImage: "chevron.up")
                        }
                        .labelStyle(.iconOnly)
                        .disabled(index == nil || index == 0)

                        Button {
                            if let index, index + 1 < order.count { focus.wrappedValue = order[index + 1] }
                        } label: {
                            Label("下一项", systemImage: "chevron.down")
                        }
                        .labelStyle(.iconOnly)
                        .disabled(index == nil || index == order.count - 1)
                    }
                    Spacer()
                    Button("收起") { focus.wrappedValue = nil }
                        .accessibilityLabel("收起键盘")
                        .fontWeight(.semibold)
                }
            }
    }
}

struct InputWarning: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}
