import Foundation
import Observation

/// Shared state between YouTubeSearchView (sets it) and ContentView (reads it).
/// Lets the YouTube player bar live at the same bottom slot as NowPlayingBar.
@MainActor
@Observable
final class YouTubePlayerState {
    static let shared = YouTubePlayerState()
    private init() {}

    var currentVideo: InvidiousVideo? = nil
    var isLoading: Bool = false
    var hasPrev: Bool = false
    var hasNext: Bool = false

    var likedVideoIds: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "youtube.liked") ?? [])

    // Navigation / dismiss callbacks — registered by YouTubeSearchView
    var onPrev: (() -> Void)? = nil
    var onNext: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    func toggleLike(_ video: InvidiousVideo) {
        if likedVideoIds.contains(video.videoId) {
            likedVideoIds.remove(video.videoId)
        } else {
            likedVideoIds.insert(video.videoId)
        }
        UserDefaults.standard.set(Array(likedVideoIds), forKey: "youtube.liked")
    }

    func clear() {
        currentVideo = nil
        isLoading = false
        hasPrev = false
        hasNext = false
        onPrev = nil
        onNext = nil
        onDismiss = nil
    }
}
