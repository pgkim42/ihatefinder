import CoreServices
import Foundation

/// Label/value rows for the info sheet. Lists a folder, so call it off the main thread.
public func infoRows(_ url: URL) -> [(String, String)] {
    guard let entry = try? FileEntry(url, includeHidden: true) else { return [("경로", url.path), ("상태", "정보를 읽지 못했습니다.")] }
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    let date = { (value: Any?) in (value as? Date).map { $0.formatted(date: .long, time: .shortened) } ?? "—" }
    let count = try? FileManager.default.contentsOfDirectory(atPath: url.path).count
    let rows: [(String, String?)] = [
        ("이름", entry.name), ("종류", entry.kind), ("크기", entry.size.map(sizeText)),
        ("항목 수", entry.isDirectory ? count.map { "\($0)개" } ?? "—" : nil),
        ("만든 날짜", date(attributes?[.creationDate])), ("수정한 날짜", date(attributes?[.modificationDate])),
        ("원본", target(of: entry)), ("내려받은 곳", origin(of: url)), ("경로", url.path.precomposedStringWithCanonicalMapping),
        ("권한", ((attributes?[.posixPermissions] as? NSNumber)?.intValue).map(permissionText) ?? "—"),
    ]
    return (rows + diskRows(url)).compactMap { label, value in value.map { (label, $0) } }
}

/// `1.2MB (1,234,567바이트)`, or just the bytes when there are few.
public func sizeText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + (bytes < 1_000 ? "" : " (\(bytes.formatted())바이트)")
}

/// What a whole disk holds, when the item is one.
private func diskRows(_ url: URL) -> [(String, String?)] {
    let keys: Set<URLResourceKey> = [.isVolumeKey, .volumeTotalCapacityKey, .volumeLocalizedFormatDescriptionKey]
    guard let values = try? url.resourceValues(forKeys: keys), values.isVolume == true, let total = values.volumeTotalCapacity else { return [] }
    let text = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    return [("전체 공간", text(Int64(total))), ("사용 가능", text(Volume(url).free)), ("형식", values.volumeLocalizedFormatDescription)]
}

/// Where a link or an alias leads.
private func target(of entry: FileEntry) -> String? {
    guard entry.isLink else { return nil }
    let original = try? URL(resolvingAliasFileAt: entry.url, options: [.withoutUI, .withoutMounting])
    return original?.path.precomposedStringWithCanonicalMapping ?? "없어졌거나 연결되지 않았습니다."
}

/// The address a browser or a mail app saved the file from.
private func origin(of url: URL) -> String? {
    let item = MDItemCreateWithURL(nil, url as CFURL)
    let addresses = item.flatMap { MDItemCopyAttribute($0, kMDItemWhereFroms) as? [String] }
    return addresses?.first { !$0.isEmpty }
}
