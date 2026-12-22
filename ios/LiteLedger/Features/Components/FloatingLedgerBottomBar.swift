import Observation
import SwiftUI
import UIKit

/// 滚动采样快照（量化到整数 pt 避免无意义高频刷新）
struct BottomBarScrollMetrics: Equatable, Sendable {
    let offsetY: CGFloat
    let maxOffsetY: CGFloat
}

/// 跨 Tab 共享的底部导航收缩控制器（含触顶展开、触底锁定、方向累计阈值与冷却防抖）
@MainActor
@Observable
final class BottomBarScrollController {
    var isCollapsed: Bool = false
    var isHiddenForKeyboard: Bool = false

    private var automaticCollapse = true

    func setAutomaticCollapse(_ enabled: Bool) {
        automaticCollapse = enabled
        lastOffsets.removeAll()
        expand()
    }

    private var lastOffsets: [AppTab: CGFloat] = [:]
    private var accumulatedDeltas: [AppTab: CGFloat] = [:]
    private var lastToggleDate: Date = .distantPast

    private let topExpandZone: CGFloat = 24
    private let bottomLockZone: CGFloat = 24
    private let collapseThreshold: CGFloat = 36
    private let expandThreshold: CGFloat = 28
    private let toggleCooldown: TimeInterval = 0.22

    func handleScroll(tab: AppTab, activeTab: AppTab, metrics: BottomBarScrollMetrics) {
        guard tab == activeTab, automaticCollapse, !isHiddenForKeyboard else { return }
        guard metrics.maxOffsetY > collapseThreshold + bottomLockZone else {
            lastOffsets[tab] = nil
            expand()
            return
        }

        guard let previousY = lastOffsets[tab] else {
            lastOffsets[tab] = metrics.offsetY
            accumulatedDeltas[tab] = 0
            return
        }

        // 仅累计真实内容内的位移，避免弹性回拉被当作第二次手势。
        let delta = min(metrics.maxOffsetY, max(0, metrics.offsetY))
            - min(metrics.maxOffsetY, max(0, previousY))
        lastOffsets[tab] = metrics.offsetY

        // 顶部安全区：强制展开，防止下拉弹性误收缩
        if metrics.offsetY <= topExpandZone {
            accumulatedDeltas[tab] = 0
            if isCollapsed {
                setCollapsed(false, force: true)
            }
            return
        }

        // 触底弹性区：锁定状态，防止反弹抖动
        if previousY >= metrics.maxOffsetY - bottomLockZone && metrics.offsetY >= metrics.maxOffsetY - bottomLockZone {
            accumulatedDeltas[tab] = 0
            return
        }

        var accumulated = accumulatedDeltas[tab] ?? 0
        if (delta > 0 && accumulated < 0) || (delta < 0 && accumulated > 0) {
            accumulated = 0
        }
        accumulated += delta
        accumulatedDeltas[tab] = accumulated

        let threshold = isCollapsed ? expandThreshold : collapseThreshold
        let distance = isCollapsed ? -accumulated : accumulated
        if distance >= threshold {
            // 冷却期保留累计值；明确反向滑动可直接接续当前弹簧。
            let old = isCollapsed
            setCollapsed(!old, force: distance >= threshold * 2)
            if old != isCollapsed { accumulatedDeltas[tab] = 0 }
        }
    }

    func onTabChanged(to tab: AppTab) {
        isHiddenForKeyboard = false
        lastOffsets[tab] = nil
        expand()
    }

    func expand() {
        accumulatedDeltas.removeAll()
        setCollapsed(false, force: true)
        lastToggleDate = .distantPast
    }

    private func setCollapsed(_ next: Bool, force: Bool) {
        guard next != isCollapsed else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastToggleDate) < toggleCooldown {
            return
        }
        lastToggleDate = now
        isCollapsed = next
    }
}

/// 底部导航条环境注入，便于各页面统一上报滚动与键盘避让状态
extension EnvironmentValues {
    @Entry var bottomBarController: BottomBarScrollController? = nil
    @Entry var quickEntryActions: QuickEntryActions? = nil
    @Entry var activeAppTab: AppTab = .ledger
}

struct QuickEntryActions: Sendable {
    let position: QuickEntryPosition
    let record: @MainActor @Sendable () -> Void
    let photo: @MainActor @Sendable () -> Void
    let camera: @MainActor @Sendable () -> Void
    let scan: @MainActor @Sendable () -> Void
    let templates: @MainActor @Sendable () -> Void
    let loan: @MainActor @Sendable () -> Void
    let importBills: @MainActor @Sendable () -> Void
}

struct QuickEntryBar: View {
    let actions: QuickEntryActions
    var width: CGFloat? = nil
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var feedback = false

    var body: some View {
        let isTop = actions.position == .top
        let capsuleHeight: CGFloat = isTop ? LedgerBarLayout.controlVisual : 60
        let capsuleWidth: CGFloat = width ?? (isTop ? LedgerBarLayout.topEntryWidth : LedgerBarLayout.bottomEntryWidth)
        let gemSize: CGFloat = isTop ? 34 : 48
        let leadingPad: CGFloat = 4
        let trailingPad: CGFloat = isTop ? 3 : 6
        let photoWidth = max(32, capsuleWidth - leadingPad - trailingPad - gemSize)
        let ink = scheme == .dark ? Color.black : Color.white

        HStack(spacing: 0) {
            Button {
                feedback.toggle()
                actions.photo()
            } label: {
                Image(systemName: "photo")
                    .font(.system(size: isTop ? 16.5 : 19.5, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(Color(.label))
                    .frame(width: photoWidth, height: capsuleHeight)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("识图记账")
            .accessibilityHint("轻点选择支付截图，长按打开更多识图方式")
            .contextMenu {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("拍照识别", systemImage: "camera", action: actions.camera)
                }
                Button("打开识图页面", systemImage: "doc.text.viewfinder", action: actions.scan)
            }

            Button {
                feedback.toggle()
                actions.record()
            } label: {
                ZStack {
                    Circle()
                        .fill(accent)
                        .frame(width: gemSize, height: gemSize)
                        .shadow(
                            color: accent.opacity(scheme == .dark ? 0.22 : 0.28),
                            radius: isTop ? 4.5 : 6.5,
                            y: isTop ? 1.5 : 2.5
                        )
                    Image(systemName: "plus")
                        .font(.system(size: isTop ? 17 : 21, weight: .bold))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(ink)
                }
                .frame(width: gemSize, height: capsuleHeight)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("手动记账")
            .accessibilityHint("长按打开快捷记账菜单")
            .contextMenu {
                Button("高频模板快记", systemImage: "bolt.fill", action: actions.templates)
                Button("记借还往来", systemImage: "arrow.left.arrow.right", action: actions.loan)
                Button("导入微信 / 支付宝账单", systemImage: "tray.and.arrow.down", action: actions.importBills)
            }
        }
        .padding(.leading, leadingPad)
        .padding(.trailing, trailingPad)
        .frame(width: capsuleWidth, height: capsuleHeight)
        .fixedSize()
        .buttonStyle(.plain)
        .ledgerGlassSurface(shape: Capsule(), opaque: opaque, interactive: true)
        .frame(height: isTop ? LedgerBarLayout.hitHeight : capsuleHeight)
        .sensoryFeedback(.selection, trigger: feedback)
    }
}

struct NavigationCapsuleLayout {
    static let collapsedSize: CGFloat = 60
    let available: CGFloat
    let collapsed: Bool

    var width: CGFloat { collapsed ? Self.collapsedSize : max(Self.collapsedSize, available) }
    var itemWidth: CGFloat { collapsed ? 52 : (width - 8) / CGFloat(AppTab.allCases.count) }

    func leading(for tab: AppTab) -> CGFloat {
        let index = AppTab.allCases.firstIndex(of: tab) ?? 0
        return collapsed ? 4 : 4 + CGFloat(index) * itemWidth
    }
}

struct FloatingLedgerBottomBar: View {
    /// 列表底部预留滚动余量，保证末行内容可完整滚动至底部控件上方
    static let contentBottomClearance: CGFloat = 96
    static let dockHeight: CGFloat = 60

    @Binding var selectedTab: AppTab
    let controller: BottomBarScrollController
    @Environment(\.quickEntryActions) private var actions
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var dockAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.81, blendDuration: 0.12)
    }

    private var bottomBackdropGradient: LinearGradient {
        let base = Color(.systemGroupedBackground)
        return LinearGradient(
            stops: [
                .init(color: base.opacity(0.0), location: 0.0),
                .init(color: base.opacity(opaque ? 0.88 : 0.42), location: 0.36),
                .init(color: base.opacity(opaque ? 0.98 : 0.92), location: 0.78),
                .init(color: base, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        dockContainer {
            HStack(spacing: 10) {
                GeometryReader { proxy in
                    navigationCapsule(available: proxy.size.width)
                        .opacity(controller.isHiddenForKeyboard ? 0 : 1)
                        .allowsHitTesting(!controller.isHiddenForKeyboard)
                        .accessibilityHidden(controller.isHiddenForKeyboard)
                }
                .frame(height: Self.dockHeight)
                if let actions, actions.position == .bottom {
                    QuickEntryBar(actions: actions).transition(.opacity)
                }
            }
            .animation(dockAnimation, value: actions?.position)
        }
        .padding(.horizontal, LedgerBarLayout.inset)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(bottomBackdropGradient, ignoresSafeAreaEdges: .bottom)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: controller.isHiddenForKeyboard)
    }

    // MARK: - 左侧可收缩导航区域

    // 保留同一个玻璃表面和四个按钮，收缩只改变它们的几何位置和可见度。
    private func navigationCapsule(available: CGFloat) -> some View {
        let collapsed = controller.isCollapsed
        let geometry = NavigationCapsuleLayout(available: available, collapsed: collapsed)
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(accent.opacity(collapsed ? 0 : colorScheme == .dark ? 0.20 : 0.13))
                .frame(width: geometry.itemWidth, height: 52)
                .offset(x: geometry.leading(for: selectedTab))
            ForEach(AppTab.allCases) { tab in
                tabItemButton(for: tab, collapsed: collapsed)
                    .frame(width: geometry.itemWidth, height: 52)
                    .contentShape(Rectangle())
                    .offset(x: geometry.leading(for: tab))
                    .opacity(collapsed && tab != selectedTab ? 0 : 1)
                    .allowsHitTesting(!collapsed || tab == selectedTab)
                    .accessibilityHidden(collapsed && tab != selectedTab)
                    .zIndex(tab == selectedTab ? 1 : 0)
            }
        }
        .frame(width: geometry.width, height: Self.dockHeight, alignment: .leading)
        .ledgerGlassSurface(shape: Capsule(), opaque: opaque, interactive: true)
        .animation(dockAnimation, value: collapsed)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: selectedTab)
    }

    private func tabItemButton(for tab: AppTab, collapsed: Bool) -> some View {
        let isSelected = selectedTab == tab
        let iconOnly = collapsed || dynamicTypeSize.isAccessibilitySize
        return Button {
            if collapsed {
                controller.expand()
            } else if !isSelected {
                selectedTab = tab
            }
        } label: {
            ZStack {
                Image(systemName: tab.systemImage)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 20, weight: isSelected ? .semibold : .medium))
                    .scaleEffect(collapsed && isSelected ? 1.12 : 1)
                    .offset(y: iconOnly ? 0 : -8)
                Text(tab.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .fixedSize()
                    .opacity(iconOnly ? 0 : 1)
                    .offset(y: 13)
            }
            .foregroundStyle(isSelected ? accent : Color.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(collapsed ? "\(tab.title)，展开导航栏" : tab.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private func dockContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if #available(iOS 26.0, *), !opaque {
            GlassEffectContainer(spacing: 10) {
                content()
            }
        } else {
            content()
        }
    }
}

struct LedgerGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let opaque: Bool
    let interactive: Bool
    var tint: Color? = nil
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if opaque {
            content
                .background {
                    if let tint {
                        shape.fill(Color(.secondarySystemGroupedBackground))
                            .overlay(shape.fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                    } else {
                        shape.fill(Color(.secondarySystemGroupedBackground))
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        (tint ?? Color(.separator)).opacity(tint != nil ? 0.36 : 0.45),
                        lineWidth: 0.75
                    )
                }
                .shadow(color: .black.opacity(0.09), radius: 7, y: 2.5)
        } else if #available(iOS 26.0, *) {
            content
                .background {
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            .allowsHitTesting(false)
                    }
                }
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content
                .background {
                    shape.fill(.regularMaterial)
                        .overlay {
                            if let tint {
                                shape.fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            }
                        }
                }
                .overlay {
                    shape.strokeBorder(
                        (tint ?? Color.white).opacity(tint != nil ? 0.34 : (colorScheme == .dark ? 0.16 : 0.75)),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.10), radius: 10, y: 3)
        }
    }
}

extension View {
    func ledgerGlassSurface<S: InsettableShape>(
        shape: S,
        opaque: Bool,
        interactive: Bool = true,
        tint: Color? = nil
    ) -> some View {
        modifier(LedgerGlassSurfaceModifier(shape: shape, opaque: opaque, interactive: interactive, tint: tint))
    }
}

/// 供主页面列表/滚动容器统一接入底部导航滚动监听与安全底距
private struct BottomBarScrollObserverModifier: ViewModifier {
    let tab: AppTab
    @Environment(\.bottomBarController) private var controller
    @Environment(\.activeAppTab) private var activeTab

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.bottom, FloatingLedgerBottomBar.contentBottomClearance)
            .onScrollGeometryChange(for: BottomBarScrollMetrics.self) { geometry in
                let offsetY = (geometry.contentOffset.y + geometry.contentInsets.top).rounded()
                let maxOffsetY = max(
                    0,
                    geometry.contentSize.height
                        - geometry.containerSize.height
                        + geometry.contentInsets.top
                        + geometry.contentInsets.bottom
                ).rounded()
                return BottomBarScrollMetrics(offsetY: offsetY, maxOffsetY: maxOffsetY)
            } action: { _, newMetrics in
                controller?.handleScroll(tab: tab, activeTab: activeTab, metrics: newMetrics)
            }
    }
}

extension View {
    func observeBottomBarScroll(for tab: AppTab) -> some View {
        modifier(BottomBarScrollObserverModifier(tab: tab))
    }
}
