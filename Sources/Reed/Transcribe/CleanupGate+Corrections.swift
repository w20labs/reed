import Foundation

/// How CleanupGate reads a spoken correction: which marker words are cues,
/// which are said literally, and whether a deletion dropped a correction's
/// new option. Split from CleanupGate.swift for the file-length cap.
extension CleanupGate {
    /// A marker is a correction cue only with something after it: a
    /// trailing "No." is content ("Do it. No."). And "sorry" is a cue only
    /// between two options: an apology is content ("I'm sorry, I can't make
    /// it", "Sorry, I'm late", "really sorry about the delay" — field
    /// 2026-10-07, the model deleted "I'm sorry" and the gate let it).
    static func isCue(_ i: Int, _ tokens: [String]) -> Bool {
        guard markers.contains(tokens[i]), i < tokens.count - 1 else { return false }
        // "I mean it…" opening a sentence corrects nothing: content.
        if tokens[i] == "mean" { return i >= 2 && tokens[i - 1] == "i" }
        // "let's wait", "wait for me", "no way": the word itself, said (#31 review).
        if tokens[i] == "wait" { return !(i > 0 && waitLeads.contains(tokens[i - 1])) && !waitObjects.contains(tokens[i + 1]) }
        if tokens[i] == "no" { return !noObjects.contains(tokens[i + 1]) }
        guard tokens[i] == "sorry" else { return true }
        return i > 0 && !apologyLeads.contains(tokens[i - 1]) && !apologyObjects.contains(tokens[i + 1])
    }
    /// Folded words that make the next "sorry" an apology ("I'm", "so", "we're").
    static let apologyLeads: Set<String> = [
        "im", "am", "so", "very", "really", "truly", "terribly", "awfully", "were", "are", "is", "was",
        "be", "been", "feel", "felt", "youre", "theyre", "hes", "shes", "its", "say"
    ]
    /// Words after "sorry" that make it an apology ("sorry for", "sorry about").
    static let apologyObjects: Set<String> = ["for", "about", "to", "that"]
    /// Folded words that make the next "wait" a verb ("let's wait", "can't wait").
    static let waitLeads: Set<String> = [
        "lets", "let", "please", "cant", "can", "will", "ill", "well", "wed", "should", "must", "to", "just",
        "dont", "not", "could", "would", "might", "may", "gonna", "and", "i", "we", "you", "they"
    ]
    /// Words after "wait" that make it a verb ("wait for", "wait until").
    static let waitObjects: Set<String> = ["for", "until", "till", "up", "a", "on", "around", "here", "there", "outside", "longer"]
    /// Words after "no" that make it a determiner ("no way", "no problem").
    static let noObjects: Set<String> = [
        "way", "problem", "problems", "one", "longer", "idea", "doubt", "matter", "more", "thanks", "worries",
        "need", "rush", "reason", "time", "longer", "big", "other", "less"
    ]

    /// A span opening the input with "no", or a marker-free span opening it
    /// with a marker word used literally ("Wait for me", "I mean it").
    /// Openers and restarts never license either: nothing in the chunk comes
    /// before it to correct. A span with a real marker is a correction whose
    /// tied alignment can start at 0 ("We'll wait for you, no, we'll leave").
    static func leadsWithLiteral(_ span: Range<Int>, _ tokens: [String]) -> Bool {
        guard span.lowerBound == 0 else { return false }
        if tokens[0] == "no" { return true }
        guard !span.contains(where: { isCue($0, tokens) }) else { return false }
        return span.prefix(2).contains { markers.contains(tokens[$0]) }
    }

    /// A restart deletion reaching the end may only lose words kept
    /// elsewhere: a window slid over an LCS tie always "re-speaks" its first
    /// word, and "seven pm. Sorry, five pm." → "seven pm." lost the new
    /// option (field 2026-10-06). Markers and fillers do not count.
    static func losesNewOptionAtEnd(_ raw: Range<Int>, input: [String], output: [String]) -> Bool {
        guard raw.contains(input.count - 1) else { return false }
        if raw.contains(where: { isCue($0, input) }) {
            return dropsNewOption(raw, input: input, output: output, cue: { isCue($0, input) }, incidental: { fillers.contains(input[$0]) })
        }
        let kept = Set(output)
        return raw.contains { !kept.contains(input[$0]) && !isCue($0, input) && !fillers.contains(input[$0]) }
    }

    /// A span keeps a correction's wrong option when it drops content said
    /// after its last marker (the new option), or is only the marker,
    /// between two options. Judged on the deleted tokens themselves: the
    /// same word kept elsewhere in the output is a different occurrence
    /// ("…no, to Paris. I was just in Paris.", #31 review). An aside
    /// (", I mean,") is a filler, not a marker; "okay"/"actually" alone are
    /// not judged.
    static func keepsWrongOption(_ span: Range<Int>, input: [String], output: [String], asides: Set<Int>) -> Bool {
        let cue = { (i: Int) in isCue(i, input) && !asides.contains(i) }
        // A span reaching the end is the truncation rule's, as it always was.
        guard span.upperBound < input.count, span.contains(where: cue) else { return false }
        let incidental = { (i: Int) in cue(i) || fillers.contains(input[i]) || asides.contains(i) || functionWords.contains(input[i]) }
        if dropsNewOption(span, input: input, output: output, cue: cue, incidental: incidental) { return true }
        return span.lowerBound > 0 && span.allSatisfy(incidental)
            && span.contains { cue($0) && ["no", "wait", "sorry", "mean", "scratch", "rather"].contains(input[$0]) }
    }

    /// Whether a span holding a marker deleted the correction's new option
    /// (content after its last marker). With the old option KEPT (nothing
    /// but markers and incidentals before the first marker), deleting the
    /// new one is wrong however often its words appear elsewhere ("…no, to
    /// Paris. I was just in Paris.", #31 review). With the old option deleted
    /// too, the words after the marker may be the re-spoken frame ("Bob.
    /// Wait, no, send it to Alice"): wrong only if the output nowhere keeps them.
    static func dropsNewOption(_ span: Range<Int>, input: [String], output: [String],
                               cue: @escaping (Int) -> Bool, incidental: @escaping (Int) -> Bool) -> Bool {
        guard let first = span.first(where: cue), let last = span.last(where: cue) else { return false }
        func content(_ i: Int) -> Bool { !cue(i) && !incidental(i) && !functionWords.contains(input[i]) }
        let newOption = span.filter { $0 > last && content($0) }
        guard !newOption.isEmpty else { return false }
        if !span.contains(where: { $0 < first && content($0) }) { return true }
        let kept = Set(output)
        return newOption.contains { !kept.contains(input[$0]) }
    }
}
