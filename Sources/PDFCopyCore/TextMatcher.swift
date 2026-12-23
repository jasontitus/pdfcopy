import Foundation

public enum TextMatcher {
    /// Finds a phrase without regard to case, accents, or how its words are spaced, so a phrase that
    /// wraps onto the next line still matches. Ranges are UTF-16 offsets in the original text.
    public static func ranges(of query: String, in text: String, limit: Int = .max) -> [NSRange] {
        let needle = collapsed(query.trimmingCharacters(in: .whitespacesAndNewlines)).text
        guard needle.length > 0, limit > 0 else { return [] }
        let (haystack, offsets) = collapsed(text)
        var found: [NSRange] = []
        var position = 0
        while position < haystack.length, found.count < limit {
            let match = haystack.range(of: needle as String, options: [.caseInsensitive, .diacriticInsensitive],
                                       range: NSRange(location: position, length: haystack.length - position))
            guard match.location != NSNotFound, match.length > 0 else { break }
            let start = offsets[match.location]
            found.append(NSRange(location: start, length: offsets[NSMaxRange(match) - 1] + 1 - start))
            position = NSMaxRange(match)
        }
        return found
    }

    /// Reduces each run of whitespace to one space and records where every remaining unit came from.
    private static func collapsed(_ string: String) -> (text: NSString, offsets: [Int]) {
        var units: [unichar] = [], offsets: [Int] = []
        var inSpace = false
        for (offset, unit) in string.utf16.enumerated() {
            let isSpace = Unicode.Scalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
            if isSpace && inSpace { continue }
            inSpace = isSpace
            units.append(isSpace ? 0x20 : unit)
            offsets.append(offset)
        }
        return (NSString(characters: units, length: units.count), offsets)
    }
}
