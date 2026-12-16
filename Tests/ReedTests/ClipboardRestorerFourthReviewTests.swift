import AppKit
import XCTest
@testable import Reed

/// Fourth review of PR #30 (2026-12-16): late timers, UTF-16 byte order,
/// snapshot lifetime, the grace edge and the logged snapshot size. Private
/// pasteboard, production `deliver` path; each check runs at the time a
/// test gives it, late or on time.
final class ClipboardRestorerFourthReviewTests: XCTestCase {
    private var board: NSPasteboard!
    private let clock = ClipboardTestClock()
    private lazy var restorer = clock.restorer()
    private var checks: [String: [() -> Void]] = [:]
    private var logged: [ClipboardRestorer.Check] = []

    override func setUp() {
        board = NSPasteboard(name: .init("reed-tests-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("original copy", forType: .string)
        restorer.onCheck = { [unowned self] in logged.append($0) }
    }

    override func tearDown() { board.releaseGlobally() }

    private func paste(_ text: String, at time: TimeInterval) {
        clock.now = time
        restorer.deliver(text, on: board, trusted: true, pressPaste: { true }) { _, check in
            checks[text, default: []].append(check)
        }
    }

    /// Runs `text`'s check `index` when the timer actually fires.
    private func fire(_ text: String, check index: Int, at time: TimeInterval) {
        clock.now = time
        checks[text]?[index]()
    }

    private func copy(rich text: String, at time: TimeInterval) {
        clock.now = time
        board.clearContents()
        board.setString(text, forType: .string)
        board.setData(Data("<b>\(text)</b>".utf8), forType: .html)
    }

    private func writeItem(_ representations: [(String, Data)]) {
        let item = NSPasteboardItem()
        for (type, data) in representations { item.setData(data, forType: .init(type)) }
        board.clearContents()
        board.writeObjects([item])
    }

    // MARK: - A late timer is judged when it fires

    func testALateFirstCheckDoesNotRestoreUnderANewerPaste() {
        paste("same", at: 0)
        copy(rich: "new copy", at: 0.21)
        paste("same", at: 0.228)               // saves the new copy
        fire("same", check: 0, at: 0.234)      // A's 0.2 s check, 34 ms late
        XCTAssertEqual(board.string(forType: .string), "same", "B's ⌘V is 6 ms old: nothing is restored under it")
        fire("same", check: 3, at: 0.428)      // B's own first check (A: 0.2 s, 1 s, cleanup)
        XCTAssertEqual(board.data(forType: .html), Data("<b>new copy</b>".utf8), "B restores the new copy, not A's snapshot")
    }

    func testALateLastCheckDoesNotOverwriteACopyMadeAfterTheWindow() {
        paste("A", at: 0)
        fire("A", check: 0, at: 0.2)
        clock.now = 1.1                        // the user copies A on purpose
        board.clearContents()
        board.setString("A", forType: .string)
        fire("A", check: 1, at: 1.12)          // the 1 s check, late
        XCTAssertEqual(board.string(forType: .string), "A", "A's window closed at 1.05 s")
    }

    // MARK: - UTF-16 byte order

    func testANativeUTF16RepresentationThatDiffersIsTheUsersCopy() {
        paste("dictation", at: 0)
        clock.now = 0.3
        let native = "different".data(using: .utf16LittleEndian)!
        writeItem([("public.utf8-plain-text", Data("dictation".utf8)), ("public.utf16-plain-text", native)])
        fire("dictation", check: 1, at: 1.0)
        XCTAssertEqual(board.data(forType: .init("public.utf16-plain-text")), native, "the differing copy stays")
    }

    func testANativeUTF16EchoIsRestored() {
        paste("dictation", at: 0)
        clock.now = 0.3
        writeItem([("public.utf16-plain-text", "dictation".data(using: .utf16LittleEndian)!)])
        fire("dictation", check: 1, at: 1.0)
        XCTAssertEqual(board.string(forType: .string), "original copy", "a native UTF-16 echo is Reed's text")
    }

    func testExternalAndBOMUTF16AreReadInTheirOwnOrder() {
        let external = "dictation".data(using: .utf16BigEndian)!
        let withBOM = Data([0xFF, 0xFE]) + "dictation".data(using: .utf16LittleEndian)!
        // A BOM picks the order and stays in the text as U+FEFF, as in
        // AppKit's own UTF-8 form of the item (fifth review).
        let expected = [("public.utf16-external-plain-text", external, Array("dictation".utf8)),
                        ("public.utf16-plain-text", withBOM, [0xEF, 0xBB, 0xBF] + Array("dictation".utf8))]
        for (type, data, bytes) in expected {
            writeItem([(type, data)])
            XCTAssertEqual(ClipboardRestorer.plainText(on: board), bytes, type)
        }
    }

    // MARK: - Nothing outlives its window in memory

    func testNoSnapshotIsHeldAfterEveryCheckRan() {
        paste("one", at: 0)
        paste("two", at: 0.5)
        for (text, start) in [("one", 0.0), ("two", 0.5)] {
            fire(text, check: 0, at: start + 0.2)
            fire(text, check: 1, at: start + 1.0)
            fire(text, check: 2, at: start + ClipboardRestorer.cleanupDelay)
        }
        XCTAssertEqual(restorer.heldPasteCount, 0, "idle Reed holds no clipboard snapshot")
    }

    // MARK: - The grace edge and the log

    func testTheGraceEdgeDecidesTheSameWayAtAnyClockOrigin() {
        var actions: [ClipboardRestorer.CheckAction] = []
        for origin in [0.0, 1.0, 1000.3] {
            logged = []
            board.clearContents()
            board.setString("original copy", forType: .string)
            paste("A", at: origin)
            paste("B", at: origin + 0.05)
            fire("A", check: 0, at: origin + 0.05 + ClipboardRestorer.newerPasteGrace)
            actions.append(logged.last?.action ?? .left)
            restorer.cancelPendingRestores()
            checks = [:]
        }
        XCTAssertEqual(Set(actions).count, 1, "the same 150 ms decides the same way: \(actions)")
    }

    func testTheLogReportsTheSnapshotActuallyRestored() {
        paste("A", at: 0)
        clock.now = 0.3
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        first.setString("one", forType: .string)
        second.setString("two", forType: .string)
        board.clearContents()
        board.writeObjects([first, second])
        fire("A", check: 0, at: 0.31)
        paste("B", at: 0.4)                    // saves the two-item copy
        fire("A", check: 1, at: 1.0)           // restores B's snapshot
        XCTAssertEqual(logged.last?.action, .restored)
        XCTAssertEqual(logged.last?.savedItems, 2, "the two items restored, not A's one")
    }
}
