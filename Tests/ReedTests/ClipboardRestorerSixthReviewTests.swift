import AppKit
import XCTest
@testable import Reed

/// Sixth review of PR #30 (2026-12-16): another app's write taken for
/// Reed's, a cleanup that dropped a stalled paste, a UTF-8 BOM stripped.
/// Private pasteboard; per paste the recorded callbacks are 0.2 s, 1 s,
/// cleanup.
final class ClipboardRestorerSixthReviewTests: XCTestCase {
    private var board: NSPasteboard!
    private let clock = ClipboardTestClock()
    private lazy var restorer = clock.restorer()
    private var checks: [String: [() -> Void]] = [:]

    override func setUp() {
        board = NSPasteboard(name: .init("reed-tests-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("original copy", forType: .string)
    }

    override func tearDown() { board.releaseGlobally() }

    private func paste(_ text: String, at time: TimeInterval, then: (() -> Void)? = nil) {
        clock.now = time
        restorer.deliver(text, on: board, trusted: true, pressPaste: { then?(); return true }) { _, check in
            checks[text, default: []].append(check)
        }
    }

    private func fire(_ text: String, _ index: Int, at time: TimeInterval) {
        clock.now = time
        checks[text]?[index]()
    }

    // MARK: - Reed's own write

    func testAWriteThatIsNotReedsIsNeverTakenForIt() {
        // Another app writes in the gap after Reed's write, before Reed
        // records it: the board is not Reed's write.
        restorer.afterWrite = { board in
            board.clearContents()
            board.setString("rich", forType: .string)
            board.setData(Data("<b>rich</b>".utf8), forType: .html)
        }
        paste("A", at: 0)
        fire("A", 0, at: 1.2)                  // late: the window is closed
        XCTAssertEqual(board.data(forType: .html), Data("<b>rich</b>".utf8))
    }

    func testTheWriteIsRecordedFromReedsOwnClear() {
        let paste = restorer.begin("A", on: board)
        XCTAssertEqual(paste.written, board.changeCount, "the count Reed's clear returned, still current")
    }

    // MARK: - A stalled check keeps its paste

    func testAnOlderPastesCleanupDoesNotDropAPasteWithChecksToRun() {
        paste("A", at: 0)
        fire("A", 0, at: 0.2)
        fire("A", 1, at: 1.0)
        paste("B", at: 1.02)
        fire("A", 2, at: 2.5)                  // A's cleanup, after a stall past B's window
        fire("B", 0, at: 2.5)                  // B's checks, stalled too
        XCTAssertEqual(board.string(forType: .string), "original copy", "B's untouched board is restored")
        fire("B", 1, at: 2.5)
        fire("B", 2, at: 2.6)
        XCTAssertEqual(restorer.heldPasteCount, 0)
    }

    // MARK: - UTF-8 BOM

    func testAUTF8CopyWithABOMIsTheUsersCopy() {
        paste("A", at: 0)
        clock.now = 0.3
        let item = NSPasteboardItem()
        item.setData(Data([0xEF, 0xBB, 0xBF, 0x41]), forType: .init("public.utf8-plain-text"))
        board.clearContents()
        board.writeObjects([item])
        fire("A", 1, at: 1.0)
        XCTAssertEqual(board.data(forType: .init("public.utf8-plain-text")), Data([0xEF, 0xBB, 0xBF, 0x41]))
    }

    func testAnEchoOfADictationThatStartsWithABOMIsRestored() {
        paste("\u{FEFF}A", at: 0)
        clock.now = 0.3
        board.clearContents()
        board.setString("\u{FEFF}A", forType: .string)
        fire("\u{FEFF}A", 1, at: 1.0)
        XCTAssertEqual(board.string(forType: .string), "original copy")
    }
}
