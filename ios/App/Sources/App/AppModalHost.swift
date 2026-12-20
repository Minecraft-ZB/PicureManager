import PictureManagerCore
import SwiftUI

/// Central slot registration and modal host bridging `AppRouter` to all concrete Feature views.
@MainActor
public enum AppModalHost {
    /// Builds the production `AppSlotRegistry` wiring all 3 Tabs, 2 FullScreenRoutes, and 21 SheetRoutes.
    public static func makeDefaultRegistry() -> AppSlotRegistry {
        AppSlotRegistry(
            makeHomeTab: { AnyView(HomeView()) },
            makeGalleryTab: { AnyView(GalleryRootView()) },
            makeSettingsTab: { AnyView(SettingsView()) },
            makeFullScreenOverlay: { route in
                switch route {
                case let .viewer(items, initialIndex, libraryContextId):
                    return AnyView(
                        FullScreenViewerView(
                            items: items,
                            initialIndex: initialIndex,
                            libraryContextId: libraryContextId
                        )
                    )
                case .quickSearchWorkbench:
                    return AnyView(QuickSearchWorkbenchView())
                }
            },
            makeSheetView: { route in
                switch route {
                case .trash:
                    return AnyView(TrashSheetView())
                case .syncCenter:
                    return AnyView(SyncCenterSheet())
                case let .downloadAlbum(items):
                    return AnyView(DownloadAlbumSheet(items: items))
                case let .imageHostShare(items):
                    return AnyView(ImageHostShareSheet(items: items))
                case .imageHostManage:
                    return AnyView(ImageHostManageSheet())
                case let .imageHostProfileEditor(profile):
                    return AnyView(ImageHostProfileEditorSheet(profile: profile))
                case let .tagEditor(item):
                    return AnyView(TagEditorSheet(item: item))
                case let .batchTag(items):
                    return AnyView(BatchTagSheet(items: items))
                case let .transfer(items, action):
                    return AnyView(TransferSheet(items: items, action: action))
                case let .itemDetail(item):
                    return AnyView(ItemDetailSheet(item: item))
                case let .wechatSend(items):
                    return AnyView(WeChatSendSheet(items: items))
                case .authLogin:
                    return AnyView(AuthLoginSheet())
                case .authRegister:
                    return AnyView(AuthRegisterSheet())
                case .authBindEmail:
                    return AnyView(AuthBindEmailSheet())
                case .inviteGenerator:
                    return AnyView(InviteGeneratorSheet())
                case .serverConfig:
                    return AnyView(ServerConfigSheet())
                case let .aiProfileEditor(profile):
                    return AnyView(AISearchProfileEditorSheet(profile: profile))
                case .aiQuickSwitch:
                    return AnyView(AISearchQuickSwitchSheet())
                case let .libraryEditor(library):
                    return AnyView(LibraryEditorSheet(library: library))
                case let .libraryShares(library):
                    return AnyView(LibrarySharesSheet(library: library))
                case let .updateRelease(info):
                    return AnyView(UpdateReleaseSheet(info: info))
                }
            }
        )
    }
}

/// Top-level full-screen overlay host rendered above tabs and bottom Dock.
/// Keeping full-screen overlays in SwiftUI `ZStack` (rather than UIKit `fullScreenCover`) enables:
/// 1. 1:1 Android zoom/fade entrance & pull-to-dismiss background translucency over the Gallery grid.
/// 2. Seamless `.sheet` presentation on top of `FullScreenViewerView` & `QuickSearchWorkbenchView`.
public struct AppFullScreenHostView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    public let registry: AppSlotRegistry

    public init(registry: AppSlotRegistry) {
        self.registry = registry
    }

    public var body: some View {
        ZStack {
            ForEach(Array(router.fullScreenStack.enumerated()), id: \.element.id) { index, route in
                registry.makeFullScreenOverlay(route)
                    .id(route.id)
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.94)),
                            removal: .opacity.combined(with: .scale(scale: 0.96))
                        )
                    )
                    .zIndex(Double(10 + index))
            }
        }
        .animation(PMAnimation.appleEaseOut(duration: 0.20), value: router.fullScreenStack.map(\.id))
        .onChange(of: router.fullScreenStack) { newStack in
            appState.setViewerOpen(!newStack.isEmpty)
        }
    }
}

/// View modifier attaching both primary `activeSheet` and nested `nestedSheet` presentations
/// with consistent dark-mode backdrop and environment propagation.
public struct AppSheetHostModifier: ViewModifier {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    public let registry: AppSlotRegistry

    public func body(content: Content) -> some View {
        content
            .sheet(item: $router.activeSheet, onDismiss: {
                router.nestedSheet = nil
            }) { route in
                ZStack {
                    PMColor.bgModal.ignoresSafeArea()
                    registry.makeSheetView(route)
                    if router.nestedSheet == nil {
                        PMToastOverlay(
                            toastCenter: appState.toastCenter,
                            bottomInset: 24
                        )
                        .zIndex(100)
                    }
                }
                .preferredColorScheme(.dark)
                .environmentObject(container)
                .environmentObject(appState)
                .environmentObject(router)
                .environmentObject(appState.toastCenter)
                .environment(\.remoteImageLoader, container.remoteImageLoader)
                .sheet(item: $router.nestedSheet) { nestedRoute in
                    ZStack {
                        PMColor.bgModal.ignoresSafeArea()
                        registry.makeSheetView(nestedRoute)
                        PMToastOverlay(
                            toastCenter: appState.toastCenter,
                            bottomInset: 24
                        )
                        .zIndex(100)
                    }
                    .preferredColorScheme(.dark)
                    .environmentObject(container)
                    .environmentObject(appState)
                    .environmentObject(router)
                    .environmentObject(appState.toastCenter)
                    .environment(\.remoteImageLoader, container.remoteImageLoader)
                }
            }
    }
}

public extension View {
    func pmSheetHost(registry: AppSlotRegistry) -> some View {
        modifier(AppSheetHostModifier(registry: registry))
    }
}
