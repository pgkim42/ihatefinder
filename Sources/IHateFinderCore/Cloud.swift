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
    /// The user's iCloud Drive; nil when this Mac has none.
    public static let systemCloudDrive: URL? = {
        let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: drive.path) ? drive : nil
    }()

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

    /// A folder's name for people; some have names only the system uses.
    public func name(of folder: URL) -> String {
        switch folder.path {
        case trashFolder.path: "휴지통"
        case cloudDrive?.path: "iCloud Drive"
        default: folder.lastPathComponent
        }
    }
}
