import PictureManagerCore
import SwiftUI

/// Root container for Tab 1 (Gallery) coordinating Layer 1 (`AlbumsWallView`) and Layer 2 (`PhotoGridView`).
/// Synchronizes reactive `AppState` tokens and drives `appState.setDockHidden(...)` for immersive browsing.
public struct GalleryRootView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter

    @StateObject private var viewModel = GalleryViewModel()

    public init() {}

    public var body: some View {
        ZStack {
            AlbumsWallView(viewModel: viewModel)
                .opacity(viewModel.isBrowserOpen ? 0.0 : 1.0)
                .allowsHitTesting(!viewModel.isBrowserOpen)
                .accessibilityHidden(viewModel.isBrowserOpen)
                .zIndex(0)

            if viewModel.isBrowserOpen {
                PhotoGridView(viewModel: viewModel)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        )
                    )
                    .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            (viewModel.isBrowserOpen ? PMColor.oledBlack : PMColor.bgCanvas)
                .ignoresSafeArea()
        )
        .animation(PMAnimation.appleEaseOut(duration: 0.23), value: viewModel.isBrowserOpen)
        .task {
            await viewModel.loadPersistedGridColumnsIfNeeded(container: container)
            if appState.isConfigured && appState.libraries.isEmpty {
                await viewModel.refreshLibraries(appState: appState, showErrorToast: false)
            }
        }
        .onChange(of: appState.activeTab) { newTab in
            if newTab == .gallery {
                viewModel.syncDockState(appState: appState)
            }
        }
        .onChange(of: appState.galleryResetChromeToken) { _ in
            viewModel.handleResetChromeToken(appState: appState)
        }
        .onChange(of: appState.deletedItemKeys) { deletedKeys in
            viewModel.handleDeletedItemKeys(deletedKeys, appState: appState)
        }
        .onChange(of: appState.galleryReloadToken) { _ in
            viewModel.handleGalleryReloadToken(appState: appState)
        }
        .onChange(of: appState.viewerMutatedItem) { mutated in
            viewModel.handleViewerMutatedItem(mutated)
        }
        .onChange(of: appState.libraryMutatedToken) { _ in
            viewModel.handleLibraryMutated(appState: appState)
        }
        .onChange(of: appState.aiProfileChangedToken) { _ in
            viewModel.handleAIProfileChanged(appState: appState, router: router)
        }
        .onReceive(NotificationCenter.default.publisher(for: .pmGalleryBatchActionDidComplete)) { _ in
            viewModel.handleBatchActionCompleted(appState: appState)
        }
        .onChange(of: router.activeSheet) { newSheet in
            if newSheet == nil {
                viewModel.clearPendingBatchActionFlagIfDismissed()
                if viewModel.pendingAIRerunAfterProfileSwitch {
                    // Delay slightly so `aiProfileChangedToken` triggered on dismiss still wins.
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        if router.activeSheet == nil {
                            viewModel.pendingAIRerunAfterProfileSwitch = false
                        }
                    }
                }
            }
        }
        .onDisappear {
            viewModel.cancelRunningRequests()
        }
    }
}
