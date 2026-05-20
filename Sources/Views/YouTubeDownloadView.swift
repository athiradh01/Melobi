import SwiftUI
import AppKit
import GRDB

enum YouTubeTab: String, CaseIterable {
    case search = "Search"
    case download = "Download Song"
}

/// Shared router that lets the search tab switch to the download tab with a pre-filled URL.
@MainActor
@Observable
final class YouTubeTabRouter {
    static let shared = YouTubeTabRouter()
    var pendingURL: String? = nil
    var pendingFormat: YouTubeDownloader.Format? = nil
    private init() {}
}

struct YouTubeDownloadView: View {
    @Environment(\.colorScheme) var colorScheme
    @State private var downloader = YouTubeDownloader.shared
    @State private var settings = YouTubeSettings.shared
    @State private var library = LibraryStore.shared
    @State private var activeTab: YouTubeTab = .search
    @State private var urlField: String = ""
    @State private var router = YouTubeTabRouter.shared
    @State private var showLog: Bool = false
    @State private var showEditSheet: Bool = false
    @State private var pendingResult: YouTubeDownloader.DownloadResult? = nil

    let db: DatabasePool

    private var t: Theme { Theme(scheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider().opacity(0.3)
            tabContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { downloader.refreshBinaryState() }
        .onChange(of: router.pendingURL) { _, newURL in
            guard let url = newURL else { return }
            urlField = url
            if let fmt = router.pendingFormat {
                settings.preferredFormat = fmt
            }
            withAnimation(.easeInOut(duration: 0.15)) { activeTab = .download }
            router.pendingURL = nil
            router.pendingFormat = nil
            Task { await startDownload() }
        }
        .sheet(isPresented: $showEditSheet) {
            if let result = pendingResult {
                TrackEditSheet(
                    filePath: result.audioPath,
                    suggestedTitle: result.suggestedTitle,
                    thumbnailPath: result.thumbnailPath,
                    db: db
                )
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(YouTubeTab.allCases, id: \.self) { tab in
                    Button { withAnimation(.easeInOut(duration: 0.15)) { activeTab = tab } } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: activeTab == tab ? .bold : .medium))
                            .foregroundStyle(activeTab == tab ? t.primary : t.onSurfaceVariant)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(activeTab == tab ? t.primaryContainer.opacity(0.25) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 8)

            Spacer()

            // Binary status pill always visible
            binaryStatusPill
                .padding(.trailing, 28)
                .padding(.top, 20)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch activeTab {
        case .search:
            YouTubeSearchView(db: db)
        case .download:
            downloadTab
        }
    }

    private var downloadTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                urlInput
                actionRow
                progressCard
                if showLog { logCard }
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 120)
            .frame(maxWidth: 900, alignment: .leading)
        }
    }

    private var binaryStatusPill: some View {
        Group {
            if downloader.isBinaryInstalled {
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(downloader.binaryVersion.map { "yt-dlp \($0)" } ?? "yt-dlp ready")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(t.onSurfaceVariant)
                }
            } else {
                HStack(spacing: 6) {
                    Circle().fill(Color.orange).frame(width: 7, height: 7)
                    Text("yt-dlp not installed")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(t.onSurfaceVariant)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(t.surfaceContainerHigh.opacity(0.5))
        .clipShape(Capsule())
    }

    // MARK: - URL input

    private var urlInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Video URL")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(t.onSurfaceVariant)
                .tracking(0.5)

            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 13))
                    .foregroundStyle(t.onSurfaceVariant)

                TextField("https://www.youtube.com/watch?v=…", text: $urlField)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(t.onSurface)
                    .onSubmit { Task { await startDownload() } }

                if !urlField.isEmpty {
                    Button { urlField = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(t.outlineVariant)
                    }
                    .buttonStyle(.plain)
                }

                Button { pasteFromClipboard() } label: {
                    Text("Paste")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(t.surfaceContainerHigh)
                        .foregroundStyle(t.onSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(t.surfaceContainer)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: - Action row

    private var actionRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Format")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(t.onSurfaceVariant)
                    .tracking(0.5)

                Picker("", selection: Bindable(settings).preferredFormat) {
                    ForEach(YouTubeDownloader.Format.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(t.primary)
                .frame(width: 220)
            }

            Spacer()

            if isWorking {
                Button { downloader.cancel() } label: {
                    Label("Cancel", systemImage: "stop.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(t.surfaceContainerHigh)
                        .foregroundStyle(t.onSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    Task { await startDownload() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("Download")
                    }
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(canDownload ? t.primary : t.surfaceContainerHigh)
                    .foregroundStyle(canDownload ? t.onPrimary : t.onSurfaceVariant)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canDownload)
            }
        }
    }

    private var canDownload: Bool {
        !urlField.trimmingCharacters(in: .whitespaces).isEmpty && !isWorking
    }

    private var isWorking: Bool {
        switch downloader.status {
        case .checkingBinary, .downloadingBinary, .extracting: return true
        default: return false
        }
    }

    // MARK: - Progress / status card

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch downloader.status {
            case .idle:
                emptyState
            case .checkingBinary:
                statusRow(icon: "arrow.down.app", text: "Installing yt-dlp…", tint: t.primary, progress: 0)
            case .downloadingBinary(let p):
                statusRow(icon: "arrow.down.app", text: "Installing yt-dlp binary…", tint: t.primary, progress: p)
            case .extracting(let title, let p):
                VStack(alignment: .leading, spacing: 10) {
                    statusRow(
                        icon: "waveform",
                        text: title ?? "Extracting audio…",
                        tint: t.primary,
                        progress: p
                    )
                }
            case .finished(let result):
                VStack(alignment: .leading, spacing: 10) {
                    statusRow(icon: "checkmark.circle.fill", text: result.suggestedTitle, tint: .green, progress: nil)
                    Text((result.audioPath as NSString).lastPathComponent)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(t.onSurfaceVariant)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 8) {
                        // Edit track info — primary action
                        Button {
                            pendingResult = result
                            showEditSheet = true
                        } label: {
                            Label("Edit Info & Artwork", systemImage: "pencil")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(t.primary)
                                .foregroundStyle(t.onPrimary)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.audioPath)])
                        } label: {
                            Label("Reveal in Finder", systemImage: "folder")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(t.surfaceContainerHigh)
                                .foregroundStyle(t.onSurface)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button { downloader.resetStatus() } label: {
                            Text("Done")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(t.surfaceContainerHigh)
                                .foregroundStyle(t.onSurface)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    statusRow(icon: "exclamationmark.triangle.fill", text: message, tint: .red, progress: nil)
                    Button { downloader.resetStatus() } label: {
                        Text("Dismiss")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(t.surfaceContainerHigh)
                            .foregroundStyle(t.onSurface)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Spacer()
                Button { showLog.toggle() } label: {
                    Text(showLog ? "Hide log" : "Show log")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(t.onSurfaceVariant)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(t.surfaceContainerLow)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(t.outlineVariant.opacity(0.3), lineWidth: 1)
        )
    }

    private var emptyState: some View {
        HStack(spacing: 14) {
            Image(systemName: "tray")
                .font(.system(size: 22))
                .foregroundStyle(t.outlineVariant)
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.onSurface)
                Text("Paste a link above to begin.")
                    .font(.system(size: 12))
                    .foregroundStyle(t.onSurfaceVariant)
            }
            Spacer()
        }
    }

    private func statusRow(icon: String, text: String, tint: Color, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(tint)
                Text(text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.onSurface)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if let p = progress {
                    Text("\(Int(p * 100))%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(t.onSurfaceVariant)
                }
            }

            if let p = progress {
                ProgressView(value: p, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(t.primary)
            }
        }
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("yt-dlp output")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(t.onSurfaceVariant)
                .tracking(1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(downloader.recentLog.enumerated()), id: \.offset) { idx, line in
                            Text(line)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(t.onSurfaceVariant)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(idx)
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 180)
                .background(Color.black.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onChange(of: downloader.recentLog.count) { _, count in
                    if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                }
            }
        }
    }

    // MARK: - Actions

    private func pasteFromClipboard() {
        if let text = NSPasteboard.general.string(forType: .string) {
            urlField = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func startDownload() async {
        let url = urlField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        let result = await downloader.download(
            youtubeURL: url,
            format: settings.preferredFormat,
            into: settings.downloadFolder
        )
        guard let result else { return }

        if settings.autoImportIntoLibrary, let artworkDir = AppDatabase.shared.artworkDirectory {
            library.importFolder(
                url: URL(fileURLWithPath: result.audioPath),
                db: db,
                artworkDir: artworkDir,
                as: .music
            )
        }

        // Stash result so Edit sheet can reference it
        pendingResult = result
    }
}
