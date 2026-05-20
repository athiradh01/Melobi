import SwiftUI
import AppKit
import GRDB

struct YouTubeSearchView: View {
    @Environment(\.colorScheme) var colorScheme
    @State private var settings = YouTubeSettings.shared
    @State private var downloader = YouTubeDownloader.shared
    @State private var engine = AudioEngine.shared
    @State private var library = LibraryStore.shared
    @State private var ytState = YouTubePlayerState.shared

    @State private var query: String = ""
    @State private var results: [InvidiousVideo] = []
    @State private var isSearching = false
    @State private var searchError: String? = nil
    @State private var usedInstance: String? = nil

    @State private var downloadingVideoId: String? = nil

    /// Tracks which video has its quality picker popover open.
    @State private var qualityPickerVideoId: String? = nil

    /// Monotonic token bumped on every `streamVideo` call. A load that returns from an
    /// `await` whose token no longer matches has been superseded by a newer tap and bails
    /// without touching playback — this is what lets a new song selection always win
    /// instead of being dropped by a still-resolving previous one.
    @State private var loadGeneration: Int = 0

    @State private var trendingResults: [InvidiousVideo] = []
    @State private var isLoadingTrending = false

    // Search suggestions dropdown state.
    @FocusState private var isSearchFocused: Bool
    @State private var suggestions: [String] = []

    /// Popular seed queries shown as suggestions when the user has no search history yet.
    private static let popularQueries: [String] = [
        "Taylor Swift", "The Weeknd", "Billie Eilish", "Drake",
        "Kendrick Lamar", "Arctic Monkeys", "lo-fi hip hop",
        "jazz piano", "synthwave", "K-pop hits"
    ]

    let db: DatabasePool

    private var t: Theme { Theme(scheme: colorScheme) }

    private var navList: [InvidiousVideo] { results.isEmpty ? trendingResults : results }

    /// Instance to try FIRST when resolving streams. Search records which instance actually
    /// answered in `usedInstance`; preferring it avoids re-timing-out (~10s) on a configured
    /// instance that search already found to be unavailable.
    private var resolveInstance: String { usedInstance ?? settings.invidiousInstance }

    private var currentIndex: Int? {
        guard let v = ytState.currentVideo else { return nil }
        return navList.firstIndex(where: { $0.videoId == v.videoId })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                searchBar
                if isSearchFocused && !suggestions.isEmpty {
                    suggestionsDropdown
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 14)

            if let err = searchError {
                errorBanner(err)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 12)
            }

            if results.isEmpty && !isSearching {
                if trendingResults.isEmpty && !isLoadingTrending {
                    emptyState
                } else {
                    trendingSection
                }
            } else {
                resultsSection
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await loadTrending() }
        .onAppear {
            registerCallbacks()
            updateSuggestions()
        }
        .onChange(of: query) { _, _ in updateSuggestions() }
        .onChange(of: isSearchFocused) { _, focused in
            if focused { updateSuggestions() }
        }
        .onDisappear {
            ChunkedStreamer.shared.cancel()
            downloader.clearStreamCache()
            ytState.clear()
            engine.stop()
        }
    }

    // MARK: - Search bar

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(isSearchFocused ? t.primary : t.onSurfaceVariant)

                TextField("Search YouTube…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(t.onSurface)
                    .focused($isSearchFocused)
                    .onSubmit {
                        isSearchFocused = false
                        Task { await runSearch() }
                    }

                if isSearching {
                    ProgressView().controlSize(.small)
                } else if !query.isEmpty || isSearchFocused {
                    // Cancel/clear button — visible whenever there's text OR the field is focused
                    // (matches the "active state shows X" requirement).
                    Button {
                        query = ""; results = []; searchError = nil; usedInstance = nil
                        isSearchFocused = false
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(t.outlineVariant)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    isSearchFocused = false
                    Task { await runSearch() }
                } label: {
                    Text("Search")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(query.isEmpty ? t.surfaceContainerHigh : t.primary)
                        .foregroundStyle(query.isEmpty ? t.onSurfaceVariant : t.onPrimary)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(query.isEmpty || isSearching)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(t.surfaceContainer)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSearchFocused ? t.primary.opacity(0.4) : Color.clear, lineWidth: 1)
            )

            if let used = usedInstance, used != settings.invidiousInstance {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10))
                    Text("Preferred instance unavailable — using \(used)").font(.system(size: 11))
                }
                .foregroundStyle(t.onSurfaceVariant)
                .padding(.leading, 4)
            }
        }
    }

    // MARK: - Suggestions dropdown

    private var suggestionsDropdown: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(query.isEmpty ? "Popular Recommendations" : "Suggestions")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(t.onSurfaceVariant)
                    .tracking(0.4)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)

            ForEach(Array(suggestions.enumerated()), id: \.offset) { idx, s in
                Button {
                    query = s
                    isSearchFocused = false
                    Task { await runSearch() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isFromHistory(s) ? "clock.arrow.circlepath" : "sparkles")
                            .font(.system(size: 11))
                            .foregroundStyle(t.outlineVariant)
                            .frame(width: 14)
                        Text(s)
                            .font(.system(size: 13))
                            .foregroundStyle(t.onSurface)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 10))
                            .foregroundStyle(t.outlineVariant.opacity(0.6))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if idx < suggestions.count - 1 {
                    Divider().padding(.horizontal, 14).opacity(0.3)
                }
            }
        }
        .padding(.bottom, 8)
        .background(t.surfaceContainer)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(t.outlineVariant.opacity(0.2), lineWidth: 1)
        )
    }

    // MARK: - Suggestion ranking (fuzzy match against history + popular seeds)

    private func updateSuggestions() {
        let history = UserDefaults.standard.stringArray(forKey: "youtube.searchHistory") ?? []
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()

        if q.isEmpty {
            // No query: show recent searches first, fall back to popular seeds.
            var seen = Set<String>()
            var combined: [String] = []
            for h in history.prefix(6) where seen.insert(h.lowercased()).inserted {
                combined.append(h)
            }
            for p in Self.popularQueries where combined.count < 8 && seen.insert(p.lowercased()).inserted {
                combined.append(p)
            }
            suggestions = combined
            return
        }

        // Pool = history + popular, deduplicated.
        var pool: [String] = []
        var seenPool = Set<String>()
        for s in history + Self.popularQueries where seenPool.insert(s.lowercased()).inserted {
            pool.append(s)
        }

        // Score: 0 = prefix match (best), 1 = substring, 2+d = fuzzy with edit distance.
        // Wider tolerance for longer queries since typos are likelier in long strings.
        let tolerance = Swift.max(2, q.count / 3)
        let scored: [(String, Int)] = pool.compactMap { item in
            let lower = item.lowercased()
            if lower.hasPrefix(q) { return (item, 0) }
            if lower.contains(q) { return (item, 1) }
            let d = Self.levenshtein(lower, q)
            if d <= tolerance { return (item, 2 + d) }
            return nil
        }
        suggestions = scored
            .sorted { $0.1 < $1.1 }
            .prefix(6)
            .map { $0.0 }
    }

    private func isFromHistory(_ s: String) -> Bool {
        let history = UserDefaults.standard.stringArray(forKey: "youtube.searchHistory") ?? []
        return history.contains(where: { $0.lowercased() == s.lowercased() })
    }

    /// Standard Levenshtein edit distance — used to spell-correct against history/popular pool.
    /// O(|a|·|b|) time, O(|b|) space via rolling row.
    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }
        var prev = Array(0...bChars.count)
        var curr = [Int](repeating: 0, count: bChars.count + 1)
        for i in 1...aChars.count {
            curr[0] = i
            for j in 1...bChars.count {
                let cost = aChars[i-1] == bChars[j-1] ? 0 : 1
                curr[j] = Swift.min(Swift.min(prev[j] + 1, curr[j-1] + 1), prev[j-1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[bChars.count]
    }

    // MARK: - Results list

    private var resultsSection: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(results) { video in
                    VideoResultRow(
                        video: video,
                        isPlaying: isCurrentlyPlaying(video),
                        isDownloading: downloadingVideoId == video.videoId,
                        isQualityPickerOpen: Binding(
                            get: { qualityPickerVideoId == video.videoId },
                            set: { qualityPickerVideoId = $0 ? video.videoId : nil }
                        ),
                        onPlay: { Task { await streamVideo(video) } },
                        onSave: { qualityPickerVideoId = video.videoId },
                        onSelectQuality: { format in
                            qualityPickerVideoId = nil
                            let router = YouTubeTabRouter.shared
                            router.pendingFormat = format
                            router.pendingURL = video.youtubeURL
                        }
                    )
                }
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 120)
        }
    }

    // MARK: - Trending section

    private var trendingSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isLoadingTrending {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Loading recommendations…")
                            .font(.system(size: 13))
                            .foregroundStyle(t.onSurfaceVariant)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 32)
                } else {
                    Text("Recommended for You")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.onSurfaceVariant)
                        .tracking(0.4)
                        .padding(.horizontal, 32)

                    LazyVStack(spacing: 2) {
                        ForEach(trendingResults) { video in
                            VideoResultRow(
                                video: video,
                                isPlaying: isCurrentlyPlaying(video),
                                isDownloading: downloadingVideoId == video.videoId,
                                isQualityPickerOpen: Binding(
                                    get: { qualityPickerVideoId == video.videoId },
                                    set: { qualityPickerVideoId = $0 ? video.videoId : nil }
                                ),
                                onPlay: { Task { await streamVideo(video) } },
                                onSave: { qualityPickerVideoId = video.videoId },
                                onSelectQuality: { format in
                                    qualityPickerVideoId = nil
                                    let router = YouTubeTabRouter.shared
                                    router.pendingFormat = format
                                    router.pendingURL = video.youtubeURL
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 32)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(t.outlineVariant)
            Text("Search for songs, artists, or albums")
                .font(.system(size: 14))
                .foregroundStyle(t.onSurfaceVariant)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.system(size: 12)).foregroundStyle(t.onSurface)
            Spacer()
            Button { searchError = nil } label: {
                Image(systemName: "xmark").foregroundStyle(t.outlineVariant)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color.orange.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Navigation callbacks (registered with shared state)

    private func registerCallbacks() {
        ytState.onPrev = { playPrev() }
        ytState.onNext = { playNext() }
        ytState.onDismiss = {
            engine.stop()
            ytState.clear()
        }
    }

    private func updateNavState(for video: InvidiousVideo) {
        ytState.hasPrev = (navList.firstIndex(where: { $0.videoId == video.videoId }) ?? 0) > 0
        ytState.hasNext = (navList.firstIndex(where: { $0.videoId == video.videoId }) ?? -1) + 1 < navList.count
    }

    private func playNext() {
        guard let idx = currentIndex, idx + 1 < navList.count else { return }
        Task { await streamVideo(navList[idx + 1]) }
    }

    private func playPrev() {
        guard let idx = currentIndex, idx > 0 else { return }
        Task { await streamVideo(navList[idx - 1]) }
    }

    // MARK: - Actions

    private func loadTrending() async {
        guard trendingResults.isEmpty else { return }
        isLoadingTrending = true

        let artists = topPlayedArtists(limit: 5)
        let history = Array((UserDefaults.standard.stringArray(forKey: "youtube.searchHistory") ?? []).prefix(3))

        var queries: [String] = []
        for a in artists { queries.append(a) }
        for h in history where !queries.contains(where: { $0.lowercased() == h.lowercased() }) {
            queries.append(h)
        }

        if !queries.isEmpty {
            let recs = await InvidiousClient.shared.recommendations(
                from: queries, preferredInstance: settings.invidiousInstance
            )
            trendingResults = Self.enforceAdjacencyRule(recs)
        }

        if trendingResults.isEmpty {
            let raw = await InvidiousClient.shared.trending(preferredInstance: settings.invidiousInstance)
            trendingResults = Self.enforceAdjacencyRule(raw)
        }

        isLoadingTrending = false

        // Page-load prefetch: first 10s of the top 10 displayed recommendations.
        if !trendingResults.isEmpty {
            ChunkedStreamer.shared.prefetchResults(trendingResults, preferredInstance: settings.invidiousInstance)
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        isSearching = true
        searchError = nil
        usedInstance = nil
        // Wipe the previous top-10 prefetch immediately on search submit — the user's
        // request explicitly says "delete the previously downloaded 10-second segments".
        ChunkedStreamer.shared.clearResultPrefetch()
        do {
            let (found, instance) = try await InvidiousClient.shared.search(
                query: q, preferredInstance: settings.invidiousInstance
            )
            let rebalanced = Self.enforceAdjacencyRule(found)
            usedInstance = instance
            if rebalanced.isEmpty {
                results = rebalanced
                searchError = "No results found. Try a different search."
            } else {
                saveToHistory(q)
                // Download the first ~10s of the top 10 results BEFORE revealing the list, so
                // the moment it appears, tapping Play on any visible track starts instantly.
                // `resolveInstance` is now set (usedInstance = instance above) so this hits the
                // instance that actually answered the search.
                await ChunkedStreamer.shared.prefetchResultsBlocking(rebalanced, preferredInstance: resolveInstance)
                results = rebalanced
            }
        } catch {
            searchError = "All search servers failed. Check connection or try a different instance in Settings → YouTube."
        }
        isSearching = false
    }

    /// Enforces the adjacency rule: at most two consecutive videos with the same (case-
    /// insensitive) title. A third+ same-title video must be separated by a song with a
    /// **different title AND different author**. Greedy rebalance:
    ///   - Walk a working pool; pick the first item that doesn't violate the rule given
    ///     the current tail of the output.
    ///   - When the last two output entries already share a title, search the pool for a
    ///     valid separator. Fall back to "next available" if no separator exists (e.g.
    ///     entire result set is the same song re-uploaded by the same author).
    static func enforceAdjacencyRule(_ videos: [InvidiousVideo]) -> [InvidiousVideo] {
        guard videos.count > 2 else { return videos }
        var pool = videos
        var result: [InvidiousVideo] = []
        result.reserveCapacity(videos.count)

        while !pool.isEmpty {
            let pickIdx: Int
            if result.count < 2 {
                pickIdx = 0
            } else {
                let last = result[result.count - 1]
                let secondLast = result[result.count - 2]
                let lastTitle = last.title.lowercased()
                let secondLastTitle = secondLast.title.lowercased()

                if lastTitle == secondLastTitle {
                    // Need a separator: different title AND different author from `last`.
                    let lastAuthor = last.author.lowercased()
                    if let idx = pool.firstIndex(where: {
                        $0.title.lowercased() != lastTitle && $0.author.lowercased() != lastAuthor
                    }) {
                        pickIdx = idx
                    } else {
                        // No valid separator left in the pool — degrade gracefully.
                        pickIdx = 0
                    }
                } else {
                    pickIdx = 0
                }
            }
            result.append(pool.remove(at: pickIdx))
        }
        return result
    }

    private func saveToHistory(_ query: String) {
        var history = UserDefaults.standard.stringArray(forKey: "youtube.searchHistory") ?? []
        history.removeAll { $0.lowercased() == query.lowercased() }
        history.insert(query, at: 0)
        UserDefaults.standard.set(Array(history.prefix(20)), forKey: "youtube.searchHistory")
    }

    /// Returns the top N artists ranked by **total accumulated play count** across all
    /// their tracks in the user's library. Falls back to library-size ranking when no
    /// plays have been recorded yet (fresh install) so new users still get personalized
    /// recommendations on first launch.
    private func topPlayedArtists(limit: Int = 5) -> [String] {
        // Only consider tracks that have actually been listened to (scrobble fires at 50%).
        let played = library.tracks.filter { $0.playCount > 0 && ($0.artist?.isEmpty == false) }
        if played.isEmpty {
            // Cold start — rank by track count per artist instead so we still have a signal.
            let grouped = Dictionary(grouping: library.tracks.compactMap(\.artist)) { $0.lowercased() }
            return grouped
                .sorted { $0.value.count > $1.value.count }
                .prefix(limit)
                .compactMap { $0.value.first }
        }

        // Group by lowercased artist so "Beatles"/"beatles" collapse, then sum playCount.
        let grouped = Dictionary(grouping: played) { ($0.artist ?? "").lowercased() }
        return grouped
            .map { (key, tracks) -> (artist: String, total: Int) in
                let total = tracks.reduce(0) { $0 + $1.playCount }
                return (artist: tracks[0].artist ?? key, total: total)
            }
            .sorted { $0.total > $1.total }
            .prefix(limit)
            .map { $0.artist }
    }

    private func streamVideo(_ video: InvidiousVideo) async {
        // Kill ALL background full-file downloads, not just this video's. 10 parallel
        // downloads through one free Invidious proxy starve the active stream's bandwidth —
        // that's what leaves playback stuck at 0:00. The active track owns the proxy now.
        ChunkedStreamer.shared.suspendResultDownloads()

        // Claim this load. Any earlier still-resolving load sees its token go stale at the
        // next checkpoint and bails, so tapping a new song always supersedes the old one
        // instead of being dropped by an `isLoading` guard.
        loadGeneration += 1
        let gen = loadGeneration

        ytState.currentVideo = video
        ytState.isLoading = true
        updateNavState(for: video)
        registerCallbacks()

        let artPath: String? = if let thumbURL = video.displayThumbnailURL {
            await InvidiousClient.shared.cacheArtwork(from: thumbURL)
        } else { nil }
        guard gen == loadGeneration else { return }

        // 1. Cached → instant. File is already on disk; skip the chunked pipeline since
        //    there's nothing to fetch incrementally — just warm up neighbors.
        if let cached = YouTubeDownloader.cachedPath(for: video.videoId) {
            ytState.isLoading = false
            loadAndPlay(fileURL: URL(fileURLWithPath: cached), video: video, artPath: artPath)
            Task { await refreshNeighbors(for: video) }
            return
        }

        // 2. Invidious direct CDN stream URL (~1-2s, no subprocess). Fast when the proxy is
        //    healthy, but free instances throttle/403 unpredictably — so a watchdog auto-falls
        //    back to yt-dlp if playback never advances past 0:00.
        if let invURL = await InvidiousClient.shared.streamURL(for: video.videoId, preferredInstance: resolveInstance) {
            guard gen == loadGeneration else { return }
            ytState.isLoading = false
            loadAndPlay(fileURL: invURL, video: video, artPath: artPath)
            startChunkPipeline(video: video, url: invURL)
            Task { await watchdogFallback(video: video, gen: gen, artPath: artPath) }
            return
        }
        guard gen == loadGeneration else { return }

        // 3. yt-dlp -g → stream directly (fallback, ~10-15s). The returned URL is also a
        //    YouTube CDN URL, so the chunked pipeline still works.
        if let streamURL = await downloader.extractStreamURL(videoId: video.videoId) {
            guard gen == loadGeneration else { return }
            ytState.isLoading = false
            loadAndPlay(fileURL: streamURL, video: video, artPath: artPath)
            startChunkPipeline(video: video, url: streamURL)
            return
        }
        guard gen == loadGeneration else { return }

        // 4. Fallback: full download. Local file = no chunk pipeline needed, but still
        //    refresh neighbors so the next tap is instant.
        guard let path = await downloader.downloadForStream(videoId: video.videoId, onProgress: { _ in }) else {
            if gen == loadGeneration {
                ytState.isLoading = false
                ytState.currentVideo = nil
            }
            return
        }
        guard gen == loadGeneration else { return }
        ytState.isLoading = false
        loadAndPlay(fileURL: URL(fileURLWithPath: path), video: video, artPath: artPath)
        Task { await refreshNeighbors(for: video) }
    }

    /// Watchdog for the Invidious proxy path. If, ~5s after starting, the track is still the
    /// current one but playback hasn't advanced (proxy stalled / item failed), re-resolve a
    /// playable URL via yt-dlp `-g` — a direct CDN URL valid for THIS machine's IP — and, if
    /// that also fails, a full local download. yt-dlp output is reliable where the free
    /// Invidious proxy is not.
    private func watchdogFallback(video: InvidiousVideo, gen: Int, artPath: String?) async {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        // Still the active selection? Did it actually start?
        guard gen == loadGeneration,
              ytState.currentVideo?.videoId == video.videoId else { return }
        let stalled = engine.currentTime < 0.5 || engine.error != nil
        guard stalled else { return }

        ytState.isLoading = true
        engine.error = nil

        // yt-dlp -g: direct stream URL deciphered locally, bound to our IP.
        if let streamURL = await downloader.extractStreamURL(videoId: video.videoId) {
            guard gen == loadGeneration, ytState.currentVideo?.videoId == video.videoId else { return }
            ytState.isLoading = false
            loadAndPlay(fileURL: streamURL, video: video, artPath: artPath)
            startChunkPipeline(video: video, url: streamURL)
            return
        }
        guard gen == loadGeneration, ytState.currentVideo?.videoId == video.videoId else { return }

        // Last resort: full download, then play the local file.
        if let path = await downloader.downloadForStream(videoId: video.videoId, onProgress: { _ in }),
           gen == loadGeneration, ytState.currentVideo?.videoId == video.videoId {
            ytState.isLoading = false
            loadAndPlay(fileURL: URL(fileURLWithPath: path), video: video, artPath: artPath)
            Task { await refreshNeighbors(for: video) }
        } else if gen == loadGeneration {
            ytState.isLoading = false
        }
    }

    /// Kicks off both the rolling chunk simulation for the current track and the
    /// neighbor prefetch for prev/next. Runs in a detached Task so playback isn't gated.
    private func startChunkPipeline(video: InvidiousVideo, url: URL) {
        Task {
            await ChunkedStreamer.shared.start(
                videoId: video.videoId,
                streamURL: url,
                durationSec: video.lengthSeconds
            )
            await refreshNeighbors(for: video)
        }
    }

    /// Resolves the Invidious stream URLs for the prev/next queue tracks in parallel,
    /// then hands them to ChunkedStreamer for first-10s memory prefetch + disk warmup.
    private func refreshNeighbors(for video: InvidiousVideo) async {
        guard let idx = navList.firstIndex(where: { $0.videoId == video.videoId }) else {
            ChunkedStreamer.shared.setNeighbors(prevId: nil, prevURL: nil, nextId: nil, nextURL: nil)
            return
        }
        let prev: InvidiousVideo? = idx > 0 ? navList[idx - 1] : nil
        let next: InvidiousVideo? = idx + 1 < navList.count ? navList[idx + 1] : nil

        let instance = resolveInstance
        let prevTask: Task<URL?, Never> = Task {
            guard let v = prev else { return nil }
            return await InvidiousClient.shared.streamURL(for: v.videoId, preferredInstance: instance)
        }
        let nextTask: Task<URL?, Never> = Task {
            guard let v = next else { return nil }
            return await InvidiousClient.shared.streamURL(for: v.videoId, preferredInstance: instance)
        }

        let prevURL = await prevTask.value
        let nextURL = await nextTask.value

        ChunkedStreamer.shared.setNeighbors(
            prevId: prev?.videoId, prevURL: prevURL,
            nextId: next?.videoId, nextURL: nextURL
        )
    }

    private func loadAndPlay(fileURL: URL, video: InvidiousVideo, artPath: String?) {
        engine.loadStream(
            url: fileURL,
            title: video.title,
            artist: video.author,
            durationSeconds: video.lengthSeconds,
            artworkPath: artPath
        )
        engine.play()
        withAnimation(.easeInOut(duration: 0.3)) { engine.isNowPlayingViewActive = false }
    }

    private func downloadVideo(_ video: InvidiousVideo) async {
        guard downloadingVideoId == nil else { return }
        downloadingVideoId = video.videoId
        let result = await downloader.download(
            youtubeURL: video.youtubeURL,
            format: settings.preferredFormat,
            into: settings.downloadFolder
        )
        downloadingVideoId = nil
        if let result, settings.autoImportIntoLibrary,
           let artworkDir = AppDatabase.shared.artworkDirectory {
            library.importFolder(
                url: URL(fileURLWithPath: result.audioPath),
                db: db, artworkDir: artworkDir, as: .music
            )
        }
    }

    private func isCurrentlyPlaying(_ video: InvidiousVideo) -> Bool {
        ytState.currentVideo?.videoId == video.videoId && engine.isPlaying
    }
}

// MARK: - Video result row

private struct VideoResultRow: View {
    @Environment(\.colorScheme) var colorScheme
    let video: InvidiousVideo
    let isPlaying: Bool
    let isDownloading: Bool
    @Binding var isQualityPickerOpen: Bool
    let onPlay: () -> Void
    let onSave: () -> Void
    let onSelectQuality: (YouTubeDownloader.Format) -> Void

    private var t: Theme { Theme(scheme: colorScheme) }

    var body: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                AsyncImage(url: video.displayThumbnailURL) { phase in
                    switch phase {
                    case .success(let img): img.resizable().aspectRatio(contentMode: .fill)
                    case .failure: placeholderThumbnail
                    default: ZStack { t.surfaceContainerHigh; ProgressView().controlSize(.small) }
                    }
                }
                .frame(width: 120, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(video.durationString)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Color.black.opacity(0.72))
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .padding(5)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(video.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isPlaying ? t.primary : t.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)
                Text(video.author)
                    .font(.system(size: 11))
                    .foregroundStyle(t.onSurfaceVariant)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 7) {
                Button(action: onPlay) {
                    Group {
                        if isPlaying { Label("Playing", systemImage: "waveform") }
                        else { Label("Play", systemImage: "play.fill") }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(minWidth: 84)
                    .background(isPlaying ? t.primaryContainer : t.primary)
                    .foregroundStyle(isPlaying ? t.primary : t.onPrimary)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(action: onSave) {
                    Group {
                        if isDownloading {
                            HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Saving…") }
                        } else {
                            Label("Save", systemImage: "arrow.down.circle")
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(minWidth: 84)
                    .background(t.surfaceContainerHigh)
                    .foregroundStyle(t.onSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isDownloading)
                .popover(isPresented: $isQualityPickerOpen, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Download Quality")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(t.onSurfaceVariant)
                            .tracking(0.3)
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .padding(.bottom, 8)

                        ForEach(YouTubeDownloader.Format.allCases) { format in
                            Button {
                                onSelectQuality(format)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: format == .m4a ? "waveform" : "music.note")
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.primary)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(format == .m4a ? "M4A" : "MP3")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(t.onSurface)
                                        Text(format == .m4a ? "AAC · Best quality" : "Re-encoded · Universal")
                                            .font(.system(size: 10))
                                            .foregroundStyle(t.onSurfaceVariant)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(t.primary.opacity(0.6))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(Color.clear)
                            .onHover { hovering in
                                if hovering {
                                    NSCursor.pointingHand.push()
                                } else {
                                    NSCursor.pop()
                                }
                            }

                            if format == .m4a {
                                Divider().padding(.horizontal, 14).opacity(0.3)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                    .frame(width: 220)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(isPlaying ? t.primaryContainer.opacity(0.15) : t.surfaceContainerLow)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isPlaying ? t.primary.opacity(0.4) : Color.clear, lineWidth: 1)
        )
    }

    private var placeholderThumbnail: some View {
        ZStack {
            t.surfaceContainerHigh
            Image(systemName: "music.note.tv").font(.system(size: 22)).foregroundStyle(t.outlineVariant)
        }
    }
}
