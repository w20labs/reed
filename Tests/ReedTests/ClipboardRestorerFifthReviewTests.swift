import AppKit
import XCTest
@testable import Reed

/// Fifth review of PR #30 (2026-12-16): a dictation retired before its
/// window closed, a stalled main queue, malformed UTF-16. Private
/// pasteboard, production `deliver` path; each check runs at the time a
/// test gives it. Per paste the recorded callbacks are: 0.2 s, 1 s, cleanup.
final class ClipboardRestorerFifthReviewTests: XCTestCase {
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

    private func paste(_ text: String, at time: TimeInterval) {
        clock.now = time
        restorer.deliver(text, on: board, trusted: true, pressPaste: { true }) { _, check in
            checks[text, default: []].append(check)
        }
    }

    private func fire(_ text: String, _ index: Int, at time: TimeInterval) {
        clock.now = time
        checks[text]?[index]()
    }

    private func echo(_ text: String, at time: TimeInterval) {
        clock.now = time
        board.clearContents()
        board.setString(text, forType: .string)
    }

    // MARK: - A dictation stays Reed's until its window closes

    func testALastCheckThatStoodAsideDoesNotRetireItsDictation() {
        paste("A", at: 0)
        fire("A", 0, at: 0.2)                  // restores the original
        paste("B", at: 0.9)
        fire("A", 1, at: 1.0)                  // stands aside: B is 0.1 s old
        echo("A", at: 1.01)                    // A's echo, A's window open to 1.05 s
        paste("C", at: 1.03)
        fire("C", 0, at: 1.23)
        XCTAssertEqual(board.string(forType: .string), "original copy", "C must not save A's echo as the user's copy")
    }

    func testANewerPastesLastCheckDoesNotRetireAnOlderOpenDictation() {
        paste("A", at: 0)
        paste("B", at: 0.05)
        fire("B", 0, at: 0.25)
        fire("B", 1, at: 1.0)                  // B's last check fires before A's
        echo("A", at: 1.01)
        paste("C", at: 1.03)
        fire("C", 0, at: 1.23)
        XCTAssertEqual(board.string(forType: .string), "original copy")
    }

    func testCleanupLetsGoOnlyOfClosedPastes() {
        paste("A", at: 0)
        paste("B", at: 0.9)
        fire("A", 0, at: 0.2)
        fire("A", 1, at: 1.0)
        fire("A", 2, at: ClipboardRestorer.cleanupDelay)
        XCTAssertEqual(restorer.heldPasteCount, 1, "B's window is still open")
        fire("B", 0, at: 1.1)
        fire("B", 1, at: 1.9)
        fire("B", 2, at: 0.9 + ClipboardRestorer.cleanupDelay)
        XCTAssertEqual(restorer.heldPasteCount, 0)
    }

    // MARK: - A stalled main queue

    func testAClipboardUntouchedSinceReedsWriteIsRestoredHoweverLateTheChecks() {
        paste("A", at: 0)
        fire("A", 0, at: 1.125)                // both checks held past the window
        XCTAssertEqual(board.string(forType: .string), "original copy")
    }

    func testAStalledCheckStillLeavesACopyTheUserMade() {
        paste("A", at: 0)
        echo("something else", at: 0.5)
        fire("A", 0, at: 1.125)
        XCTAssertEqual(board.string(forType: .string), "something else")
    }

    // MARK: - Malformed UTF-16

    func testAnOddLengthUTF16RepresentationIsTheUsersCopy() {
        paste("A", at: 0)
        clock.now = 0.3
        let odd = Data([0xFF, 0xFE, 0x41, 0x00, 0x20])
        let item = NSPasteboardItem()
        item.setData(Data("A".utf8), forType: .init("public.utf8-plain-text"))
        item.setData(odd, forType: .init("public.utf16-plain-text"))
        board.clearContents()
        board.writeObjects([item])
        fire("A", 1, at: 1.0)
        XCTAssertEqual(board.data(forType: .init("public.utf16-plain-text")), odd, "a truncated code unit is not the dictation")
    }

    func testMalformedTextNeverDecodes() {
        XCTAssertNil(ClipboardRestorer.decode(Data([0x41, 0x00, 0x20]), utf16Order: .utf16LittleEndian))
        XCTAssertNil(ClipboardRestorer.decode(Data([0x00, 0xD8]), utf16Order: .utf16LittleEndian), "a lone surrogate")
        XCTAssertNil(ClipboardRestorer.decode(Data([0xC3]), utf16Order: nil), "a cut UTF-8 sequence")
        XCTAssertEqual(ClipboardRestorer.decode(Data([0xEF, 0xBB, 0xBF, 0x41]), utf16Order: nil), "\u{FEFF}A",
                       "a UTF-8 BOM is text, never stripped")
    }
}
