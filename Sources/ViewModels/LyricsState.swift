import Foundation
import Observation

@MainActor
@Observable
public final class LyricsState {
    public static let shared = LyricsState()
    public var variants: [LyricVariant] = []
    public var activeVariantIndex: Int = 0
    public var activeIndex: Int? = nil
    public var isFetchingOnline: Bool = false
    
    public var activeVariant: LyricVariant? {
        guard variants.indices.contains(activeVariantIndex) else { return nil }
        return variants[activeVariantIndex]
    }
    
    public var lines: [LRCLine] {
        activeVariant?.lines ?? []
    }
    
    public var currentSource: LyricSource? {
        activeVariant?.source
    }
    
    /// The file path of the audio track whose lyrics are currently loaded.
    /// Used to detect when the track changes, even if two tracks share the same title.
    public private(set) var loadedForFilePath: String? = nil
    
    public var hasLyrics: Bool {
        activeVariant != nil && activeVariant?.source != LyricSource.none && !lines.isEmpty
    }
    
    private init() {}
    
    /// Load lyrics for the given audio URL and optional metadata.
    /// Always clears previous state and re-fetches — called on every track change.
    public func load(for url: URL, title: String? = nil, artist: String? = nil, album: String? = nil, duration: Double? = nil) {
        let path = url.path
        
        // Always clear existing lyrics and start fresh for each track
        loadedForFilePath = path
        variants = []
        activeVariantIndex = 0
        activeIndex = nil
        isFetchingOnline = false
        
        // Load local .lrc files first (fast, synchronous)
        let localVariants = LRCParser.loadVariants(for: url)
        variants = localVariants
        
        // Always include "No Lyrics" option in variants menu
        variants.append(LyricVariant(name: "No Lyrics", lines: [], source: .none))
        
        // If local lyrics exist, select first local variant; otherwise keep default
        if !localVariants.isEmpty {
            activeVariantIndex = 0
        }
        
        // Always fetch LRCLIB online if we have title + artist
        if let title = title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let artist = artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fetchOnlineLyrics(title: title, artist: artist, album: album, duration: duration, targetPath: path)
        }
    }
    
    public func fetchOnlineLyrics(title: String, artist: String, album: String?, duration: Double?, targetPath: String) {
        isFetchingOnline = true
        Task { @MainActor in
            // 1. Try exact metadata match first (most accurate)
            var onlineTrack = await LRCLIBClient.shared.fetchExactMatch(title: title, artist: artist, album: album, duration: duration)
            
            // 2. Fallback to general search query
            if onlineTrack == nil {
                let results = await LRCLIBClient.shared.search(query: "\(artist) \(title)")
                onlineTrack = results.first(where: { $0.syncedLyrics != nil && !$0.syncedLyrics!.isEmpty })
                    ?? results.first(where: { $0.plainLyrics != nil && !$0.plainLyrics!.isEmpty })
            }
            
            // Always clear the spinner — even if the track changed while we were fetching
            self.isFetchingOnline = false
            
            // Guard: abort if user has moved to a different track while we were fetching
            guard self.loadedForFilePath == targetPath else { return }
            
            guard let track = onlineTrack else { return }
            
            // Capture whether we had local lyrics BEFORE appending online ones
            let hadNoLocalLyrics = !self.variants.contains(where: { $0.source == .local })
            
            if let synced = track.syncedLyrics, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let syncedLines = LRCParser.parse(synced)
                if !syncedLines.isEmpty && !self.variants.contains(where: { $0.source == .onlineSynced }) {
                    let variant = LyricVariant(name: "LRCLIB (Synced)", lines: syncedLines, source: .onlineSynced)
                    // Insert before "No Lyrics" option
                    let noneIdx = self.variants.firstIndex(where: { $0.source == LyricSource.none }) ?? self.variants.count
                    self.variants.insert(variant, at: noneIdx)
                    
                    // Auto-switch to online synced if no local lyrics existed
                    if hadNoLocalLyrics {
                        self.activeVariantIndex = noneIdx
                    }
                    
                    // Immediately sync active line to current audio time
                    self.update(currentTime: AudioEngine.shared.currentTime)
                }
            } else if let plain = track.plainLyrics, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let plainLines = plain
                    .components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .map { LRCLine(timestamp: -1, text: $0.trimmingCharacters(in: .whitespaces)) }
                if !plainLines.isEmpty && !self.variants.contains(where: { $0.source == .onlinePlain }) {
                    let variant = LyricVariant(name: "LRCLIB (Plain)", lines: plainLines, source: .onlinePlain)
                    let noneIdx = self.variants.firstIndex(where: { $0.source == LyricSource.none }) ?? self.variants.count
                    self.variants.insert(variant, at: noneIdx)
                    if hadNoLocalLyrics {
                        self.activeVariantIndex = noneIdx
                    }
                    self.update(currentTime: AudioEngine.shared.currentTime)
                }
            }
        }
    }
    
    public func update(currentTime: TimeInterval) {
        let newIndex = LRCParser.activeIndex(in: lines, at: currentTime)
        if activeIndex != newIndex {
            activeIndex = newIndex
        }
    }
    
    /// Saves the current active lyrics as a .lrc file in the track's folder
    /// (or global lyrics directory) so it is available locally for offline playback.
    @discardableResult
    public func saveActiveLyricsLocally(for track: Track) -> String? {
        guard hasLyrics, !lines.isEmpty else { return nil }
        let lrcContent = LRCFormatter.formatLRC(lines)
        let audioURL = URL(fileURLWithPath: track.filePath)
        let baseName = audioURL.deletingPathExtension().lastPathComponent
        let targetDir = audioURL.deletingLastPathComponent()
        let targetURL = targetDir.appendingPathComponent("\(baseName).lrc")
        
        do {
            try lrcContent.write(to: targetURL, atomically: true, encoding: .utf8)
            
            // Reload variants so the newly saved local file is registered
            if let currentPath = loadedForFilePath, currentPath == track.filePath {
                let localVariants = LRCParser.loadVariants(for: audioURL)
                var newVariants = localVariants
                for v in variants where v.source != .local {
                    if !newVariants.contains(where: { $0.source == v.source && $0.name == v.name }) {
                        newVariants.append(v)
                    }
                }
                if !newVariants.contains(where: { $0.source == .none }) {
                    newVariants.append(LyricVariant(name: "No Lyrics", lines: [], source: .none))
                }
                self.variants = newVariants
                if let localIdx = self.variants.firstIndex(where: { $0.source == .local }) {
                    self.activeVariantIndex = localIdx
                }
            }
            return targetURL.path
        } catch {
            return nil
        }
    }
    
    public func clear() {
        variants = []
        activeVariantIndex = 0
        activeIndex = nil
        loadedForFilePath = nil
        isFetchingOnline = false
    }
}

