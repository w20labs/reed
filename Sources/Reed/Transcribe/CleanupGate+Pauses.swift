import Foundation

/// Where the transcript pauses, from its punctuation: what makes "no" a
/// marker ("no, one pill") and where a sentence ends. Split from
/// CleanupGate.swift for the length cap.
extension CleanupGate {
    /// Titles: before a capitalised word, a name follows ("Dr. Lee",
    /// "St. Mary's"). Single letters other than "I" read the same way
    /// (initials: "J. Smith", "U.S. Senate").
    static let titles: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "mt", "gen", "gov", "lt", "col", "sgt", "capt", "rev", "hon", "vs"
    ]
    /// Other abbreviations whose period may or may not end a sentence:
    /// "…at 5 p.m. No, …" and "5 p.m. no later". Digits and "I" read the
    /// same way ("gate 5.", "so do I.").
    static let abbreviations: Set<String> = titles.union([
        "ft", "inc", "ltd", "co", "corp", "jr", "sr", "dept", "approx", "est", "fig", "etc", "ave", "rd", "blvd", "no",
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
            // An abbreviation's, an initial's or a digit's period may or may
            // not end a sentence (rounds 7–10). Read from the next word itself,
            // never the quotes or brackets before it ("p.m. “No, …”"):
            // lowercase or a number goes on ("p.m. no later", "Jan. 12"); a
            // capitalised marker or opener ends it, even after a title ("Oak
            // St. No, …", "p.m. Well, no, …"; "Dr. Sorry" is refused with it,
            // the side to err on); another capital is a name after a title or
            // initial ("Dr. Lee", "J. Smith") and a new sentence otherwise.
            let folded = tokens[i].text
            if mark == ".", abbreviations.contains(folded) || folded.count == 1, i + 1 < tokens.count {
                let next = tokens[i + 1], capital = text[next.characters].first?.isUppercase == true
                let opens = markers.contains(next.text) || openers.contains(next.text)
                let named = titles.contains(folded) || (folded.count == 1 && folded != "i" && folded.first?.isLetter == true)
                guard capital, opens || !named else { continue }
            }
            result[i] = mark
        }
        return result
    }
}
