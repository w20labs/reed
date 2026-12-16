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
/// "The dictation" means one plain-text item holding a dictation's exact
/// text, the shape of Reed's own write and of an echo. A rich or multi-item
/// clipboard that merely contains the same text is a copy (review of PR #30).
/// One case content cannot tell apart: the user copying the very same text,
/// as plain text only, within a second of the paste.
final class ClipboardRestorer {
    /// One restorer for the app, so Reed's own Copy buttons can cancel a
    /// pending restore (`cancelPendingRestores()`).
    static let shared = ClipboardRestorer()

    /// The types a plain-text write (Reed's or an echo's) carries. Clipboard
    /// managers' `org.nspasteboard.*` markers ride along without changing
    /// what the item is.
    static let plainTextTypes: Set<String> = [
        NSPasteboard.PasteboardType.string.rawValue, "NSStringPboardType", "public.plain-text",
        "public.utf16-plain-text", "public.utf16-external-plain-text",
    ]

    /// When the clipboard is checked after the paste. The second check
    /// catches an echo that lands after the first restore (+0.41 s seen).
    static let checkDelays: [TimeInterval] = [0.2, 1.0]

    /// One paste: the user's clipboard as it was, and the text Reed put there.
    final class Paste {
        let pasteboard: NSPasteboard
        /// Each item's data by type: an `NSPasteboardItem` can be written to
        /// a pasteboard only once, and a second restore needs fresh items.
        let saved: [[(NSPasteboard.PasteboardType, Data)]]
        let text: String
        /// Every dictation of this run of back-to-back pastes: a late echo
        /// of an earlier one is Reed's text too, never the user's copy.
        let texts: Set<String>
        let generation: Int
        /// When the dictation went onto the clipboard (uptime), for the
        /// diagnostic's actual elapsed time.
        let started = DispatchTime.now().uptimeNanoseconds

        init(pasteboard: NSPasteboard, saved: [[(NSPasteboard.PasteboardType, Data)]], text: String,
             texts: Set<String>, generation: Int) {
            self.pasteboard = pasteboard
            self.saved = saved
            self.text = text
            self.texts = texts.union([text])
            self.generation = generation
        }
    }

    /// Bumped by every clipboard write of Reed's: a later paste or an
    /// untrusted delivery owns the clipboard, so an older paste's pending
    /// checks must not restore over it.
    private var generation = 0

    /// The latest paste while its checks are still pending. A paste that
    /// begins while the clipboard still holds this one's dictation (not yet
    /// restored, or echoed back) carries its snapshot: the clipboard then is
    /// Reed's own text, not the user's (review of PR #30).
    private var pending: Paste?

    /// True when the clipboard is one plain-text item holding one of `texts`.
    static func holdsOnly(_ texts: Set<String>, on pasteboard: NSPasteboard) -> Bool {
        guard let items = pasteboard.pasteboardItems, items.count == 1,
              items[0].types.allSatisfy({ plainTextTypes.contains($0.rawValue) || $0.rawValue.hasPrefix("org.nspasteboard.") }),
              let current = pasteboard.string(forType: .string) else { return false }
        return texts.contains(current)
    }

    /// Snapshots the clipboard, then puts `text` on it for the paste.
    func begin(_ text: String, on pasteboard: NSPasteboard) -> Paste {
        let saved: [[(NSPasteboard.PasteboardType, Data)]]
        var texts: Set<String> = []
        if let pending, pending.pasteboard == pasteboard, Self.holdsOnly(pending.texts, on: pasteboard) {
            saved = pending.saved
            texts = pending.texts
        } else {
            saved = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
        }
        generation += 1
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let paste = Paste(pasteboard: pasteboard, saved: saved, text: text, texts: texts, generation: generation)
        pending = paste
        return paste
    }

    /// Leaves `text` on the clipboard as the delivery itself (no
    /// Accessibility trust, so no ⌘V), and cancels every pending restore:
    /// one would erase the user's only copy of the dictation.
    func leave(_ text: String, on pasteboard: NSPasteboard) {
        generation += 1
        pending = nil
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// No pending restore may overwrite the clipboard: Reed's own Copy
    /// buttons just wrote the user's copy, or ⌘V was never posted.
    func cancelPendingRestores() {
        generation += 1
        pending = nil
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
        for (index, delay) in Self.checkDelays.enumerated() {
            let last = index == Self.checkDelays.count - 1
            after(delay) { [weak self] in
                guard let self else { return }
                self.restoreIfStillOurs(paste, scheduled: delay)
                if last, self.pending === paste { self.pending = nil }
            }
        }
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

    /// Sees every check after it is logged (tests).
    var onCheck: ((Check) -> Void)?

    /// Restores the user's clipboard while it still holds exactly the
    /// dictation and no later paste has taken over.
    @discardableResult
    func restoreIfStillOurs(_ paste: Paste, scheduled: TimeInterval = 0) -> Check {
        let board = paste.pasteboard
        let itemsBefore = board.pasteboardItems?.count ?? 0, changeBefore = board.changeCount
        let current = board.string(forType: .string)
        let ours = Self.holdsOnly(paste.texts, on: board)
        let action: CheckAction
        if paste.generation != generation {
            action = .superseded
        } else if ours {
            board.clearContents()
            let items = paste.saved.map { types in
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
            pasteID: paste.generation, scheduledMs: Int((scheduled * 1000).rounded()),
            elapsedMs: Int((DispatchTime.now().uptimeNanoseconds - paste.started) / 1_000_000),
            savedItems: paste.saved.count, itemsBefore: itemsBefore, changeBefore: changeBefore,
            hasText: current != nil, textMatches: ours,
            itemsAfter: board.pasteboardItems?.count ?? 0, changeAfter: board.changeCount, action: action)
        clog.info(check.line)
        onCheck?(check)
        return check
    }
}
