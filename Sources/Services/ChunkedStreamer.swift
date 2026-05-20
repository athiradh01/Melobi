import Foundation
import Observation

/// Phase-3 chunked stream cache for YouTube streaming.
///
/// Implements the 10-second chunked download pipeline:
///   1. Chunk 0 (first 10s of current song) downloads immediately on `start(...)`.
///   2. Wall-clock timer fires at +5s and kicks off chunk 1 download.
///   3. Each subsequent chunk downloads ~10s after the previous.
///   4. Chunks of EVERY played song are retained in memory for the lifetime of the app —
///      no eviction during streaming, no eviction on track change. Returning to a
///      previously-played track reuses its cached chunks and resumes the timer chain at
///      the first still-missing chunk.
///   5. In parallel, the first ~10s of the previous and next queue tracks are
///      pre-fetched into memory so neighbor transitions feel instant.
///
/// Implementation notes:
///  - Chunk byte-ranges are estimated from `Content-Length / duration` since arbitrary
///    YouTube CDN audio doesn't expose timestamp→byte indexes. This is approximate but
///    accurate enough for CBR M4A audio.
///  - Chunks live in memory keyed by videoId (`[String: [Int: Data]]`). They are *not*
///    fed into AVPlayer — that would require a custom `AVAssetResourceLoaderDelegate`.
///    Playback uses AVPlayer's native HTTPS streaming; the chunk pipeline runs alongside
///    as an explicit caching state machine.
///  - The neighbor prefetch ALSO triggers `YouTubeDownloader.downloadForStream` for the
///    full file in the background — this is what actually makes Next/Prev instant, since
///    `YouTubeSearchView.streamVideo` checks the disk cache first.
@MainActor
@Observable
public final class ChunkedStreamer {
    public static let shared = ChunkedStreamer()

    // MARK: - Observable state (readable from views for debugging/UI)

    public private(set) var currentVideoId: String?
    /// Chunk indices loaded for the *current* track. Sorted ascending. Updates as chunks land.
    public private(set) var loadedChunkIndices: [Int] = []
    public private(set) var prefetchedNeighborIds: [String] = []
    /// Video IDs whose first-10s chunk is currently held in the results-list prefetch pool.
    public private(set) var prefetchedResultIds: [String] = []

    // MARK: - Internal state

    /// Persistent per-track chunk store. videoId → (chunkIndex → bytes). Never cleared
    /// during the app's lifetime — accumulates across every song played in the session.
    /// The OS reclaims the memory when the process exits.
    private var playedChunks: [String: [Int: Data]] = [:]
    /// In-flight fetches per track, used to avoid duplicate Range requests.
    private var chunksInFlight: [String: Set<Int>] = [:]
    /// Cached content-length per track URL — avoids re-doing the HEAD probe on replay.
    private var contentLengthByVideo: [String: Int64] = [:]

    private var currentStreamURL: URL?
    private var currentDurationSec: Int = 0
    private var chunkTimer: Task<Void, Never>?

    /// Per-neighbor task for first-chunk prefetch (memory) + full-file warmup (disk).
    private var neighborTasks: [String: Task<Void, Never>] = [:]
    /// First-chunk bytes for neighbor videos — kept in memory until they cycle out.
    private var neighborChunks: [String: Data] = [:]

    /// Top-10 results-list prefetch state. Per-video tasks so a single one can be cancelled
    /// independently — used when the user taps Play on a result that's still mid-prefetch,
    /// to free up bandwidth + avoid YouTube rate-limits from duplicate concurrent requests.
    private var resultPrefetchTasks: [String: Task<Void, Never>] = [:]
    private var resultChunks: [String: Data] = [:]

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    private init() {}

    // MARK: - Public API

    /// Begin chunked simulation for a track. Cancels any prior session's TIMER (not data)
    /// and resumes/starts the chunk chain. If the song was played before, its cached chunks
    /// are reused and the chain jumps to the first still-missing chunk.
    public func start(videoId: String, streamURL: URL, durationSec: Int) async {
        cancelCurrentTimer()
        currentVideoId = videoId
        currentStreamURL = streamURL
        currentDurationSec = durationSec
        loadedChunkIndices = (playedChunks[videoId] ?? [:]).keys.sorted()

        // Resolve content-length once per track URL — cache it so replays skip the HEAD probe.
        let contentLength: Int64
        if let cached = contentLengthByVideo[videoId] {
            contentLength = cached
        } else if let fetched = await fetchContentLength(streamURL), fetched > 0 {
            contentLengthByVideo[videoId] = fetched
            contentLength = fetched
        } else {
            // Probe failed — abort the chunked pipeline. AVPlayer is still streaming
            // independently so playback is unaffected.
            return
        }

        let totalChunks = (durationSec + 9) / 10
        let cachedIdx = Set(loadedChunkIndices)
        guard let firstMissing = (0..<totalChunks).first(where: { !cachedIdx.contains($0) }) else {
            // Whole song already cached — nothing to fetch.
            return
        }

        if firstMissing == 0 {
            // Chunk 0 must come down right away so the "first 10s" guarantee holds.
            await downloadChunk(0, videoId: videoId, contentLength: contentLength)
            // Schedule next missing chunk at +5s per the spec.
            scheduleNextMissingChunk(after: 0, delay: 5.0, videoId: videoId,
                                      contentLength: contentLength, totalChunks: totalChunks)
        } else {
            // Resuming a partial track — chunk 0 is already cached, so just continue the chain.
            scheduleChunkAt(index: firstMissing, delay: 5.0, videoId: videoId,
                            contentLength: contentLength, totalChunks: totalChunks)
        }
    }

    /// Pre-fetch the first ~10s of the previous and next queue tracks. Stale neighbors
    /// (no longer adjacent to the current track) are cancelled and their bytes dropped.
    public func setNeighbors(
        prevId: String?, prevURL: URL?,
        nextId: String?, nextURL: URL?
    ) {
        let keepIds = Set([prevId, nextId].compactMap { $0 })

        // Drop neighbors no longer adjacent — their cached bytes are no longer useful
        // and shouldn't squat in memory.
        for (id, task) in neighborTasks where !keepIds.contains(id) {
            task.cancel()
            neighborTasks.removeValue(forKey: id)
            neighborChunks.removeValue(forKey: id)
        }

        if let id = nextId, let url = nextURL, neighborTasks[id] == nil {
            neighborTasks[id] = Task { [weak self] in
                await self?.prefetchNeighbor(id: id, url: url)
            }
        }
        if let id = prevId, let url = prevURL, neighborTasks[id] == nil {
            neighborTasks[id] = Task { [weak self] in
                await self?.prefetchNeighbor(id: id, url: url)
            }
        }
        prefetchedNeighborIds = Array(neighborChunks.keys)
    }

    /// Stops the timer chain and clears neighbor prefetches. **Played-song chunks survive** —
    /// they only go away when the app process exits.
    public func cancel() {
        cancelCurrentTimer()
        for (_, task) in neighborTasks { task.cancel() }
        neighborTasks.removeAll()
        neighborChunks.removeAll()
        prefetchedNeighborIds = []
        clearResultPrefetch()
    }

    /// Pre-fetch the first 10 seconds (≤256KB Range request) of up to the first 10 displayed
    /// videos, plus kick off a full-file disk download in the background so Play is instant.
    /// Each video gets its own Task so `cancelPrefetch(for:)` can target one item without
    /// affecting the others.
    func prefetchResults(_ videos: [InvidiousVideo], preferredInstance: String) {
        clearResultPrefetch()
        for video in videos.prefix(10) {
            let id = video.videoId
            guard resultPrefetchTasks[id] == nil else { continue }
            resultPrefetchTasks[id] = Task { [weak self] in
                await self?.prefetchResultItem(videoId: id, preferredInstance: preferredInstance)
            }
        }
    }

    /// Blocking variant of `prefetchResults`: **awaits** the first ~10s of the top 10 videos
    /// landing in memory before returning, so the caller can hold the results off-screen until
    /// every visible track's head is cached and Play is instant. Once the heads are in (or the
    /// `deadlineSeconds` safety cap fires — so a slow/dead instance can never wedge the UI), the
    /// full-file disk downloads are kicked off in the background exactly like `prefetchResults`.
    func prefetchResultsBlocking(
        _ videos: [InvidiousVideo],
        preferredInstance: String,
        deadlineSeconds: Double = 12
    ) async {
        clearResultPrefetch()
        let head = Array(videos.prefix(10))
        guard !head.isEmpty else { return }

        // Phase 1 (blocking): race "all first-chunks fetched" against the deadline; whichever
        // wins, cancel the loser. fetchFirstChunk honours cancellation at each await.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                await withTaskGroup(of: Void.self) { inner in
                    for video in head {
                        let id = video.videoId
                        inner.addTask { [weak self] in
                            await self?.fetchFirstChunk(videoId: id, preferredInstance: preferredInstance)
                        }
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(deadlineSeconds * 1_000_000_000))
            }
            // First branch to finish (all fetches OR the timeout) ends the wait.
            await group.next()
            group.cancelAll()
        }

        // Phase 2 (background): warm the full files on disk so Play stays instant after the
        // in-memory head is consumed. Skips any video already cached by Phase 1's disk hits.
        for video in head {
            let id = video.videoId
            guard resultPrefetchTasks[id] == nil else { continue }
            resultPrefetchTasks[id] = Task { [weak self] in
                await self?.downloadFullFile(videoId: id)
            }
        }
    }

    /// Cancel a single video's prefetch. Called by `YouTubeSearchView.streamVideo` the
    /// instant the user taps Play on a result so AVPlayer doesn't have to fight the
    /// background yt-dlp download for bandwidth — that's what was leaving songs stuck
    /// at 0:00 in the player.
    func cancelPrefetch(for videoId: String) {
        resultPrefetchTasks[videoId]?.cancel()
        resultPrefetchTasks.removeValue(forKey: videoId)
    }

    /// Cancel ALL in-flight top-10 full-file disk downloads. Called the moment a track starts
    /// streaming: 10 parallel downloads through one free Invidious proxy saturate it and starve
    /// the active AVPlayer stream → stuck at 0:00. Cached heads and already-finished disk files
    /// survive; only the in-flight background downloads stop.
    func suspendResultDownloads() {
        for (_, task) in resultPrefetchTasks { task.cancel() }
        resultPrefetchTasks.removeAll()
    }

    /// Wipes the top-10 prefetch state — call when the user submits a new search.
    /// Also evicts on-disk stream-cache files belonging to prefetched-but-unplayed videos
    /// (the currently-playing track's file is preserved by ID).
    public func clearResultPrefetch() {
        for (_, task) in resultPrefetchTasks { task.cancel() }
        resultPrefetchTasks.removeAll()
        let staleIds = resultChunks.keys.filter { $0 != currentVideoId }
        resultChunks.removeAll()
        prefetchedResultIds = []
        if !staleIds.isEmpty {
            var keep: Set<String> = []
            if let cur = currentVideoId { keep.insert(cur) }
            // Also keep neighbor IDs — those were prefetched specifically for next/prev.
            for id in neighborChunks.keys { keep.insert(id) }
            YouTubeDownloader.shared.clearStreamCache(keepingVideoIds: keep)
        }
    }

    /// Per-result prefetch worker (non-blocking path). Layer 1: first ~10s into memory.
    /// Layer 2: full-file disk download so a subsequent Play taps the cached path in
    /// `YouTubeSearchView.streamVideo`.
    private func prefetchResultItem(videoId: String, preferredInstance: String) async {
        await fetchFirstChunk(videoId: videoId, preferredInstance: preferredInstance)
        guard !Task.isCancelled else { return }
        await downloadFullFile(videoId: videoId)
    }

    /// Layer 1: resolve the stream URL and pull the first ~10s (≤256KB Range request) into
    /// memory. 256KB covers 10s of even 256kbps M4A audio. Idempotent — no-ops if the head is
    /// already cached or the full file is already on disk.
    private func fetchFirstChunk(videoId: String, preferredInstance: String) async {
        if resultChunks[videoId] != nil { return }
        if YouTubeDownloader.cachedPath(for: videoId) != nil { return }

        guard let url = await InvidiousClient.shared.streamURL(
            for: videoId, preferredInstance: preferredInstance
        ) else { return }
        if Task.isCancelled { return }

        var req = URLRequest(url: url)
        req.setValue("bytes=0-262143", forHTTPHeaderField: "Range")
        if let (data, _) = try? await session.data(for: req), !Task.isCancelled {
            resultChunks[videoId] = data
            prefetchedResultIds = Array(resultChunks.keys)
        }
    }

    /// Layer 2: full-file disk download. This is what actually makes Play instant since
    /// `streamVideo` checks the disk cache before any network round-trip.
    private func downloadFullFile(videoId: String) async {
        if YouTubeDownloader.cachedPath(for: videoId) != nil { return }
        if Task.isCancelled { return }
        _ = await YouTubeDownloader.shared.downloadForStream(videoId: videoId, onProgress: { _ in })
    }

    // MARK: - Internal pipeline

    /// Tears down the in-flight timer + current-track pointer state. Does NOT touch
    /// `playedChunks` — those are session-permanent per user requirement.
    private func cancelCurrentTimer() {
        chunkTimer?.cancel()
        chunkTimer = nil
        currentStreamURL = nil
        currentDurationSec = 0
        currentVideoId = nil
        loadedChunkIndices = []
    }

    /// Schedule a specific chunk to download after `delay` seconds. Captures the track
    /// identity so a stale timer fired for a previous track no-ops via the videoId check.
    private func scheduleChunkAt(index: Int, delay: Double, videoId: String,
                                  contentLength: Int64, totalChunks: Int) {
        chunkTimer?.cancel()
        chunkTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            // Drop the work if the user moved on to a different track.
            guard self.currentVideoId == videoId else { return }

            await self.downloadChunk(index, videoId: videoId, contentLength: contentLength)
            self.scheduleNextMissingChunk(after: index, delay: 10.0, videoId: videoId,
                                           contentLength: contentLength, totalChunks: totalChunks)
        }
    }

    /// Finds the smallest chunk index > `after` that isn't cached for this track, then
    /// schedules it. Jumps over already-cached chunks so resumes don't stall on no-ops.
    private func scheduleNextMissingChunk(after: Int, delay: Double, videoId: String,
                                           contentLength: Int64, totalChunks: Int) {
        let cached = playedChunks[videoId] ?? [:]
        guard let next = (after + 1..<totalChunks).first(where: { cached[$0] == nil }) else {
            return
        }
        scheduleChunkAt(index: next, delay: delay, videoId: videoId,
                        contentLength: contentLength, totalChunks: totalChunks)
    }

    private func downloadChunk(_ index: Int, videoId: String, contentLength: Int64) async {
        // Skip if already cached or another task is fetching this index.
        let inFlight = chunksInFlight[videoId] ?? []
        if playedChunks[videoId]?[index] != nil || inFlight.contains(index) { return }

        // Need a stream URL and a known duration to compute byte ranges.
        guard let url = currentStreamURL,
              currentDurationSec > 0,
              currentVideoId == videoId else { return }

        chunksInFlight[videoId, default: []].insert(index)

        // Byte-range estimation: bytes/sec = contentLength / duration.
        // Approximation works for CBR audio (true for YouTube M4A 128/256 kbps streams).
        let bytesPerSecond = Double(contentLength) / Double(currentDurationSec)
        let startByte = Int64(Double(index * 10) * bytesPerSecond)
        let endByte = Swift.min(
            Int64(Double((index + 1) * 10) * bytesPerSecond) - 1,
            contentLength - 1
        )
        guard startByte < contentLength, startByte <= endByte else {
            chunksInFlight[videoId]?.remove(index)
            return
        }

        var req = URLRequest(url: url)
        req.setValue("bytes=\(startByte)-\(endByte)", forHTTPHeaderField: "Range")
        do {
            let (data, _) = try await session.data(for: req)
            playedChunks[videoId, default: [:]][index] = data
            // Only refresh the observable index list if we're still on this track.
            if currentVideoId == videoId {
                loadedChunkIndices = (playedChunks[videoId] ?? [:]).keys.sorted()
            }
        } catch {
            // Range request failed — fine, AVPlayer is still streaming the same URL.
        }
        chunksInFlight[videoId]?.remove(index)
    }

    /// Two-layer prefetch:
    ///  1. Memory: HTTP Range request for first ~10s of the audio. Stored in `neighborChunks`
    ///     so the pipeline's "first 10s of neighbor" state is satisfied per the spec.
    ///  2. Disk: full-file download via `YouTubeDownloader.downloadForStream`. This is what
    ///     actually accelerates Next/Prev playback because `YouTubeSearchView.streamVideo`
    ///     checks the disk cache first and plays instantly when found.
    private func prefetchNeighbor(id: String, url: URL) async {
        // Layer 1: first-10s memory prefetch. Use a fixed 256KB ceiling — enough to cover
        // 10s of even 256kbps M4A audio without a HEAD round-trip.
        var req = URLRequest(url: url)
        req.setValue("bytes=0-262143", forHTTPHeaderField: "Range")
        if let (data, _) = try? await session.data(for: req), !Task.isCancelled {
            neighborChunks[id] = data
            prefetchedNeighborIds = Array(neighborChunks.keys)
        }

        guard !Task.isCancelled else { return }

        // Layer 2: warm the on-disk StreamCache so the next/prev tap hits a local file.
        _ = await YouTubeDownloader.shared.downloadForStream(videoId: id, onProgress: { _ in })
    }

    private func fetchContentLength(_ url: URL) async -> Int64? {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        if let (_, resp) = try? await session.data(for: req),
           let http = resp as? HTTPURLResponse,
           let cl = http.value(forHTTPHeaderField: "Content-Length"),
           let len = Int64(cl) {
            return len
        }
        // Some Invidious-proxied URLs strip Content-Length on HEAD — fall back to a
        // GET request with a zero-byte Range header to discover the total size.
        var rangeReq = URLRequest(url: url)
        rangeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, resp2) = try? await session.data(for: rangeReq),
              let http2 = resp2 as? HTTPURLResponse else { return nil }
        // Content-Range looks like "bytes 0-0/1234567" — total is after the slash.
        if let cr = http2.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/"),
           let total = Int64(cr[cr.index(after: slash)...]) {
            return total
        }
        return nil
    }
}
