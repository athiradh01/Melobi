import SwiftUI
import AppKit

/// YouTube-specific player bar rendered at the same bottom slot as NowPlayingBar.
/// Reads from YouTubePlayerState.shared and AudioEngine.shared.
struct YouTubePlayerBar: View {
    @Environment(\.colorScheme) var colorScheme
    @State private var engine  = AudioEngine.shared
    @State private var ytState = YouTubePlayerState.shared

    @State private var isDragging        = false
    @State private var dragValue: Double = 0
    @State private var isHoveringProgress = false
    @State private var preMuteVolume: Float = 0.7
    @State private var isVolumeExpanded  = false
    @State private var volumeCollapseTask: Task<Void, Never>?
    @State private var artworkAccent: Color = .clear

    private var t: Theme { Theme(scheme: colorScheme) }

    var body: some View {
        guard let video = ytState.currentVideo else { return AnyView(EmptyView()) }
        return AnyView(content(video: video))
    }

    private func content(video: InvidiousVideo) -> some View {
        VStack(spacing: 10) {
            // ── Progress bar (same style as NowPlayingBar) ─────────────────
            HStack(spacing: 10) {
                Text(formatTime(isDragging ? dragValue : engine.currentTime))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(t.onSurfaceVariant)
                    .monospacedDigit()
                    .frame(width: 36, alignment: .trailing)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(t.isGlassmorphic ? Color.white.opacity(0.1) : t.secondaryContainer)
                            .frame(height: (isHoveringProgress || isDragging) ? 8 : 4)

                        let progress = engine.duration > 0
                            ? (isDragging ? dragValue : engine.currentTime) / engine.duration
                            : 0
                        Capsule()
                            .fill(t.isGlassmorphic
                                ? AnyShapeStyle(LinearGradient(colors: [t.primary, t.secondary], startPoint: .leading, endPoint: .trailing))
                                : AnyShapeStyle(t.primary))
                            .frame(width: geo.size.width * max(0, min(1, progress)),
                                   height: (isHoveringProgress || isDragging) ? 8 : 4)
                            .shadow(color: t.isGlassmorphic ? t.primary.opacity(0.5) : .clear, radius: 8)
                    }
                    .frame(height: geo.size.height)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { isHoveringProgress = hovering }
                    }
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            isDragging = true
                            dragValue  = max(0, min(1, v.location.x / geo.size.width)) * engine.duration
                        }
                        .onEnded { _ in engine.seek(to: dragValue); isDragging = false }
                    )
                }
                .frame(height: 16)

                Text(formatTime(engine.duration))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(t.onSurfaceVariant)
                    .monospacedDigit()
                    .frame(width: 36, alignment: .leading)
            }

            // ── Controls row ───────────────────────────────────────────────
            HStack {
                // Left: artwork + scrolling title
                HStack(spacing: 8) {
                    AsyncImage(url: video.displayThumbnailURL) { phase in
                        switch phase {
                        case .success(let img): img.resizable().aspectRatio(contentMode: .fill)
                        default: t.surfaceContainerHigh
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(t.onSurface)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(video.author)
                            .font(.system(size: 11))
                            .foregroundStyle(t.onSurfaceVariant)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                // Hard cap: thumbnail(44) + gap(8) + text. Prevents bleed into center controls.
                .frame(maxWidth: 260, alignment: .leading)

                Spacer(minLength: 12)

                // Center: ⏮ · play/pause circle · ⏭
                HStack(spacing: 20) {
                    Button { ytState.onPrev?() } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(ytState.hasPrev && !ytState.isLoading
                                ? t.onSurface : t.onSurfaceVariant.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                    .disabled(!ytState.hasPrev || ytState.isLoading)

                    Button { if !ytState.isLoading { engine.togglePlayPause() } } label: {
                        ZStack {
                            Circle()
                                .fill(t.isGlassmorphic
                                    ? AnyShapeStyle(LinearGradient(colors: [t.primaryContainer, t.secondary.opacity(0.7)],
                                                                   startPoint: .topLeading, endPoint: .bottomTrailing))
                                    : AnyShapeStyle(t.primary))
                                .frame(width: 44, height: 44)
                                .shadow(color: t.isGlassmorphic
                                    ? t.primaryContainer.opacity(0.4) : t.primary.opacity(0.2),
                                        radius: t.isGlassmorphic ? 16 : 10, y: t.isGlassmorphic ? 0 : 3)

                            if ytState.isLoading {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.white)
                                    .offset(x: engine.isPlaying ? 0 : 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Button { ytState.onNext?() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(ytState.hasNext && !ytState.isLoading
                                ? t.onSurface : t.onSurfaceVariant.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                    .disabled(!ytState.hasNext || ytState.isLoading)
                }

                Spacer(minLength: 12)

                // Right: volume · like · dismiss
                HStack(spacing: 12) {
                    volumeControl

                    let isLiked = ytState.currentVideo.map { ytState.likedVideoIds.contains($0.videoId) } ?? false
                    Button {
                        if let v = ytState.currentVideo { ytState.toggleLike(v) }
                    } label: {
                        Image(systemName: isLiked ? "heart.fill" : "heart")
                            .font(.system(size: 13))
                            .foregroundStyle(isLiked ? Color(r: 255, g: 60, b: 80) : t.onSurfaceVariant.opacity(0.6))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)

                    Button { ytState.onDismiss?() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(t.onSurfaceVariant.opacity(0.5))
                            .frame(width: 22, height: 22)
                            .background(t.surfaceContainerHighest.opacity(0.4))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background {
            let isDark = colorScheme == .dark
            ZStack {
                if artworkAccent != .clear {
                    LinearGradient(
                        colors: [artworkAccent.opacity(isDark ? 0.5 : 0.28),
                                 artworkAccent.opacity(isDark ? 0.18 : 0.10),
                                 Color.clear],
                        startPoint: .leading, endPoint: .trailing
                    )
                    .animation(.easeInOut(duration: 0.6), value: artworkAccent)
                }
                t.isGlassmorphic
                    ? AnyView(Color.white.opacity(0.06))
                    : AnyView(Rectangle().fill(.ultraThinMaterial))
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                t.isGlassmorphic
                ? AnyView(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(LinearGradient(colors: [Color.white.opacity(0.15), Color.white.opacity(0.03)],
                                          startPoint: .top, endPoint: .bottom), lineWidth: 1))
                : AnyView(EmptyView())
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: artworkAccent == .clear ? t.primaryDim.opacity(0.10) : artworkAccent.opacity(0.18),
                radius: 24, x: 0, y: 0)
        .task(id: video.videoId) { extractAccent(from: video.displayThumbnailURL) }
    }

    // MARK: - Volume (same expand-on-click behaviour as NowPlayingBar)

    private var volumeControl: some View {
        let vState = engine.volume == 0 ? 0 : (engine.volume < 0.3 ? 1 : (engine.volume < 0.7 ? 2 : 3))
        let icon   = engine.volume == 0 ? "speaker.slash.fill"
            : (engine.volume < 0.3 ? "speaker.wave.1.fill"
            : (engine.volume < 0.7 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"))

        return Group {
            if isVolumeExpanded {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 14))
                        .foregroundStyle(t.onSurfaceVariant)
                        .contentTransition(.symbolEffect(.replace))
                        .animation(.snappy(duration: 0.3), value: vState)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleMute(); resetVolumeTimer() }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(t.primary.opacity(0.3)).frame(height: 4)
                            Capsule().fill(t.primary)
                                .frame(width: geo.size.width * CGFloat(max(0, min(1, engine.volume))), height: 4)
                        }
                        .frame(height: geo.size.height)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                volumeCollapseTask?.cancel()
                                engine.volume = Float(max(0, min(1, v.location.x / geo.size.width)))
                            }
                            .onEnded { _ in resetVolumeTimer() }
                        )
                    }
                    .frame(width: 80, height: 14)
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(t.onSurfaceVariant)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.snappy(duration: 0.3), value: vState)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { isVolumeExpanded = true }
                        resetVolumeTimer()
                    }
                    .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isVolumeExpanded)
    }

    private func toggleMute() {
        if engine.volume > 0 { preMuteVolume = engine.volume; engine.volume = 0 }
        else { engine.volume = preMuteVolume > 0 ? preMuteVolume : 0.5 }
    }

    private func resetVolumeTimer() {
        volumeCollapseTask?.cancel()
        volumeCollapseTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { isVolumeExpanded = false }
            }
        }
    }

    private func formatTime(_ secs: TimeInterval) -> String {
        let s = Int(secs)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func extractAccent(from url: URL?) {
        guard let url else { artworkAccent = .clear; return }
        Task.detached(priority: .utility) {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let nsImage = NSImage(data: data) else { return }
            let color = extractDominantColor(from: nsImage)
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.6)) { artworkAccent = color }
            }
        }
    }
}
