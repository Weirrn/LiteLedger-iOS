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

struct PeriodNavigator: View {
    let title: String
    let atPresent: Bool
    var canAdvance = true
    let step: (Int) -> Void
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button { step(-1) } label: {
                Image(systemName: "chevron.backward").frame(width: 44, height: 44)
            }
            .accessibilityLabel("上一期")
            Spacer(minLength: 0)
            if atPresent {
                Text(title).multilineTextAlignment(.center)
            } else {
                Button(action: reset) {
                    HStack(spacing: 6) {
                        Text(title)
                        Image(systemName: "arrow.uturn.backward.circle").imageScale(.small)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityLabel("\(title)，回到当前周期")
            }
            Spacer(minLength: 0)
            Button { step(1) } label: {
                Image(systemName: "chevron.forward").frame(width: 44, height: 44)
            }
            .disabled(!canAdvance)
            .accessibilityLabel("下一期")
        }
        .font(.headline)
        .buttonStyle(.borderless)
    }
}

struct MonthNavigator: View {
    @Binding var year: Int
    @Binding var month: Int
    @State private var showPicker = false
    @State private var pickerYear = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button {
            pickerYear = year
            showPicker = true
        } label: {
            HStack(spacing: 6) {
                Text(Formatters.formatMonthTitle(year: year, month: month))
                    .foregroundStyle(.primary)
                Image(systemName: "chevron.down")
                    .font(.caption.bold())
                    .foregroundStyle(.tint)
            }
            .font(.headline)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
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
