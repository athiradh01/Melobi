import Foundation
import AVFoundation

public struct ExtractedMetadata {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var durationMs: Int64?
    public var artworkData: Data?
    public var format: String?
    public var author: String?
    public var chapters: [ExtractedChapter] = []
}

public struct ExtractedChapter {
    public var title: String?
    public var startTimeMs: Int64
    public var index: Int
}

public actor MetadataExtractor {
    public static let shared = MetadataExtractor()
    
    private init() {}
    
    public func extract(from url: URL) async -> ExtractedMetadata {
        let asset = AVAsset(url: url)
        var meta = ExtractedMetadata()
        meta.format = url.pathExtension.lowercased()
        
        do {
            let duration = try await asset.load(.duration)
            meta.durationMs = Int64(duration.seconds * 1000)
        } catch {
            print("[MetadataExtractor] Failed to load duration: \(error)")
        }

        do {
            var metadataItems = try await asset.load(.commonMetadata)
            if metadataItems.isEmpty || url.pathExtension.lowercased() == "flac" {
                metadataItems = try await asset.load(.metadata)
            }
            for item in metadataItems {
                if let key = item.commonKey {
                    switch key {
                    case .commonKeyTitle:
                        if let val = try? await item.load(.stringValue) { meta.title = val }
                    case .commonKeyArtist:
                        if let val = try? await item.load(.stringValue) { meta.artist = val }
                    case .commonKeyAlbumName:
                        if let val = try? await item.load(.stringValue) { meta.album = val }
                    case .commonKeyArtwork:
                        if let val = try? await item.load(.dataValue) { meta.artworkData = val }
                    case .commonKeyAuthor:
                        if let val = try? await item.load(.stringValue) { meta.author = val }
                    default: break
                    }
                }
            }
        } catch {
            print("[MetadataExtractor] Failed to load metadata: \(error)")
        }
        
        // Fallback: FLAC files can store artwork as a native PICTURE metadata block
        // which AVFoundation exposes as an attached-picture video track rather than
        // through the metadata API. Extract the image data from that track if we
        // didn't find artwork above.
        if meta.artworkData == nil {
            do {
                let tracks = try await asset.loadTracks(withMediaType: .video)
                for track in tracks {
                    // This is an attached picture track — read its sample data
                    if let reader = try? AVAssetReader(asset: asset) {
                        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                        reader.add(output)
                        reader.startReading()
                        if let sampleBuffer = output.copyNextSampleBuffer(),
                           let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) {
                            var length = 0
                            var dataPointer: UnsafeMutablePointer<Int8>?
                            CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &dataPointer)
                            if let dataPointer, length > 0 {
                                meta.artworkData = Data(bytes: dataPointer, count: length)
                            }
                        }
                        reader.cancelReading()
                    }
                    break // Only need the first picture track
                }
            } catch {
                // Non-fatal — just means no artwork from this path either
            }
        }
        
        if meta.title == nil { meta.title = url.deletingPathExtension().lastPathComponent }
        
        let ext = url.pathExtension.lowercased()
        if ext == "m4b" || ext == "mp4b" {
            do {
                let locales = try await asset.load(.availableChapterLocales)
                let locale = locales.first ?? .current
                let chapterGroups = try await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [.commonKeyTitle])
                for (index, group) in chapterGroups.enumerated() {
                    var chapterTitle: String? = nil
                    for item in group.items {
                        if item.commonKey == .commonKeyTitle {
                            chapterTitle = try? await item.load(.stringValue)
                        }
                    }
                    meta.chapters.append(ExtractedChapter(
                        title: chapterTitle ?? "Chapter \(index + 1)",
                        startTimeMs: Int64(group.timeRange.start.seconds * 1000),
                        index: index
                    ))
                }
            } catch {
                print("[MetadataExtractor] Failed to load chapter metadata: \(error)")
            }
        }
        
        // If there are absolutely no chapters embedded, create a single "Full Audiobook" overarching chapter stub.
        if meta.chapters.isEmpty {
            meta.chapters.append(ExtractedChapter(
                title: "Full Audiobook",
                startTimeMs: 0,
                index: 0
            ))
        }
        
        return meta
    }
}
