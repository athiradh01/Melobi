import Foundation

// MARK: - Models

struct InvidiousVideo: Codable, Identifiable, Equatable {
    let videoId: String
    let title: String
    let author: String
    let lengthSeconds: Int
    let videoThumbnails: [InvidiousThumbnail]

    var id: String { videoId }

    var youtubeURL: String { "https://www.youtube.com/watch?v=\(videoId)" }

    var durationString: String {
        let h = lengthSeconds / 3600
        let m = (lengthSeconds % 3600) / 60
        let s = lengthSeconds % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// YouTube CDN thumbnail — bypasses Invidious proxy entirely.
    var displayThumbnailURL: URL? {
        URL(string: "https://i.ytimg.com/vi/\(videoId)/mqdefault.jpg")
    }
}

struct InvidiousThumbnail: Codable, Equatable {
    let quality: String
    let url: String
    let width: Int?
    let height: Int?
}

private struct AdaptiveFormat: Codable {
    let url: String
    let type: String
    let bitrate: String?
    let itag: String?
}

// MARK: - Client

actor InvidiousClient {
    static let shared = InvidiousClient()
    private init() {}

    /// Curated fallback instances — tried in order when the primary fails.
    static let fallbackInstances: [String] = [
        "y.com.sb",
        "invidious.darkness.services",
        "iv.melmac.space",
        "invidious.protokolla.fi",
        "invidious.privacyredirect.com"
    ]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        return URLSession(configuration: cfg)
    }()

    /// Search YouTube, trying the configured instance first then fallbacks.
    /// Returns results + the instance that succeeded.
    func search(query: String, preferredInstance: String) async throws -> (results: [InvidiousVideo], usedInstance: String) {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return ([], preferredInstance) }

        // Build ordered list: preferred first, then fallbacks (excluding preferred to avoid dupe)
        var candidates = [preferredInstance]
        candidates.append(contentsOf: Self.fallbackInstances.filter { $0 != preferredInstance })

        var lastError: Error = URLError(.badServerResponse)
        for instance in candidates {
            do {
                let results = try await fetchSearch(query: query, instance: instance)
                return (results, instance)
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError
    }

    private func fetchSearch(query: String, instance: String) async throws -> [InvidiousVideo] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let urlStr = "https://\(instance)/api/v1/search?q=\(encoded)&type=video&fields=videoId,title,author,lengthSeconds,videoThumbnails"
        guard let url = URL(string: urlStr) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode([InvidiousVideo].self, from: data)
    }

    /// Fetch trending music videos, trying instances in order.
    func trending(preferredInstance: String) async -> [InvidiousVideo] {
        var candidates = [preferredInstance]
        candidates.append(contentsOf: Self.fallbackInstances.filter { $0 != preferredInstance })
        for instance in candidates {
            if let results = try? await fetchTrending(instance: instance), !results.isEmpty {
                return results
            }
        }
        return []
    }

    private func fetchTrending(instance: String) async throws -> [InvidiousVideo] {
        let urlStr = "https://\(instance)/api/v1/trending?type=Music&fields=videoId,title,author,lengthSeconds,videoThumbnails"
        guard let url = URL(string: urlStr) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let all = try JSONDecoder().decode([InvidiousVideo].self, from: data)
        // Exclude livestreams (lengthSeconds == 0) and Shorts (< 60s)
        return all.filter { $0.lengthSeconds > 60 }
    }

    /// Fetch a direct audio stream URL from Invidious — no yt-dlp, ~1-2s latency.
    func streamURL(for videoId: String, preferredInstance: String) async -> URL? {
        var candidates = [preferredInstance]
        candidates.append(contentsOf: Self.fallbackInstances.filter { $0 != preferredInstance })
        for instance in candidates {
            if let url = try? await fetchStreamURL(videoId: videoId, instance: instance) {
                return url
            }
        }
        return nil
    }

    private func fetchStreamURL(videoId: String, instance: String) async throws -> URL {
        // `local=true` is essential: without it Invidious returns raw googlevideo CDN URLs
        // that embed the *instance server's* IP (`&ip=...`) and are IP-locked — they 403 when
        // AVPlayer fetches them from the user's machine, leaving playback stuck at 0:00.
        // With `local=true` the URLs are rewritten to a proxied `/videoplayback` path on the
        // instance itself, which streams Range requests (HTTP 206) from any client.
        let urlStr = "https://\(instance)/api/v1/videos/\(videoId)?fields=adaptiveFormats&local=true"
        guard let url = URL(string: urlStr) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        struct VideoResponse: Codable { let adaptiveFormats: [AdaptiveFormat] }
        let parsed = try JSONDecoder().decode(VideoResponse.self, from: data)
        let audioFormats = parsed.adaptiveFormats.filter { $0.type.contains("audio/mp4") }
        guard !audioFormats.isEmpty else { throw URLError(.badServerResponse) }
        let sorted = audioFormats.sorted {
            (Int($0.bitrate ?? "0") ?? 0) > (Int($1.bitrate ?? "0") ?? 0)
        }
        let best = sorted.first!
        guard let streamURL = URL(string: best.url) else { throw URLError(.badURL) }
        return streamURL
    }

    /// Search Invidious for each query and return deduplicated results — used for personalized recs.
    func recommendations(from queries: [String], preferredInstance: String) async -> [InvidiousVideo] {
        var seen = Set<String>()
        var results: [InvidiousVideo] = []
        for query in queries.prefix(4) {
            let batch = (try? await search(query: query, preferredInstance: preferredInstance).results) ?? []
            for v in batch where !seen.contains(v.videoId) && v.lengthSeconds > 60 {
                seen.insert(v.videoId)
                results.append(v)
            }
            if results.count >= 40 { break }
        }
        return results
    }

    /// Download a thumbnail to the Artwork folder and return the local path.
    func cacheArtwork(from remoteURL: URL) async -> String? {
        guard let artDir = AppDatabase.shared.artworkDirectory else { return nil }
        let dest = artDir.appendingPathComponent(UUID().uuidString + ".jpg")
        do {
            let (tmp, _) = try await session.download(from: remoteURL)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest.path
        } catch {
            return nil
        }
    }
}
