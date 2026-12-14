import PictureManagerCore
import SwiftUI

@main
struct PictureManagerApp: App {
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var container: AppContainer
    @StateObject private var appState: AppState
    @StateObject private var router: AppRouter

    private let slotRegistry: AppSlotRegistry

    init() {
        let appContainer = AppContainer()
        // Register BGProcessingTask (`$(PRODUCT_BUNDLE_IDENTIFIER).sync`) once at process launch (D6-A).
        appContainer.backgroundSyncScheduler.registerBackgroundTask()

        _container = StateObject(wrappedValue: appContainer)
        _appState = StateObject(wrappedValue: AppState(container: appContainer))
        _router = StateObject(wrappedValue: AppRouter())
        self.slotRegistry = AppModalHost.makeDefaultRegistry()
    }

    var body: some Scene {
        WindowGroup {
            RootTabContainerView(registry: slotRegistry)
                .environmentObject(container)
                .environmentObject(appState)
                .environmentObject(router)
                .environmentObject(appState.toastCenter)
                .environment(\.remoteImageLoader, container.remoteImageLoader)
                .preferredColorScheme(.dark)
                .task {
                    await appState.bootstrap()
                }
                .onChange(of: scenePhase) { newPhase in
                    appState.handleScenePhaseChange(newPhase)
                }
        }
    }
}
