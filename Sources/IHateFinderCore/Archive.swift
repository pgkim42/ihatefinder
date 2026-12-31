import Darwin
import Foundation

/// Asked for the password of an archive, and told whether the last one was wrong. Nil leaves the archive alone.
public typealias AskPassword = @Sendable (URL, Bool) -> String?

/// Zipping and unzipping with the tar that comes with macOS, which writes names Windows can read and reads its old ones.
extension FileOps {
    public static let zipTool = ["/usr/bin/bsdtar", "--format", "zip", "--options", "zip:hdrcharset=UTF-8", "-cvf"]

    /// Zips one item next to itself as `이름.zip`, or several under the name of their folder. A taken name gets a number.
    /// Leaves out what only a Mac understands, never overwrites, and leaves nothing behind on failure.
    public func compress(_ items: [URL], job: FileJob, tool: [String] = FileOps.zipTool) -> Outcome {
        guard let first = items.first else { return .unprocessed(trashFolder) }
        let folder = first.deletingLastPathComponent()
        let name = items.count == 1 ? first.lastPathComponent : folder.path == "/" ? "압축" : folder.lastPathComponent
        let title = "‘\(first.lastPathComponent)’" + (items.count > 1 ? " 외 \(items.count - 1)개" : "")
        return attempt(first) {
            let sources = Self.outermost(items).map(Mark.init)
            let stage = try Stage(beside: first, in: stages)
            defer { stage.discard() }
            let zip = stage.url.appendingPathComponent(name.appendingNameSuffix(".zip", in: stage.url))
            let list = stage.url.appendingPathComponent("list")
            job.phase(.preparing)
            let contents = try ZipContents(sources, job: job)
            try stage.checkHome()
            try contents.text.write(to: list, atomically: false, encoding: .utf8)
            var finished = 0
            let result = try Tool(command: tool + [zip.path, "@" + list.path]).run(log: stage.url.appendingPathComponent("log"), job: job) { lines, _ in
                finished += lines.count
                let bytes = contents.bytes(through: finished)
                job.phase(.copying(bytes, of: bytes == 0 ? nil : contents.total))
            }
            guard result.succeeded else { throw Problem("\(title)을(를) 압축하지 못했습니다.\(Self.complaint(result.said))") }
            try contents.checkSources(job: job)
            try stage.checkHome()
            guard exists(zip) else { throw Problem("\(title)을(를) 압축하지 못했습니다. 압축 파일이 만들어지지 않았습니다.") }
            let target = freeName(zip.lastPathComponent, in: folder, from: 2)
            try moveItem(zip, to: target)
            tidy(target)
            return .done(first, to: target, undo: [.trash(Mark(target))])
        }
    }

    // MARK: Extracting

    private static let archiveTypes: Set = ["zip", "7z", "rar", "tar", "tgz", "tbz", "tbz2", "txz", "gz", "bz2", "cpio"]

    /// Whether `extract` can open the file, going by its name.
    public static func isArchive(_ url: URL) -> Bool {
        let type = url.pathExtension.lowercased()
        return archiveTypes.contains(type) || (type == "xz" && url.deletingPathExtension().pathExtension.lowercased() == "tar")
    }

    /// Unpacks each archive next to itself: a single item inside goes there directly, more get a folder named after the archive.
    /// Goes on after a failure, since the archives do not depend on each other.
    public func extract(_ archives: [URL], job: FileJob, password: AskPassword) -> [Outcome] {
        archives.map(Mark.init).enumerated().map { index, item in
            let archive = item.url
            guard !job.isCancelled else { return .unprocessed(archive) }
            job.start(archive, item: index, of: archives.count)
            return attempt(archive) {
                try job.check()
                guard item.isCurrent else { throw Problem("선택한 압축 파일이 바뀌어 풀지 않았습니다.") }
                return try extract(archive, job: job, password: password)
            }
        }
    }

    private static func isCompressedTar(_ archive: URL) -> Bool {
        ["gz", "bz2", "xz"].contains(archive.pathExtension.lowercased()) && archive.deletingPathExtension().pathExtension.lowercased() == "tar"
    }

    private func extract(_ archive: URL, job: FileJob, password: AskPassword) throws -> Outcome {
        let original = try Stat(archive.path)
        let isLocked = Problem("‘\(archive.lastPathComponent)’에는 암호가 걸려 있습니다. 암호가 걸린 7z와 rar는 이 앱에서 풀 수 없습니다.")
        guard !RarIndex.isLocked(archive) else { throw isLocked }
        let stage = try Stage(beside: archive, in: stages)
        defer { stage.discard() }
        let name = archive.deletingPathExtension().lastPathComponent
        let stem = Self.isCompressedTar(archive) ? (name as NSString).deletingPathExtension : name
        let (box, complaint, lost) = try unpack(archive, in: stage, as: stem, job: job, password: password)
        try stage.checkHome()
        // Its files have the right size, but nothing in them that can be read.
        if complaint?.contains("encrypted, but currently not supported") == true { throw isLocked }
        try adoptResources(in: box)
        let items = try FolderWalk.read(box.path).map(\.name).filter { !isAppleDouble(box.path + "/" + $0) }
        // What could be read of a damaged archive is worth having, but not half of what does not fit on the disk, and not one empty file.
        if let complaint, items.allSatisfy({ isEmptyFile(box.appendingPathComponent($0)) }) || complaint.contains("No space left") {
            throw Problem("‘\(archive.lastPathComponent)’의 압축을 풀지 못했습니다.\(complaint)")
        }
        guard let first = items.first else { throw Problem("‘\(archive.lastPathComponent)’ 안에 든 항목이 없습니다.") }
        try job.check()
        job.phase(.committing)
        try original.checkUnchanged(archive)
        try stage.checkHome()
        quarantine(box, like: archive)
        let folder = archive.deletingLastPathComponent()
        let unpacked = items.count == 1 ? box.appendingPathComponent(first) : box
        let target = freeName(items.count == 1 ? first : stem, in: folder, from: 2, isFolder: isPlainFolder(unpacked))
        try moveItem(unpacked, to: target)
        tidy(target)
        let missing = complaint.map { Problem("일부 항목을 풀지 못했습니다.\($0)") }
        return .done(archive, to: target, undo: [.trash(Mark(target))], warning: Problem(merging: [missing, lost].compactMap { $0 }))
    }

    private func isEmptyFile(_ url: URL) -> Bool { (try? Stat(url.path).raw).map { $0.st_mode & S_IFMT == S_IFREG && $0.st_size == 0 } == true }

    private typealias Unpacked = (URL, String?, Problem?)

    /// Asks for a password until one opens the archive. Also returns what went wrong, if anything did.
    private func unpack(_ archive: URL, in stage: Stage, as stem: String, job: FileJob, password: AskPassword) throws -> Unpacked {
        let index = ZipIndex(archive)
        let source = try index?.source(archive, in: stage, job: job) ?? archive
        // Nil when it takes another password. Each try starts in an empty folder.
        let attempt = { (password: Data, isUnlocked: Bool) throws -> Unpacked? in
            try stage.checkHome()
            let box = stage.url.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: box, withIntermediateDirectories: false)
            let tool = Self.tool(for: source, into: box, as: stem, index: index, password: password)
            var progress = Progress(index: index, canAsk: tool.input != nil, isUnlocked: isUnlocked)
            do {
                let result = try tool.run(log: stage.url.appendingPathComponent("log"), job: job) { try progress.follow($0, $1, job) }
                let paths = index?.literalPaths ?? []
                let names = paths.isEmpty ? result.said : paths.map { "x " + $0 }
                return (box, result.succeeded ? nil : Self.complaint(result.said), Self.sharedNames(names, in: box, of: archive))
            } catch is PasswordNeeded {
                return nil
            }
        }
        var (wasAsked, tries) = (false, [Data()])
        while true {
            // A zip takes one wrong password in 256 for the right one and fails later, so a failure only counts when no other way fits.
            var failure: Unpacked?
            for bytes in tries {
                guard let end = try attempt(bytes, wasAsked) else { continue }
                guard end.1 != nil else { return end }
                failure = failure ?? end
            }
            if let failure { return failure }
            guard let typed = password(archive, wasAsked) else { throw Cancelled() }
            (wasAsked, tries) = (true, Self.spellings(typed))
        }
    }

    /// The bytes that programs make of a password. Hangul comes in one piece, in the old Korean set of Windows, or in parts as on a Mac.
    private static func spellings(_ password: String) -> [Data] {
        let composed = password.precomposedStringWithCanonicalMapping
        let korean = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))
        let all = [Data(composed.utf8), composed.data(using: .init(rawValue: korean)), Data(composed.decomposedStringWithCanonicalMapping.utf8)]
        return all.compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// A lone compressed file has no names or folders inside, which takes another tool.
    private static func tool(for archive: URL, into box: URL, as stem: String, index: ZipIndex?, password: Data) -> Tool {
        // Both extractors leave sidecars for adoptResources to distinguish from user files.
        if index?.literalPaths.isEmpty == false {
            return Tool(command: ["/usr/bin/ditto", "--norsrc", "-V", "-x", "-k", archive.path, box.path])
        }
        if !isCompressedTar(archive), let single = ["gz": "/usr/bin/gzip", "bz2": "/usr/bin/bzip2"][archive.pathExtension.lowercased()] {
            return Tool(command: [single, "-dc", archive.path], output: box.appendingPathComponent(stem))
        }
        let options = index.map { zip in
            ["--options", "zip:!mac-ext" + (zip.charset.map { ",zip:hdrcharset=\($0)" } ?? "")]
        } ?? []
        let canAsk = index?.isEncrypted ?? (archive.pathExtension.lowercased() == "zip")
        return Tool(command: ["/usr/bin/bsdtar"] + options + ["-xvf", archive.path, "-C", box.path], input: canAsk ? password : nil)
    }

    private struct PasswordNeeded: Error {}

    /// Reads progress off what the tool says: a line for each finished item, and then the name of the one it is at.
    private struct Progress {
        let index: ZipIndex?
        let canAsk: Bool
        /// An empty answer waits when no password is known, so the first question already means one is needed.
        let isUnlocked: Bool
        private var finished = 0
        private var questions = 0

        init(index: ZipIndex?, canAsk: Bool, isUnlocked: Bool) {
            (self.index, self.canAsk, self.isUnlocked) = (index, canAsk, isUnlocked)
        }

        mutating func follow(_ lines: [String], _ rest: String, _ job: FileJob) throws {
            finished += lines.count
            if canAsk {
                questions += lines.map(Self.prompts).reduce(0, +)
                guard questions + Self.prompts(rest) < (isUnlocked ? 2 : 1) else { throw PasswordNeeded() }
            }
            let bytes = index?.bytes(through: finished) ?? 0
            let name = rest.hasPrefix("x ") ? rest : lines.last { $0.hasPrefix("x ") } ?? ""
            let file = name.isEmpty ? nil : URL(fileURLWithPath: "/" + name.dropFirst(2))
            job.phase(.copying(bytes, of: bytes == 0 ? nil : index?.total), file: file, cumulative: true)
        }

        /// bsdtar appends the prompt to the current progress line, without a newline between retries.
        private static func prompts(_ line: String) -> Int {
            let prompt = "Enter passphrase:"
            var (tail, count) = (line[...], 0)
            while tail.hasSuffix(prompt) {
                tail = tail.dropLast(prompt.count)
                count += 1
            }
            return count
        }
    }

    /// Names that this disk takes for one, so that each of these files has given way to something else in the archive.
    private static func sharedNames(_ said: [String], in box: URL, of archive: URL) -> Problem? {
        let isExact = (try? box.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true
        let key = { (name: String) in isExact ? name : name.lowercased() }
        var (files, folders) = ([String: [String]](), [String: Set<Data>]())
        for line in said where line.hasPrefix("x ") {
            // The extractor treats ./a, a and repeated separators as the same path.
            let path = String(line.dropFirst(2))
            let name = (path as NSString).pathComponents.filter { $0 != "/" && $0 != "." }.joined(separator: "/")
            guard !name.isEmpty else { continue }
            if !path.hasSuffix("/") { files[key(name), default: []].append(name) }
            var folder = path.hasSuffix("/") ? name : (name as NSString).deletingLastPathComponent
            // Keep each byte spelling; another spelling of this folder may also spell its parents differently.
            while !folder.isEmpty, folder != "/", folders[key(folder), default: []].insert(Data(folder.utf8)).inserted {
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        let type = archive.pathExtension.lowercased()
        // The tool can say two ways to write Hangul alike. A tar can hold a file twice on purpose, the newer one last.
        let (marksFolders, countsTwice) = (["zip", "7z"].contains(type), ["zip", "7z", "rar"].contains(type))
        let shared = Set(files.keys).union(folders.keys).compactMap { key -> String? in
            let names = files[key] ?? []
            // Where folders are not marked, this can be the line for the folder itself.
            let directories = (folders[key] ?? []).compactMap { spelling -> String? in
                guard marksFolders || !names.contains(where: { $0.utf8.elementsEqual(spelling) }) else { return nil }
                return String(bytes: spelling, encoding: .utf8).map { $0 + "/" }
            }
            let all = names + directories
            guard Set(all.map { Array($0.utf8) }).count > 1 || countsTwice && names.count > 1 else { return nil }
            let shown = Set(all.map(\.precomposedStringWithCanonicalMapping)).sorted()
            return shown.count > 1 ? shown.joined(separator: ", ") : "\(shown[0]) (\(all.count)개)"
        }.sorted()
        guard !shared.isEmpty else { return nil }
        let reason = "이 디스크에서 같은 경로를 가리키는 항목은 하나씩만 남았습니다.\n"
        return Problem(reason + (shared.prefix(20) + (shared.count > 20 ? ["외 \(shared.count - 20)개"] : [])).joined(separator: "\n"))
    }

    /// The tool's own words about a failure, without its progress. A failed item has its reason after its name.
    private static func complaint(_ said: [String]) -> String {
        let isProgress = { (line: String) in (line.hasPrefix("a ") || line.hasPrefix("x ")) && !line.contains(": ") }
        let lines = said.filter { !$0.isEmpty && !isProgress($0) && !$0.contains("Error exit delayed") }
        return lines.isEmpty ? "" : " (\(lines.suffix(3).joined(separator: "\n").replacingOccurrences(of: "bsdtar: ", with: "")))"
    }

    /// A zip made on a Mac keeps tags, icons and the like in `__MACOSX`. Gives them back to their files.
    private func adoptResources(in box: URL) throws {
        let items = try FolderWalk.read(box.path)
        items.filter { isFinderStore($0.name, in: box.path) }
            .forEach { Stage.remove(box.appendingPathComponent($0.name)) }
        guard items.contains(where: { $0.name == "__MACOSX" && $0.isFolder }) else { return }
        let extra = box.appendingPathComponent("__MACOSX", isDirectory: true)
        guard let real = realpath(box.path, nil).map({ pointer in defer { free(pointer) }; return String(cString: pointer) }) else { return }
        restoreResources(from: extra, to: box, inside: real)
    }

    private func restoreResources(from extra: URL, to folder: URL, inside root: String) {
        // A link inside the archive must not lead this out of the box.
        guard let resolved = realpath(folder.path, nil) else { return }
        defer { free(resolved) }
        let path = String(cString: resolved)
        guard path == root || path.pathBelow(root) != nil, let items = try? FolderWalk.read(extra.path), !items.isEmpty else { return }
        for item in items {
            let resource = extra.appendingPathComponent(item.name, isDirectory: item.isFolder)
            if item.isFolder {
                restoreResources(from: resource, to: folder.appendingPathComponent(item.name, isDirectory: true), inside: root)
                continue
            }
            guard let owner = appleDoubleOwner(resource.path, in: folder.path) else { continue }
            let flags = copyfile_flags_t(COPYFILE_UNPACK | COPYFILE_XATTR | COPYFILE_NOFOLLOW)
            guard copyfile(resource.path, owner, nil, flags) == 0 else { continue }
            Stage.remove(resource)
        }
        // macOS rmdir can silently remove the remaining ._ files, even ones without an owner.
        if (try? FolderWalk.read(extra.path))?.isEmpty == true { rmdir(extra.path) }
    }

    /// Marks everything from a downloaded archive as downloaded, so macOS checks the programs in it before they first run.
    private func quarantine(_ box: URL, like archive: URL) {
        let name = "com.apple.quarantine"
        let size = getxattr(archive.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return }
        var value = [UInt8](repeating: 0, count: size)
        guard getxattr(archive.path, name, &value, size, 0, XATTR_NOFOLLOW) == size else { return }
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: box.path)) ?? [] {
            let item = box.path + "/" + path
            guard setxattr(item, name, value, size, 0, XATTR_NOFOLLOW) != 0, errno == EACCES, let info = try? Stat(item), !info.isLink else { continue }
            // A read-only file does not take the mark otherwise.
            chmod(item, info.raw.st_mode | S_IWUSR)
            setxattr(item, name, value, size, 0, XATTR_NOFOLLOW)
            chmod(item, info.raw.st_mode)
        }
    }
}
