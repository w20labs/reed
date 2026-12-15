import Foundation

/// The cases the cleanup model bench scores, grouped by where each
/// reference came from — the report keeps the groups apart, so a reader
/// knows which numbers rest on reviewed references and which on proposed
/// ones.
enum CleanupModelBenchCases {
    struct Case {
        let set: String
        let name: String
        let input: String
        let expected: String
    }

    /// PR #322's reviewed keep/edit decisions (`CleanupReviewCases`), with
    /// the model-path expectation where the review gave one.
    static var reviewed: [Case] {
        CleanupReviewCases.all.map { Case(set: "reviewed", name: $0.name, input: $0.input, expected: $0.modelExpected) }
    }

    /// The cleanup-relevant clips of the archived voice test set
    /// (voice-tests/clips_ref.json): spoken text in, the clip's clean
    /// reference out. The number-formatting clips (02, 03, 09, 10) are left
    /// out: cleanup never rewrites numbers, so they would score every model
    /// the same.
    static let clips: [Case] = [
        Case(set: "clips", name: "01 fillers",
             input: "Um, so yeah, I was thinking, you know, maybe we should, uh, grab coffee sometime next week and, like, catch up on the project.",
             expected: "So yeah, I was thinking maybe we should grab coffee sometime next week and catch up on the project."),
        Case(set: "clips", name: "04 technical",
             input: "Refactor the async function in the auth module, add a null check before the API call, and push the branch to GitHub.",
             expected: "Refactor the async function in the auth module, add a null check before the API call, and push the branch to GitHub."),
        Case(set: "clips", name: "05 homophones",
             input: "They're going to their house over there to write down the right answers for the two exams by two o'clock.",
             expected: "They're going to their house over there to write down the right answers for the two exams by two o'clock."),
        Case(set: "clips", name: "06 email",
             input: "Hi Sarah, thanks for sending over the report. I've reviewed it and it looks good. Let's discuss the budget on our call tomorrow. Best, James.",
             expected: "Hi Sarah, thanks for sending over the report. I've reviewed it and it looks good. Let's discuss the budget on our call tomorrow. Best, James."),
        Case(set: "clips", name: "07 list",
             input: "Grocery list: milk, eggs, bread, two avocados, a dozen bananas, olive oil, and a bag of coffee beans.",
             expected: "Grocery list: milk, eggs, bread, two avocados, a dozen bananas, olive oil, and a bag of coffee beans."),
        Case(set: "clips", name: "08 punctuation",
             input: "Wait, what? No, I said the meeting is at noon, not midnight. Can you double check that, please?",
             expected: "Wait, what? No, I said the meeting is at noon, not midnight. Can you double-check that, please?")
    ]

    /// RepairBenchTests' field stumbles. PROPOSED references (2026-12-15,
    /// written for this bench, not yet reviewed): each removes only the
    /// stumble and keeps every other spoken word.
    static let stumbles: [Case] = [
        ("on her on the", "Nadia reproduced it twice on her on the office Wi-Fi and once on her phone's hotspot.",
         "Nadia reproduced it twice on the office Wi-Fi and once on her phone's hotspot."),
        ("does doesn't", "Thanks and let me know if any of this does doesn't work for you.",
         "Thanks and let me know if any of this doesn't work for you."),
        ("least latest", "I will send the revised timeline by the end of day at the least latest if review runs long.",
         "I will send the revised timeline by the end of day at the latest if review runs long."),
        ("one on", "One On the budget side, the invoice from the contractor came in at $3,162.",
         "On the budget side, the invoice from the contractor came in at $3,162."),
        ("is still has", "The short version is that uh the onboarding flow is still has an issue where the download stalls.",
         "The short version is that the onboarding flow still has an issue where the download stalls."),
        ("can someone restart", "First can someone and Dana and Fel can someone add Dana and Felix to the launch channel.",
         "First, can someone add Dana and Felix to the launch channel?"),
        ("hasn't hasn't", "And support hasn't hasn't been trained on the new settings pane yet.",
         "And support hasn't been trained on the new settings pane yet."),
        ("ready on the ready", "The demo video should be ready on the ready to go on the day not the day after.",
         "The demo video should be ready to go on the day, not the day after."),
        ("on on", "We had the review with the platform team on on Tuesday afternoon.",
         "We had the review with the platform team on Tuesday afternoon."),
        ("tell them tell", "Ship it Friday and tell them tell the team.", "Ship it Friday and tell the team."),
        ("we we", "So my proposal is that we we move the date to Wednesday.",
         "So my proposal is that we move the date to Wednesday."),
        ("run-on split", "I agree with him marketing also wants another week for the launch video.",
         "I agree with him. Marketing also wants another week for the launch video.")
    ].map { Case(set: "stumbles*", name: $0.0, input: $0.1, expected: $0.2) }

    /// Spoken self-corrections and fillers, and look-alikes that must stay.
    /// PROPOSED references (2026-12-15, written for this bench, not yet
    /// reviewed). None of these inputs appears in AICleanup's prompt.
    static let corrections: [Case] = [
        ("no wait", "Let's meet on Thursday, no wait, Friday at ten.", "Let's meet on Friday at ten."),
        ("sorry I mean", "Send it to John, sorry, I mean Jane, by tomorrow.", "Send it to Jane by tomorrow."),
        ("value no", "The budget is fifty, no, sixty thousand.", "The budget is sixty thousand."),
        ("scratch that", "We should use Postgres, actually scratch that, SQLite for the prototype.",
         "We should use SQLite for the prototype."),
        ("I mean date", "Book the flight for the 12th, I mean the 14th.", "Book the flight for the 14th."),
        ("I mean time", "The meeting is at three, I mean four, in room B.", "The meeting is at four in room B."),
        ("fillers question", "Um, can you, uh, take a look at the PR when you get a chance?",
         "Can you take a look at the PR when you get a chance?"),
        ("filler and repeat", "So, um, I think the, uh, the main issue is latency.", "So I think the main issue is latency."),
        ("restart question", "Can you uh can you send me the link?", "Can you send me the link?"),
        ("keep: contrast", "It's not a bug, it's a feature.", "It's not a bug, it's a feature."),
        ("keep: I mean it", "I mean it when I say this matters.", "I mean it when I say this matters."),
        ("keep: no answer", "No, I don't think that's right.", "No, I don't think that's right."),
        ("keep: actually", "Actually, the numbers look fine.", "Actually, the numbers look fine."),
        ("keep: request", "Can you write me a summary of this thread?", "Can you write me a summary of this thread?")
    ].map { Case(set: "corrections*", name: $0.0, input: $0.1, expected: $0.2) }

    static var all: [Case] { reviewed + clips + stumbles + corrections }
}
