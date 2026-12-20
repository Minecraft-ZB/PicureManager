import Foundation
import PictureManagerCore
import SwiftUI

/// Full-screen overlay routes hosted above the 3-Tab container (zero cross-Feature direct view imports).
public enum FullScreenRoute: Identifiable, Hashable, Sendable {
    case viewer(items: [PictureItem], initialIndex: Int, libraryContextId: String?)
    case quickSearchWorkbench

    public var id: String {
        switch self {
        case let .viewer(items, initialIndex, libraryContextId):
            let firstKey = items.first?.uniqueKey ?? "empty"
            return "viewer|\(libraryContextId ?? "global")|\(firstKey)|\(initialIndex)|\(items.count)"
        case .quickSearchWorkbench:
            return "quick_search_workbench"
        }
    }
}

/// Unified sheet / modal route enum covering all cross-module and standalone dialogs across the 25-modal catalog.
public enum SheetRoute: Identifiable, Hashable, Sendable {
    case trash
    case syncCenter
    case downloadAlbum(items: [PictureItem])
    case imageHostShare(items: [PictureItem])
    case imageHostManage
    case imageHostProfileEditor(profile: ImageHostProfile?)
    case tagEditor(item: PictureItem)
    case batchTag(items: [PictureItem])
    case transfer(items: [PictureItem], action: TransferAction)
    case itemDetail(item: PictureItem)
    case wechatSend(items: [PictureItem])
    case authLogin
    case authRegister
    case authBindEmail
    case inviteGenerator
    case serverConfig
    case aiProfileEditor(profile: AISearchProfile?)
    case aiQuickSwitch
    case libraryEditor(library: LibraryInfo?)
    case libraryShares(library: LibraryInfo)
    case updateRelease(info: AppUpdateInfo)

    public var id: String {
        switch self {
        case .trash:
            return "trash"
        case .syncCenter:
            return "sync_center"
        case let .downloadAlbum(items):
            return "download_album|\(items.count)|\(items.first?.uniqueKey ?? "")"
        case let .imageHostShare(items):
            return "image_host_share|\(items.count)|\(items.first?.uniqueKey ?? "")"
        case .imageHostManage:
            return "image_host_manage"
        case let .imageHostProfileEditor(profile):
            return "image_host_profile_editor|\(profile?.id ?? "new")"
        case let .tagEditor(item):
            return "tag_editor|\(item.uniqueKey)"
        case let .batchTag(items):
            return "batch_tag|\(items.count)|\(items.first?.uniqueKey ?? "")"
        case let .transfer(items, action):
            return "transfer|\(action.rawValue)|\(items.count)|\(items.first?.uniqueKey ?? "")"
        case let .itemDetail(item):
            return "item_detail|\(item.uniqueKey)"
        case let .wechatSend(items):
            return "wechat_send|\(items.count)|\(items.first?.uniqueKey ?? "")"
        case .authLogin:
            return "auth_login"
        case .authRegister:
            return "auth_register"
        case .authBindEmail:
            return "auth_bind_email"
        case .inviteGenerator:
            return "invite_generator"
        case .serverConfig:
            return "server_config"
        case let .aiProfileEditor(profile):
            return "ai_profile_editor|\(profile?.id ?? "new")"
        case .aiQuickSwitch:
            return "ai_quick_switch"
        case let .libraryEditor(library):
            return "library_editor|\(library?.id ?? "new")"
        case let .libraryShares(library):
            return "library_shares|\(library.id)"
        case let .updateRelease(info):
            return "update_release|\(info.tagName)"
        }
    }

    public var displayTitle: String {
        switch self {
        case .trash:
            return "🗑️ 30 天回收站"
        case .syncCenter:
            return "📤 本地相册无损同步"
        case .downloadAlbum:
            return "⬇️ 下载原图到相册"
        case .imageHostShare:
            return "🔗 图床外链"
        case .imageHostManage:
            return "🌐 图床外链管理"
        case let .imageHostProfileEditor(profile):
            return profile == nil ? "新增图床" : "编辑图床"
        case .tagEditor:
            return "🏷️ 编辑标签"
        case .batchTag:
            return "🏷️ 批量打标"
        case let .transfer(_, action):
            return action == .copy ? "📋 复制到图库" : "📦 移动到图库"
        case .itemDetail:
            return "ⓘ 媒体详情"
        case .wechatSend:
            return "📤 发送到微信"
        case .authLogin:
            return "📧 邮箱账号登录"
        case .authRegister:
            return "✨ 邀请码注册"
        case .authBindEmail:
            return "📧 绑定 / 修改邮箱"
        case .inviteGenerator:
            return "🎟️ 生成邀请码"
        case .serverConfig:
            return "🔧 服务器与口令配置"
        case let .aiProfileEditor(profile):
            return profile == nil ? "新增 AI 搜图方案" : "编辑 AI 搜图方案"
        case .aiQuickSwitch:
            return "✨ 切换 AI 搜图方案"
        case let .libraryEditor(library):
            return library == nil ? "＋ 新建独立图库" : "⚙ 图库设置"
        case .libraryShares:
            return "🔗 管理已分享账号"
        case .updateRelease:
            #if PM_APP_STORE
            return "版本信息"
            #else
            return "🆕 发现新版本"
            #endif
        }
    }
}

/// Closure-based view slot registry decoupling `App/` from Phase 3B Feature modules.
/// Phase 3A ships clean Cupertino placeholder views; Phase 4 wires real Feature implementations in `AppModalHost.swift`.
@MainActor
public struct AppSlotRegistry {
    public var makeHomeTab: @MainActor () -> AnyView
    public var makeGalleryTab: @MainActor () -> AnyView
    public var makeSettingsTab: @MainActor () -> AnyView
    public var makeFullScreenOverlay: @MainActor (FullScreenRoute) -> AnyView
    public var makeSheetView: @MainActor (SheetRoute) -> AnyView

    public init(
        makeHomeTab: @escaping @MainActor () -> AnyView,
        makeGalleryTab: @escaping @MainActor () -> AnyView,
        makeSettingsTab: @escaping @MainActor () -> AnyView,
        makeFullScreenOverlay: @escaping @MainActor (FullScreenRoute) -> AnyView,
        makeSheetView: @escaping @MainActor (SheetRoute) -> AnyView
    ) {
        self.makeHomeTab = makeHomeTab
        self.makeGalleryTab = makeGalleryTab
        self.makeSettingsTab = makeSettingsTab
        self.makeFullScreenOverlay = makeFullScreenOverlay
        self.makeSheetView = makeSheetView
    }
}

/// Centralized `@MainActor` cross-Feature modal & overlay router.
/// Supports presenting sheets over full-screen overlays AND nested sub-sheets (e.g. `imageHostShare` -> `imageHostManage`
/// or `libraryEditor` -> `libraryShares`) without UIKit presentation collisions.
@MainActor
public final class AppRouter: ObservableObject {
    /// Ordered stack of active full-screen overlays (e.g. `.quickSearchWorkbench` beneath `.viewer(...)`)
    /// so opening the full-screen viewer from the Quick Search Workbench preserves workbench state on dismiss.
    @Published public private(set) var fullScreenStack: [FullScreenRoute] = []
    @Published public var activeSheet: SheetRoute?
    @Published public var nestedSheet: SheetRoute?

    /// Top-most active full-screen route (backward-compatible accessor over `fullScreenStack`).
    public var fullScreenRoute: FullScreenRoute? {
        get { fullScreenStack.last }
        set {
            if let route = newValue {
                fullScreenStack = [route]
            } else {
                fullScreenStack.removeAll()
            }
        }
    }

    public init() {}

    // MARK: - Full-Screen Overlay Navigation

    public func presentFullScreen(_ route: FullScreenRoute) {
        withAnimation(PMAnimation.appleEaseOut(duration: 0.20)) {
            switch route {
            case .quickSearchWorkbench:
                if !fullScreenStack.contains(.quickSearchWorkbench) {
                    fullScreenStack.append(.quickSearchWorkbench)
                }
            case .viewer:
                if case .viewer = fullScreenStack.last {
                    fullScreenStack[fullScreenStack.count - 1] = route
                } else {
                    fullScreenStack.append(route)
                }
            }
        }
    }

    public func presentViewer(
        items: [PictureItem],
        initialIndex: Int = 0,
        libraryContextId: String? = nil
    ) {
        guard !items.isEmpty else { return }
        let safeIndex = min(items.count - 1, max(0, initialIndex))
        presentFullScreen(.viewer(items: items, initialIndex: safeIndex, libraryContextId: libraryContextId))
    }

    public func presentQuickSearchWorkbench() {
        presentFullScreen(.quickSearchWorkbench)
    }

    /// Pops the top-most full-screen overlay (returning to `.quickSearchWorkbench` if `.viewer` was pushed above it).
    public func dismissFullScreen() {
        guard !fullScreenStack.isEmpty else { return }
        withAnimation(PMAnimation.appleEaseOut(duration: 0.16)) {
            _ = fullScreenStack.popLast()
        }
    }

    // MARK: - Sheet & Nested-Sheet Presentation

    /// Presents `route` as the primary sheet, or as a nested sub-sheet if a primary sheet is already visible.
    public func presentSheet(_ route: SheetRoute) {
        if activeSheet == nil {
            activeSheet = route
        } else if activeSheet != route {
            nestedSheet = route
        }
    }

    /// Alias matching design plan phrasing (`router.present(.trash)`).
    public func present(_ route: SheetRoute) {
        presentSheet(route)
    }

    /// Replaces the current primary sheet (dismissing any nested sheet first).
    public func replaceSheet(_ route: SheetRoute) {
        nestedSheet = nil
        activeSheet = route
    }

    /// Dismisses the top-most sheet (nested sheet first, otherwise primary sheet).
    public func dismissSheet() {
        if nestedSheet != nil {
            nestedSheet = nil
        } else {
            activeSheet = nil
        }
    }

    /// Dismisses every active modal and full-screen overlay.
    public func dismissAll() {
        nestedSheet = nil
        activeSheet = nil
        fullScreenStack.removeAll()
    }
}
