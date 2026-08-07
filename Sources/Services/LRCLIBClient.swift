import Foundation

public struct LRCLIBTrack: Codable, Identifiable, Equatable {
    public let id: Int
    public let trackName: String
    public let artistName: String
    public let albumName: String?
    public let duration: Double?
    public let instrumental: Bool?
    public let plainLyrics: String?
    public let syncedLyrics: String?
}

/// Actor to interface with the open-source LRCLIB database (https://lrclib.net).
public actor LRCLIBClient {
    public static let shared = LRCLIBClient()
    private init() {}

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        return URLSession(configuration: cfg)
    }()

    private var userAgent: String {
        "Melobi/1.0 (https://github.com/athiradhhari/Melobi)"
    }

    /// Fetches the exact lyrics match for a given track signature using /api/get
    public func fetchExactMatch(
        title: String,
        artist: String,
        album: String?,
        duration: Double?
    ) async -> LRCLIBTrack? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        
        if let album = album, !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queryItems.append(URLQueryItem(name: "album_name", value: album))
        }
        
        if let duration = duration, duration > 0 {
            // LRCLIB expects duration as an integer or double (seconds)
            queryItems.append(URLQueryItem(name: "duration", value: String(format: "%.0f", duration)))
        }
        
        components?.queryItems = queryItems
        
        guard let url = components?.url else { return nil }
        
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        
        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else { return nil }
            
            if httpResponse.statusCode == 200 {
                return try JSONDecoder().decode(LRCLIBTrack.self, from: data)
            } else {
                // 404 or other status code indicates no exact match found
                return nil
            }
        } catch {
            print("[LRCLIBClient] Exact match request failed: \(error)")
            return nil
        }
    }

    /// Searches for tracks matching a general query string using /api/search
    public func search(query: String) async -> [LRCLIBTrack] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query)
        ]
        
        guard let url = components?.url else { return [] }
        
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        
        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                return []
            }
            return try JSONDecoder().decode([LRCLIBTrack].self, from: data)
        } catch {
            print("[LRCLIBClient] Search request failed: \(error)")
            return []
        }
    }
}
