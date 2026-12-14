import Foundation

/// Interface implemented by video player instances managed by `VideoPlaybackCoordinator`.
@MainActor
public protocol VideoPlaybackControllable: AnyObject {
    /// Session token issued when this player started its current playback request.
    var playbackSessionID: UInt64 { get }
    /// Pauses active playback without destroying current buffer (e.g. app backgrounded or swipe started).
    func pauseForCoordinator()
    /// Immediately stops playback and tears down audio/video pipeline (`replaceCurrentItem(with: nil)`).
    func stopAndResetForCoordinator()
}

/// Process-wide single-active video playback coordinator (`@MainActor`).
///
/// Mirrors Android `MediaVideoPlayerView.activePlayers` + monotonic `playSessionId`:
/// - Weak-reference registry ensures zero retain cycles when pager cells are recycled.
/// - Every `beginPlayback(for:)` stops all other registered players and advances `activeSessionID`.
/// - Async `AVPlayerItem.status == .readyToPlay` handlers validate `isCurrentSession(sessionID)`
///   to eliminate ghost audio during fast paging or background transitions.
@MainActor
public final class VideoPlaybackCoordinator {
    private struct WeakPlayerBox {
        weak var player: (any VideoPlaybackControllable)?
    }

    public static let shared = VideoPlaybackCoordinator()

    public private(set) var activeSessionID: UInt64 = 0
    private var registry: [WeakPlayerBox] = []

    public init() {}

    /// Registers a player weakly for global pause/stop coordination.
    public func register(_ player: any VideoPlaybackControllable) {
        pruneDeadReferences()
        if !registry.contains(where: { $0.player === player }) {
            registry.append(WeakPlayerBox(player: player))
        }
    }

    /// Removes a player from the coordinator registry.
    public func unregister(_ player: any VideoPlaybackControllable) {
        registry.removeAll { $0.player == nil || $0.player === player }
    }

    /// Stops every other player, registers `player`, and returns a newly minted monotonic session ID.
    @discardableResult
    public func beginPlayback(for player: any VideoPlaybackControllable) -> UInt64 {
        stopAll(except: player)
        register(player)
        activeSessionID &+= 1
        if activeSessionID == 0 {
            activeSessionID = 1
        }
        return activeSessionID
    }

    /// Returns true if `sessionID` still matches the globally active playback session.
    public func isCurrentSession(_ sessionID: UInt64) -> Bool {
        sessionID != 0 && sessionID == activeSessionID
    }

    /// Invalidates all other players by stopping and resetting their playback pipelines.
    public func stopAll(except excluded: (any VideoPlaybackControllable)? = nil) {
        pruneDeadReferences()
        if excluded == nil {
            activeSessionID &+= 1
        }
        for box in registry {
            guard let player = box.player, player !== excluded else { continue }
            player.stopAndResetForCoordinator()
        }
    }

    /// Pauses all registered players (called immediately on pager drag start or app backgrounding).
    public func pauseAll(except excluded: (any VideoPlaybackControllable)? = nil) {
        pruneDeadReferences()
        for box in registry {
            guard let player = box.player, player !== excluded else { continue }
            player.pauseForCoordinator()
        }
    }

    private func pruneDeadReferences() {
        registry.removeAll { $0.player == nil }
    }
}
