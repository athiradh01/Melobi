import Foundation
import Observation

@MainActor
@Observable
public final class YouTubeDownloader {
    public static let shared = YouTubeDownloader()

    public struct DownloadResult: Equatable {
        public let audioPath: String
        public let thumbnailPath: String?
        /// YouTube title with the trailing `[videoID]` suffix stripped.
        public let suggestedTitle: String
    }

    public enum Status: Equatable {
        case idle
        case checkingBinary
        case downloadingBinary(progress: Double)
        case extracting(title: String?, progress: Double)
        case finished(result: DownloadResult)
        case failed(message: String)
    }

    public enum Format: String, CaseIterable, Identifiable {
        case m4a = "bestaudio[ext=m4a]/bestaudio"
        case mp3 = "bestaudio/best"

        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .m4a: return "M4A (AAC, lossy)"
            case .mp3: return "MP3 (re-encoded)"
            }
        }
        public var fileExtension: String {
            switch self {
            case .m4a: return "m4a"
            case .mp3: return "mp3"
            }
        }
    }

    public private(set) var status: Status = .idle
    public private(set) var isBinaryInstalled: Bool = false
    public private(set) var binaryVersion: String? = nil
    public private(set) var recentLog: [String] = []

    private static let releaseURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
    private var runningProcess: Process?

    private init() {
        refreshBinaryState()
    }

    // MARK: - Paths

    public static var supportDir: URL {
        AppDatabase.shared.dataDirectory ?? AppDatabase.resolveDataDirectory()
    }

    public static var binaryURL: URL {
        supportDir.appendingPathComponent("yt-dlp_macos")
    }

    public static var defaultDownloadsDir: URL {
        let dir = supportDir.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Binary management

    public func refreshBinaryState() {
        let url = Self.binaryURL
        let exists = FileManager.default.isExecutableFile(atPath: url.path)
        isBinaryInstalled = exists
        if exists {
            Task { await readVersion() }
        } else {
            binaryVersion = nil
        }
    }

    private func readVersion() async {
        let binary = Self.binaryURL
        let version: String? = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = binary
                proc.arguments = ["--version"]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = Pipe()
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    let out = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    cont.resume(returning: (out?.isEmpty == false) ? out : nil)
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }
        binaryVersion = version
    }

    @discardableResult
    public func ensureBinary() async -> Bool {
        if FileManager.default.isExecutableFile(atPath: Self.binaryURL.path) {
            isBinaryInstalled = true
            return true
        }
        return await downloadBinary()
    }

    public func downloadBinary() async -> Bool {
        status = .downloadingBinary(progress: 0)
        appendLog("Fetching yt-dlp binary from GitHub releases…")

        let dest = Self.binaryURL
        try? FileManager.default.removeItem(at: dest)

        do {
            let (asyncBytes, response) = try await URLSession.shared.bytes(from: Self.releaseURL)
            let total = (response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Length")
                .flatMap { Int64($0) } ?? 0

            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("yt-dlp_macos_download")
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tmp)
            var received: Int64 = 0
            var chunk = Data()
            chunk.reserveCapacity(256 * 1024)

            for try await byte in asyncBytes {
                chunk.append(byte)
                received += 1
                if chunk.count >= 256 * 1024 {
                    handle.write(chunk)
                    chunk.removeAll(keepingCapacity: true)
                    if total > 0 {
                        let progress = Double(received) / Double(total)
                        status = .downloadingBinary(progress: progress)
                    }
                }
            }
            if !chunk.isEmpty { handle.write(chunk) }
            try handle.close()

            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tmp, to: dest)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o755)],
                ofItemAtPath: dest.path
            )
            isBinaryInstalled = true
            appendLog("Installed yt-dlp at \(dest.path)")
            status = .idle
            await readVersion()
            return true
        } catch {
            appendLog("Binary download failed: \(error.localizedDescription)")
            status = .failed(message: error.localizedDescription)
            isBinaryInstalled = false
            return false
        }
    }

    // MARK: - Extraction

    public func cancel() {
        runningProcess?.terminate()
        runningProcess = nil
        status = .idle
    }

    /// Downloads the audio (and thumbnail) from a YouTube URL.
    /// Returns a DownloadResult on success; the view handles library import.
    @discardableResult
    public func download(youtubeURL: String, format: Format, into folder: URL) async -> DownloadResult? {
        guard let normalizedURL = validateAndNormalize(youtubeURL) else {
            status = .failed(message: "Invalid YouTube URL")
            appendLog("Invalid YouTube URL: \(youtubeURL)")
            return nil
        }

        if !FileManager.default.isExecutableFile(atPath: Self.binaryURL.path) {
            appendLog("yt-dlp binary not present — fetching first…")
            guard await ensureBinary() else { return nil }
        }

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        status = .extracting(title: nil, progress: 0)
        appendLog("Starting download: \(normalizedURL)")

        let outputTemplate = folder.appendingPathComponent("%(title).200B [%(id)s].%(ext)s").path

        var args: [String] = [
            "--no-playlist",
            "--newline",
            "--no-warnings",
            "--no-mtime",
            "--write-thumbnail",
            "-f", format.rawValue,
            "-o", outputTemplate,
            "--print", "after_move:filepath",
            normalizedURL
        ]

        if format == .mp3 {
            args.insert(contentsOf: ["-x", "--audio-format", "mp3", "--audio-quality", "0"], at: 0)
        }

        let binary = Self.binaryURL
        let pathBox = PathBox()

        let audioPath: String? = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let proc = Process()
            proc.executableURL = binary
            proc.arguments = args

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                for line in text.split(separator: "\n") {
                    let trimmed = String(line).trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty { continue }
                    if trimmed.hasPrefix("/") && FileManager.default.fileExists(atPath: trimmed) {
                        pathBox.set(trimmed)
                    }
                    Task { @MainActor in
                        YouTubeDownloader.shared.handleProgressLine(trimmed)
                    }
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                for line in text.split(separator: "\n") {
                    let trimmed = String(line).trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty { continue }
                    Task { @MainActor in YouTubeDownloader.shared.appendLog(trimmed) }
                }
            }

            proc.terminationHandler = { p in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                let captured = pathBox.get()
                let exitCode = p.terminationStatus

                Task { @MainActor in
                    YouTubeDownloader.shared.runningProcess = nil
                    if exitCode == 0, let path = captured {
                        YouTubeDownloader.shared.appendLog("Audio saved: \(path)")
                        continuation.resume(returning: path)
                    } else {
                        let msg = exitCode == 0
                            ? "Download completed but output path missing"
                            : "yt-dlp exited with code \(exitCode)"
                        YouTubeDownloader.shared.status = .failed(message: msg)
                        YouTubeDownloader.shared.appendLog(msg)
                        continuation.resume(returning: nil)
                    }
                }
            }

            do {
                self.runningProcess = proc
                try proc.run()
            } catch {
                self.runningProcess = nil
                self.status = .failed(message: error.localizedDescription)
                self.appendLog("Failed to launch yt-dlp: \(error.localizedDescription)")
                continuation.resume(returning: nil)
            }
        }

        guard let path = audioPath else { return nil }

        let thumbnail = probeForThumbnail(audioPath: path)
        let title = cleanedTitle(fromPath: path)
        let result = DownloadResult(audioPath: path, thumbnailPath: thumbnail, suggestedTitle: title)
        status = .finished(result: result)
        appendLog("Download finished: \(path)")
        return result
    }

    /// Looks for a thumbnail saved by yt-dlp next to the audio file.
    private func probeForThumbnail(audioPath: String) -> String? {
        let base = (audioPath as NSString).deletingPathExtension
        for ext in ["jpg", "jpeg", "webp", "png"] {
            let candidate = base + "." + ext
            if FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Strips the trailing ` [videoID]` suffix that yt-dlp appends to filenames.
    private func cleanedTitle(fromPath path: String) -> String {
        var name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        // Strip trailing " [xxxxxxxxxxx]" (11-char YouTube ID)
        if let range = name.range(of: #"\s\[[A-Za-z0-9_-]{6,15}\]$"#, options: .regularExpression) {
            name.removeSubrange(range)
        }
        return name
    }

    /// Thread-safe single-value box for capturing the output path from
    /// pipe handlers that may fire on arbitrary queues.
    private final class PathBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func set(_ v: String) { lock.lock(); value = v; lock.unlock() }
        func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
    }

    // MARK: - Helpers

    private func handleProgressLine(_ line: String) {
        // Capture title once we see [download] Destination: lines
        if line.hasPrefix("[download] Destination:") {
            let title = (line as NSString).lastPathComponent
                .replacingOccurrences(of: ".m4a", with: "")
                .replacingOccurrences(of: ".mp3", with: "")
                .replacingOccurrences(of: ".webm", with: "")
            status = .extracting(title: title, progress: progressValue())
        }

        // [download]  42.3% of 5.42MiB at 1.10MiB/s ETA 00:02
        if line.hasPrefix("[download]"), let pctRange = line.range(of: #"\d+(\.\d+)?%"#, options: .regularExpression) {
            let pctText = String(line[pctRange]).replacingOccurrences(of: "%", with: "")
            if let pct = Double(pctText) {
                let current = currentTitle()
                status = .extracting(title: current, progress: pct / 100.0)
                return
            }
        }

        appendLog(line)
    }

    private func progressValue() -> Double {
        if case .extracting(_, let p) = status { return p }
        return 0
    }

    private func currentTitle() -> String? {
        if case .extracting(let title, _) = status { return title }
        return nil
    }

    private func appendLog(_ line: String) {
        recentLog.append(line)
        if recentLog.count > 200 { recentLog.removeFirst(recentLog.count - 200) }
    }

    private func validateAndNormalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host?.lowercased() else { return nil }
        let allowedHosts: Set<String> = [
            "youtube.com", "www.youtube.com", "m.youtube.com",
            "youtu.be", "music.youtube.com"
        ]
        guard allowedHosts.contains(host) else { return nil }
        return trimmed
    }

    public func resetStatus() {
        status = .idle
    }

    // MARK: - Stream cache utilities

    /// Returns the path of a cached audio file for `videoId`, or nil if not cached.
    public static func cachedPath(for videoId: String) -> String? {
        let cacheDir = supportDir.appendingPathComponent("StreamCache", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil))?
            .first(where: {
                let ext = $0.pathExtension.lowercased()
                return $0.lastPathComponent.contains(videoId)
                    && (ext == "m4a" || ext == "mp3" || ext == "webm" || ext == "ogg" || ext == "opus")
            })?.path
    }

    /// Deletes all files in the StreamCache folder (called when the user leaves the YouTube tab).
    public func clearStreamCache() {
        let cacheDir = Self.supportDir.appendingPathComponent("StreamCache", isDirectory: true)
        try? FileManager.default.removeItem(at: cacheDir)
    }

    /// Deletes every cached stream file EXCEPT those belonging to the given video IDs.
    /// Used when a new search invalidates the previous top-10 prefetch but the currently
    /// playing track's file must survive (AVPlayer holds an open handle to it).
    public func clearStreamCache(keepingVideoIds keep: Set<String>) {
        let cacheDir = Self.supportDir.appendingPathComponent("StreamCache", isDirectory: true)
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) else { return }
        for url in entries {
            let name = url.lastPathComponent
            // Filenames embed the videoId — keep when any preserved ID is a substring match.
            if !keep.contains(where: { name.contains($0) }) {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: - Stream to local cache

    /// Downloads audio to a StreamCache folder without touching `status`.
    /// Returns the local file path on success, nil on failure.
    /// Reports download progress 0–1 via `onProgress`.
    public func downloadForStream(
        videoId: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> String? {
        let youtubeURL = "https://www.youtube.com/watch?v=\(videoId)"
        let cacheDir = Self.supportDir.appendingPathComponent("StreamCache", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        // Return cached file when already downloaded
        if let cached = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
            .first(where: {
                let ext = $0.pathExtension.lowercased()
                return $0.lastPathComponent.contains(videoId)
                    && (ext == "m4a" || ext == "mp3" || ext == "webm" || ext == "ogg" || ext == "opus")
            }) {
            onProgress(1.0)
            return cached.path
        }

        if !fm.isExecutableFile(atPath: Self.binaryURL.path) {
            guard await ensureBinary() else { return nil }
        }

        let outputTemplate = cacheDir.appendingPathComponent("%(title).100B [%(id)s].%(ext)s").path
        let binary = Self.binaryURL
        let pathBox = PathBox()

        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let proc = Process()
            proc.executableURL = binary
            proc.arguments = [
                "--no-playlist", "--newline", "--no-warnings", "--no-mtime",
                "-f", "bestaudio[ext=m4a]/bestaudio[acodec=aac]/bestaudio",
                "-o", outputTemplate,
                "--print", "after_move:filepath",
                youtubeURL
            ]
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                for line in text.split(separator: "\n") {
                    let trimmed = String(line).trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty { continue }
                    if trimmed.hasPrefix("/") && FileManager.default.fileExists(atPath: trimmed) {
                        pathBox.set(trimmed)
                    }
                    if trimmed.hasPrefix("[download]"),
                       let range = trimmed.range(of: #"\d+(\.\d+)?%"#, options: .regularExpression) {
                        let pctText = String(trimmed[range]).replacingOccurrences(of: "%", with: "")
                        if let pct = Double(pctText) { onProgress(pct / 100.0) }
                    }
                }
            }

            proc.terminationHandler = { p in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: p.terminationStatus == 0 ? pathBox.get() : nil)
            }

            do { try proc.run() } catch { cont.resume(returning: nil) }
        }
    }

    // MARK: - Stream URL extraction (fast path, ~10-15s)

    /// Runs yt-dlp -g to get a direct CDN stream URL without downloading.
    /// AVPlayer plays it directly — no local file needed.
    public func extractStreamURL(videoId: String) async -> URL? {
        let youtubeURL = "https://www.youtube.com/watch?v=\(videoId)"
        if !FileManager.default.isExecutableFile(atPath: Self.binaryURL.path) {
            guard await ensureBinary() else { return nil }
        }
        let binary = Self.binaryURL
        return await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            let proc = Process()
            proc.executableURL = binary
            proc.arguments = [
                "--no-playlist", "--no-warnings",
                "-f", "bestaudio[ext=m4a]/bestaudio[acodec=aac]/bestaudio",
                "-g",
                youtubeURL
            ]
            let stdoutPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = Pipe()
            proc.terminationHandler = { _ in
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8) ?? ""
                let firstLine = text.components(separatedBy: .newlines)
                    .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                let url = firstLine.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                cont.resume(returning: url)
            }
            do { try proc.run() } catch { cont.resume(returning: nil) }
        }
    }
}
