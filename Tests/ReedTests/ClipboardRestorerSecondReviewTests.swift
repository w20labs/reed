import AppKit
import XCTest
@testable import Reed

/// Second review of PR #30 (2026-12-16), replayed through the production
/// `deliver` path on a private pasteboard with a recorded clock.
final class ClipboardRestorerSecondReviewTests: XCTestCase {
    private var board: NSPasteboard!
    private var restorer: ClipboardRestorer!
    private var clock = ClipboardTestClock()
    /// Pending checks by paste, in schedule order (0.2 s, then 1 s).
    private var checks: [String: [() -> Void]] = [:]

    override func setUp() {
        board = NSPasteboard(name: .init("reed-tests-\(UUID().uuidString)"))
        clock = ClipboardTestClock()
        restorer = clock.restorer()
        checks = [:]
        board.clearContents()
        board.setString("original copy", forType: .string)
        board.setData(Data("<b>original copy</b>".utf8), forType: .html)
    }

    override func tearDown() { board.releaseGlobally() }

    private func paste(_ text: String, posted: Bool = true) {
        restorer.deliver(text, on: board, trusted: true, pressPaste: { posted }) { delay, check in
            checks[text, default: []].append(clock.onTime(delay, check))
        }
    }

    private func run(_ text: String, check index: Int) { checks[text]?[index]() }

    /// Another program re-writing `text` as plain text.
    private func echo(_ text: String, marker: Bool = false) {
        board.clearContents()
        board.setString(text, forType: .string)
        if marker { board.setString("com.example.manager", forType: .init("org.nspasteboard.source")) }
    }

    private func assertOriginal(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(board.string(forType: .string), "original copy", message, file: file, line: line)
        XCTAssertEqual(board.data(forType: .html), Data("<b>original copy</b>".utf8), message, file: file, line: line)
    }

    // MARK: - A copy that holds the same text is still the user's

    func testARichCopyOfTheSameTextIsNeverOverwritten() {
        paste("dictation")
        board.clearContents()
        board.setString("dictation", forType: .string)
        board.setData(Data("<i>dictation</i>".utf8), forType: .html)
        run("dictation", check: 0)
        run("dictation", check: 1)
        XCTAssertEqual(board.data(forType: .html), Data("<i>dictation</i>".utf8), "the rich copy stays")
    }

    func testAMultiItemCopyContainingTheTextIsNeverOverwritten() {
        paste("dictation")
        let text = NSPasteboardItem(), link = NSPasteboardItem()
        text.setString("dictation", forType: .string)
        text.setData(Data("<p>dictation</p>".utf8), forType: .html)
        link.setString("file:///tmp/report.pdf", forType: .fileURL)
        board.clearContents()
        board.writeObjects([text, link])
        run("dictation", check: 0)
        run("dictation", check: 1)
        XCTAssertEqual(board.pasteboardItems?.count, 2, "both items stay")
        XCTAssertEqual(board.string(forType: .fileURL), "file:///tmp/report.pdf")
    }

    func testARichSameTextCopyBetweenPastesIsWhatComesBack() {
        paste("one")
        board.clearContents()
        board.setString("one", forType: .string)
        board.setData(Data("<b>one</b>".utf8), forType: .html)
        paste("two")
        paste("three")
        for text in ["one", "two", "three"] { run(text, check: 0); run(text, check: 1) }
        XCTAssertEqual(board.data(forType: .html), Data("<b>one</b>".utf8), "the copy is not carried over by a snapshot")
    }

    func testAnEchoCarryingAClipboardManagerMarkerIsStillReeds() {
        paste("dictation")
        echo("dictation", marker: true)
        run("dictation", check: 0)
        assertOriginal("an org.nspasteboard.* marker does not make an echo a copy")
    }

    // MARK: - A late echo of an earlier paste is Reed's text too

    func testALateEchoOfAnEarlierPasteIsNotSavedAsTheUsersClipboard() {
        paste("A")                  // 0 ms
        paste("B")                  // 100 ms: carries the original
        echo("A")                   // 185 ms
        run("A", check: 0)          // 200 ms: superseded
        paste("C")                  // 250 ms: the clipboard holds A, Reed's text
        run("B", check: 0)          // 300 ms: superseded
        run("C", check: 0)          // 450 ms
        for text in ["A", "B", "C"] { run(text, check: 1) }
        assertOriginal("C restores the original, not A")
    }

    func testALateEchoAfterTheRestoreIsRestoredAgain() {
        paste("A")
        paste("B")
        run("A", check: 0)
        run("B", check: 0)          // 300 ms: restores the original
        assertOriginal("first restore")
        echo("A")                   // 410 ms
        run("A", check: 1)
        run("B", check: 1)          // 1.1 s
        assertOriginal("an echo of A after B restored is undone too")
    }

    // MARK: - A ⌘V that was never posted leaves the dictation

    func testAPasteWhoseCommandVWasNotPostedKeepsTheDictation() {
        paste("dictation", posted: false)
        XCTAssertNil(checks["dictation"], "no restore is scheduled")
        XCTAssertEqual(board.string(forType: .string), "dictation", "the only copy of the dictation stays")
    }

    func testANotPostedPasteCancelsAnEarlierPastesRestore() {
        paste("one")
        paste("two", posted: false)
        run("one", check: 0)
        run("one", check: 1)
        XCTAssertEqual(board.string(forType: .string), "two", "an earlier restore does not erase the undelivered dictation")
    }

    // MARK: - Reed's own Copy buttons

    func testReedsOwnCopyOfTheSameTextIsNeverOverwritten() {
        paste("dictation")
        restorer.cancelPendingRestores()   // Recent Dictations › Copy
        board.clearContents()
        board.setString("dictation", forType: .string)
        run("dictation", check: 0)
        run("dictation", check: 1)
        XCTAssertEqual(board.string(forType: .string), "dictation")
        XCTAssertNil(board.data(forType: .html), "the original is not restored over the copy")
    }
}
