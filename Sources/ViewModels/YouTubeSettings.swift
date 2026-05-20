import Foundation
import Observation

@MainActor
@Observable
final class YouTubeSettings {
    static let shared = YouTubeSettings()

    private static let folderKey = "youtube.downloadFolder"
    private static let formatKey = "youtube.preferredFormat"
    private static let autoImportKey = "youtube.autoImport"
    private static let instanceKey = "youtube.invidiousInstance"

    var downloadFolder: URL {
        didSet {
            UserDefaults.standard.set(downloadFolder.path, forKey: Self.folderKey)
        }
    }

    var preferredFormat: YouTubeDownloader.Format {
        didSet {
            UserDefaults.standard.set(preferredFormat.rawValue, forKey: Self.formatKey)
        }
    }

    /// If true, downloaded files are scanned into the library automatically.
    var autoImportIntoLibrary: Bool {
        didSet {
            UserDefaults.standard.set(autoImportIntoLibrary, forKey: Self.autoImportKey)
        }
    }

    /// Invidious instance hostname used for search (no https://, no trailing slash).
    var invidiousInstance: String {
        didSet {
            UserDefaults.standard.set(invidiousInstance, forKey: Self.instanceKey)
        }
    }

    private init() {
        if let path = UserDefaults.standard.string(forKey: Self.folderKey), !path.isEmpty {
            downloadFolder = URL(fileURLWithPath: path)
        } else {
            downloadFolder = YouTubeDownloader.defaultDownloadsDir
        }

        if let raw = UserDefaults.standard.string(forKey: Self.formatKey),
           let f = YouTubeDownloader.Format(rawValue: raw) {
            preferredFormat = f
        } else {
            preferredFormat = .m4a
        }

        if UserDefaults.standard.object(forKey: Self.autoImportKey) == nil {
            autoImportIntoLibrary = true
        } else {
            autoImportIntoLibrary = UserDefaults.standard.bool(forKey: Self.autoImportKey)
        }

        let storedInstance = UserDefaults.standard.string(forKey: Self.instanceKey) ?? ""
        invidiousInstance = storedInstance.isEmpty ? "y.com.sb" : storedInstance
    }
}
