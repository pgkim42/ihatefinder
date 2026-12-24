import Foundation

/// Where the content of an item in iCloud is.
public enum CloudStatus: Equatable, Sendable {
    /// Only in iCloud; reading it makes the system download it.
    case remote
    case downloading, uploading
    case local

    static let keys: Set<URLResourceKey> = [
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey, .ubiquitousItemIsUploadingKey,
    ]

    /// Nil for an item iCloud does not manage.
    init?(_ values: URLResourceValues) {
        guard values.isUbiquitousItem == true else { return nil }
        self = switch (values.ubiquitousItemIsDownloading, values.ubiquitousItemDownloadingStatus, values.ubiquitousItemIsUploading) {
        case (true, _, _): .downloading
        case (_, .notDownloaded, _): .remote
        case (_, _, true): .uploading
        default: .local
        }
    }

    /// Whether the content has to be downloaded before anything can read it.
    public var isAway: Bool { self == .remote || self == .downloading }
}

extension FileOps {
    private static let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)

    /// The user's iCloud Drive; nil when this Mac has none.
    public static let systemCloudDrive: URL? = {
        let folder = library.appendingPathComponent("Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }()

    /// Where services such as OneDrive, Google Drive and Dropbox keep their files.
    private static func services(in library: URL) -> [URL] {
        let folder = library.appendingPathComponent("CloudStorage", isDirectory: true)
        let services = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return (services ?? []).filter(\.hasDirectoryPath).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Asks the system to download items, or to drop their local copies while they stay in iCloud.
    /// Goes on after a failure, since the items do not depend on each other.
    public func setDownloaded(_ downloaded: Bool, _ urls: [URL]) -> [Outcome] {
        urls.map { url in
            attempt(url) {
                try (downloaded ? download : evict)(url)
                return .done(url, to: url, undo: [])
            }
        }
    }

    /// A folder's name for people; some have names only the system uses. Never waits for a disk that does not answer.
    public func name(of folder: URL) -> String {
        switch folder.path {
        case trashFolder.path: "휴지통"
        case cloudDrive?.path: "iCloud Drive"
        default: FarNames.shared.name(folder) ?? folder.lastPathComponent
        }
    }
}

/// What folders of other disks are called, from when they were read. A server that is gone would keep whoever asks it waiting.
final class FarNames: @unchecked Sendable {
    static let shared = FarNames()
    private let lock = NSLock()
    private var names: [String: String] = [:]

    private static func isFar(_ folder: URL) -> Bool { folder.path.hasPrefix("/Volumes/") }

    func name(_ folder: URL) -> String? {
        Self.isFar(folder) ? lock.withLock { names[folder.path] } : translatedName(folder)
    }

    /// Asks the disk, so not on the main thread.
    func read(_ folder: URL) {
        guard Self.isFar(folder) else { return }
        let name = translatedName(folder)
        lock.withLock { names[folder.path] = name }
    }
}
