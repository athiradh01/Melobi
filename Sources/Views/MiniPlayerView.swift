import SwiftUI
import AppKit

/// The floating Mini Player content. Album-art-centric with progressive disclosure: transport
/// and volume reveal on hover, while Up Next and synced Lyrics expand the window downward.
/// Reads everything from `AudioEngine.shared` so it stays in lock-step with the main bar.
struct MiniPlayerView: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(LyricsState.self) private var lyrics
    @Environment(\.colorScheme) private var colorScheme
    @State private var mpSettings = MiniPlayerSettings.shared

    private enum Mode { case none, queue, lyrics }

    @State private var mode: Mode = .none
    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragValue: Double = 0
    @State private var artworkAccent: Color = .clear
    @State private var preMuteVolume: Float = 0.5

    private var t: Theme { Theme(scheme: colorScheme) }

    // MARK: - Track facts (mirror NowPlayingBar so music, audiobooks & YT streams all work)

    private var artworkPath: String? {
        engine.currentTrack?.artworkPath ?? engine.currentAudiobook?.artworkPath
    }
    private var title: String {
        engine.currentTrack?.title ?? engine.currentAudiobook?.title ?? "Not Playing"
    }
    private var artist: String {
        engine.currentTrack?.artist ?? engine.currentAudiobook?.author ?? ""
    }
    private var hasTrack: Bool {
        engine.currentTrack != nil || engine.currentAudiobook != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            topSection
            if mode != .none {
                Divider().background(t.outlineVariant.opacity(0.4))
                expandedSection
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.18)) { isHovering = hovering }
        }
        .onChange(of: artworkPath) { _, p in extractColor(from: p) }
        .onAppear { extractColor(from: artworkPath) }
        .onChange(of: engine.currentTime) { _, newTime in
            if mode == .lyrics { lyrics.update(currentTime: newTime) }
        }
    }

    // MARK: - Top section (always visible)

    private var topSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ArtworkView(path: artworkPath, size: 56, cornerRadius: 10)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .contentShape(Rectangle())
                    .onTapGesture { restoreMainWindow() }
                    .help("Back to Resonance")

                VStack(alignment: .leading, spacing: 3) {
                    MarqueeText(text: title, font: .system(size: 14, weight: .bold))
                        .foregroundStyle(t.onSurface)
                        .frame(height: 18)
                    Text(artist)
                        .font(.system(size: 11))
                        .foregroundStyle(t.onSurfaceVariant)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                windowButtons
            }

            scrubber
            controlsRow
            utilityBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    /// Pin (float-on-top), back-to-app, close — top-right cluster.
    private var windowButtons: some View {
        HStack(spacing: 6) {
            Button {
                mpSettings.floatOnTop.toggle()
            } label: {
                Image(systemName: mpSettings.floatOnTop ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(mpSettings.floatOnTop ? t.primary : t.onSurfaceVariant.opacity(0.6))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help(mpSettings.floatOnTop ? "Floating on top" : "Float on top")

            Button { restoreMainWindow() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(t.onSurfaceVariant.opacity(0.7))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Back to Resonance")

            Button { MiniPlayerWindowController.shared.hide() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(t.onSurfaceVariant.opacity(0.7))
                    .frame(width: 24, height: 24)
                    .background(t.surfaceContainerHighest.opacity(0.35))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close Mini Player")
        }
    }

    // MARK: - Scrubber

    private var scrubber: some View {
        HStack(spacing: 8) {
            Text(formatTime(isDragging ? dragValue : engine.currentTime))
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(t.onSurfaceVariant)
                .monospacedDigit()
                .frame(width: 32, alignment: .trailing)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(t.onSurfaceVariant.opacity(0.2))
                        .frame(height: isHovering || isDragging ? 6 : 4)
                    let prog = engine.duration > 0
                        ? (isDragging ? dragValue : engine.currentTime) / engine.duration
                        : 0
                    Capsule().fill(t.primary)
                        .frame(width: geo.size.width * max(0, min(1, prog)),
                               height: isHovering || isDragging ? 6 : 4)
                }
                .frame(height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            isDragging = true
                            dragValue = max(0, min(1, v.location.x / geo.size.width)) * engine.duration
                        }
                        .onEnded { _ in engine.seek(to: dragValue); isDragging = false }
                )
            }
            .frame(height: 14)

            Text(formatTime(engine.duration))
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(t.onSurfaceVariant)
                .monospacedDigit()
                .frame(width: 32, alignment: .leading)
        }
    }

    // MARK: - Controls

    private var controlsRow: some View {
        HStack(spacing: 0) {
            // Secondary controls fade in on hover (progressive disclosure).
            Button { engine.isShuffleOn.toggle() } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 12))
                    .foregroundStyle(engine.isShuffleOn ? t.primary : t.onSurfaceVariant.opacity(0.7))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .opacity(isHovering ? 1 : 0)

            Spacer(minLength: 0)

            HStack(spacing: 18) {
                Button { engine.previous() } label: {
                    Image(systemName: "backward.fill").font(.system(size: 16)).foregroundStyle(t.onSurface)
                }
                .buttonStyle(.plain)

                Button { engine.togglePlayPause() } label: {
                    ZStack {
                        Circle().fill(t.primary).frame(width: 40, height: 40)
                            .shadow(color: t.primary.opacity(0.3), radius: 8, y: 2)
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: engine.isPlaying ? 0 : 1)
                    }
                }
                .buttonStyle(.plain)

                Button { engine.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 16)).foregroundStyle(t.onSurface)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)

            Button {
                switch engine.repeatMode {
                case .none: engine.repeatMode = .all
                case .all:  engine.repeatMode = .one
                case .one:  engine.repeatMode = .none
                }
            } label: {
                Image(systemName: engine.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 12))
                    .foregroundStyle(engine.repeatMode != .none ? t.primary : t.onSurfaceVariant.opacity(0.7))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .opacity(isHovering ? 1 : 0)
        }
    }

    /// Like + Up-Next + Lyrics — a reserved row beneath the transport controls, revealed on
    /// hover. Reserved (not floating) so the section divider always sits cleanly below it.
    private var utilityBar: some View {
        HStack(spacing: 14) {
            if let tid = engine.currentTrack?.id {
                let liked = LibraryStore.shared.isTrackLiked(trackId: tid)
                Button {
                    guard let db = AppDatabase.shared.dbWriter else { return }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) {
                        LibraryStore.shared.toggleLike(trackId: tid, db: db)
                    }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 12))
                        .foregroundStyle(liked ? Color(r: 255, g: 60, b: 80) : t.onSurfaceVariant.opacity(0.7))
                }
                .buttonStyle(.plain)
            }

            Button { toggleMode(.queue) } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 12))
                    .foregroundStyle(mode == .queue ? t.primary : t.onSurfaceVariant.opacity(0.7))
            }
            .buttonStyle(.plain)
            .help("Up Next")

            Button { toggleMode(.lyrics) } label: {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 12))
                    .foregroundStyle(mode == .lyrics ? t.primary : t.onSurfaceVariant.opacity(0.7))
            }
            .buttonStyle(.plain)
            .help("Lyrics")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(t.surfaceContainerHighest.opacity(0.5))
        .clipShape(Capsule())
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .opacity(isHovering ? 1 : 0)
        .allowsHitTesting(isHovering)
    }

    // MARK: - Expanded section (queue / lyrics)

    @ViewBuilder
    private var expandedSection: some View {
        switch mode {
        case .queue:  queueList
        case .lyrics: lyricsList
        case .none:   EmptyView()
        }
    }

    private var queueList: some View {
        let upcoming: [Track] = engine.isShuffleOn
            ? engine.shuffledIndices.map { engine.queue[$0] }
            : Array(engine.queue.suffix(from: min(engine.currentQueueIndex + 1, engine.queue.count)))
        return Group {
            if upcoming.isEmpty {
                centeredHint("No upcoming tracks")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(upcoming.enumerated()), id: \.offset) { idx, track in
                            HStack(spacing: 10) {
                                ArtworkView(path: track.artworkPath, size: 32, cornerRadius: 5)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(track.title ?? "Unknown")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(t.onSurface).lineLimit(1)
                                    Text(track.artist ?? "")
                                        .font(.system(size: 10))
                                        .foregroundStyle(t.onSurfaceVariant).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .contentShape(Rectangle())
                            .onTapGesture { engine.playUpcoming(at: idx) }
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private var lyricsList: some View {
        Group {
            if lyrics.hasLyrics {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { idx, line in
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(.system(size: 13, weight: idx == lyrics.activeIndex ? .bold : .regular))
                                    .foregroundStyle(idx == lyrics.activeIndex ? t.primary : t.onSurfaceVariant.opacity(0.6))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(idx)
                            }
                        }
                        .padding(16)
                    }
                    .onChange(of: lyrics.activeIndex) { _, idx in
                        guard let idx else { return }
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                }
            } else {
                centeredHint("No lyrics for this track")
            }
        }
    }

    private func centeredHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(t.onSurfaceVariant)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Dynamic background

    private var background: some View {
        ZStack {
            Rectangle().fill(t.surface)
            if let path = artworkPath, let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: 60)
                    .opacity(0.45)
            }
            if artworkAccent != .clear {
                LinearGradient(
                    colors: [artworkAccent.opacity(colorScheme == .dark ? 0.55 : 0.4), .clear],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                .animation(.easeInOut(duration: 0.6), value: artworkAccent)
            }
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    private func extractColor(from path: String?) {
        guard let path, let image = NSImage(contentsOfFile: path) else {
            withAnimation(.easeInOut(duration: 0.4)) { artworkAccent = .clear }
            return
        }
        Task.detached(priority: .utility) {
            let color = extractDominantColor(from: image)
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.6)) { artworkAccent = color }
            }
        }
    }

    // MARK: - Actions

    private func toggleMode(_ target: Mode) {
        let new: Mode = (mode == target) ? .none : target
        if new == .lyrics { lyrics.update(currentTime: engine.currentTime) }
        withAnimation(.easeInOut(duration: 0.2)) { mode = new }
        MiniPlayerWindowController.shared.setExpanded(new != .none)
    }

    /// Bring the main app window forward (and close the mini player, mirroring Apple Music's
    /// "click art to return to the full app").
    private func restoreMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
        MiniPlayerWindowController.shared.hide()
    }
}
