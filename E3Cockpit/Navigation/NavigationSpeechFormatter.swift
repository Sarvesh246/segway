import Foundation

/// Expands street abbreviations, directionals, and route tokens for spoken turn-by-turn guidance
/// without mutating the compact text shown on screen.
enum NavigationSpeechFormatter {
    private static let suffixReplacements: [(pattern: String, replacement: String)] = [
        (#"\bBlvd(?=\.?(?:\s|$|[,;:.!?]))"#, "Boulevard"),
        (#"\bPkwy(?=\.?(?:\s|$|[,;:.!?]))"#, "Parkway"),
        (#"\bExpy(?=\.?(?:\s|$|[,;:.!?]))"#, "Expressway"),
        (#"\bFwy(?=\.?(?:\s|$|[,;:.!?]))"#, "Freeway"),
        (#"\bHwy(?=\.?(?:\s|$|[,;:.!?]))"#, "Highway"),
        (#"\bAve(?=\.?(?:\s|$|[,;:.!?]))"#, "Avenue"),
        (#"\bDr(?=\.?(?:\s|$|[,;:.!?]))"#, "Drive"),
        (#"\bRd(?=\.?(?:\s|$|[,;:.!?]))"#, "Road"),
        (#"\bLn(?=\.?(?:\s|$|[,;:.!?]))"#, "Lane"),
        (#"\bCt(?=\.?(?:\s|$|[,;:.!?]))"#, "Court"),
        (#"\bPl(?=\.?(?:\s|$|[,;:.!?]))"#, "Place"),
        (#"\bCir(?=\.?(?:\s|$|[,;:.!?]))"#, "Circle"),
        (#"\bTerr(?=\.?(?:\s|$|[,;:.!?]))"#, "Terrace"),
        (#"\bTer(?=\.?(?:\s|$|[,;:.!?]))"#, "Terrace"),
        (#"\bSq(?=\.?(?:\s|$|[,;:.!?]))"#, "Square"),
        (#"\bTrl(?=\.?(?:\s|$|[,;:.!?]))"#, "Trail"),
        (#"\bPt(?=\.?(?:\s|$|[,;:.!?]))"#, "Point"),
        (#"\bXing(?=\.?(?:\s|$|[,;:.!?]))"#, "Crossing"),
        (#"\bByp(?=\.?(?:\s|$|[,;:.!?]))"#, "Bypass"),
        (#"\bJct(?=\.?(?:\s|$|[,;:.!?]))"#, "Junction"),
        (#"\bSte(?=\.?(?:\s|$|[,;:.!?]))"#, "Suite"),
        (#"\bRte\.?(?=\s+\d)"#, "Route"),
        (#"\bRt\.?(?=\s+\d)"#, "Route"),
        (#"\bMt\.?(?=\s+[A-Z])"#, "Mount"),
    ]

    private static let directionalMap: [(pattern: String, replacement: String)] = [
        ("NE", "Northeast"),
        ("NW", "Northwest"),
        ("SE", "Southeast"),
        ("SW", "Southwest"),
        ("N", "North"),
        ("S", "South"),
        ("E", "East"),
        ("W", "West"),
    ]

    private static let unitReplacements: [(pattern: String, replacement: String)] = [
        (#"(\d)\s*ft\.?(?=\s|$|[,;:.!?])"#, "$1 feet"),
        (#"(\d)\s*mi\.?(?=\s|$|[,;:.!?])"#, "$1 miles"),
        (#"(\d)\s*km\.?(?=\s|$|[,;:.!?])"#, "$1 kilometers"),
    ]

    static func format(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return text }

        // Normalize interstate / US route tokens first (e.g., I-35 -> Interstate 35, US-101 -> U.S. 101).
        text = replace(text, pattern: #"\bI-(\d+[A-Z]?)\b"#, with: "Interstate $1", caseInsensitive: false)
        text = replace(text, pattern: #"\bUS[-\s](\d+[A-Z]?)\b"#, with: "U.S. $1", caseInsensitive: false)

        // Expand "St." / "St" before a capitalized word that is likely a place/person name as "Saint".
        text = replace(
            text,
            pattern: #"\bSt\.?(?=\s+(?:Mary|Charles|Louis|Paul|Peter|John|Joseph|Mark|Thomas|Francis|Jude|Anne|Claire|Andrew|George|James|Luke|Matthew|Patrick|Stephen|Anthony|Augustine|Helena|Petersburg)\b)"#,
            with: "Saint",
            caseInsensitive: false
        )

        // Expand leading street directionals after navigation prepositions (e.g., "onto N University Dr").
        for (abbr, full) in directionalMap {
            let leadPattern = #"(?<=\b(?:onto|on|via|toward|towards|along|down|across)\s)"# + abbr + #"\.?(?=\s+[A-Z0-9])"#
            text = replace(text, pattern: leadPattern, with: full, caseInsensitive: true)
            // Expand trailing quadrant/directional after a street word (e.g., "Main St NW").
            let trailPattern = #"(?<=[A-Za-z]\s)"# + abbr + #"\.?(?=\s*(?:[,;:.!?]|$|\bthen\b))"#
            text = replace(text, pattern: trailPattern, with: full, caseInsensitive: false)
        }

        // Expand street suffixes (leave "St" after "Saint" untouched; here "St" only matches as suffix).
        for rule in suffixReplacements {
            text = replace(text, pattern: rule.pattern, with: rule.replacement, caseInsensitive: true)
        }
        // Remaining "St" / "St." as a street suffix (after a name/number word, not sentence start).
        text = replace(text, pattern: #"(?<=[A-Za-z0-9]\s)St\.?(?=\s|$|[,;:.!?])"#, with: "Street", caseInsensitive: false)

        // Expand compact distance units when attached to numbers.
        for rule in unitReplacements {
            text = replace(text, pattern: rule.pattern, with: rule.replacement, caseInsensitive: true)
        }

        // Clean up extra spaces and punctuation spacing so TTS prosody pauses naturally.
        text = replace(text, pattern: #"\s{2,}"#, with: " ", caseInsensitive: false)
        text = replace(text, pattern: #"\s+([,;:.!?])"#, with: "$1", caseInsensitive: false)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replace(
        _ input: String,
        pattern: String,
        with replacement: String,
        caseInsensitive: Bool
    ) -> String {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: replacement)
    }
}
