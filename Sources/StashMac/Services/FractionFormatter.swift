import Foundation

/// Normalizes spoken/spelled-out culinary fractions, OCR mangled fractions, and ASCII
/// fractions into clean numeric + Unicode vulgar fraction strings (e.g., `"One and one-quarter"` -> `"1 ¼"`,
/// `"three fourths"` -> `"¾"`, `"1/% tablespoons"` -> `"1 ½ tablespoons"`, `"1/4"` -> `"¼"`).
public enum FractionFormatter {

    private static let wholeNumbers: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12
    ]

    private static let numeratorWords: [String: Int] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3,
        "four": 4, "five": 5, "six": 6, "seven": 7
    ]

    private static let denominatorWords: [String: Int] = [
        "half": 2, "halves": 2,
        "third": 3, "thirds": 3,
        "quarter": 4, "quarters": 4,
        "fourth": 4, "fourths": 4,
        "eighth": 8, "eighths": 8,
        "sixteenth": 16, "sixteenths": 16
    ]

    private static let unicodeFractions: [String: String] = [
        "1/2": "½",
        "1/3": "⅓", "2/3": "⅔",
        "1/4": "¼", "3/4": "¾",
        "1/8": "⅛", "3/8": "⅜", "5/8": "⅝", "7/8": "⅞"
    ]

    /// Formats all recognized fraction patterns in `text` (multi-line or single-line).
    public static func format(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text

        // 1. Repair common OCR fraction corruptions before culinary units (e.g. "1/% tbsp", "V2 tsp", "34 Gup")
        out = repairCommonOCRFractions(out)

        // 2. Spelled-out mixed numbers: e.g. "One and one-quarter", "two and a half", "1 and three-fourths"
        // Pattern: <wholeWordOrDigit> and <numWord>[- ]<denWord>
        let mixedPattern = #"\b(one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\d+)\s+and\s+(a|an|one|two|three|four|five|six|seven)(?:[\s-]+)(half|halves|thirds?|quarters?|fourths?|eighths?)\b"#
        out = replaceRegex(in: out, pattern: mixedPattern) { match, ns in
            let wholeRaw = ns.substring(with: match.range(at: 1)).lowercased()
            let numRaw = ns.substring(with: match.range(at: 2)).lowercased()
            let denRaw = ns.substring(with: match.range(at: 3)).lowercased()
            guard let whole = Int(wholeRaw) ?? wholeNumbers[wholeRaw],
                  let num = numeratorWords[numRaw],
                  let den = denominatorWords[denRaw],
                  let frac = unicodeFractions["\(num)/\(den)"] else {
                return nil
            }
            return "\(whole) \(frac)"
        }

        // 3. Standalone spelled-out fractions: e.g. "one-quarter", "one fourth", "three-quarters", "two thirds", "one half", "a half", "a quarter"
        // For "a/an half|quarter|third|eighth", require either start-of-line, bullet, or followed by "of" / unit so prose "a half hour" or "a quarter cup" converts cleanly.
        let standaloneWordPattern = #"\b(one|two|three|four|five|six|seven)(?:[\s-]+)(half|halves|thirds?|quarters?|fourths?|eighths?)\b"#
        out = replaceRegex(in: out, pattern: standaloneWordPattern) { match, ns in
            let numRaw = ns.substring(with: match.range(at: 1)).lowercased()
            let denRaw = ns.substring(with: match.range(at: 2)).lowercased()
            guard let num = numeratorWords[numRaw],
                  let den = denominatorWords[denRaw],
                  let frac = unicodeFractions["\(num)/\(den)"] else {
                return nil
            }
            return frac
        }

        let articleWordPattern = #"\b(a|an)\s+(half|third|quarter|fourth|eighth)\b(?=\s+(?:of\b|cups?\b|c\.|tbsp\b|tablespoons?\b|tsp\b|teaspoons?\b|oz\b|ounces?\b|lbs?\b|pounds?\b|inch(?:es)?\b|pinch\b|can\b|stick\b|head\b|bunch\b|clove\b|slice\b))"#
        out = replaceRegex(in: out, pattern: articleWordPattern) { match, ns in
            let denRaw = ns.substring(with: match.range(at: 2)).lowercased()
            guard let den = denominatorWords[denRaw],
                  let frac = unicodeFractions["1/\(den)"] else {
                return nil
            }
            return frac
        }

        // 4. Spelled-out whole numbers immediately preceding a Unicode fraction or culinary unit at start of ingredient line
        // e.g. "One ¼ cups" -> "1 ¼ cups", "Two tablespoons" -> "2 tablespoons"
        let wholeBeforeFracPattern = #"\b(one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+([½⅓⅔¼¾⅛⅜⅝⅞])"#
        out = replaceRegex(in: out, pattern: wholeBeforeFracPattern) { match, ns in
            let wholeRaw = ns.substring(with: match.range(at: 1)).lowercased()
            let frac = ns.substring(with: match.range(at: 2))
            guard let whole = wholeNumbers[wholeRaw] else { return nil }
            return "\(whole) \(frac)"
        }

        let wholeBeforeUnitPattern = #"(?m)^(\s*(?:[-*•▪◦▢]\s*)?)(one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b(?=\s+(?:\([^)]+\)\s*)?(?:cups?\b|c\.|tbsp\.?\b|tablespoons?\b|tsp\.?\b|teaspoons?\b|oz\.?\b|ounces?\b|lbs?\.?\b|pounds?\b|cans?\b|slices?\b|cloves?\b|pinch(?:es)?\b|dash(?:es)?\b|stalks?\b|bunches?\b|heads?\b|sprigs?\b|packages?\b|large\b|medium\b|small\b))"#
        out = replaceRegex(in: out, pattern: wholeBeforeUnitPattern) { match, ns in
            let prefix = ns.substring(with: match.range(at: 1))
            let wholeRaw = ns.substring(with: match.range(at: 2)).lowercased()
            guard let whole = wholeNumbers[wholeRaw] else { return nil }
            return "\(prefix)\(whole)"
        }

        // 5. Mixed numeric + ASCII slash fractions: e.g. "1 1/4" or "1-1/4" -> "1 ¼"
        // Negative lookbehind/lookahead so dates like "2026/11/25" or "1/4/2026" or URLs are never touched.
        let mixedNumericPattern = #"(?<![/\d])(\d+)(?:\s+|-)([1-7])/([2348])(?![/\d])"#
        out = replaceRegex(in: out, pattern: mixedNumericPattern) { match, ns in
            let whole = ns.substring(with: match.range(at: 1))
            let num = ns.substring(with: match.range(at: 2))
            let den = ns.substring(with: match.range(at: 3))
            guard let frac = unicodeFractions["\(num)/\(den)"] else { return nil }
            return "\(whole) \(frac)"
        }

        // 6. Standalone ASCII slash fractions: e.g. "1/2", "1/4", "3/4", "1/3", "2/3", "1/8" -> "½", "¼", "¾", ...
        let asciiFractionPattern = #"(?<![/\d])([1-7])/([2348])(?![/\d])"#
        out = replaceRegex(in: out, pattern: asciiFractionPattern) { match, ns in
            let num = ns.substring(with: match.range(at: 1))
            let den = ns.substring(with: match.range(at: 2))
            return unicodeFractions["\(num)/\(den)"]
        }

        return out
    }

    /// Live typing normalizer: when the user types a space or newline in `VimHostTextView`,
    /// checks the phrase immediately preceding the whitespace and converts completed
    /// fraction expressions (like `"One and one-quarter "` or `"1 1/4 "` or `"3/4 "`) in-place.
    /// Returns `(replacementRange, replacementString)` if a fraction at the caret should be converted.
    public static func liveReplacementBeforeWhitespace(in nsString: NSString, whitespaceIndex: Int) -> (NSRange, String)? {
        guard whitespaceIndex > 0, whitespaceIndex <= nsString.length else { return nil }
        let lineRange = nsString.lineRange(for: NSRange(location: max(0, whitespaceIndex - 1), length: 0))
        let prefixLength = whitespaceIndex - lineRange.location
        guard prefixLength >= 3 else { return nil }
        let prefixRange = NSRange(location: lineRange.location, length: prefixLength)
        let linePrefix = nsString.substring(with: prefixRange)

        // Do not auto-format inside URLs or markdown links
        if linePrefix.contains("http://") || linePrefix.contains("https://") {
            return nil
        }

        let formattedPrefix = format(linePrefix)
        guard formattedPrefix != linePrefix else { return nil }
        return (prefixRange, formattedPrefix)
    }

    private static func repairCommonOCRFractions(_ text: String) -> String {
        var out = text
        let unitLookahead = #"(?=\s*(?:cups?\b|c\.|tbsp\.?\b|tablespoons?\b|tsp\.?\b|teaspoons?\b|oz\.?\b|ounces?\b|lbs?\.?\b|pounds?\b))"#

        // "1/%" or "1/½" or "1/2" misread as "1/%" -> "1 ½"
        out = replaceRegex(in: out, pattern: #"(?<![/\d])1\s*/\s*[%½]"# + unitLookahead) { _, _ in "1 ½" }
        // "1%" before tbsp/tsp/cup -> "1 ½"
        out = replaceRegex(in: out, pattern: #"(?<![/\d])1\s*%"# + unitLookahead) { _, _ in "1 ½" }
        // Bare "%" at start of ingredient line before tsp/tbsp/cup -> "½"
        out = replaceRegex(in: out, pattern: #"(?m)^(\s*(?:[-*•▪◦▢]\s*)?)%"# + unitLookahead) { match, ns in
            ns.substring(with: match.range(at: 1)) + "½"
        }
        // "V2" or "v2" before tsp/tbsp/cup -> "½"
        out = replaceRegex(in: out, pattern: #"\b[Vv]2"# + unitLookahead) { _, _ in "½" }
        // "V4" or "v4" before tsp/tbsp/cup -> "¼"
        out = replaceRegex(in: out, pattern: #"\b[Vv]4"# + unitLookahead) { _, _ in "¼" }
        return out
    }

    private static func replaceRegex(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = [.caseInsensitive],
        transform: (NSTextCheckingResult, NSString) -> String?
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return text
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            if let replacement = transform(match, ns) {
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return mutable as String
    }
}
