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
    static func losesNewOptionAtEnd(_ raw: Range<Int>, input: [String], output: [String], pauses: [Int: Character],
                                    deleted: [Range<Int>]) -> Bool {
        guard raw.contains(input.count - 1) else { return false }
        let cue = { (i: Int) in isCue(i, input, pauses: pauses) }
        if raw.contains(where: cue) {
            return dropsNewOption(raw, input: input, cue: cue, skip: { fillers.contains(input[$0]) }, around: (pauses, deleted))
        }
        let kept = Set(output)
        return raw.contains { !kept.contains(input[$0]) && !cue($0) && !fillers.contains(input[$0]) }
    }

    /// A span keeps a correction's wrong option when it drops the new
    /// option (words said after its last marker), or is only the marker,
    /// between two options. An aside (", I mean,") is a filler, not a
    /// marker; "okay"/"actually" alone are not judged.
    static func keepsWrongOption(_ span: Range<Int>, input: [String], asides: Set<Int>, pauses: [Int: Character],
                                 deleted: [Range<Int>]) -> Bool {
        let cue = { (i: Int) in isCue(i, input, pauses: pauses) && !asides.contains(i) }
        // A span reaching the end is the truncation rule's, as it always was.
        guard span.upperBound < input.count, span.contains(where: cue) else { return false }
        // Openers and markers alone at the start are the opener rule's ("okay so").
        if span.lowerBound == 0, span.allSatisfy({ openers.contains(input[$0]) || cue($0) }) { return false }
        let skip = { (i: Int) in fillers.contains(input[i]) || asides.contains(i) }
        if dropsNewOption(span, input: input, cue: cue, skip: skip, around: (pauses, deleted)) { return true }
        // Only the marker deleted: both options stay. A preposition deleted
        // with it is the old option ("in, no, on the car" → "on the car").
        return span.lowerBound > 0 && span.allSatisfy({ cue($0) || skip($0) || endsMarker($0, input) })
            && span.contains { cue($0) && ["no", "wait", "sorry", "mean", "scratch", "rather"].contains(input[$0]) }
    }

    static func endsSentence(_ i: Int, _ pauses: [Int: Character]) -> Bool {
        pauses[i].map { ".!?…".contains($0) } ?? false
    }

    /// The "that" of "scratch that": part of the marker, not an option.
    static func endsMarker(_ i: Int, _ input: [String]) -> Bool {
        input[i] == "that" && i > 0 && input[i - 1] == "scratch"
    }

    /// Whether a deletion holding a marker took the correction's new option
    /// (the words said after its last marker). The alignment can place an
    /// equal deletion anywhere along a run of repeated words ("…in the car,
    /// no, on the car" deletes "no on the car" or "the car no on"), so every
    /// placement is read. Judged on the deleted words, never on the same
    /// word kept elsewhere ("…no, to Paris. I was just in Paris."), and a
    /// preposition or "one" counts as the new option ("no, on the car", "no,
    /// one pill"; #31 review rounds 1 and 2).
    static func dropsNewOption(_ span: Range<Int>, input: [String], cue: @escaping (Int) -> Bool,
                               skip: @escaping (Int) -> Bool,
                               around: (pauses: [Int: Character], deleted: [Range<Int>])) -> Bool {
        let (pauses, deleted) = around
        let content = { (i: Int) in !cue(i) && !skip(i) && !endsMarker(i, input) }
        var windows = [span]
        var left = span, right = span
        while left.lowerBound > 0, input[left.lowerBound - 1] == input[left.upperBound - 1] {
            left = (left.lowerBound - 1)..<(left.upperBound - 1); windows.append(left)
        }
        while right.upperBound < input.count, input[right.lowerBound] == input[right.upperBound] {
            right = (right.lowerBound + 1)..<(right.upperBound + 1); windows.append(right)
        }
        // Resolved when some placement ends at its last marker.
        let tail = { (window: Range<Int>) in window.last(where: cue).map { last in window.contains { $0 > last && content($0) } } }
        if windows.contains(where: { tail($0) == false }) { return false }
        // The old option kept in some placement, the new one deleted.
        let keepsOld = { (window: Range<Int>) in window.first(where: cue).map { first in !window.contains { $0 < first && content($0) } } }
        if windows.contains(where: { tail($0) == true && keepsOld($0) == true }) { return true }
        // Both deleted in every placement: the tail may only be a frame
        // re-spoken, in order, from the words kept before it in the sentence ("Bob. Wait, no,
        // send it to Alice"), with whatever is left restated by the words kept
        // right after the deletion ("on 5:00 PM, at 5:00 PM"). A mention
        // elsewhere is not the new option kept ("Add Bob, no, Alice, and call
        // Alice", rounds 3 and 4). Function words count when they are all
        // the tail has ("in, no, on until Friday").
        guard let last = span.last(where: cue) else { return false }
        let opens = (0..<span.lowerBound).last(where: { endsSentence($0, pauses) }).map { $0 + 1 } ?? 0
        let said = span.filter { $0 > last && content($0) }
        let words = said.filter { !functionWords.contains(input[$0]) }
        let counted = words.isEmpty ? Set(said) : Set(words)
        // Only words the output keeps: another deletion's words are not a
        // frame (round 5: "Alice, no, Carol said to call Bob, no, Alice").
        let gone = Set(deleted.flatMap { Array($0) })
        let counts = { (i: Int) in !gone.contains(i) && (words.isEmpty || !functionWords.contains(input[i])) }
        var frame = (opens..<span.lowerBound).filter(counts).map { input[$0] }[...]
        var rest = said.filter(counted.contains).map { input[$0] }[...]
        while let word = rest.first, let at = frame.firstIndex(of: word) {
            frame = frame[(at + 1)...]
            rest = rest.dropFirst()
        }
        // …and only in the tail's own sentence (round 5: "…call Alice. And
        // Alice will be at the desk").
        let closes = (last..<input.count).first(where: { endsSentence($0, pauses) }).map { $0 + 1 } ?? input.count
        let kept = (span.upperBound..<max(span.upperBound, closes)).filter(counts).prefix(rest.count).map { input[$0] }
        return Array(rest) != kept
    }
}
