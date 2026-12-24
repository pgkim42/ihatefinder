import Darwin
import Foundation

/// Knows where a folder is now, whatever happened to its name or to a folder above it. Does not keep its disk from being ejected.
final class FolderHandle: Sendable {
    private let descriptor: Int32

    init?(_ url: URL) {
        descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
    }

    deinit { close(descriptor) }

    /// Nil when its disk is gone. A folder that was deleted keeps the last place it had.
    var url: URL? {
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &path) == 0, let text = String(bytes: path.prefix { $0 != 0 }, encoding: .utf8) else { return nil }
        return URL(fileURLWithPath: text, isDirectory: true).standardizedFileURL
    }
}
