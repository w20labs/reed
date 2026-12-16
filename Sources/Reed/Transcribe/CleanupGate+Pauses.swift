import Foundation

/// Where the transcript pauses, from its punctuation: what makes "no" a
/// marker ("no, one pill") and where a sentence ends. Split from
/// CleanupGate.swift for the length cap.
extension CleanupGate {
    /// Abbreviations whose period may or may not end a sentence: "Dr. Lee"
    /// and "Oak St. No, …", "J. Smith" and "…at 5 p.m. No, …". Single
    /// letters and digits read the same way ("U.S.", "I.", "5.").
    static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "mt", "ft", "gen", "gov", "lt", "col", "sgt", "capt", "rev", "hon", "vs",
        "inc", "ltd", "co", "corp", "jr", "sr", "dept", "approx", "est", "fig", "etc", "ave", "rd", "blvd"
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
            // A period then another mark ("U.S., no"): the second is the pause.
            let marks = after.prefix(while: { ",;:.!?…".contains($0) })
            guard var mark = marks.first, ",;:.!?…".contains(mark) else {
                if gap.contains(where: { dashes.contains($0) }), gap.contains(where: \.isWhitespace) || gap.count == rest.count {
                    result[i] = ","
                }
                continue
            }
            if mark == ".", let other = marks.dropFirst().first(where: { $0 != "." }) { mark = other }
            let next = gap.isEmpty ? after.dropFirst().first : nil
            // A mark inside a number or a word is no pause ("1.2", "1,200",
            // "a.m", "example.com"); a comma before a word still is ("no,one",
            // round 7).
            if mark == ".", next.map({ $0.isLetter || $0.isNumber }) == true { continue }
            if ",:".contains(mark), next?.isNumber == true, word.last?.isNumber == true { continue }
            // An abbreviation's, an initial's or a digit's period can't say
            // whether it ends a sentence; it matters only when the next
            // sentence opens with a correction marker, which must not read as
            // this one's ("Oak St. No, that office…"). So it ends one exactly
            // then, read from the next word, never its case or the quotes and
            // brackets before it ("J. Smith", "p.m. “No, …”"; rounds 7–9).
            if mark == ".", abbreviations.contains(tokens[i].text) || tokens[i].text.count == 1 {
                guard i + 1 < tokens.count, markers.contains(tokens[i + 1].text) else { continue }
            }
            result[i] = mark
        }
        return result
    }
}
