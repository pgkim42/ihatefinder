import Foundation

/// What someone typed or pasted into the address bar.
public enum Address: Equatable, Sendable {
    case folder(URL)
    /// Anything else on disk, and an app: its folder opens with the item selected.
    case item(URL)
    case server(URL)
    case terminal

    /// Takes a path as people have it at hand: in quotes, with a line break, as a `file:` address, with the backslashes of a shell or of Windows.
    /// Looks at the disk, so call it off the main thread.
    public init(_ text: String, base: URL) throws {
        let typed = Self.bare(text)
        guard !typed.isEmpty else { throw Problem("경로를 입력하십시오.") }
        if ["cmd", "powershell", "terminal", "터미널"].contains(typed.lowercased()) {
            self = .terminal
            return
        }
        if let server = Self.server(typed) {
            self = .server(server)
            return
        }
        for path in Self.readings(typed) {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) || (try? Stat(url.path)) != nil else { continue }
            let target = url.resolvingSymlinksInPath()
            // A slash at the end leads into a package, which counts as a file otherwise. So does staying in it.
            let enters = typed.hasSuffix("/") || target.path == base.path ? FileOps().isFolder(target) : leadsToFolder(target)
            self = enters ? .folder(target) : .item(Self.listed(url))
            return
        }
        guard !typed.contains("://") else { throw Problem("‘\(typed)’은(는) 이 앱에서 열 수 있는 주소가 아닙니다.") }
        throw Problem("‘\(typed)’을(를) 찾을 수 없습니다.")
    }

    /// An item the way its folder lists it: with the letters its name has on the disk, and without links on the way there.
    private static func listed(_ url: URL) -> URL {
        let name = (try? url.resourceValues(forKeys: [.nameKey]))?.name ?? url.lastPathComponent
        return url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(name)
    }

    /// Without the quotes and spaces around it.
    private static func bare(_ text: String) -> String {
        let marks: [(String, String)] = [("\"", "\""), ("'", "'"), ("‘", "’"), ("“", "”"), ("<", ">")]
        var bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in marks where bare.count > 2 && bare.hasPrefix(open) && bare.hasSuffix(close) {
            bare = String(bare.dropFirst().dropLast())
        }
        return bare
    }

    /// `smb://nas/share`, or `\\nas\share` as Windows writes it.
    private static func server(_ text: String) -> URL? {
        let address = text.hasPrefix("\\\\") ? "smb:" + text.replacingOccurrences(of: "\\", with: "/") : text
        guard ["smb://", "afp://", "nfs://", "cifs://", "ftp://"].contains(where: address.lowercased().hasPrefix) else { return nil }
        let url = URL(string: address) ?? address.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union([":"])).flatMap(URL.init)
        return url?.host?.isEmpty == false ? url : nil
    }

    /// The paths a text may mean, the most literal one first.
    private static func readings(_ text: String) -> [String] {
        if text.lowercased().hasPrefix("file:"), let url = URL(string: text) ?? URL(string: text.replacingOccurrences(of: " ", with: "%20")) {
            return [url.path]
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = text
        for name in ["$HOME", "${HOME}", "%USERPROFILE%", "%HOMEPATH%"] where path.hasPrefix(name) { path = home + path.dropFirst(name.count) }
        path = (path as NSString).expandingTildeInPath
        guard path.contains("\\") else { return [path] }
        return [path, unescaped(path), path.replacingOccurrences(of: "\\", with: "/")]
    }

    /// `My\ Folder` is `My Folder` in a shell.
    private static func unescaped(_ path: String) -> String {
        var (result, isEscaped) = ("", false)
        for character in path {
            if character == "\\", !isEscaped {
                isEscaped = true
            } else {
                result.append(character)
                isEscaped = false
            }
        }
        return result
    }
}
