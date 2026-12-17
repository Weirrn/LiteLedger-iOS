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

    private var lastOffsets: [AppTab: CGFloat] = [:]
    private var accumulatedDeltas: [AppTab: CGFloat] = [:]
    private var lastToggleDate: Date = .distantPast

    private let topExpandZone: CGFloat = 24
    private let bottomLockZone: CGFloat = 24
    private let collapseThreshold: CGFloat = 36
    private let expandThreshold: CGFloat = 28
    private let toggleCooldown: TimeInterval = 0.22

    func handleScroll(tab: AppTab, activeTab: AppTab, metrics: BottomBarScrollMetrics) {
        guard tab == activeTab else { return }

        guard let previousY = lastOffsets[tab] else {
            lastOffsets[tab] = metrics.offsetY
            accumulatedDeltas[tab] = 0
            return
        }

        let delta = metrics.offsetY - previousY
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
        if metrics.maxOffsetY > 40 && metrics.offsetY >= metrics.maxOffsetY - bottomLockZone {
            accumulatedDeltas[tab] = 0
            return
        }

        var accumulated = accumulatedDeltas[tab] ?? 0
        if (delta > 0 && accumulated < 0) || (delta < 0 && accumulated > 0) {
            accumulated = 0
        }
        accumulated += delta
        accumulatedDeltas[tab] = accumulated

        if accumulated >= collapseThreshold && !isCollapsed {
            accumulatedDeltas[tab] = 0
            setCollapsed(true, force: false)
        } else if accumulated <= -expandThreshold && isCollapsed {
            accumulatedDeltas[tab] = 0
            setCollapsed(false, force: false)
        }
    }

    func onTabChanged(to tab: AppTab) {
        accumulatedDeltas[tab] = 0
        setCollapsed(false, force: true)
    }

    func expand() {
        accumulatedDeltas.removeAll()
        setCollapsed(false, force: true)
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
    @Entry var activeAppTab: AppTab = .ledger
}

/// 左侧可收缩 Liquid Glass 导航胶囊 + 右侧常驻识图/手动记账双按钮
struct FloatingLedgerBottomBar: View {
    /// 列表底部预留滚动余量，保证末行内容可完整滚动至底部控件上方
    static let contentBottomClearance: CGFloat = 86
    /// Undo Toast 距底部的额外偏移，避免遮挡底部导航与双记账按钮
    static let toastBottomOffset: CGFloat = 72

    @Binding var selectedTab: AppTab
    let controller: BottomBarScrollController
    let primaryButtonFill: Color
    let onQuickRecord: () -> Void
    let onQuickScanPhoto: () -> Void
    let onQuickScanCamera: () -> Void
    let onOpenScanSheet: () -> Void
    let onOpenTemplates: () -> Void
    let onOpenLoanRecord: () -> Void
    let onOpenImportBills: () -> Void

    @Environment(\.ledgerAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var activeTabNamespace

    private var dockAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)
    }

    private var canUseCamera: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    var body: some View {
        dockContainer {
            HStack(alignment: .center, spacing: 10) {
                leftNavigationCapsule
                    .animation(dockAnimation, value: controller.isCollapsed)
                    .animation(dockAnimation, value: selectedTab)

                Spacer(minLength: 0)

                rightActionDock
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .opacity(controller.isHiddenForKeyboard ? 0 : 1)
        .allowsHitTesting(!controller.isHiddenForKeyboard)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: controller.isHiddenForKeyboard)
    }

    // MARK: - 左侧可收缩导航区域

    private var leftNavigationCapsule: some View {
        Group {
            if controller.isCollapsed {
                Button {
                    controller.expand()
                } label: {
                    Image(systemName: selectedTab.systemImage)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 50, height: 50)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .dockGlassSurface(shape: Circle(), opaque: opaque, interactive: true)
                .accessibilityLabel("\(selectedTab.title)，展开导航栏")
                .accessibilityHint("轻点恢复完整底部导航")
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else {
                HStack(spacing: 2) {
                    ForEach(AppTab.allCases) { tab in
                        tabItemButton(for: tab)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .frame(maxWidth: 276, minHeight: 54)
                .dockGlassSurface(shape: Capsule(), opaque: opaque, interactive: true)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
            }
        }
    }

    private func tabItemButton(for tab: AppTab) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            guard selectedTab != tab else { return }
            selectedTab = tab
            controller.onTabChanged(to: tab)
        } label: {
            VStack(spacing: dynamicTypeSize.isAccessibilitySize ? 0 : 2) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 17, weight: isSelected ? .semibold : .medium))
                    .symbolVariant(isSelected ? .fill : .none)
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(tab.title)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .foregroundStyle(isSelected ? accent : .secondary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background {
                if isSelected {
                    Capsule()
                        .fill(accent.opacity(colorScheme == .dark ? 0.20 : 0.13))
                        .matchedGeometryEffect(
                            id: "activeTabHighlight",
                            in: activeTabNamespace
                        )
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - 右侧常驻双记账操作区域（坐标固定，不随左侧收缩变化）

    private var rightActionDock: some View {
        HStack(alignment: .center, spacing: 8) {
            Button(action: onQuickScanPhoto) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .dockGlassSurface(shape: Circle(), opaque: opaque, interactive: true)
            .accessibilityLabel("识图记账")
            .accessibilityHint("轻点选择支付截图，长按打开更多识图方式")
            .contextMenu {
                if canUseCamera {
                    Button("拍照识别", systemImage: "camera", action: onQuickScanCamera)
                }
                Button("打开识图页面", systemImage: "doc.text.viewfinder", action: onOpenScanSheet)
            }

            Button(action: onQuickRecord) {
                Image(systemName: "plus")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .background(primaryButtonFill.gradient, in: Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(.white.opacity(colorScheme == .dark ? 0.22 : 0.30), lineWidth: 0.75)
                    }
                    .shadow(
                        color: primaryButtonFill.opacity(colorScheme == .dark ? 0.36 : 0.32),
                        radius: 10,
                        y: 4
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("记一笔")
            .accessibilityHint("轻点手动记账，长按打开快捷记账菜单")
            .contextMenu {
                Button("高频模板快记", systemImage: "bolt.fill", action: onOpenTemplates)
                Button("记借还往来", systemImage: "arrow.left.arrow.right", action: onOpenLoanRecord)
                Button("导入微信 / 支付宝账单", systemImage: "tray.and.arrow.down", action: onOpenImportBills)
            }
        }
        .frame(height: 54)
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
