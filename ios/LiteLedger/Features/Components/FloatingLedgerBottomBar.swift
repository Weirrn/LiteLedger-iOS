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
    var width: CGFloat = 100
    @Environment(\.ledgerAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @State private var feedback = false

    var body: some View {
        let height: CGFloat = actions.position == .top ? 44 : 50
        let ink = scheme == .dark ? Color.black : Color.white
        HStack(spacing: 0) {
            Button {
                feedback.toggle()
                actions.photo()
            } label: {
                Image(systemName: "photo")
                    .font(.system(size: 19, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(ink)
                    .frame(width: width / 2, height: height).contentShape(Rectangle())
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
                Image(systemName: "plus")
                    .font(.system(size: 23, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(ink)
                    .frame(width: width / 2, height: height).contentShape(Rectangle())
            }
            .accessibilityLabel("手动记账")
            .accessibilityHint("长按打开快捷记账菜单")
            .contextMenu {
                Button("高频模板快记", systemImage: "bolt.fill", action: actions.templates)
                Button("记借还往来", systemImage: "arrow.left.arrow.right", action: actions.loan)
                Button("导入微信 / 支付宝账单", systemImage: "tray.and.arrow.down", action: actions.importBills)
            }
        }
        .fixedSize()
        .buttonStyle(.plain)
        .background(accent, in: Capsule())
        .overlay {
            Rectangle().fill(ink.opacity(0.32))
                .frame(width: 0.8, height: height * 0.64)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .shadow(color: accent.opacity(actions.position == .top ? 0 : 0.22), radius: 7, y: 3)
        .sensoryFeedback(.selection, trigger: feedback)
    }
}

struct NavigationCapsuleLayout {
    let available: CGFloat
    let collapsed: Bool

    var width: CGFloat { collapsed ? 54 : max(54, available) }
    var itemWidth: CGFloat { collapsed ? 46 : (width - 8) / CGFloat(AppTab.allCases.count) }

    func leading(for tab: AppTab) -> CGFloat {
        let index = AppTab.allCases.firstIndex(of: tab) ?? 0
        return collapsed ? 4 : 4 + CGFloat(index) * itemWidth
    }
}

struct FloatingLedgerBottomBar: View {
    /// 列表底部预留滚动余量，保证末行内容可完整滚动至底部控件上方
    static let contentBottomClearance: CGFloat = 86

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

    var body: some View {
        dockContainer {
            HStack(spacing: 10) {
                GeometryReader { proxy in
                    navigationCapsule(available: proxy.size.width)
                        .opacity(controller.isHiddenForKeyboard ? 0 : 1)
                        .allowsHitTesting(!controller.isHiddenForKeyboard)
                        .accessibilityHidden(controller.isHiddenForKeyboard)
                }
                .frame(height: 54)
                if let actions, actions.position == .bottom {
                    QuickEntryBar(actions: actions).transition(.opacity)
                }
            }
            .animation(dockAnimation, value: actions?.position)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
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
                .frame(width: geometry.itemWidth, height: 46)
                .offset(x: geometry.leading(for: selectedTab))
            ForEach(AppTab.allCases) { tab in
                tabItemButton(for: tab, collapsed: collapsed)
                    .frame(width: geometry.itemWidth, height: 46)
                    .contentShape(Rectangle())
                    .offset(x: geometry.leading(for: tab))
                    .opacity(collapsed && tab != selectedTab ? 0 : 1)
                    .allowsHitTesting(!collapsed || tab == selectedTab)
                    .accessibilityHidden(collapsed && tab != selectedTab)
                    .zIndex(tab == selectedTab ? 1 : 0)
            }
        }
        .frame(width: geometry.width, height: 54, alignment: .leading)
        .dockGlassSurface(shape: Capsule(), opaque: opaque, interactive: true)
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
                    .font(.system(size: 18, weight: isSelected ? .semibold : .medium))
                    .scaleEffect(collapsed && isSelected ? 1.12 : 1)
                    .offset(y: iconOnly ? 0 : -7)
                Text(tab.title)
                    .font(.system(size: 10, weight: .semibold))
                    .fixedSize()
                    .opacity(iconOnly ? 0 : 1)
                    .offset(y: 12)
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

private struct DockGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let opaque: Bool
    let interactive: Bool
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if opaque {
            content
                .background(Color(.secondarySystemGroupedBackground), in: shape)
                .overlay {
                    shape.strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
        } else if #available(iOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(
                        .white.opacity(colorScheme == .dark ? 0.16 : 0.75),
                        lineWidth: 0.75
                    )
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 12, y: 4)
        }
    }
}

private extension View {
    func dockGlassSurface<S: InsettableShape>(shape: S, opaque: Bool, interactive: Bool) -> some View {
        modifier(DockGlassSurfaceModifier(shape: shape, opaque: opaque, interactive: interactive))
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
