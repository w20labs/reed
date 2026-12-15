import XCTest
@testable import Reed

/// A spoken correction is fixed by deleting the ABANDONED option and the
/// marker, keeping the new option. The gate accepted three edits that
/// keep the wrong option (cleanup model bench, 2026-12-15): Apple's model
/// produced the first, second and fourth; LvW-Dictate the fifth.
final class CleanupGateCorrectionTests: XCTestCase {
    private func verdict(_ input: String, _ output: String, repair: Bool) -> CleanupGate.Rejection? {
        CleanupGate.rejection(input: input, output: output, repairHint: repair)
    }

    // MARK: - The wrong option kept: refused with or without the repair hint

    func testDeletingTheNewOptionAfterTheMarkerIsRefused() {
        for repair in [false, true] {
            XCTAssertEqual(verdict("The meeting is at three, I mean four, in room B.",
                                   "The meeting is at three, in room B.", repair: repair), .wrongOption)
            XCTAssertEqual(verdict("Wait, what? No, I said the meeting is at noon, not midnight.",
                                   "The meeting is at noon, not midnight.", repair: repair), .wrongOption)
        }
    }

    func testDeletingOnlyTheMarkerKeepsBothOptionsAndIsRefused() {
        for repair in [false, true] {
            XCTAssertEqual(verdict("Let's meet on Thursday, no wait, Friday at ten.",
                                   "Let's meet on Thursday, Friday at ten.", repair: repair), .wrongOption)
            XCTAssertEqual(verdict("We should use Postgres, actually scratch that, SQLite for the prototype.",
                                   "We should use Postgres, SQLite for the prototype.", repair: repair), .wrongOption)
        }
    }

    /// "I mean" opening a sentence corrects nothing before it: the words
    /// are content, and deleting them is an unlicensed edit.
    func testLeadingIMeanIsContentNotAMarker() {
        XCTAssertEqual(verdict("I mean it when I say this matters.", "It when I say this matters.", repair: false),
                       .unlicensedDeletion)
    }

    // MARK: - Correct resolutions still pass

    func testCorrectResolutionsPass() {
        let fixes: [(String, String)] = [
            ("The meeting is at three, I mean four, in room B.", "The meeting is at four in room B."),
            ("Let's meet on Thursday, no wait, Friday at ten.", "Let's meet on Friday at ten."),
            ("We should use Postgres, actually scratch that, SQLite for the prototype.", "We should use SQLite for the prototype."),
            ("Let's meet at three, no, at four in the afternoon.", "Let's meet at four in the afternoon."),
            ("Send the invoice to Bob. Wait, no, to Alice, not Bob.", "Send the invoice to Alice, not Bob."),
            ("Send it to John, sorry, I mean Jane, by tomorrow.", "Send it to Jane by tomorrow."),
            ("Send it to Bob, no, send it to Alice.", "Send it to Alice."),
            ("Let's meet Tuesday, sorry, Wednesday at three.", "Let's meet Wednesday at three."),
            ("The budget is fifty, no, sixty thousand.", "The budget is sixty thousand."),
            ("I was thinking, I mean, we could ship it.", "I was thinking we could ship it."),
            // The new option re-uses words of the old one: the alignment's
            // tie must not read as the new option deleted.
            ("Meet at the office, no, at the cafe.", "Meet at the cafe."),
            ("Send Bob the file, no, send Alice the file.", "Send Alice the file."),
            ("Call me at seven, sorry, at eight tonight.", "Call me at eight tonight.")
        ]
        for (input, output) in fixes {
            XCTAssertNil(verdict(input, output, repair: false), "\(input) → \(output)")
        }
    }
}
