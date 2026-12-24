import AppKit
import IHateFinderCore
import QuickLookThumbnailing

/// Two items that want the same name, as they were just before asking. Read off the main thread.
struct Clash: Sendable {
    let source: URL
    let existing: URL
    /// Both are folders whose contents can go together.
    let merges: Bool
    private let new: FileEntry?
    private let old: FileEntry?
    private let counts: [Int?]

    init(_ source: URL, _ existing: URL, _ ops: FileOps) {
        (self.source, self.existing, merges) = (source, existing, ops.canMerge(source, existing))
        (new, old) = (try? FileEntry(source, includeHidden: true), try? FileEntry(existing, includeHidden: true))
        counts = [new, old].map { entry in
            guard let entry, entry.isDirectory else { return nil }
            return try? FileManager.default.contentsOfDirectory(atPath: entry.url.path).count
        }
    }

    /// The first one is what Return means, and it never throws anything away.
    private var answers: [(title: String, answer: Conflict?)] {
        [merges ? ("합치기", .merge) : ("둘 다 유지", .keepBoth), ("바꾸기", .replace), ("건너뛰기", .skip)]
            + (merges ? [("둘 다 유지", .keepBoth)] : []) + [("전체 작업 취소", nil)]
    }

    func answer(_ response: NSApplication.ModalResponse) -> Conflict? {
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return answers.indices.contains(index) ? answers[index].answer : nil
    }

    @MainActor
    func dialog() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = merges ? "‘\(existing.lastPathComponent)’ 폴더가 이미 있습니다" : "‘\(existing.lastPathComponent)’이(가) 이미 있습니다"
        alert.informativeText = merges
            ? "합치면 두 폴더의 내용이 한 폴더에 모입니다. 안에 든 폴더도 합치고, 이름이 같은 파일은 내용이 다를 때만 다시 묻습니다. "
                + "바꾸면 이미 있는 폴더는 통째로 휴지통으로 갑니다."
            : "바꾸면 이미 있는 항목은 휴지통으로 갑니다."
        answers.forEach { alert.addButton(withTitle: $0.title) }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = merges ? "남은 폴더에도 모두 적용" : "남은 파일에도 모두 적용"
        let rows = Studio.column([row("넣을 항목", source, new, comparedTo: old, count: counts[0]),
                                  row("이미 있는 항목", existing, old, comparedTo: new, count: counts[1])], spacing: 12).size(width: 420)
        rows.frame.size = rows.fittingSize
        alert.accessoryView = rows
        return alert
    }

    @MainActor
    private func row(_ title: String, _ url: URL, _ entry: FileEntry?, comparedTo other: FileEntry?, count: Int?) -> NSView {
        let picture = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path)).size(width: 48, height: 48)
        picture.imageScaling = .scaleProportionallyUpOrDown
        if entry?.isDirectory == false, entry?.cloud?.isAway != true { Self.showThumbnail(of: url, in: picture) }
        let path = Studio.label(url.deletingLastPathComponent().path)
        path.toolTip = url.path
        let date = entry.map { "수정: \($0.modified.formatted(date: .abbreviated, time: .standard))" } ?? "확인할 수 없음"
        let labels = [Studio.label(title, font: .systemFont(ofSize: 12, weight: .semibold), color: Studio.ink), path,
                      Studio.label(([size(of: entry, count)] + marks(entry, other).filter { $0.contains("큼") }).joined(separator: " · "), color: Studio.ink),
                      Studio.label(([date] + marks(entry, other).filter { $0.contains("최신") }).joined(separator: " · "), color: Studio.ink)]
        for label in labels {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let row = Studio.row([picture, Studio.column(labels, spacing: 2)], spacing: 12)
        row.distribution = .fill
        return row
    }

    private func size(of entry: FileEntry?, _ count: Int?) -> String {
        guard let entry else { return "확인할 수 없음" }
        if entry.isDirectory { return count.map { "\(entry.kind) · 항목 \($0)개" } ?? entry.kind }
        return "\(entry.kind) · " + (entry.size.map(sizeText) ?? "크기를 알 수 없음")
    }

    /// What sets one apart from the other at a glance.
    private func marks(_ entry: FileEntry?, _ other: FileEntry?) -> [String] {
        guard let entry, let other else { return [] }
        let isLarger = entry.size.flatMap { size in other.size.map { size > $0 } } ?? false
        // Some disks only keep every other second.
        return (isLarger ? ["더 큼"] : []) + (entry.modified.timeIntervalSince(other.modified) >= 2 ? ["더 최신"] : [])
    }

    @MainActor
    private static func showThumbnail(of url: URL, in picture: NSImageView) {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: NSSize(width: 48, height: 48), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak picture] thumbnail, _ in
            guard let image = thumbnail?.nsImage else { return }
            DispatchQueue.main.async { picture?.image = image }
        }
    }
}

/// An answer that one thread gives and another waits for.
private final class Reply<Value: Sendable>: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var value: Value?

    func give(_ value: Value) {
        self.value = value
        ready.signal()
    }

    func wait() -> Value? {
        ready.wait()
        return value
    }
}

/// Asks on the main thread and waits off it.
private func answer<Value: Sendable>(_ ask: @escaping @MainActor @Sendable (@escaping @MainActor @Sendable (Value) -> Void) -> Void) -> Value? {
    let reply = Reply<Value>()
    DispatchQueue.main.async { ask { reply.give($0) } }
    return reply.wait()
}

/// The questions of running operations.
extension BrowserWindowController {
    func questions(of operation: FileOperation) -> Questions {
        let ops = focused.session.ops
        return Questions(resolve: { [weak self, weak operation] source, existing in
            let clash = Clash(source, existing, ops)
            return answer { reply in
                guard let self, let operation else { return reply(.skip) }
                self.settle(clash, in: operation, then: reply)
            } ?? .skip
        }, password: { [weak self, weak operation] archive, wasWrong in
            let password: String?? = answer { reply in
                guard let self, let operation else { return reply(nil) }
                self.askPassword(for: archive, wasWrong, in: operation, then: reply)
            }
            return password.flatMap { $0 }
        }, unlock: { [weak self, weak operation] urls in
            answer { reply in
                guard let self, let operation else { return reply(false) }
                self.askToUnlock(urls, in: operation, then: reply)
            } ?? false
        })
    }

    private func askToUnlock(_ urls: [URL], in operation: FileOperation, then reply: @escaping (Bool) -> Void) {
        let question = Confirmation.unlock(FileOperation.name(urls))
        if let decideUnlock { return reply(decideUnlock(question)) }
        ask(question.dialog(), in: operation) { reply($0 == .alertFirstButtonReturn) }
    }

    /// Asks once per name clash; "apply to the rest" answers the remaining clashes of the same kind.
    func settle(_ clash: Clash, in operation: FileOperation, then reply: @escaping (Conflict) -> Void) {
        if let remembered = operation.remembered[clash.merges] { return reply(remembered) }
        if let decideConflict {
            let choice = decideConflict(clash.source, clash.existing)
            if choice == nil { cancel(operation) }
            return reply(choice ?? .skip)
        }
        let dialog = clash.dialog()
        ask(dialog, in: operation) { [weak self] response in
            guard let choice = clash.answer(response) else {
                self?.cancel(operation)
                return reply(.skip)
            }
            if dialog.suppressionButton?.state == .on { operation.remembered[clash.merges] = choice }
            reply(choice)
        }
    }

    /// Asks in front of the tab the question belongs to.
    func ask(_ dialog: NSAlert, in operation: FileOperation, then answer: @escaping (NSApplication.ModalResponse) -> Void) {
        // It takes a moment to find out what to ask.
        guard operation.job?.isCancelled != true else { return answer(.cancel) }
        operation.question = (dialog, { [weak self, weak operation] response in
            operation?.question = nil
            operation?.asked = ProcessInfo.processInfo.systemUptime
            self?.showOperations()
            answer(response)
        })
        showOperations()
        callForAttention()
        whenFree(since: operation.asked) { [weak self] in
            // Someone may have cancelled the operation before they saw this.
            if let question = operation.question, question.dialog === dialog { self?.begin(dialog, then: question.answer) }
        }
    }
}
