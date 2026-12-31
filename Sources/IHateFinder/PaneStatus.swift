import AppKit
import IHateFinderCore

/// What a pane says about itself: under its list, and in place of an empty one.
extension FilePaneController {
    /// Reading the folder on screen again says nothing, or a busy folder would keep flashing its status.
    private var isOpening: Bool { session.isNavigating || !session.hasCurrentListing }

    /// No visible rows is not a count of zero until the listing or search succeeds.
    var emptyDescription: (message: String, confirmed: Bool) {
        switch (session.load, lens) {
        case (.loading, _) where isOpening: ("폴더를 읽는 중…", false)
        case (.failed(let url, _), _) where !session.hasCurrentListing || url.path == session.url.path: ("폴더를 열 수 없습니다", false)
        case (_, .search(_, .running)): ("검색 중…", false)
        case (_, .search(_, .failed)): ("검색하지 못했습니다", false)
        case (_, .search(let query, _)) where query.isEmpty: ("찾을 말을 입력하세요", false)
        case (_, .search(_, .found(_, let issues))) where !issues.isEmpty: ("일부 폴더를 검색하지 못했습니다", false)
        case (_, .filter("")), (_, .all): ("이 폴더는 비어 있습니다", true)
        default: ("일치하는 항목이 없습니다", true)
        }
    }

    func summary() -> (String, NSColor) {
        switch (session.load, lens) {
        case (.loading(let url), _) where isOpening: ("불러오는 중… \(url.path)", Studio.muted)
        case let (.failed(url, message), _): ("\(url.path): \(message)", .systemRed)
        case _ where session.notice != nil: (session.notice ?? "", Studio.muted)
        case let (_, .search(.mac(query), .running)): ("\(query.isInside ? "이 폴더 안" : "내 Mac") 검색 중…", Studio.muted)
        case let (_, .search(_, .running(entries))):
            ("하위 폴더 검색 중…" + (entries.isEmpty ? "" : " 지금까지 \(entries.count)개 ·") + " \(session.url.path)", Studio.muted)
        case (_, .search(_, .failed(let message))): ("검색하지 못했습니다: \(message)", .systemRed)
        case let (_, .search(.mac(query), .found(entries, issues))):
            ((["\(query.isInside ? "이 폴더 안" : "내 Mac") 검색 \(entries.count)개", "선택 \(selection.count)개"] + issues).joined(separator: " · "),
             issues.isEmpty ? Studio.muted : .systemOrange)
        case let (_, .search(_, .found(entries, issues))) where !issues.isEmpty:
            ("부분 검색 · 확인된 결과 \(entries.count)개 · 선택 \(selection.count)개 · 검색하지 못한 경로 \(issues.count)개\n"
                + issues.joined(separator: "\n"), .systemOrange)
        case (_, .search(_, .found(let entries, _))): ("하위 폴더 검색 \(entries.count)개 · 선택 \(selection.count)개 · \(session.url.path)", Studio.muted)
        default: (folderSummary(), Studio.muted)
        }
    }

    private func folderSummary() -> String {
        let count = rows.count < session.entries.count ? "\(session.entries.count)개 중 \(rows.count)개 표시" : "\(rows.count)개 항목"
        let selected = selection
        guard !selected.isEmpty else { return count }
        let size = bytes(of: selected).map { ", " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        guard selected.contains(where: { !$0.isDirectory }) else { return "\(count), 폴더 \(selected.count)개 선택\(size)" }
        return "\(count) · 선택 \(selected.count)개\(size)"
    }

    /// Folders count when the list says how large all of them are. Otherwise only files do.
    private func bytes(of selected: [FileEntry]) -> Int64? {
        let sums = selected.compactMap { $0.size ?? sizes[$0.url] }
        if sums.count == selected.count { return sums.reduce(0, +) }
        return selected.contains { !$0.isDirectory } ? selected.fileBytes : nil
    }
}
