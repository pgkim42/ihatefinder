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
        ("경로", url.path.precomposedStringWithCanonicalMapping),
        ("권한", ((attributes?[.posixPermissions] as? NSNumber)?.intValue).map(permissionText) ?? "—"),
    ]
    return rows.compactMap { label, value in value.map { (label, $0) } }
}

/// `1.2MB (1,234,567바이트)`, or just the bytes when there are few.
public func sizeText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + (bytes < 1_000 ? "" : " (\(bytes.formatted())바이트)")
}
