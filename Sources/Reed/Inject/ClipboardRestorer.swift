import AppKit
import Foundation

private let clog = Log(category: "inject")

/// Puts the user's clipboard back after the clipboard+⌘V paste.
///
/// The restore is decided by what the clipboard holds, not by whether it
/// changed: another program can re-write the clipboard with its own current
/// text a fraction of a second after any change (seen 2026-10-17 with
/// Terminal in front: the same text, re-written 0.18–0.41 s later). The old
/// change-count guard read that echo as a new copy and skipped the restore,
/// leaving the dictation on the clipboard and the user's copy lost. Anything
/// other than the dictation is still the user's and is never overwritten.
///
/// "The dictation" is one plain-text item whose every text representation
/// holds a dictation's exact bytes (Reed's own write, or an echo of it), and
/// each dictation counts as Reed's only during its own checks' window. A
/// rich, multi-item or differing item is the user's copy, and so is the same
/// text copied after that window (reviews of PR #30). One case content
/// cannot tell apart: the user copying the very same bytes, as plain text
/// only, inside that dictation's own one-second window.
final class ClipboardRestorer {
    /// One restorer for the app, so Reed's own Copy buttons can cancel a
    /// pending restore (`cancelPendingRestores()`).
    static let shared = ClipboardRestorer()

    /// Plain-text types, and the byte order a BOM-less UTF-16 payload has
    /// (nil: UTF-8). `public.utf16-plain-text` is native order (Reed runs on
    /// Apple Silicon: little-endian); the external form is big-endian.
    /// Clipboard managers' `org.nspasteboard.*` markers ride along without
    /// changing the item.
    static let plainTextUTF16Order: [String: String.Encoding?] = [
        NSPasteboard.PasteboardType.string.rawValue: nil, "NSStringPboardType": nil, "public.plain-text": nil,
        "public.utf16-plain-text": .utf16LittleEndian, "public.utf16-external-plain-text": .utf16BigEndian,
    ]

    /// Decodes one plain-text representation, exactly: the text must encode
    /// back to the very bytes, so malformed or truncated input never passes
    /// for the dictation. Nothing is stripped: a UTF-16 BOM picks the byte
    /// order and stays in the text as U+FEFF, as it does in AppKit's own
    /// UTF-8 form of that item (review of PR #30).
    /// UTF-8, scalar by scalar: a BOM stays text (Foundation's decoder
    /// drops it), and any invalid byte is nil.
    static func exactUTF8(_ data: Data) -> String? {
        var decoder = UTF8(), bytes = data.makeIterator(), text = String.UnicodeScalarView()
        while true {
            switch decoder.decode(&bytes) {
            case .scalarValue(let scalar): text.append(scalar)
            case .emptyInput: return String(text)
            case .error: return nil
            }
        }
    }

    static func decode(_ data: Data, utf16Order: String.Encoding?) -> String? {
        guard var encoding = utf16Order else {
            return exactUTF8(data)
        }
        if data.starts(with: [0xFF, 0xFE]) { encoding = .utf16LittleEndian }
        if data.starts(with: [0xFE, 0xFF]) { encoding = .utf16BigEndian }
        guard let text = String(data: data, encoding: encoding), text.data(using: encoding) == data else { return nil }
        return text
    }

    /// When the clipboard is checked after the paste. The second check
    /// catches an echo that lands after the first restore (+0.41 s seen).
    static let checkDelays: [TimeInterval] = [0.2, 1.0]

    /// A check this soon after a newer paste's ⌘V stands aside: the target
    /// app may still be reading that paste's dictation, and that paste's own
    /// checks follow.
    static let newerPasteGrace: TimeInterval = 0.15

    /// Absorbs floating-point rounding at the grace and window edges, so the
    /// same interval decides the same way whatever the clock's origin.
    static let tolerance: TimeInterval = 1e-6

    /// A dictation counts as Reed's until its last check (plus timer slack).
    static let window: TimeInterval = (checkDelays.last ?? 1) + 0.05

    /// One paste: the user's clipboard as it was, and the text Reed put there.
    final class Paste {
        let pasteboard: NSPasteboard
        /// Each item's data by type: an `NSPasteboardItem` can be written to
        /// a pasteboard only once, and a second restore needs fresh items.
        let saved: [[(NSPasteboard.PasteboardType, Data)]]
        let text: String
        /// Logged as the paste ID.
        let id: Int
        /// The cancel generation it began in; a cancel since voids its checks.
        let generation: Int
        /// When the dictation went onto the clipboard, on the restorer's clock.
        let started: TimeInterval
        /// The change count Reed's own clear returned, when Reed's write then
        /// held (nil: another app wrote in between). Unchanged since, the
        /// clipboard is still Reed's dictation.
        var written: Int?
        /// Checks still to run: the paste is kept until they have.
        var pendingChecks = ClipboardRestorer.checkDelays.count

        init(pasteboard: NSPasteboard, saved: [[(NSPasteboard.PasteboardType, Data)]], text: String,
             id: Int, generation: Int, started: TimeInterval) {
            self.pasteboard = pasteboard
            self.saved = saved
            self.text = text
            self.id = id
            self.generation = generation
            self.started = started
        }

        func isOpen(at time: TimeInterval) -> Bool { time <= started + ClipboardRestorer.window + ClipboardRestorer.tolerance }
    }

    /// Seconds on a monotonic clock; a settable clock in tests.
    private let clock: () -> TimeInterval

    init(clock: @escaping () -> TimeInterval = { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1e9 }) {
        self.clock = clock
    }

    /// Bumped by every cancel: a cancelled paste's checks never restore.
    private var generation = 0
    private var pasteCount = 0

    /// Recent pastes, oldest first, while their windows may still matter.
    /// The last one's snapshot is the user's clipboard.
    private var recent: [Paste] = []

    /// The text one plain-text item holds, when every text representation
    /// agrees byte for byte; nil for anything else. Bytes, not `String`
    /// equality: canonically equivalent text is still a different copy.
    static func plainText(on pasteboard: NSPasteboard) -> [UInt8]? {
        guard let items = pasteboard.pasteboardItems, items.count == 1 else { return nil }
        var text: [UInt8]?
        for type in items[0].types where !type.rawValue.hasPrefix("org.nspasteboard.") {
            guard let order = plainTextUTF16Order[type.rawValue], let data = items[0].data(forType: type),
                  let decoded = decode(data, utf16Order: order) else { return nil }
            let bytes = Array(decoded.utf8)
            if let text, text != bytes { return nil }
            text = bytes
        }
        return text
    }

    /// True when the clipboard is one plain-text item holding one of `texts`.
    static func holdsOnly(_ texts: [String], on pasteboard: NSPasteboard) -> Bool {
        guard let current = plainText(on: pasteboard) else { return false }
        return texts.contains { Array($0.utf8) == current }
    }

    /// Snapshots the clipboard, then puts `text` on it for the paste. While
    /// the clipboard holds a dictation still in its window (not yet restored,
    /// or echoed back), the user's clipboard is the latest paste's snapshot.
    func begin(_ text: String, on pasteboard: NSPasteboard) -> Paste {
        let now = clock()
        recent.removeAll { $0.pasteboard != pasteboard }
        retireFinished(at: now)
        let saved: [[(NSPasteboard.PasteboardType, Data)]]
        if let latest = recent.last, isReeds(pasteboard, at: now) {
            saved = latest.saved
        } else {
            saved = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
        }
        let cleared = pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        afterWrite?(pasteboard)
        pasteCount += 1
        let paste = Paste(pasteboard: pasteboard, saved: saved, text: text, id: pasteCount,
                          generation: generation, started: now)
        paste.written = wrote && pasteboard.changeCount == cleared ? cleared : nil
        recent.append(paste)
        return paste
    }

    /// Leaves `text` on the clipboard as the delivery itself (no
    /// Accessibility trust, so no ⌘V), and cancels every pending restore:
    /// one would erase the user's only copy of the dictation.
    func leave(_ text: String, on pasteboard: NSPasteboard) {
        cancelPendingRestores()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// No pending restore may overwrite the clipboard: Reed's own Copy
    /// buttons just wrote the user's copy, or ⌘V was never posted.
    func cancelPendingRestores() {
        generation += 1
        recent.removeAll()
    }

    /// The clipboard side of the paste fallback: trusted, paste and restore;
    /// untrusted, leave the dictation there. `pressPaste` posts ⌘V and says
    /// whether it did (trust re-checked at the post, the event created);
    /// when it did not, the dictation on the clipboard is the only copy and
    /// is never restored over. `after` is the clock (the main queue in the
    /// app, a recorder in tests).
    func deliver(_ text: String, on pasteboard: NSPasteboard, trusted: Bool, pressPaste: () -> Bool,
                 after: (TimeInterval, @escaping () -> Void) -> Void) {
        guard trusted else {
            leave(text, on: pasteboard)
            clog.info("AX untrusted: dictation left on the clipboard, no ⌘V")
            return
        }
        let paste = begin(text, on: pasteboard)
        guard pressPaste() else {
            cancelPendingRestores()
            clog.info("⌘V not posted: dictation left on the clipboard")
            return
        }
        scheduleRestore(paste, after: after)
    }

    /// Schedules every check of `paste`; `after` is the clock (the main
    /// queue in the app, a recorder in tests).
    func scheduleRestore(_ paste: Paste, after: (TimeInterval, @escaping () -> Void) -> Void) {
        for delay in Self.checkDelays {
            after(delay) { [weak self] in self?.restoreIfStillOurs(paste, scheduled: delay) }
        }
        after(Self.cleanupDelay) { [weak self] in
            guard let self else { return }
            retireFinished(at: clock())
        }
    }

    /// After a paste's window has closed, its snapshot is let go: by time,
    /// never by its last check, which may stand aside while its window is
    /// still open (review of PR #30).
    static let cleanupDelay: TimeInterval = window + 0.05

    /// Drops pastes whose window has closed and whose own checks have all
    /// run: a stalled check still finds its paste (review of PR #30).
    func retireFinished(at time: TimeInterval) {
        recent.removeAll { !$0.isOpen(at: time) && $0.pendingChecks <= 0 }
    }

    /// The board is Reed's: untouched since the latest paste's own write
    /// (however late), or holding exactly a dictation still in its window.
    private func isReeds(_ board: NSPasteboard, at time: TimeInterval) -> Bool {
        let live = recent.filter { $0.pasteboard == board && $0.started <= time }
        if let latest = live.last, let written = latest.written, board.changeCount == written { return true }
        return Self.holdsOnly(live.filter { $0.isOpen(at: time) }.map(\.text), on: board)
    }

    /// One restore check, as logged: counts, change counts and booleans,
    /// never the clipboard's contents. Tells an empty clipboard Reed found
    /// (items before 0, left) from one Reed emptied (saved 0, restored).
    enum CheckAction: String { case restored, left, superseded }

    struct Check: Equatable {
        let pasteID: Int
        let scheduledMs: Int
        let elapsedMs: Int
        let savedItems: Int
        let itemsBefore: Int
        let changeBefore: Int
        let hasText: Bool
        let textMatches: Bool
        let itemsAfter: Int
        let changeAfter: Int
        let action: CheckAction

        var line: String {
            "clipboard check paste=\(pasteID) scheduled=\(scheduledMs)ms actual=\(elapsedMs)ms saved=\(savedItems)"
                + " before=\(itemsBefore) items cc=\(changeBefore) text=\(hasText) matches=\(textMatches)"
                + " after=\(itemsAfter) items cc=\(changeAfter) action=\(action.rawValue)"
        }
    }

    /// Runs between Reed's write and its ownership check (tests: another
    /// app's write landing in that gap).
    var afterWrite: ((NSPasteboard) -> Void)?

    /// Sees every check after it is logged (tests).
    var onCheck: ((Check) -> Void)?

    /// Restores the user's clipboard (the latest paste's snapshot) while it
    /// holds a dictation still in its window, unless a newer paste's ⌘V is
    /// still landing. Judged when the check actually runs: a late timer must
    /// see the pastes and the time that are real by then (review of PR #30).
    @discardableResult
    func restoreIfStillOurs(_ paste: Paste, scheduled: TimeInterval) -> Check {
        let board = paste.pasteboard, time = clock()
        let itemsBefore = board.pasteboardItems?.count ?? 0, changeBefore = board.changeCount
        let current = board.string(forType: .string)
        let live = recent.filter { $0.pasteboard == board && $0.started <= time }
        let ours = isReeds(board, at: time)
        let action: CheckAction
        var restoredItems = paste.saved.count
        if paste.generation != generation || !recent.contains(where: { $0 === paste }) {
            action = .superseded
        } else if let latest = live.last, time - latest.started < Self.newerPasteGrace - Self.tolerance {
            action = .superseded
        } else if ours, let latest = live.last {
            restoredItems = latest.saved.count
            board.clearContents()
            let items = latest.saved.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { board.writeObjects(items) }
            action = .restored
        } else {
            action = .left
        }
        let check = Check(
            pasteID: paste.id, scheduledMs: Int((scheduled * 1000).rounded()),
            elapsedMs: Int(((time - paste.started) * 1000).rounded()),
            savedItems: restoredItems, itemsBefore: itemsBefore, changeBefore: changeBefore,
            hasText: current != nil, textMatches: ours,
            itemsAfter: board.pasteboardItems?.count ?? 0, changeAfter: board.changeCount, action: action)
        paste.pendingChecks -= 1
        retireFinished(at: time)
        clog.info(check.line)
        onCheck?(check)
        return check
    }

    /// Pastes still held (tests: nothing outlives its last check).
    var heldPasteCount: Int { recent.count }
}
