import AppKit
import SwiftUI

/// Owns the single floating Mini Player `NSPanel` and its lifecycle.
///
/// The app is a one-`WindowGroup` SwiftUI app, so the mini player lives outside the SwiftUI
/// scene graph as a borderless, transparent panel hosting `MiniPlayerView`. Kept as a panel
/// (not a window) so it can float over other apps without stealing key focus.
@MainActor
final class MiniPlayerWindowController: NSObject, NSWindowDelegate {
    static let shared = MiniPlayerWindowController()

    private var panel: NSPanel?

    /// Default content width, and the two canonical heights. The panel stays user-resizable
    /// between `minSize`/`maxSize`; these are just the sizes we snap to on open / mode change.
    private let defaultWidth: CGFloat = 360
    private let compactHeight: CGFloat = 196
    private let expandedHeight: CGFloat = 500

    var isOpen: Bool { panel?.isVisible ?? false }

    private override init() { super.init() }

    // MARK: - Open / close

    func toggle() { isOpen ? hide() : show() }

    func show() {
        if panel == nil { build() }
        applyFloatLevel()
        // Order front without activating the app — preserves the user's current focus, which is
        // the entire point of a float-on-top controller.
        panel?.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    // MARK: - Float level

    /// Re-apply the window level from `MiniPlayerSettings.floatOnTop`. Called on open and
    /// whenever the toggle flips.
    func applyFloatLevel() {
        panel?.level = MiniPlayerSettings.shared.floatOnTop ? .floating : .normal
    }

    // MARK: - Size

    /// Grow/shrink the panel between the compact (art + controls) and expanded (queue/lyrics)
    /// layouts, animated. Width and origin-top are preserved so the window doesn't jump.
    func setExpanded(_ expanded: Bool) {
        guard let panel else { return }
        let targetHeight = expanded ? expandedHeight : compactHeight
        var frame = panel.frame
        let delta = targetHeight - frame.height
        guard abs(delta) > 0.5 else { return }
        // Keep the top edge fixed: AppKit origin is bottom-left, so move origin.y down by delta.
        frame.origin.y -= delta
        frame.size.height = targetHeight
        panel.setFrame(frame, display: true, animate: true)
    }

    // MARK: - Build

    private func build() {
        let root = MiniPlayerView()
            .environment(AudioEngine.shared)
            .environment(LyricsState.shared)
            .preferredColorScheme(ThemeManager.shared.overrideScheme)
        let hosting = NSHostingView(rootView: AnyView(root))

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: defaultWidth, height: compactHeight),
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = hosting
        panel.contentMinSize = NSSize(width: 300, height: compactHeight)
        panel.contentMaxSize = NSSize(width: 520, height: 640)
        panel.delegate = self

        // First-run placement: top-right corner of the main screen, inset from the edges.
        if let screen = NSScreen.main {
            let v = screen.visibleFrame
            let origin = NSPoint(x: v.maxX - defaultWidth - 24, y: v.maxY - compactHeight - 24)
            panel.setFrameOrigin(origin)
        } else {
            panel.center()
        }
        self.panel = panel
    }
}
