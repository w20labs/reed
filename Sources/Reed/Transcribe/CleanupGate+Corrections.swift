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
    static func isCue(_ i: Int, _ tokens: [String], pauses: [Int: Character] = [:]) -> Bool {
        guard markers.contains(tokens[i]), i < tokens.count - 1 else { return false }
        // A marker that ends its sentence is a tag on it ("…, okay?",
        // "actually.", "sorry!", "I mean."), not a cue for the next one
        // (rounds 7–8). "no" and "wait" pause before the new option
        // whatever the mark ("no! One pill", "wait? No").
        if let mark = pauses[i], ".…?!".contains(mark), !["no", "wait"].contains(tokens[i]) { return false }
        // "I mean it…" opening a sentence corrects nothing: content.
        // Nor after openers alone ("Okay, so, I mean it"): nothing to correct.
        if tokens[i] == "mean" {
            return i >= 2 && tokens[i - 1] == "i" && tokens[..<(i - 1)].contains { !openers.contains($0) && !fillers.contains($0) }
        }
        // "let's wait", "wait for me", "no way": the word itself, said (#31
        // review). A pause after it ("no, one pill") ends that reading: the
        // next word is the new option, not its object (#31 review, round 2).
        let paused = pauses[i] != nil
        if tokens[i] == "wait" {
            return !(i > 0 && waitLeads.contains(tokens[i - 1])) && (paused || !waitObjects.contains(tokens[i + 1]))
        }
        if tokens[i] == "no" { return paused || !noObjects.contains(tokens[i + 1]) }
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
    /// with a marker word used literally ("Wait for me", "I mean it") —
    /// after any openers and fillers ("Well, no, …", "Um, so, wait for me",
    /// #31 review round 2). Openers and restarts never license either:
    /// nothing in the chunk comes before it to correct. A span with a real
    /// marker is a correction whose tied alignment can start at 0 ("We'll
    /// wait for you, no, we'll leave").
    static func leadsWithLiteral(_ span: Range<Int>, _ tokens: [String], pauses: [Int: Character]) -> Bool {
        // A sentence opening inside the chunk is a start too (round 3:
        // "Guard the door. Wait for me outside.").
        // Kept openers before it do not move the start (round 4: "Well, wait
        // for me" with "Well" kept), and an ellipsis ends a sentence too.
        var start = span.lowerBound
        while start > 0, !endsSentence(start - 1, pauses), openers.contains(tokens[start - 1]) || fillers.contains(tokens[start - 1]) {
            start -= 1
        }
        let opensSentence = start == 0 || endsSentence(start - 1, pauses)
        guard opensSentence,
              let head = span.first(where: { !openers.contains(tokens[$0]) && !fillers.contains(tokens[$0]) }) else { return false }
        if tokens[head] == "no" { return true }
        guard !span.contains(where: { isCue($0, tokens, pauses: pauses) }) else { return false }
        return (head..<min(head + 2, span.upperBound)).contains { markers.contains(tokens[$0]) }
    }

    /// A restart deletion reaching the end may only lose words kept
    /// elsewhere: a window slid over an LCS tie always "re-speaks" its first
    /// word, and "seven pm. Sorry, five pm." → "seven pm." lost the new
    /// option (field 2026-10-06). Markers and fillers do not count.
    static func losesNewOptionAtEnd(_ raw: Range<Int>, input: [String], output: [String], around: Surroundings) -> Bool {
        guard raw.contains(input.count - 1) else { return false }
        let cue = { (i: Int) in isCue(i, input, pauses: around.pauses) }
        if raw.contains(where: cue) {
            return dropsNewOption(raw, input: input, cue: cue, skip: { fillers.contains(input[$0]) }, around: around)
        }
        let kept = Set(output)
        return raw.contains { !kept.contains(input[$0]) && !cue($0) && !fillers.contains(input[$0]) }
    }

    /// A span keeps a correction's wrong option when it drops the new
    /// option (words said after its last marker), or is only the marker,
    /// between two options. An aside (", I mean,") is a filler, not a
    /// marker; "okay"/"actually" alone are not judged.
    static func keepsWrongOption(_ span: Range<Int>, input: [String], asides: Set<Int>, around: Surroundings) -> Bool {
        let cue = { (i: Int) in isCue(i, input, pauses: around.pauses) && !asides.contains(i) }
        // A span reaching the end is the truncation rule's, as it always was.
        guard span.upperBound < input.count, span.contains(where: cue) else { return false }
        // Openers and markers alone at the start are the opener rule's ("okay so").
        if span.lowerBound == 0, span.allSatisfy({ openers.contains(input[$0]) || cue($0) }) { return false }
        let skip = { (i: Int) in fillers.contains(input[i]) || asides.contains(i) }
        if dropsNewOption(span, input: input, cue: cue, skip: skip, around: around) { return true }
        // Only the marker deleted: both options stay. A preposition deleted
        // with it is the old option ("in, no, on the car" → "on the car").
        return span.lowerBound > 0 && span.allSatisfy({ cue($0) || skip($0) || endsMarker($0, input) })
            && span.contains { cue($0) && ["no", "wait", "sorry", "mean", "scratch", "rather"].contains(input[$0]) }
    }

    /// A sentence end, or a period that may be one ("p.m. On second
    /// thought"): the strict reading, so a next sentence's marker never
    /// closes this one's correction (round 11).
    static func endsSentence(_ i: Int, _ pauses: [Int: Character]) -> Bool {
        pauses[i].map { ".!?…".contains($0) || $0 == maybeStop } ?? false
    }

    /// The "that" of "scratch that": part of the marker, not an option.
    static func endsMarker(_ i: Int, _ input: [String]) -> Bool {
        input[i] == "that" && i > 0 && input[i - 1] == "scratch"
    }
}
