import Foundation
import GRDB
import NaturalLanguage

public enum MediaType {
    case music
    case audiobook
}

/// Detects the dominant language of a track from its title + artist metadata.
/// Returns a BCP-47 code ("en", "ja", "ml", …) or `nil` when the input has no
/// detectable language (e.g. empty strings, pure numbers, or instrumentals).
public enum LanguageDetector {
    public static func detect(title: String?, artist: String?) -> String? {
        let parts = [title, artist].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                                   .filter { !$0.isEmpty }
        let text = parts.joined(separator: " ")
        guard text.count >= 2 else { return nil }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }
}

public actor LibraryScanner {
    public static let shared = LibraryScanner()
    private init() {}

    // Every audio format AVFoundation / Core Audio can decode on macOS.
    // AVPlayer handles all of these natively; AVAudioEngine (EQ mode) supports
    // a subset (PCM / ALAC / AAC / MP3) — the engine will auto-fallback to
    // AVPlayer for unsupported EQ formats.
    public nonisolated let supportedMusicFormats = Set([
        // Compressed — lossy
        "mp3", "aac", "m4a", "ogg", "oga", "opus", "wma", "mp2",
        // Compressed — lossless
        "flac", "alac",
        // Uncompressed / PCM
        "wav", "wave", "aif", "aiff", "aifc",
        // Apple / Core Audio containers
        "caf", "m4r",
        // Video containers (audio-only playback)
        "mp4", "m4v", "mov",
        // Surround / broadcast
        "ac3", "eac3", "ec3",
        // Telephony / mobile
        "amr", "3gp", "3gpp", "3g2", "3gpp2",
        // MIDI (Core Audio synthesises these)
        "mid", "midi", "kar",
        // Adaptive streaming segments
        "ts", "mts", "m2ts",
        // Legacy / niche
        "au", "snd", "sd2",
    ])
    public nonisolated let supportedAudiobookFormats = Set(["m4b", "mp4b"])
    
    public func scanFolder(at url: URL, db: DatabasePool, artworkDir: URL, as forcedMediaType: MediaType? = nil) async {
        let fm = FileManager.default
        var allURLs: [URL] = []
        
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
            if isDir.boolValue {
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .nameKey],
                    options: [.skipsHiddenFiles]
                ) else { return }
                
                if let files = enumerator.allObjects as? [URL] {
                    allURLs.append(contentsOf: files)
                }
            } else {
                allURLs.append(url)
            }
        } else {
            return
        }
        
        var musicBatch: [Track] = []
        var audiobookBatch: [(Audiobook, [ExtractedChapter])] = []
        
        for fileURL in allURLs {
            let ext = fileURL.pathExtension.lowercased()
            let isForcedMusic = forcedMediaType == .music
            let isForcedAudiobook = forcedMediaType == .audiobook
            
            let isMusicFallback = supportedMusicFormats.contains(ext)
            let isAudiobookFallback = supportedAudiobookFormats.contains(ext)
            
            let shouldCheck = isForcedMusic || isForcedAudiobook || isMusicFallback || isAudiobookFallback
            guard shouldCheck else { continue }
            
            let meta = await MetadataExtractor.shared.extract(from: fileURL)
            
            // Save artwork to disk
            var artworkPath: String? = nil
            if let artData = meta.artworkData {
                let artFile = artworkDir.appendingPathComponent(UUID().uuidString + ".jpg")
                try? artData.write(to: artFile)
                artworkPath = artFile.path
            }
            
            let targetIsMusic = isForcedMusic || (forcedMediaType == nil && isMusicFallback)
            let targetIsAudiobook = isForcedAudiobook || (forcedMediaType == nil && isAudiobookFallback)
            
            if targetIsMusic {
                let track = Track(
                    filePath: fileURL.path,
                    title: meta.title,
                    artist: meta.artist,
                    album: meta.album,
                    artworkPath: artworkPath,
                    durationMs: meta.durationMs,
                    format: ext,
                    language: LanguageDetector.detect(title: meta.title, artist: meta.artist)
                )
                musicBatch.append(track)
                if musicBatch.count >= 100 {
                    await flushMusic(&musicBatch, db: db)
                }
            } else if targetIsAudiobook {
                let audiobook = Audiobook(
                    filePath: fileURL.path,
                    title: meta.title,
                    author: meta.author ?? meta.artist,
                    artworkPath: artworkPath,
                    durationMs: meta.durationMs,
                    format: ext
                )
                audiobookBatch.append((audiobook, meta.chapters))
                if audiobookBatch.count >= 20 {
                    await flushAudiobooks(&audiobookBatch, db: db)
                }
            }
        }
        
        // Final flush
        await flushMusic(&musicBatch, db: db)
        await flushAudiobooks(&audiobookBatch, db: db)
    }
    
    private func flushMusic(_ batch: inout [Track], db: DatabasePool) async {
        let toWrite = batch
        batch.removeAll()
        do {
            try await db.write { conn in
                for var track in toWrite {
                    if let existing = try Track.filter(Column("filePath") == track.filePath).fetchOne(conn) {
                        track.id = existing.id
                        try track.update(conn)
                    } else {
                        try track.insert(conn)
                    }
                }
            }
        } catch {
            print("[LibraryScanner] Failed to flush music batch: \(error)")
        }
    }
    
    private func flushAudiobooks(_ batch: inout [(Audiobook, [ExtractedChapter])], db: DatabasePool) async {
        let toWrite = batch
        batch.removeAll()
        for (audiobook, chapters) in toWrite {
            do {
                try await db.write { conn in
                    var saved = audiobook
                    if let existing = try Audiobook.filter(Column("filePath") == saved.filePath).fetchOne(conn) {
                        saved.id = existing.id
                        try saved.update(conn)
                    } else {
                        try saved.insert(conn)
                    }
                    guard let bookId = saved.id else { return }
                    try Chapter.filter(Column("audiobookId") == bookId).deleteAll(conn)
                    for chapter in chapters {
                        var ch = Chapter(
                            audiobookId: bookId,
                            title: chapter.title,
                            startTimeMs: chapter.startTimeMs,
                            index: chapter.index
                        )
                        try ch.insert(conn)
                    }
                }
            } catch {
                print("[LibraryScanner] Failed to flush audiobook: \(error)")
            }
        }
    }
}
