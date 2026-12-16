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

    /// Review round 1 (PR #31): the new option said once more ELSEWHERE in
    /// the output does not stand in for the one the edit deleted.
    func testTheNewOptionKeptElsewhereDoesNotExcuseDeletingIt() {
        for repair in [false, true] {
            XCTAssertEqual(verdict("Go to London, no, to Paris. I was just in Paris.",
                                   "Go to London. I was just in Paris.", repair: repair), .wrongOption)
            // At the end of the input: the truncation rule, same reading.
            XCTAssertEqual(verdict("No, Alice at noon. Bob, no, Alice at noon.",
                                   "No, Alice at noon. Bob.", repair: repair), .truncation)
        }
    }

    /// Review round 1: a marker word used literally is content. Deleting it
    /// is never licensed, by the opener rule or by the repair hint.
    func testLiteralMarkerWordsAtTheStartAreContent() {
        for repair in [false, true] {
            XCTAssertEqual(verdict("Wait for me at the door.", "For me at the door.", repair: repair), .unlicensedDeletion)
            XCTAssertEqual(verdict("No, I don't think that's right.", "I don't think that's right.", repair: repair),
                           .unlicensedDeletion)
            XCTAssertEqual(verdict("I mean it when I say this matters.", "It when I say this matters.", repair: repair),
                           .unlicensedDeletion)
        }
    }

    /// Review round 2: an opener or filler before the literal word does not
    /// turn it into one ("Well, no, …" answers; "so, wait for me" asks).
    func testALiteralMarkerAfterAnOpenerIsStillContent() {
        for repair in [false, true] {
            XCTAssertEqual(verdict("Well, no, I don't think that's right.", "I don't think that's right.", repair: repair),
                           .unlicensedDeletion)
            XCTAssertEqual(verdict("Um, so, wait for me at the door.", "For me at the door.", repair: repair),
                           .unlicensedDeletion)
        }
        XCTAssertNotNil(verdict("Okay, so, I mean it this time.", "It this time.", repair: true))
        // The opener alone may still go.
        XCTAssertNil(verdict("Well, no, I don't think that's right.", "No, I don't think that's right.", repair: false))
    }

    /// Review round 2: a new option that is only a preposition, or "one"
    /// after a paused "no,", is still the new option.
    func testANewOptionOfFunctionWordsOrOneIsStillTheNewOption() {
        for repair in [false, true] {
            XCTAssertEqual(verdict("Put it in the car, no, on the car today.", "Put it in the car today.", repair: repair),
                           .wrongOption)
            XCTAssertEqual(verdict("Take two pills, no, one pill before bed.", "Take two pills before bed.", repair: repair),
                           .wrongOption)
        }
        XCTAssertNil(verdict("Put it in the car, no, on the car today.", "Put it on the car today.", repair: false))
        XCTAssertNil(verdict("Put it in, no, on the car.", "Put it on the car.", repair: false))
        // Both options deleted: the next sentence's "Paris" is not the new option.
        XCTAssertEqual(verdict("Go to London, no, to Paris. I was just in Paris.", "Go. I was just in Paris.", repair: true),
                       .wrongOption)
        XCTAssertNil(verdict("Take two pills, no, one pill before bed.", "Take one pill before bed.", repair: false))
        // "no one" without the pause is the pronoun: no marker licenses deleting it.
        XCTAssertEqual(verdict("There was no one at the door.", "There was at the door.", repair: false), .unlicensedDeletion)
    }

    /// Review round 3: both options deleted. A frame word does not excuse
    /// it, and neither does the same name said for another reason later.
    func testDeletingBothOptionsIsRefused() {
        for repair in [false, true] {
            XCTAssertNotNil(verdict("Leave it in, no, on until Friday.", "Leave it until Friday.", repair: repair))
            XCTAssertNotNil(verdict("Add Bob, no, Alice, and add an agenda item about Alice.",
                                    "Add an agenda item about Alice.", repair: repair))
        }
    }

    /// Review round 4: a mention of the new option somewhere near is not the
    /// new option kept. Only a re-spoken frame, in order, or a restatement
    /// kept right after the deletion excuses deleting both options.
    func testANearbyMentionDoesNotStandInForTheNewOption() {
        for repair in [false, true] {
            XCTAssertNotNil(verdict("Add Bob, no, Alice, and call Alice.", "Call Alice.", repair: repair))
            // Round 5: a later sentence's "Alice" does not keep this one's.
            XCTAssertNotNil(verdict("Call Bob, no, call Alice. And Alice will be at the desk.",
                                    "Call. And Alice will be at the desk.", repair: repair))
            // Round 5: a word another deletion removed is not a kept frame.
            XCTAssertNotNil(verdict("Alice, no, Carol said to call Bob, no, Alice, before noon.",
                                    "Carol said to call before noon.", repair: repair))
            XCTAssertNotNil(verdict("Call Bob, no, Alice, Alice and Dana, no, Erin.", "Call Dana.", repair: repair))
            // The old option's own words are deleted too: not a kept frame.
            XCTAssertNotNil(verdict("Leave it in the box, no, on the box until Friday.", "Leave it until Friday.", repair: repair))
            XCTAssertNotNil(verdict("Alice is waiting, so send the file to Bob, no, send the file to Alice before noon.",
                                    "Alice is waiting, so send the file before noon.", repair: repair))
        }
    }

    /// Review round 6: a deletion that runs into the next sentence is read
    /// sentence by sentence; the next sentence's "No" closes nothing here.
    func testADeletionAcrossASentenceEndIsReadPerSentence() {
        for repair in [false, true] {
            XCTAssertNotNil(verdict("Call Bob, no, call Alice. No, I don't have her number.",
                                    "Call Bob. I don't have her number.", repair: repair))
            XCTAssertNotNil(verdict("Call Alice at noon, tell Bob, no, call Alice. At noon, reply to the thread.",
                                    "Call Alice at noon. Reply to the thread.", repair: repair))
        }
        // The same words with the output's break where the input had it: a
        // clean correction, still accepted.
        XCTAssertNil(verdict("Call Alice at noon, tell Bob, no, call Alice. At noon, reply to the thread.",
                             "Call Alice. At noon, reply to the thread.", repair: false))
        // A correction said across a sentence end still passes.
        XCTAssertNil(verdict("Send the report to Bob. Wait, no, send it to Alice.", "Send the report to Alice.", repair: false))
    }

    /// Review round 7: a marker that ends its sentence ("okay?",
    /// "actually.", "sorry!") is a tag, not a cue for what follows.
    func testASentenceFinalTagIsNotACue() {
        for repair in [false, true] {
            XCTAssertNotNil(verdict("Call Bob, no, call Alice, I mean. No, her number is missing.",
                                    "Call Bob. Her number is missing.", repair: repair))
        }
        for tag in ["okay?", "actually.", "sorry!", "I mean."] {
            for repair in [false, true] {
                XCTAssertNotNil(verdict("Call Bob, no, call Alice, \(tag) No, I don't have her number.",
                                        "Call Bob. I don't have her number.", repair: repair), tag)
            }
        }
    }

    /// Review round 8: a real sentence end after an abbreviation, an initial
    /// or a digit still ends the sentence.
    func testASentenceEndAfterAnAbbreviationStillEndsIt() {
        for end in ["at 5 p.m.", "in the U.S.", "at Acme Inc.", "at gate 5.", "and so do I.", "on Oak St.", "with the Dr.", "at 6 ft."] {
            for repair in [false, true] {
                XCTAssertNotNil(verdict("Call Bob, no, call Alice \(end) No, I don't have her number.",
                                        "Call Bob. I don't have her number.", repair: repair), end)
            }
        }
        XCTAssertNil(verdict("I live in the U.S. No, Canada.", "I live in Canada.", repair: false))
        // Round 9: whatever quote or bracket opens the next sentence.
        for quoted in ["“No, I don’t have her number.”", "[No, I don't have her number.]", "(No, I don't have her number.)"] {
            XCTAssertNotNil(verdict("Call Bob, no, call Alice at 5 p.m. \(quoted)", "Call Bob. \(quoted.dropFirst(4))", repair: true), quoted)
        }
        // Round 11: any next sentence after a dotted abbreviation; "no." before lowercase.
        XCTAssertNotNil(verdict("Call Bob, no, call Alice at 5 p.m. On second thought, no, her number is missing.",
                                "Call Bob. Her number is missing.", repair: true))
        XCTAssertEqual(verdict("Take two pills, no. one pill before bed.", "Take two pills before bed.", repair: true), .wrongOption)
        for repair in [false, true] {
            XCTAssertNotNil(verdict("Meet at 5 p.m. today, email Bob, no, meet at 5 p.m. Today, send the report.",
                                    "Meet at 5 p.m. today. Send the report.", repair: repair))
        }
        // Round 10: a next sentence opening with an opener, or with content.
        XCTAssertNotNil(verdict("Call Bob, no, call Alice at 5 p.m. Well, no, her number is missing.",
                                "Call Bob. Her number is missing.", repair: true))
        XCTAssertNotNil(verdict("Send it to Pine Street, no, send it to Oak St. No, that office is closed.",
                                "Send it to Pine Street. That office is closed.", repair: true))
    }

    /// Review round 8: "no" and "wait" pause before the new option whatever the mark.
    func testAnExclaimedOrAskedMarkerStillCorrects() {
        for input in ["Take two pills, no! One pill before bed.", "Take two pills, no? One pill before bed.",
                      "Take two pills, wait! One pill before bed."] {
            XCTAssertEqual(verdict(input, "Take two pills before bed.", repair: true), .wrongOption, input)
            XCTAssertNil(verdict(input, "Take one pill before bed.", repair: false), input)
        }
    }

    /// Review round 7: an abbreviation's period ends no sentence.
    func testAbbreviationsEndNoSentence() {
        for (input, output) in [("Call Dr. Lee, no, Dr. Lee about the report.", "Call Dr. Lee about the report."),
                                ("Ask Ms. Kim, no, Ms. Kim's team.", "Ask Ms. Kim's team."),
                                ("Ship it in the U.S., no, in the U.S. and Canada.", "Ship it in the U.S. and Canada."),
                                // Round 9: an initial or abbreviation before a capitalised name.
                                ("Call J. Smith, no, J. Jones.", "Call J. Jones."),
                                ("Brief the U.S. House, no, the U.S. Senate.", "Brief the U.S. Senate."),
                                ("Meet at St. Mary's, no, St. Paul's.", "Meet at St. Paul's."),
                                // Round 10: a lowercase marker after the period, and month abbreviations.
                                ("Be there by 5 p.m., no, 6 p.m. no later than seven.", "Be there by 6 p.m. no later than seven."),
                                // Round 11: capitals inside names.
                                ("Ask Acme Inc. Support, no, Acme Inc. Sales about the report.", "Ask Acme Inc. Sales about the report."),
                                ("Call I. Smith, no, I. Jones.", "Call I. Jones."),
                                ("Call Dr. Sorry, no, Dr. Sorry about the report.", "Call Dr. Sorry about the report."),
                                // Round 12: a title inside an untied deletion; a marker's own stop.
                                ("Ask Dr. Lee for feedback, call Bob, no, ask Dr. Lee by noon.", "Ask Dr. Lee for feedback by noon."),
                                ("Call J. Smith, no. J. Jones before lunch.", "Call J. Jones before lunch.")]
            + ["Jan", "Feb", "Mar", "Apr", "Jun", "Jul", "Aug", "Sep", "Sept", "Oct", "Nov", "Dec"].map { (month: String) in
                ("Meet on \(month). 5, no, \(month). 12 near the office.", "Meet on \(month). 12 near the office.")
            } as [(String, String)] {
            XCTAssertNil(verdict(input, output, repair: false), input)
        }
    }

    /// Review round 7: two deletions of one chunk read together.
    func testTwoTiedDeletionsAreReadTogether() {
        XCTAssertNil(verdict("Send the report today, no, send the report. Email me, no, send the report today, please.",
                             "Send the report. Send the report today, please.", repair: false))
    }

    /// Review round 3: a dash, tab or no-break space before the comma is
    /// still the pause that makes "no" a marker.
    func testAPauseAfterADashOrAnyWhitespaceStillCounts() {
        for spoken in ["Take two pills, no-, one pill before bed.", "Take two pills, no\t, one pill before bed.",
                       "Take two pills, no\u{00A0}, one pill before bed.", "Take two pills, no — one pill before bed.",
                       "Take two pills, no… one pill before bed.", "Take two pills, no. One pill before bed.",
                       "Take two pills, no,one pill before bed."] {
            XCTAssertEqual(verdict(spoken, "Take two pills before bed.", repair: true), .wrongOption, spoken)
        }
        // A hyphen joining two words is not a pause: "no-one" is the pronoun.
        XCTAssertEqual(verdict("There was no-one at the door.", "There was at the door.", repair: false), .unlicensedDeletion)
    }

    /// Review round 3: a sentence opening inside the chunk is a start too.
    func testALiteralMarkerOpeningALaterSentenceIsContent() {
        for repair in [false, true] {
            XCTAssertEqual(verdict("Guard the door. Wait for me outside.", "Guard the door. For me outside.", repair: repair),
                           .unlicensedDeletion)
            XCTAssertNotNil(verdict("That works. No, I don't think so.", "That works. I don't think so.", repair: repair))
            // Round 4: an opener kept before it, or an ellipsis ending the sentence.
            XCTAssertEqual(verdict("Guard the door. Well, wait for me outside.", "Guard the door. Well, for me outside.",
                                   repair: repair), .unlicensedDeletion)
            XCTAssertEqual(verdict("Guard the door… Wait for me outside.", "Guard the door… For me outside.", repair: repair),
                           .unlicensedDeletion)
        }
    }

    // MARK: - Correct resolutions still pass

    /// Review round 1: "wait" governed by the word before it is the
    /// abandoned option, not a second marker.
    func testALiteralWaitBeforeTheMarkerIsTheAbandonedOption() {
        for repair in [false, true] {
            XCTAssertNil(verdict("Let's wait, no, go now.", "Let's go now.", repair: repair))
            XCTAssertNil(verdict("Please wait, sorry, send the file.", "Please send the file.", repair: repair))
            // A tied alignment can open the span at "we'll": still a correction.
            XCTAssertNil(verdict("We'll wait for you, no, we'll leave now.", "We'll leave now.", repair: repair))
        }
    }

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
            ("Call me at seven, sorry, at eight tonight.", "Call me at eight tonight."),
            // A repeat at the end: the alignment deletes the second saying,
            // an equal placement deletes the first.
            ("Meet at noon, sorry, at noon.", "Meet at noon.")
        ]
        for (input, output) in fixes {
            XCTAssertNil(verdict(input, output, repair: false), "\(input) → \(output)")
        }
    }
}
