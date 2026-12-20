import SwiftUI

/// Top-level 3-Tab container with custom 60pt translucent Cupertino Dark Mode bottom Dock
/// matching Android `MainActivity.kt` (`🏠 首页` / `🖼️ 图库` / `⚙️ 设置`).
///
/// Key behavioral guarantees:
/// - Top-centered `24×3pt` blue active indicator bar (`#0A84FF`) on the selected tab.
/// - 190ms smooth slide-out hide when `appState.effectiveDockHidden` is true (immersive gallery browse,
///   multi-select mode, or full-screen viewer open); 200ms slide-in restore.
/// - Switching back to Home or Settings automatically resets Gallery top chrome and restores Dock.
/// - Preserves live tab view hierarchies across switches so Gallery scroll & Layer 1/2 state stay intact.
/// - Hosts `AppFullScreenHostView`, `AppSheetHostModifier`, and topmost `PMToastOverlay`.
public struct RootTabContainerView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter

    public let registry: AppSlotRegistry

    @State private var initializedTabs: Set<RootTab> = [.home]

    public init(registry: AppSlotRegistry) {
        self.registry = registry
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            PMColor.bgCanvas
                .ignoresSafeArea()

            // Live 3-Tab content stack (lazy-initialized on first visit, kept alive thereafter).
            ZStack {
                tabLayer(for: .home) {
                    registry.makeHomeTab()
                }
                tabLayer(for: .gallery) {
                    registry.makeGalleryTab()
                }
                tabLayer(for: .settings) {
                    registry.makeSettingsTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Custom 60pt translucent bottom Dock with 190ms immersive slide-out.
            RootBottomDockView(
                activeTab: appState.activeTab,
                isHidden: appState.effectiveDockHidden
            ) { selectedTab in
                appState.selectTab(selectedTab)
            }
            .zIndex(5)

            // Full-screen overlays (`viewer`, `quickSearchWorkbench`) above tabs and Dock.
            AppFullScreenHostView(registry: registry)
                .zIndex(10)

            // Global top/bottom dark capsule Toast queue above root tabs and full-screen ZStack overlays.
            // Suppressed while a `.sheet` is active so only the topmost modal presentation renders the toast.
            if router.activeSheet == nil {
                PMToastOverlay(
                    toastCenter: appState.toastCenter,
                    bottomInset: appState.effectiveDockHidden ? 24 : PMSpacing.dockHeight + 16
                )
                .zIndex(20)
            }
        }
        .pmSheetHost(registry: registry)
        .onChange(of: appState.activeTab) { newTab in
            initializedTabs.insert(newTab)
        }
    }

    @ViewBuilder
    private func tabLayer<Content: View>(
        for tab: RootTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isActive = appState.activeTab == tab
        if initializedTabs.contains(tab) || isActive {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(isActive ? 1.0 : 0.0)
                .offset(y: isActive ? 0 : 6)
                .allowsHitTesting(isActive)
                .accessibilityHidden(!isActive)
                .zIndex(isActive ? 1 : 0)
                .animation(PMAnimation.tabSwitch, value: appState.activeTab)
        }
    }
}

// MARK: - Custom 60pt Cupertino Dark Translucent Bottom Dock

private struct RootBottomDockView: View {
    let activeTab: RootTab
    let isHidden: Bool
    let onSelect: (RootTab) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(PMColor.divider)
                .frame(height: 1.0 / UIScreen.main.scale)

            HStack(spacing: 0) {
                ForEach(RootTab.allCases) { tab in
                    DockTabButton(
                        tab: tab,
                        isSelected: tab == activeTab
                    ) {
                        onSelect(tab)
                    }
                }
            }
            .frame(height: PMSpacing.dockHeight)
        }
        .background(
            PMColor.bgDock
                .ignoresSafeArea(edges: .bottom)
        )
        .shadow(color: .black.opacity(0.35), radius: 10, x: 0, y: -2)
        .offset(y: isHidden ? 110 : 0)
        .opacity(isHidden ? 0.0 : 1.0)
        .allowsHitTesting(!isHidden)
        .accessibilityHidden(isHidden)
        .animation(isHidden ? PMAnimation.dockHide : PMAnimation.dockShow, value: isHidden)
    }
}

private struct DockTabButton: View {
    let tab: RootTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            VStack(spacing: 0) {
                Capsule(style: .continuous)
                    .fill(isSelected ? PMColor.accentBlue : Color.clear)
                    .frame(
                        width: PMSpacing.dockIndicatorWidth,
                        height: PMSpacing.dockIndicatorHeight
                    )
                    .scaleEffect(x: isSelected ? 1.0 : 0.4, y: 1.0)
                    .opacity(isSelected ? 1.0 : 0.0)
                    .animation(PMAnimation.appleSpring, value: isSelected)

                Spacer(minLength: 4)

                Text(tab.emoji)
                    .font(.system(size: 19))
                    .opacity(isSelected ? 1.0 : 0.58)
                    .scaleEffect(isSelected ? 1.0 : 0.92)
                    .animation(PMAnimation.appleSpring, value: isSelected)

                Text(tab.title)
                    .font(.system(size: 11, weight: isSelected ? .bold : .regular))
                    .foregroundStyle(isSelected ? PMColor.accentBlue : PMColor.textSecondary)
                    .padding(.top, 2)

                Spacer(minLength: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94, dimOpacity: 0.92))
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
