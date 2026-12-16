import AppKit
import XCTest
@testable import Reed

/// Third review of PR #30 (2026-12-16), replayed through the production
/// `deliver` path on a private pasteboard. The clock is set by each test, so
/// every paste and check happens at the reviewer's millisecond.
final class ClipboardRestorerThirdReviewTests: XCTestCase {
    private var board: NSPasteboard!
    private var now: TimeInterval = 0
    private lazy var restorer = ClipboardRestorer(clock: { [unowned self] in now })
    /// Each paste's checks, in schedule order (0.2 s, then 1 s).
    private var checks: [String: [() -> Void]] = [:]

    override func setUp() {
        board = NSPasteboard(name: .init("reed-tests-\(UUID().uuidString)"))
        board.clearContents()
        board.setString("original copy", forType: .string)
        board.setData(Data("<b>original copy</b>".utf8), forType: .html)
    }

    override func tearDown() { board.releaseGlobally() }

    private func paste(_ text: String, at time: TimeInterval) {
        now = time
        restorer.deliver(text, on: board, trusted: true, pressPaste: { true }) { _, check in
            checks[text, default: []].append(check)
        }
    }

    /// Runs `text`'s check `index` with the clock at its scheduled time.
    private func run(_ text: String, check index: Int, at time: TimeInterval) {
        now = time
        checks[text]?[index]()
    }

    private func write(plain text: String, at time: TimeInterval) {
        now = time
        board.clearContents()
        board.setString(text, forType: .string)
    }

    private func assertOriginal(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(board.string(forType: .string), "original copy", message, file: file, line: line)
        XCTAssertEqual(board.data(forType: .html), Data("<b>original copy</b>".utf8), message, file: file, line: line)
    }

    // MARK: - Every representation must hold the dictation's bytes

    func testAnItemWhoseUTF16TextDiffersIsTheUsersCopy() {
        let utf16 = NSPasteboard.PasteboardType("public.utf16-external-plain-text")
        // Both orders: whichever representation is read last must not decide.
        for differingFirst in [false, true] {
            board.clearContents()
            board.setString("original copy", forType: .string)
            paste("dictation", at: 0)
            now = 0.35
            let item = NSPasteboardItem()
            if differingFirst { item.setData("different words".data(using: .utf16)!, forType: utf16) }
            item.setData(Data("dictation".utf8), forType: .string)
            if !differingFirst { item.setData("different words".data(using: .utf16)!, forType: utf16) }
            board.clearContents()
            board.writeObjects([item])
            run("dictation", check: 1, at: 1.0)
            XCTAssertEqual(board.data(forType: utf16), "different words".data(using: .utf16),
                           "the differing copy stays (differing first: \(differingFirst))")
            restorer.cancelPendingRestores()
            checks = [:]
        }
    }

    func testACanonicallyEquivalentCopyWithOtherBytesIsTheUsersCopy() {
        let composed = "caf\u{E9}", decomposed = "cafe\u{301}"
        XCTAssertEqual(composed, decomposed, "Swift calls them equal")
        paste(composed, at: 0)
        write(plain: decomposed, at: 0.35)
        run(composed, check: 1, at: 1.0)
        XCTAssertEqual(board.data(forType: .string), Data(decomposed.utf8), "the decomposed copy stays")
    }

    func testAnEchoInPlainTextOfUnspecifiedEncodingIsRestored() {
        paste("dictation", at: 0)
        now = 0.3
        let item = NSPasteboardItem()
        item.setData(Data("dictation".utf8), forType: .init("public.plain-text"))
        board.clearContents()
        board.writeObjects([item])
        run("dictation", check: 1, at: 1.0)
        assertOriginal("a public.plain-text echo is Reed's text")
    }

    // MARK: - Each dictation is Reed's for its own window

    func testALateEchoAfterTheFirstRestoreIsUndoneWhenTheNextPasteStartedLater() {
        paste("A", at: 0)
        run("A", check: 0, at: 0.212)          // restores the original
        assertOriginal("first restore")
        paste("B", at: 0.255)                   // saves the original
        write(plain: "A", at: 0.423)            // the echo of A
        run("B", check: 0, at: 0.455)
        assertOriginal("A's echo is Reed's text while A's window is open")
        run("A", check: 1, at: 1.0)
        run("B", check: 1, at: 1.255)
        paste("C", at: 1.3)
        run("C", check: 0, at: 1.5)
        run("C", check: 1, at: 2.3)
        assertOriginal("C saved and restored the original, never A")
    }

    func testACopyOfAnEarlierDictationAfterItsWindowIsTheUsers() {
        paste("A", at: 0)
        paste("B", at: 0.15)                    // carries the original
        run("A", check: 0, at: 0.2)             // B's ⌘V is landing: stands aside
        run("B", check: 0, at: 0.35)
        assertOriginal("B restores the original")
        run("A", check: 1, at: 1.0)
        write(plain: "A", at: 1.05)             // the user copies A on purpose
        run("B", check: 1, at: 1.15)
        XCTAssertEqual(board.string(forType: .string), "A", "A's window closed at 1.05 s: the copy is the user's")
    }

    func testACheckRightAfterANewerPastesCommandVStandsAside() {
        paste("A", at: 0)
        paste("B", at: 0.1)
        run("A", check: 0, at: 0.2)
        XCTAssertEqual(board.string(forType: .string), "B", "B's ⌘V is 0.1 s old: A's check does not restore under it")
        run("B", check: 0, at: 0.3)
        assertOriginal("B's own check restores")
    }
}
