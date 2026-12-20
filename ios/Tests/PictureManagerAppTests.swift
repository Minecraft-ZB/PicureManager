@testable import PictureManager
import PictureManagerCore
import SwiftUI
import XCTest

@MainActor
final class PictureManagerAppTests: XCTestCase {
    func testAppGroupConstantsAlignment() {
        XCTAssertEqual(AppGroupConstants.defaultBundleIdentifier, "com.qubaobao.picturemanager")
        XCTAssertEqual(AppGroupConstants.marketingVersion, "1.13.0")
        XCTAssertEqual(AppGroupConstants.buildNumber, 44)
        XCTAssertEqual(
            AppGroupConstants.appGroupIdentifier(bundleIdentifier: "com.qubaobao.picturemanager.keyboard"),
            "group.com.qubaobao.picturemanager"
        )
    }

    func testDefaultRegistryWiresAllTabsFullScreenAnd21Sheets() {
        let registry = AppModalHost.makeDefaultRegistry()

        // 3 Tabs
        _ = registry.makeHomeTab()
        _ = registry.makeGalleryTab()
        _ = registry.makeSettingsTab()

        let sampleItem = PictureItem(
            id: "a1b2c3d4e5f60001",
            folder: "测试目录",
            brand: "奔驰",
            model: "G级",
            summary: "测试样图",
            libraryId: "lib_legacy_samples",
            libraryName: "历史改装样品库"
        )
        let sampleLibrary = LibraryInfo(
            id: "lib_test0001",
            name: "测试图库",
            isOwner: true,
            permission: "owner",
            enabled: true,
            isUploadTarget: true
        )
        let sampleUpdate = AppUpdateInfo(
            available: true,
            latestVersion: "1.14.0",
            tagName: "v1.14.0",
            releaseNotes: "Test release notes",
            downloadUrl: "https://example.invalid/releases/v1.14.0",
            releasePageUrl: "https://example.invalid/releases/v1.14.0",
            assetName: "PictureManager-iOS-v1.14.0-unsigned.ipa",
            assetSizeBytes: 5_242_880
        )

        // 2 FullScreenRoutes
        let fullScreenRoutes: [FullScreenRoute] = [
            .viewer(items: [sampleItem], initialIndex: 0, libraryContextId: sampleLibrary.id),
            .quickSearchWorkbench,
        ]
        XCTAssertEqual(fullScreenRoutes.count, 2)
        for route in fullScreenRoutes {
            _ = registry.makeFullScreenOverlay(route)
        }

        // All 21 SheetRoutes
        let sheetRoutes: [SheetRoute] = [
            .trash,
            .syncCenter,
            .downloadAlbum(items: [sampleItem]),
            .imageHostShare(items: [sampleItem]),
            .imageHostManage,
            .imageHostProfileEditor(profile: nil),
            .tagEditor(item: sampleItem),
            .batchTag(items: [sampleItem]),
            .transfer(items: [sampleItem], action: .copy),
            .itemDetail(item: sampleItem),
            .wechatSend(items: [sampleItem]),
            .authLogin,
            .authRegister,
            .authBindEmail,
            .inviteGenerator,
            .serverConfig,
            .aiProfileEditor(profile: nil),
            .aiQuickSwitch,
            .libraryEditor(library: sampleLibrary),
            .libraryShares(library: sampleLibrary),
            .updateRelease(info: sampleUpdate),
        ]
        XCTAssertEqual(sheetRoutes.count, 21)
        XCTAssertEqual(Set(sheetRoutes.map(\.id)).count, 21)
        for route in sheetRoutes {
            XCTAssertFalse(route.displayTitle.isEmpty)
            _ = registry.makeSheetView(route)
        }
    }

    func testAppRouterSheetNestedSheetAndFullScreenTransitions() {
        let router = AppRouter()
        let sampleItem = PictureItem(id: "item0001", libraryId: "lib_test0001")
        let sampleLib = LibraryInfo(id: "lib_test0001", name: "测试库")

        XCTAssertNil(router.activeSheet)
        XCTAssertNil(router.nestedSheet)
        XCTAssertNil(router.fullScreenRoute)

        router.present(.libraryEditor(library: sampleLib))
        XCTAssertEqual(router.activeSheet, .libraryEditor(library: sampleLib))
        XCTAssertNil(router.nestedSheet)

        // Presenting a second distinct sheet promotes it to nestedSheet
        router.present(.libraryShares(library: sampleLib))
        XCTAssertEqual(router.activeSheet, .libraryEditor(library: sampleLib))
        XCTAssertEqual(router.nestedSheet, .libraryShares(library: sampleLib))

        // Dismiss dismisses nestedSheet first
        router.dismissSheet()
        XCTAssertEqual(router.activeSheet, .libraryEditor(library: sampleLib))
        XCTAssertNil(router.nestedSheet)

        // Replace swaps primary sheet
        router.replaceSheet(.authLogin)
        XCTAssertEqual(router.activeSheet, .authLogin)

        // Full-screen overlay & dismissAll
        router.presentViewer(items: [sampleItem], initialIndex: 5, libraryContextId: sampleLib.id)
        if case let .viewer(items, index, libId) = router.fullScreenRoute {
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(index, 0) // clamped safely to items.count - 1
            XCTAssertEqual(libId, sampleLib.id)
        } else {
            XCTFail("Expected .viewer fullScreenRoute")
        }

        router.dismissAll()
        XCTAssertNil(router.activeSheet)
        XCTAssertNil(router.nestedSheet)
        XCTAssertNil(router.fullScreenRoute)
    }

    func testAppStateTabSelectionDockAndViewerCoordination() {
        let suiteName = "pm.apptests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let container = AppContainer()
        let state = AppState(container: container)

        XCTAssertEqual(state.activeTab, .home)
        XCTAssertFalse(state.effectiveDockHidden)

        // Hiding dock on Home is ignored; only Gallery allows immersive dock hiding
        state.setDockHidden(true)
        XCTAssertFalse(state.isDockHidden)

        state.selectTab(.gallery)
        XCTAssertEqual(state.activeTab, .gallery)
        state.setDockHidden(true)
        XCTAssertTrue(state.isDockHidden)
        XCTAssertTrue(state.effectiveDockHidden)

        // Leaving Gallery automatically restores Dock and increments galleryResetChromeToken
        let prevResetToken = state.galleryResetChromeToken
        state.selectTab(.settings)
        XCTAssertEqual(state.activeTab, .settings)
        XCTAssertFalse(state.isDockHidden)
        XCTAssertEqual(state.galleryResetChromeToken, prevResetToken &+ 1)

        // Full-screen viewer hides Dock regardless of tab
        state.setViewerOpen(true)
        XCTAssertTrue(state.effectiveDockHidden)
        state.setViewerOpen(false)
        XCTAssertFalse(state.effectiveDockHidden)
    }

    func testAppRouterFullScreenStackPreservesQuickSearchWorkbenchUnderViewer() {
        let router = AppRouter()
        let sampleItem = PictureItem(id: "qs_item_01", libraryId: "lib_test0001")

        router.presentQuickSearchWorkbench()
        XCTAssertEqual(router.fullScreenStack, [.quickSearchWorkbench])
        XCTAssertEqual(router.fullScreenRoute, .quickSearchWorkbench)

        // Opening Viewer from QuickSearchWorkbench pushes Viewer above Workbench
        router.presentViewer(items: [sampleItem], initialIndex: 0, libraryContextId: nil)
        XCTAssertEqual(router.fullScreenStack.count, 2)
        if case .viewer = router.fullScreenRoute {
            // expected
        } else {
            XCTFail("Expected .viewer on top of fullScreenStack")
        }

        // Dismissing Viewer returns cleanly to QuickSearchWorkbench without tearing it down
        router.dismissFullScreen()
        XCTAssertEqual(router.fullScreenStack, [.quickSearchWorkbench])
        XCTAssertEqual(router.fullScreenRoute, .quickSearchWorkbench)

        // Dismissing QuickSearchWorkbench empties the stack
        router.dismissFullScreen()
        XCTAssertTrue(router.fullScreenStack.isEmpty)
        XCTAssertNil(router.fullScreenRoute)
    }

    func testVideoCoverSourceNeverUsesVideoPreviewURL() {
        let liveStyleVideo = PictureItem(
            id: "vid_live_001",
            thumbUrl: "/media/lib/lib_legacy_samples/thumbs/vid_live_001.jpg",
            previewUrl: "/media/lib/lib_legacy_samples/originals/vid_live_001.mp4",
            originalUrl: "/media/lib/lib_legacy_samples/originals/vid_live_001.mp4",
            ext: "mp4",
            mime: "video/mp4",
            mediaKind: "video",
            hasPreview: false
        )
        let cover1 = MediaVideoPlayerView.resolveCoverSource(for: liveStyleVideo)
        XCTAssertEqual(cover1.url, liveStyleVideo.thumbUrl)
        XCTAssertEqual(cover1.cacheKey, "t_vid_live_001")

        let mismatchedExtVideo = PictureItem(
            id: "vid_live_002",
            thumbUrl: "/media/thumbs/vid_live_002.jpg",
            previewUrl: "/media/stream/vid_live_002.mp4?token=abc",
            originalUrl: "/media/originals/vid_live_002.mp4",
            ext: "mp4",
            mime: "video/mp4",
            mediaKind: "video",
            hasPreview: true
        )
        let cover2 = MediaVideoPlayerView.resolveCoverSource(for: mismatchedExtVideo)
        XCTAssertEqual(cover2.url, mismatchedExtVideo.thumbUrl)
        XCTAssertEqual(cover2.cacheKey, "t_vid_live_002")

        let rasterPreviewVideo = PictureItem(
            id: "vid_live_003",
            thumbUrl: "/media/thumbs/vid_live_003.jpg",
            previewUrl: "/media/previews/vid_live_003.jpg",
            originalUrl: "/media/originals/vid_live_003.mp4",
            ext: "mp4",
            mime: "video/mp4",
            mediaKind: "video",
            hasPreview: true
        )
        let cover3 = MediaVideoPlayerView.resolveCoverSource(for: rasterPreviewVideo)
        XCTAssertEqual(cover3.url, rasterPreviewVideo.previewUrl)
        XCTAssertEqual(cover3.cacheKey, "p_vid_live_003")
    }
}
