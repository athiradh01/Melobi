import Foundation
import Observation

/// Persistent preferences for the floating Mini Player window.
///
/// Mirrors the `LyricsSettings` / `YouTubeSettings` singleton pattern: each property writes
/// straight through to `UserDefaults` in its `didSet`, and the initial value is read back in
/// `init`. Setting a property inside `init` does NOT fire `didSet`, so the window controller is
/// never touched mid-initialization (avoids a singleton init cycle).
@MainActor
@Observable
final class MiniPlayerSettings {
    static let shared = MiniPlayerSettings()

    /// Keep the Mini Player above all other windows ("Float on Top"). Default on — the whole
    /// point of the mini player is one-click control while another app has focus.
    var floatOnTop: Bool {
        didSet {
            UserDefaults.standard.set(floatOnTop, forKey: "miniPlayer.floatOnTop")
            MiniPlayerWindowController.shared.applyFloatLevel()
        }
    }

    /// Automatically open the Mini Player on app launch.
    var openOnLaunch: Bool {
        didSet { UserDefaults.standard.set(openOnLaunch, forKey: "miniPlayer.openOnLaunch") }
    }

    private init() {
        let d = UserDefaults.standard
        // `object(forKey:)` distinguishes "never set" (→ default true) from an explicit false.
        floatOnTop = (d.object(forKey: "miniPlayer.floatOnTop") as? Bool) ?? true
        openOnLaunch = d.bool(forKey: "miniPlayer.openOnLaunch")
    }
}
