import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Lyrics Panel (Velvet Echo Real-time Lyrics)
struct LyricsPanel: View {
    @Environment(LyricsState.self) var lyrics
    @Environment(AudioEngine.self) var engine
    @Environment(\.colorScheme) var colorScheme

    @State private var isAutoScrolling = true
    @State private var showEditor = false
    @State private var toastMessage: String? = nil
    
    private var t: Theme { Theme(scheme: colorScheme) }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Toast notification banner
            if let toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                    Text(toastMessage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(t.onSurface)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(t.primaryContainer.opacity(0.85))
                .clipShape(Capsule())
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Header Toolbar
            HStack(spacing: 8) {
                Text("REAL-TIME LYRICS")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(t.outline)
                    .tracking(2)
                
                // Active Source Badge Indicator
                if let activeVariant = lyrics.activeVariant {
                    HStack(spacing: 4) {
                        Image(systemName: activeVariant.source.iconName)
                            .font(.system(size: 8))
                        Text(activeVariant.source.rawValue)
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(t.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(t.primaryContainer.opacity(0.25))
                    .clipShape(Capsule())
                }
                
                if lyrics.isFetchingOnline {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                }

                Spacer()

                // Download / Export .lrc Button Menu
                if lyrics.hasLyrics {
                    Menu {
                        Button {
                            saveLRCLocally()
                        } label: {
                            Label("Save .lrc to Track Folder", systemImage: "arrow.down.to.line.circle")
                        }
                        Button {
                            exportLRCFile()
                        } label: {
                            Label("Export .lrc File As...", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 14))
                            .foregroundStyle(t.primary.opacity(0.85))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Download / Save Time-Synced .lrc File")
                }

                Button {
                    showEditor = true
                } label: {
                    Image(systemName: "pencil.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(t.primary.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Edit / Custom Lyrics")

                // Lyrics Source & Variant Selection Menu
                Menu {
                    if !lyrics.variants.isEmpty {
                        Section("SELECT LYRICS SOURCE") {
                            ForEach(Array(lyrics.variants.enumerated()), id: \.offset) { idx, variant in
                                Button {
                                    lyrics.activeVariantIndex = idx
                                } label: {
                                    HStack {
                                        Label(variant.name, systemImage: variant.source.iconName)
                                        if idx == lyrics.activeVariantIndex {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                        Divider()
                    }
                    
                    if lyrics.hasLyrics {
                        Button {
                            saveLRCLocally()
                        } label: {
                            Label("Save .lrc to Track Directory", systemImage: "arrow.down.doc")
                        }
                        Button {
                            exportLRCFile()
                        } label: {
                            Label("Export .lrc File As...", systemImage: "square.and.arrow.up")
                        }
                        Divider()
                    }
                    
                    if let track = engine.currentTrack,
                       let title = track.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let artist = track.artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            LyricsState.shared.fetchOnlineLyrics(
                                title: title,
                                artist: artist,
                                album: track.album,
                                duration: Double(track.durationMs ?? 0) / 1000.0,
                                targetPath: track.filePath
                            )
                        } label: {
                            Label("Fetch LRCLIB Online", systemImage: "arrow.clockwise.icloud")
                        }
                    }

                    Button {
                        showEditor = true
                    } label: {
                        Label("Add / Edit Custom Lyrics", systemImage: "sparkles")
                    }
                } label: {
                    Text(lyrics.hasLyrics ? lyrics.variants[lyrics.activeVariantIndex].name : "No Lyrics")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(t.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(t.surfaceContainerHighest.opacity(0.6))
                        .clipShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 12)
            
            if lyrics.hasLyrics {
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottomTrailing) {
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 22) {
                                Spacer().frame(height: 20)
                                
                                ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                                    LyricLineView(
                                        text: line.text.isEmpty ? "♪" : line.text,
                                        isActive: index == lyrics.activeIndex,
                                        isPast: index < (lyrics.activeIndex ?? 0)
                                    )
                                    .id(index)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        engine.seek(to: line.timestamp)
                                        isAutoScrolling = true
                                    }
                                }
                                
                                Spacer().frame(height: 120)
                            }
                        }
                        .onChange(of: lyrics.activeIndex) { _, idx in
                            guard let idx, isAutoScrolling else { return }
                            withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) {
                                proxy.scrollTo(idx, anchor: .center)
                            }
                        }
                        
                        if !isAutoScrolling {
                            Button {
                                isAutoScrolling = true
                                if let idx = lyrics.activeIndex {
                                    withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) {
                                        proxy.scrollTo(idx, anchor: .center)
                                    }
                                }
                            } label: {
                                Image(systemName: "location.fill")
                                    .font(.system(size: 14))
                                    .foregroundColor(t.surface)
                                    .padding(12)
                                    .background(t.primary)
                                    .clipShape(Circle())
                                    .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                            }
                            .buttonStyle(.plain)
                            .padding(24)
                            .transition(.opacity.combined(with: .scale))
                        }
                    }
                    .animation(.spring(), value: isAutoScrolling)
                }
            } else {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: "music.note.list")
                        .font(.system(size: 36, weight: .thin))
                        .foregroundStyle(t.outlineVariant.opacity(0.5))
                    Text(lyrics.activeVariant?.source == LyricSource.none ? "Lyrics Hidden (No Lyrics Selected)" : "No synced lyrics available")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(t.onSurfaceVariant.opacity(0.5))
                    
                    HStack(spacing: 12) {
                        if let track = engine.currentTrack,
                           let title = track.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           let artist = track.artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button {
                                LyricsState.shared.fetchOnlineLyrics(
                                    title: title,
                                    artist: artist,
                                    album: track.album,
                                    duration: Double(track.durationMs ?? 0) / 1000.0,
                                    targetPath: track.filePath
                                )
                            } label: {
                                Label("Fetch Online", systemImage: "arrow.clockwise.icloud")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(t.primary)
                                    .padding(.vertical, 8)
                                    .padding(.horizontal, 14)
                                    .background(t.primaryContainer.opacity(0.4))
                                    .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
                        }

                        Button { showEditor = true } label: {
                            Label("Add & Sync Lyrics", systemImage: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(t.onPrimary)
                                .padding(.vertical, 8)
                                .padding(.horizontal, 14)
                                .background(t.primary)
                                .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background(t.surfaceContainerLow.opacity(0.5))
        .sheet(isPresented: $showEditor) {
            let existingText = lyrics.hasLyrics
                ? LRCFormatter.formatLRC(lyrics.lines)
                : ""
            let trackURL = engine.currentTrack.map { URL(fileURLWithPath: $0.filePath) }
            LyricsEditorView(initialRawText: existingText, initialURL: trackURL)
        }
    }
    
    private func saveLRCLocally() {
        guard let track = engine.currentTrack else { return }
        if let savedPath = lyrics.saveActiveLyricsLocally(for: track) {
            let fileName = (savedPath as NSString).lastPathComponent
            showToast("Saved \(fileName) for offline use!")
        }
    }

    private func exportLRCFile() {
        guard lyrics.hasLyrics, let track = engine.currentTrack else { return }
        let artist = track.artist ?? "Artist"
        let title = track.title ?? "Track"
        let defaultFilename = "\(artist) - \(title).lrc"
        let formattedText = LRCFormatter.formatLRC(lyrics.lines)
        
        let savePanel = NSSavePanel()
        savePanel.title = "Save Time-Synced Lyrics (.lrc)"
        savePanel.nameFieldStringValue = defaultFilename
        savePanel.allowedContentTypes = [.init(filenameExtension: "lrc") ?? .plainText]
        savePanel.canCreateDirectories = true
        
        savePanel.begin { result in
            if result == .OK, let targetURL = savePanel.url {
                try? formattedText.write(to: targetURL, atomically: true, encoding: .utf8)
                showToast("Exported \(defaultFilename) successfully!")
            }
        }
    }
    
    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.3)) {
            toastMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            withAnimation(.easeInOut(duration: 0.3)) {
                toastMessage = nil
            }
        }
    }
}

// MARK: - Single lyric line with smooth animated transitions
private struct LyricLineView: View {
    let text: String
    let isActive: Bool
    let isPast: Bool
    @Environment(\.colorScheme) var colorScheme
    
    private var t: Theme { Theme(scheme: colorScheme) }
    
    var body: some View {
        Text(text)
            .font(.system(
                size: isActive ? 24 : 16,
                weight: isActive ? .bold : .semibold
            ))
            .foregroundStyle(
                isActive
                    ? t.primary
                    : t.onSurface.opacity(isPast ? 0.18 : 0.22)
            )
            .padding(.horizontal, 24)
            .scaleEffect(isActive ? 1.0 : 0.97, anchor: .leading)
            .blur(radius: isActive ? 0 : (isPast ? 0.5 : 0))
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: isActive)
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: isPast)
    }
}
