import Foundation

/// Where the transcript pauses, from its punctuation: what makes "no" a
/// marker ("no, one pill") and where a sentence ends. Split from
/// CleanupGate.swift for the length cap.
extension CleanupGate {
    /// A period that may or may not end a sentence: "…at 5 p.m. On second
    /// thought, no, …" and "Call J. Smith", "Acme Inc. Sales". Punctuation
    /// can't tell them apart (#31 review rounds 7–11), so the gate reads
    /// both ways: a strict check takes it as a sentence end, and choosing
    /// between readings of a tied deletion lets it agree with either.
    static let maybeStop: Character = "\u{2024}"
    /// Titles: before a capitalised word that is no marker or opener, a
    /// name follows and the period ends nothing ("Ask Dr. Lee by noon",
    /// round 12). Initials read the same way ("J. Smith"; not "I.").
    static let titles: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "mt", "gen", "gov", "lt", "col", "sgt", "capt", "rev", "hon", "vs"
    ]
    /// Abbreviations whose period is such a period. Single
    /// letters and digits read the same way ("U.S.", "I.", "5.").
    static let abbreviations: Set<String> = titles.union([
        "ft", "inc", "ltd", "co", "corp", "jr", "sr", "dept", "approx", "est", "fig", "etc", "ave", "rd", "blvd",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun"
    ])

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
            // An abbreviation's, an initial's or a digit's period may end a
            // sentence wherever another word follows; at the end it does. No
            // guess from the next word's case (rounds 7–11).
            let folded = tokens[i].text
            if mark == ".", abbreviations.contains(folded) || folded.count == 1, i + 1 < tokens.count {
                // An initial stands alone: the "m" of "p.m." or the "s" of
                // "U.S." is no initial (round 10, "p.m. On second thought").
                let start = tokens[i].characters.lowerBound
                let dotted = start > text.startIndex && text[text.index(before: start)] == "."
                let initial = folded.count == 1 && folded != "i" && folded.first?.isLetter == true && !dotted
                let next = tokens[i + 1], named = titles.contains(folded) || initial
                let name = text[next.characters].first?.isUppercase == true && !markers.contains(next.text) && !openers.contains(next.text)
                if named && name { continue }
                mark = maybeStop
            }
            result[i] = mark
        }
        return result
    }
}
