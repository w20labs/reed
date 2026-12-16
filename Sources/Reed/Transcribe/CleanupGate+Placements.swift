import Foundation

/// Where a correction's deletion sits. The alignment can place an equal
/// deletion anywhere along a run of repeated words ("…in the car, no, on the
/// car" deletes "no on the car" or "the car no on"), and the gate compares
/// words, not punctuation, so each placement is a different reading of the
/// same output. Split from CleanupGate+Corrections.swift for the length cap.
extension CleanupGate {
    /// What a span's reading needs from outside the span.
    struct Surroundings {
        let pauses: [Int: Character]
        /// Every aligned deletion: another deletion's words are not kept.
        let deleted: [Range<Int>]
        /// Output tokens that end a sentence, and the output tokens the
        /// alignment matched to kept input words, in order.
        let outputStops: Set<Int>, outputMaybes: Set<Int>
        let matchedOutput: [Int]

        init(pauses: [Int: Character], deleted: [Range<Int>], output: String, added: [Int]) {
            self.pauses = pauses
            self.deleted = deleted
            let tokens = tokens(of: output)
            let marks = pauseIndices(output, tokens: tokens)
            outputStops = Set(marks.filter { ".!?…".contains($0.value) }.keys)
            outputMaybes = Set(marks.filter { $0.value == maybeStop }.keys)
            let unmatched = Set(added)
            matchedOutput = tokens.indices.filter { !unmatched.contains($0) }
        }
    }

    /// Every placement of `span` the alignment could equally have chosen,
    /// never reaching into another deletion (round 7).
    static func placements(_ span: Range<Int>, input: [String], blocked: Set<Int> = []) -> [Range<Int>] {
        var windows = [span]
        var left = span, right = span
        while left.lowerBound > 0, !blocked.contains(left.lowerBound - 1), input[left.lowerBound - 1] == input[left.upperBound - 1] {
            left = (left.lowerBound - 1)..<(left.upperBound - 1); windows.append(left)
        }
        while right.upperBound < input.count, !blocked.contains(right.upperBound), input[right.lowerBound] == input[right.upperBound] {
            right = (right.lowerBound + 1)..<(right.upperBound + 1); windows.append(right)
        }
        return windows
    }

    /// The placements whose sentence breaks agree best with the output's.
    /// For each pair of neighbouring kept words in the tied region, the
    /// input has a break between them (a sentence end on the first or on a
    /// deleted word between) or not, and the output has one after the first
    /// or not; the readings with the fewest disagreements are read. Round
    /// 6: "…call Alice. At noon, reply" → "Call Alice at noon. Reply" passed
    /// as a clean correction by reading "at noon" into the first sentence.
    /// A correction that merges two sentences ("Bob. Wait, no, send it to
    /// Alice") disagrees equally in every reading, so all are read.
    static func readings(_ span: Range<Int>, input: [String], around: Surroundings) -> [Range<Int>] {
        // This span's own deletion is one of its placements; every other
        // deletion stays deleted in every reading (round 7: one deletion's
        // reading counted its neighbour's words as kept).
        let own = placements(span, input: input)
        let others = Set(around.deleted.filter { !own.contains($0) }.flatMap { Array($0) })
        let windows = placements(span, input: input, blocked: others)
        let lo = windows.map(\.lowerBound).min() ?? span.lowerBound, hi = windows.map(\.upperBound).max() ?? span.upperBound
        // From the nearest kept word before the tied region to the nearest after it.
        let from = (0..<lo).last(where: { !others.contains($0) }) ?? lo
        let to = (hi..<input.count).first(where: { !others.contains($0) }) ?? (input.count - 1)
        let scored = windows.map { window -> (Range<Int>, Int) in
            let keptBefore = (0..<from).filter { !others.contains($0) }.count
            let region = (from...max(from, to)).filter { !window.contains($0) && !others.contains($0) }
            var disagreements = 0
            for (offset, (word, next)) in zip(region, region.dropFirst()).enumerated() {
                // A period that may end a sentence agrees with either reading
                // ("J. Smith" kept as "J. Jones"; round 11).
                let marks = (word..<next).compactMap { around.pauses[$0] }
                let inputBreak = marks.contains { ".!?…".contains($0) }, inputMaybe = marks.contains(maybeStop)
                let rank = keptBefore + offset, matched = rank < around.matchedOutput.count ? around.matchedOutput[rank] : -1
                let outputBreak = around.outputStops.contains(matched), outputMaybe = around.outputMaybes.contains(matched)
                if !(inputMaybe && !inputBreak) && !outputMaybe && inputBreak != outputBreak { disagreements += 1 }
            }
            return (window, disagreements)
        }
        let best = scored.map(\.1).min() ?? 0
        return scored.filter { $0.1 == best }.map(\.0)
    }

    /// Whether a deletion holding a marker took the correction's new option
    /// (the words said after its last marker), in every reading. Judged on
    /// the deleted words, never on the same word kept elsewhere ("…no, to
    /// Paris. I was just in Paris."), and a preposition or "one" counts as
    /// the new option ("no, on the car", "no, one pill"; #31 review rounds 1–2).
    static func dropsNewOption(_ span: Range<Int>, input: [String], cue: @escaping (Int) -> Bool,
                               skip: @escaping (Int) -> Bool, around: Surroundings) -> Bool {
        let pauses = around.pauses
        let content = { (i: Int) in !cue(i) && !skip(i) && !endsMarker(i, input) }
        let windows = readings(span, input: input, around: around)
        // Resolved when some reading ends each of its sentences that holds a
        // marker at that sentence's last marker: a deletion running into the
        // next sentence is read sentence by sentence, so the next sentence's
        // "No" closes nothing in this one (round 6).
        let tail = { (window: Range<Int>) -> Bool? in
            guard window.contains(where: cue) else { return nil }
            var start = window.lowerBound
            // A stop on the marker itself is its pause ("no… one pill"), not a sentence end.
            for i in window where (endsSentence(i, pauses) && !cue(i)) || i == window.upperBound - 1 {
                let sentence = start...i
                start = i + 1
                if let last = sentence.last(where: cue), sentence.contains(where: { $0 > last && content($0) }) { return true }
            }
            return false
        }
        if windows.contains(where: { tail($0) == false }) { return false }
        // The old option kept in some reading, the new one deleted.
        let keepsOld = { (window: Range<Int>) in window.first(where: cue).map { first in !window.contains { $0 < first && content($0) } } }
        if windows.contains(where: { tail($0) == true && keepsOld($0) == true }) { return true }
        return !windows.contains { reframes($0, input: input, cue: cue, content: content, around: around) }
    }

    /// Both options deleted: the tail may only be a frame re-spoken, in
    /// order, from the words kept before it in the sentence ("Bob. Wait, no,
    /// send it to Alice"), with whatever is left restated by the words kept
    /// right after it in its own sentence ("on 5:00 PM, at 5:00 PM"). A
    /// mention elsewhere is not the new option kept (rounds 3–5), another
    /// deletion's words are not kept (round 5), and words deleted from a
    /// later sentence are no part of the correction (round 6). Function
    /// words count when they are all the tail has ("in, no, on until Friday").
    static func reframes(_ span: Range<Int>, input: [String], cue: (Int) -> Bool, content: (Int) -> Bool,
                         around: Surroundings) -> Bool {
        let pauses = around.pauses
        guard let last = span.last(where: cue) else { return true }
        if let end = (last..<span.upperBound).first(where: { endsSentence($0, pauses) && !cue($0) }),
           span.contains(where: { $0 > end && content($0) }) { return false }
        let opens = (0..<span.lowerBound).last(where: { endsSentence($0, pauses) }).map { $0 + 1 } ?? 0
        let said = span.filter { $0 > last && content($0) }
        let words = said.filter { !functionWords.contains(input[$0]) }
        let counted = words.isEmpty ? Set(said) : Set(words)
        let gone = Set(around.deleted.flatMap { Array($0) })
        let counts = { (i: Int) in !gone.contains(i) && (words.isEmpty || !functionWords.contains(input[i])) }
        var frame = (opens..<span.lowerBound).filter(counts).map { input[$0] }[...]
        var rest = said.filter(counted.contains).map { input[$0] }[...]
        while let word = rest.first, let at = frame.firstIndex(of: word) {
            frame = frame[(at + 1)...]
            rest = rest.dropFirst()
        }
        let closes = (last..<input.count).first(where: { endsSentence($0, pauses) && !cue($0) }).map { $0 + 1 } ?? input.count
        let kept = (span.upperBound..<max(span.upperBound, closes)).filter(counts).prefix(rest.count).map { input[$0] }
        return Array(rest) == kept
    }
}
