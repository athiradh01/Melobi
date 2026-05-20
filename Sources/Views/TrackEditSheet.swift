import SwiftUI
import AppKit
import GRDB

struct TrackEditSheet: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var colorScheme
    @State private var library = LibraryStore.shared

    // Editable fields
    @State var title: String
    @State var artist: String
    @State var album: String

    // Artwork state
    @State private var artworkImage: NSImage?
    @State private var chosenArtworkURL: URL?
    @State private var isSaving = false

    let filePath: String
    let thumbnailPath: String?
    let db: DatabasePool

    private var t: Theme { Theme(scheme: colorScheme) }

    init(filePath: String, suggestedTitle: String, thumbnailPath: String? = nil, db: DatabasePool) {
        self.filePath = filePath
        self.thumbnailPath = thumbnailPath
        self.db = db
        _title = State(initialValue: suggestedTitle)
        _artist = State(initialValue: "")
        _album = State(initialValue: "")
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Edit Track Info")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(t.onSurface)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(t.onSurface.opacity(0.5))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 20)

            Divider().opacity(0.4)

            ScrollView {
                HStack(alignment: .top, spacing: 28) {
                    // Artwork column
                    artworkColumn

                    // Fields column
                    fieldsColumn
                }
                .padding(24)
            }

            Divider().opacity(0.4)

            // Footer buttons
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(t.onSurfaceVariant)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(t.surfaceContainerHigh)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button {
                    Task { await save() }
                } label: {
                    HStack(spacing: 6) {
                        if isSaving {
                            ProgressView().controlSize(.small)
                        }
                        Text("Save")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.onPrimary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(t.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isSaving)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 560)
        .background(t.surface)
        .onAppear { loadInitialArtwork() }
    }

    // MARK: - Artwork column

    private var artworkColumn: some View {
        VStack(spacing: 12) {
            // Artwork preview
            Group {
                if let img = artworkImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        t.surfaceContainerHigh
                        Image(systemName: "music.note")
                            .font(.system(size: 32))
                            .foregroundStyle(t.outlineVariant)
                    }
                }
            }
            .frame(width: 160, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(t.outlineVariant.opacity(0.3), lineWidth: 1)
            )

            // Thumbnail button (only shown if yt-dlp saved one)
            if thumbnailPath != nil {
                Button {
                    useThumbnail()
                } label: {
                    Label("Use YouTube Thumbnail", systemImage: "photo.badge.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(t.primary)
                        .frame(maxWidth: 160)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.plain)
            }

            Button {
                chooseArtworkFile()
            } label: {
                Label("Choose Image…", systemImage: "folder")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(t.onSurfaceVariant)
                    .frame(maxWidth: 160)
            }
            .buttonStyle(.plain)

            if artworkImage != nil {
                Button {
                    artworkImage = nil
                    chosenArtworkURL = nil
                } label: {
                    Text("Remove Artwork")
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Fields column

    private var fieldsColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            labeledField("Title", text: $title)
            labeledField("Artist", text: $artist)
            labeledField("Album", text: $album)

            VStack(alignment: .leading, spacing: 6) {
                Text("File")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(t.onSurfaceVariant)
                    .tracking(0.5)
                Text((filePath as NSString).lastPathComponent)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(t.onSurfaceVariant)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func labeledField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(t.onSurfaceVariant)
                .tracking(0.5)
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(t.onSurface)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(t.surfaceContainer)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    // MARK: - Artwork actions

    private func loadInitialArtwork() {
        // Pre-load existing artwork from DB, or the thumbnail if present
        Task.detached(priority: .userInitiated) {
            let artworkPath: String? = (try? await AppDatabase.shared.dbWriter?.read { db in
                try Track.filter(Column("filePath") == self.filePath).fetchOne(db)?.artworkPath
            }) ?? nil
            if let p = artworkPath {
                if let img = NSImage(contentsOfFile: p) {
                    await MainActor.run { self.artworkImage = img }
                    return
                }
            }
            // Fall back to thumbnail
            if let tp = self.thumbnailPath, let img = NSImage(contentsOfFile: tp) {
                await MainActor.run {
                    self.artworkImage = img
                    self.chosenArtworkURL = URL(fileURLWithPath: tp)
                }
            }
        }
    }

    private func useThumbnail() {
        guard let tp = thumbnailPath, let img = NSImage(contentsOfFile: tp) else { return }
        artworkImage = img
        chosenArtworkURL = URL(fileURLWithPath: tp)
    }

    private func chooseArtworkFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .webP, .bmp]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Use as Artwork"
        if panel.runModal() == .OK, let url = panel.url {
            if let img = NSImage(contentsOf: url) {
                artworkImage = img
                chosenArtworkURL = url
            }
        }
    }

    // MARK: - Save

    private func save() async {
        isSaving = true
        defer { isSaving = false }

        // Copy chosen image into Artwork folder
        var savedArtworkPath: String? = nil
        if let img = artworkImage,
           let artworkDir = AppDatabase.shared.artworkDirectory {
            savedArtworkPath = copyArtwork(img, into: artworkDir)
        }

        await library.updateTrack(
            filePath: filePath,
            title: title.isEmpty ? nil : title,
            artist: artist.isEmpty ? nil : artist,
            album: album.isEmpty ? nil : album,
            artworkPath: savedArtworkPath,
            db: db
        )
        dismiss()
    }

    private func copyArtwork(_ image: NSImage, into dir: URL) -> String? {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
        else { return nil }
        let dest = dir.appendingPathComponent(UUID().uuidString + ".jpg")
        try? jpegData.write(to: dest)
        return dest.path
    }
}
