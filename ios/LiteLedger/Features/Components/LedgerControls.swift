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

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.dateComponents([.year, .month], from: Date())
        PeriodNavigator(
            title: Formatters.formatMonthTitle(year: year, month: month),
            atPresent: year == today.year && month == today.month,
            step: { delta in
                guard let date = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                      let next = calendar.date(byAdding: .month, value: delta, to: date) else { return }
                year = calendar.component(.year, from: next)
                month = calendar.component(.month, from: next)
            },
            reset: {
                year = today.year ?? year
                month = today.month ?? month
            }
        )
    }
}
