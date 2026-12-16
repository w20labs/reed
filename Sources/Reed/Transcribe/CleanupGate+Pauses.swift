import Foundation

/// Where the transcript pauses, from its punctuation: what makes "no" a
/// marker ("no, one pill") and where a sentence ends. Split from
/// CleanupGate.swift for the length cap.
extension CleanupGate {
    /// Abbreviations whose period ends no sentence ("Dr. Lee", #31 review
    /// round 7). Single letters are initials ("U.S.", "J. Smith").
    static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "mt", "ft", "inc", "ltd", "co", "corp",
        "dept", "approx", "est", "fig", "gen", "gov", "lt", "col", "sgt", "capt", "rev", "hon", "e.g", "i.e"
    ]

    /// Token indices followed by a spoken pause in the transcript (a comma,
    /// semicolon or sentence end), by the mark: "no, one pill" is a marker,
    /// "no one" is not.
    static func pauseIndices(_ text: String, tokens: [GateVerdict.Token]) -> [Int: Character] {
        // Any whitespace and dashes may sit between the word and its mark
        // ("no-,", "no\t,"); a dash set off by a space is a pause itself
        // ("no — one"), one joining two words is not ("no-one"). Round 3.
        let dashes: Set<Character> = ["-", "‐", "‑", "‒", "–", "—", "―"]
        var result: [Int: Character] = [:]
        for i in tokens.indices {
            let word = text[tokens[i].characters]
            let rest = text[tokens[i].characters.upperBound...]
            let gap = rest.prefix(while: { $0.isWhitespace || dashes.contains($0) })
            let after = rest.dropFirst(gap.count)
            guard let mark = after.first, ",;:.!?…".contains(mark) else {
                if gap.contains(where: { dashes.contains($0) }), gap.contains(where: \.isWhitespace) || gap.count == rest.count {
                    result[i] = ","
                }
                continue
            }
            let next = gap.isEmpty ? after.dropFirst().first : nil
            // A mark inside a number or a word is no pause ("1.2", "1,200",
            // "a.m", "example.com"); a comma before a word still is ("no,one",
            // round 7).
            if mark == ".", next.map({ $0.isLetter || $0.isNumber }) == true { continue }
            if ",:".contains(mark), next?.isNumber == true, word.last?.isNumber == true { continue }
            // An abbreviation's or an initial's period ends nothing (round 7).
            if mark == ".", abbreviations.contains(tokens[i].text) || tokens[i].text.count == 1 { continue }
            result[i] = mark
        }
        return result
    }
}
