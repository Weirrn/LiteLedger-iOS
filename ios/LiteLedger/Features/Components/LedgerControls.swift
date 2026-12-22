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
    static let control: CGFloat = 44
    static let height: CGFloat = 56
    static let inset: CGFloat = 8

    // 留足筛选、搜索、更多及最窄年月的空间。宽屏额外空间优先分给月份。
    static func entryWidth(in width: CGFloat) -> CGFloat {
        min(110, max(88, (width - 2 * inset - 3 * control - 84) * 0.5 + 44))
    }
}

struct LedgerBarIcon: View {
    let symbol: String
    @Environment(\.ledgerAccent) private var accent

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(accent)
            .frame(width: LedgerBarLayout.control, height: LedgerBarLayout.control)
            .contentShape(Rectangle())
    }
}

/// 主页固定工具栏。只有内容区随搜索和统计周期改变，记账按钮始终占用独立宽度。
private struct AdaptiveHeader<Controls: View>: ViewModifier {
    @Environment(\.quickEntryActions) private var actions
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controls: () -> Controls

    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                GeometryReader { proxy in
                    HStack(alignment: .center, spacing: 0) {
                        controls()
                        if let actions, actions.position == .top {
                            QuickEntryBar(actions: actions, width: LedgerBarLayout.entryWidth(in: proxy.size.width))
                                .transition(.opacity)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, LedgerBarLayout.inset)
                    .frame(width: proxy.size.width, height: LedgerBarLayout.height)
                }
                .frame(height: LedgerBarLayout.height)
                .background {
                    if opaque { Color(.systemGroupedBackground) } else { Rectangle().fill(.bar) }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: actions?.position)
            }
    }
}

extension View {
    func adaptiveHeader<Controls: View>(@ViewBuilder _ controls: @escaping () -> Controls) -> some View {
        modifier(AdaptiveHeader(controls: controls))
    }

    /// 分开使用进入和退出阈值，避免在同一条边界反复触发过渡。
    func trackSummary(_ compact: Binding<Bool>) -> some View {
        onScrollVisibilityChange(threshold: 0.22) { visible in
            if !visible { compact.wrappedValue = true }
        }
        .onScrollVisibilityChange(threshold: 0.55) { visible in
            if visible { compact.wrappedValue = false }
        }
    }
}

struct PeriodSummary {
    let label: String
    let cents: Int64
    let hidden: Bool
}

struct PeriodHeading: View {
    let title: String
    let shortTitle: String
    let summary: PeriodSummary?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let summary {
                let amount = Formatters.formatCompactYuan(cents: summary.cents, privacyBlur: summary.hidden)
                VStack(spacing: 1) {
                    Text(summary.label).font(.caption2).foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        Text(amount).fixedSize()
                        if !summary.hidden {
                            Text("¥" + (Double(summary.cents) / 100).formatted(.number.notation(.compactName).precision(.significantDigits(1...4))))
                        }
                    }
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title)，\(summary.label)，\(amount)")
            } else {
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        Text(title).fixedSize()
                        Text(shortTitle).font(.system(size: 15, weight: .bold))
                    }
                    .font(.headline.bold())
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .heavy))
                        .foregroundStyle(.tint)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
            }
        }
        .foregroundStyle(.primary)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: summary != nil)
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
