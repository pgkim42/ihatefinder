import Foundation

extension String {
    /// The path inside a folder, not a sibling with the same prefix. A slash and a leading combining mark
    /// form one Swift Character, so remove only the slash itself.
    package func pathBelow(_ folder: String) -> String? {
        let base = folder == "/" ? "" : folder
        guard hasPrefix(base) else { return nil }
        let rest = dropFirst(base.count).unicodeScalars
        guard rest.first == "/" else { return nil }
        return String(rest.dropFirst())
    }
}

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
        if ["cmd", "powershell", "terminal", "터미널"].contains(typed.lowercased()) {
            self = .terminal
            return
        }
        let server = Self.server(typed)
        let paths: [String]
        if server == nil {
            paths = Self.readings(text)
        } else {
            // A Windows network path can also be the exact name of an item on this disk.
            paths = typed.hasPrefix("\\\\") ? Self.readings(text, interpreting: false) : []
        }
        for path in paths {
            let url = Self.url(for: path, from: base)
            guard FileManager.default.fileExists(atPath: url.path) || (try? Stat(url.path)) != nil else { continue }
            let target = Self.follow(url)
            // A slash at the end leads into a package, which counts as a file otherwise. So does staying in it.
            let enters = path.hasSuffix("/") || target.path == base.path ? FileOps().isFolder(target) : leadsToFolder(target)
            self = enters ? .folder(target) : .item(Self.listed(url))
            return
        }
        if let server {
            self = .server(server)
            return
        }
        guard !typed.isEmpty else { throw Problem("경로를 입력하십시오.") }
        guard !typed.contains("://") else { throw Problem("‘\(typed)’은(는) 이 앱에서 열 수 있는 주소가 아닙니다.") }
        throw Problem("경로를 찾을 수 없습니다: ‘\(typed)’")
    }

    static func url(for path: String, from base: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)
    }

    static func follow(_ url: URL) -> URL {
        let alias = (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true
            ? try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) : nil
        return (alias ?? url).resolvingSymlinksInPath()
    }

    /// An item the way its folder lists it: with the letters its name has on the disk, and without links on the way there.
    package static func listed(_ url: URL, in parent: URL? = nil) -> URL {
        let name = (try? url.resourceValues(forKeys: [.nameKey]))?.name ?? url.lastPathComponent
        let folder = parent ?? url.deletingLastPathComponent().resolvingSymlinksInPath()
        return folder.appendingPathComponent(name)
    }

    /// Without the quotes and spaces around it.
    private static func bare(_ text: String) -> String {
        let marks: [(String, String)] = [("\"", "\""), ("'", "'"), ("‘", "’"), ("“", "”"), ("<", ">")]
        let bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in marks where bare.count > 2 && bare.hasPrefix(open) && bare.hasSuffix(close) {
            return String(bare.dropFirst().dropLast())
        }
        return bare
    }

    /// `smb://nas/share`, or `\\nas\share` as Windows writes it.
    private static func server(_ text: String) -> URL? {
        var address = text
        if text.hasPrefix("\\\\") {
            // A Windows path is not a URL: # and % are literal parts of its names.
            let share = text.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
            let host = share.prefix { $0 != "/" }
            guard let path = share.dropFirst(host.count).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            address = "smb://\(host)\(path)"
        }
        guard ["smb://", "afp://", "nfs://", "cifs://", "ftp://"].contains(where: address.lowercased().hasPrefix) else { return nil }
        let url = URL(string: address) ?? address.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union([":"])).flatMap(URL.init)
        return url?.host?.isEmpty == false ? url : nil
    }

    /// The paths a text may mean, the most literal one first.
    static func readings(_ text: String, interpreting: Bool = true) -> [String] {
        let typed = bare(text)
        var forms = [text, typed]
        if interpreting {
            let scheme = typed.lowercased()
            if scheme.hasPrefix("file:/") {
                // An explicit file URL never names a relative path, but `file:/name` can.
                if scheme.hasPrefix("file://") { forms = [] }
                if let parts = URLComponents(string: typed), ["", "localhost"].contains(parts.host?.lowercased() ?? ""),
                   parts.path.hasPrefix("/") {
                    forms.append(parts.path)
                }
            } else {
                forms += paths(typed)
            }
        }
        var seen = Set<String>()
        return forms.filter { !$0.isEmpty && !$0.utf8.contains(0) && seen.insert($0).inserted }
    }

    private static func paths(_ text: String) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = text
        for name in ["$HOME", "${HOME}", "%USERPROFILE%", "%HOMEPATH%"] where text.hasPrefix(name) {
            let rest = text.dropFirst(name.count)
            if rest.isEmpty || rest.hasPrefix("/") || rest.hasPrefix("\\") {
                path = home + rest
                break
            }
        }
        if path.hasPrefix("~") {
            path = (path as NSString).expandingTildeInPath
            // NSString strips the slash that asks to enter a package or list children.
            if text.hasSuffix("/"), !path.hasSuffix("/") { path += "/" }
        }
        guard path.contains("\\") else { return [path] }
        return [path, path.replacingOccurrences(of: "\\", with: "/"), unescaped(path)]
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
