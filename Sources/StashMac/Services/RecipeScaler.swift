import Foundation

/// Deterministic, zero-AI-cost recipe scaler that scales servings/yield,
/// ingredient quantities, and explicit culinary measurements inside instructions
/// while preserving temperatures, timers, pan dimensions, and package sizes.
enum RecipeScaler {

    private static let unicodeFractions: [Character: Double] = [
        "¼": 0.25, "½": 0.5, "¾": 0.75,
        "⅐": 1.0 / 7.0, "⅑": 1.0 / 9.0, "⅒": 0.1,
        "⅓": 1.0 / 3.0, "⅔": 2.0 / 3.0,
        "⅕": 0.2, "⅖": 0.4, "⅗": 0.6, "⅘": 0.8,
        "⅙": 1.0 / 6.0, "⅚": 5.0 / 6.0,
        "⅛": 0.125, "⅜": 0.375, "⅝": 0.625, "⅞": 0.875
    ]

    private static let culinaryFractionTable: [(value: Double, glyph: String)] = [
        (0.125, "⅛"),
        (0.25, "¼"),
        (1.0 / 3.0, "⅓"),
        (0.375, "⅜"),
        (0.5, "½"),
        (0.625, "⅝"),
        (2.0 / 3.0, "⅔"),
        (0.75, "¾"),
        (0.875, "⅞")
    ]

    /// Culinary measurement units that are safe to scale when preceded by a quantity
    /// inside free-form cooking instructions (never temperatures, times, or dimensions).
    private static let instructionUnitAlternation =
        #"(?:tablespoons?|tbsp\.?|tbs\.?|teaspoons?|tsp\.?|cups?|fluid\s+ounces?|fl\.?\s*oz\.?|ounces?|oz\.?|pounds?|lbs?\.?|kilograms?|kg\.?|grams?|g\.?|milliliters?|mL|ml\.?|liters?|litres?|pints?|pt\.?|quarts?|qt\.?|gallons?|gal\.?|cloves?|sticks?|pinch(?:es)?|dash(?:es)?|cans?|jars?|packages?|pkgs?\.?|bags?|boxes?|bottles?|cartons?|tins?|pouches?|envelopes?|slices?|sprigs?|stalks?|heads?|bunches?|sheets?)"#

    /// Package nouns that indicate a preceding parenthetical like `(15-ounce)` is a fixed
    /// container size rather than a scalable equivalent weight.
    private static let containerNounPattern =
        #"^\s*(?:cans?|jars?|packages?|pkgs?\.?|bags?|boxes?|bottles?|cartons?|tins?|pouches?|sticks?|envelopes?|loaves?|loaf|blocks?|containers?|tubs?)\b"#

    /// Single quantity token: mixed number (`1 1/2`, `1½`, `1-1/2`), ASCII fraction (`1/2`),
    /// unicode fraction (`½`), decimal (`1.5`), or integer (`2`).
    private static let singleQtyPattern =
        #"(?:\d+\s*[- ]\s*\d+\s*/\s*\d+|\d+\s*[¼½¾⅓⅔⅕⅖⅗⅘⅙⅚⅛⅜⅝⅞]|\d+\s*/\s*\d+|[¼½¾⅓⅔⅕⅖⅗⅘⅙⅚⅛⅜⅝⅞]|\d+(?:\.\d+)?)"#

    /// Quantity or quantity range (e.g. `1-2`, `1 to 2`, `½–1`, `1 1/2`).
    private static let qtyOrRangePattern =
        "(?:\(singleQtyPattern)(?:\\s*(?:to|–|—|-)\\s*\(singleQtyPattern))?)"

    // MARK: - Public API

    /// Extracts the base serving count from a recipe `yield` string (e.g. `"4 servings"` -> `4`,
    /// `"4 to 6"` -> `4`, `"Makes 12 cookies"` -> `12`). Returns `nil` if no numeric yield is present.
    static func parseBaseServings(from yield: String?) -> Double? {
        guard let yield = yield?.trimmingCharacters(in: .whitespacesAndNewlines), !yield.isEmpty else {
            return nil
        }
        let pattern = singleQtyPattern
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(yield.startIndex..<yield.endIndex, in: yield)
        guard let match = regex.firstMatch(in: yield, range: nsRange),
              let range = Range(match.range, in: yield) else {
            return nil
        }
        guard let val = parseQuantity(String(yield[range])), val > 0 else { return nil }
        return val
    }

    /// Returns a scaled copy of `recipe` with `yield`, all `ingredients`, and all `instructions`
    /// scaled by `factor`. Prep/cook/total times are intentionally preserved.
    static func scale(recipe: RecipeData, factor: Double) -> RecipeData {
        guard factor > 0, abs(factor - 1.0) >= 0.001 else { return recipe }
        var copy = recipe
        copy.yield = scaleYield(recipe.yield, factor: factor)
        copy.ingredients = recipe.ingredients.map { ing in
            RecipeIngredient(
                text: scaleIngredient(ing.text, factor: factor),
                section: ing.section
            )
        }
        copy.instructions = recipe.instructions.map { step in
            RecipeInstruction(
                stepNumber: step.stepNumber,
                title: step.title,
                text: scaleInstruction(step.text, factor: factor),
                section: step.section
            )
        }
        return copy
    }

    /// Scales the numeric portion(s) of a yield string (including ranges like `"4 to 6 servings"` -> `"8 to 12 servings"`).
    static func scaleYield(_ yield: String?, factor: Double) -> String? {
        guard let yield = yield?.trimmingCharacters(in: .whitespacesAndNewlines), !yield.isEmpty else {
            return nil
        }
        guard factor > 0, abs(factor - 1.0) >= 0.001 else { return yield }

        guard let regex = try? NSRegularExpression(pattern: qtyOrRangePattern, options: [.caseInsensitive]) else {
            return yield
        }
        let nsRange = NSRange(yield.startIndex..<yield.endIndex, in: yield)
        guard let match = regex.firstMatch(in: yield, range: nsRange),
              let range = Range(match.range, in: yield) else {
            return yield
        }
        let original = String(yield[range])
        guard let scaled = scaleQuantityOrRange(original, factor: factor) else { return yield }
        var result = yield
        result.replaceSubrange(range, with: scaled)
        return result
    }

    /// Scales ingredient quantities in an ingredient line, preserving fixed package sizes
    /// like `2 (15-ounce) cans beans` -> `4 (15-ounce) cans beans`, while scaling equivalent
    /// weights like `1/2 lb (225 g) pork` -> `1 lb (450 g) pork`.
    static func scaleIngredient(_ text: String, factor: Double) -> String {
        guard factor > 0, abs(factor - 1.0) >= 0.001 else { return text }

        // 1. Scale leading quantity (with optional "About " / "Approx. " prefix)
        let leadingPattern = #"^((?:about|approx\.?|approximately|roughly|generous|scant|heaping)\s+)?(\#(qtyOrRangePattern))(\s*)([a-zA-Z\.]+)?"#
        var result = text
        var leadingReplacedEnd: String.Index = result.startIndex

        if let regex = try? NSRegularExpression(pattern: leadingPattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(result.startIndex..<result.endIndex, in: result)
            if let match = regex.firstMatch(in: result, range: nsRange),
               let qtyRange = Range(match.range(at: 2), in: result) {
                let rawQty = String(result[qtyRange])
                // Guard against scaling temperature/dimension at start (rare in ingredients)
                if let scaledQty = scaleQuantityOrRange(rawQty, factor: factor) {
                    var replacement = scaledQty
                    var replaceEnd = qtyRange.upperBound

                    // Adjust singular/plural on immediately following unit if present
                    if match.range(at: 4).location != NSNotFound,
                       let spaceRange = Range(match.range(at: 3), in: result),
                       let unitRange = Range(match.range(at: 4), in: result) {
                        let space = String(result[spaceRange])
                        let unit = String(result[unitRange])
                        let primaryVal = parsePrimaryScaledValue(rawQty, factor: factor)
                        let adjustedUnit = adjustUnitPlurality(unit, for: primaryVal)
                        if adjustedUnit != unit {
                            replacement += space + adjustedUnit
                            replaceEnd = unitRange.upperBound
                        }
                    }

                    result.replaceSubrange(qtyRange.lowerBound..<replaceEnd, with: replacement)
                    leadingReplacedEnd = result.index(qtyRange.lowerBound, offsetBy: replacement.count)
                }
            }
        }

        // 2. Scale parenthetical equivalent weights/volumes like `(225 g)` or `(450 ml)`
        //    UNLESS followed by a container noun (`can`, `jar`, `package`, etc.).
        let parenPattern = #"\((\#(qtyOrRangePattern))(\s*)(\#(instructionUnitAlternation))\)"#
        if let parenRegex = try? NSRegularExpression(pattern: parenPattern, options: [.caseInsensitive]),
           let containerRegex = try? NSRegularExpression(pattern: containerNounPattern, options: [.caseInsensitive]) {
            let searchRange = NSRange(leadingReplacedEnd..<result.endIndex, in: result)
            let matches = parenRegex.matches(in: result, range: searchRange).reversed()
            for m in matches {
                guard let fullRange = Range(m.range, in: result),
                      let qtyRange = Range(m.range(at: 1), in: result),
                      let spaceRange = Range(m.range(at: 2), in: result),
                      let unitRange = Range(m.range(at: 3), in: result) else { continue }

                // Skip if immediately followed by a container noun (e.g. `(15-ounce) can`)
                let afterRange = NSRange(fullRange.upperBound..<result.endIndex, in: result)
                if containerRegex.firstMatch(in: result, range: afterRange) != nil {
                    continue
                }

                let rawQty = String(result[qtyRange])
                guard let scaledQty = scaleQuantityOrRange(rawQty, factor: factor) else { continue }
                let space = String(result[spaceRange])
                let unit = String(result[unitRange])
                let primaryVal = parsePrimaryScaledValue(rawQty, factor: factor)
                let adjustedUnit = adjustUnitPlurality(unit, for: primaryVal)
                result.replaceSubrange(fullRange, with: "(\(scaledQty)\(space)\(adjustedUnit))")
            }
        }

        return result
    }

    /// Scales explicit culinary quantities (quantity + measurement unit) inside cooking instructions
    /// while leaving temperatures (`350°F`), timers (`10 minutes`), dimensions (`9x13-inch`, `1-inch`),
    /// and package sizes (`15-ounce can`) untouched.
    static func scaleInstruction(_ text: String, factor: Double) -> String {
        guard factor > 0, abs(factor - 1.0) >= 0.001 else { return text }

        // Match `<qty> <unit>` where `<unit>` is a culinary measurement unit.
        // Require a word/punctuation boundary before `<qty>` so we don't match inside words or `9x13`.
        let pattern = #"(?<![\dA-Za-z/x×-])(\#(qtyOrRangePattern))(\s+)(\#(instructionUnitAlternation))(?![A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let containerRegex = try? NSRegularExpression(pattern: containerNounPattern, options: [.caseInsensitive]) else {
            return text
        }

        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else { return text }

        var result = text
        for m in matches.reversed() {
            guard let fullRange = Range(m.range, in: result),
                  let qtyRange = Range(m.range(at: 1), in: result),
                  let spaceRange = Range(m.range(at: 2), in: result),
                  let unitRange = Range(m.range(at: 3), in: result) else { continue }

            // Skip hyphenated package sizes like `15-ounce can` or `(14.5 oz) can`
            let afterRange = NSRange(fullRange.upperBound..<result.endIndex, in: result)
            if containerRegex.firstMatch(in: result, range: afterRange) != nil {
                continue
            }

            // Skip if immediately preceded by `(` and followed by `)` + container noun
            if fullRange.lowerBound > result.startIndex && fullRange.upperBound < result.endIndex {
                let prevChar = result[result.index(before: fullRange.lowerBound)]
                let nextChar = result[fullRange.upperBound]
                if prevChar == "(" && nextChar == ")" {
                    let afterParen = NSRange(result.index(after: fullRange.upperBound)..<result.endIndex, in: result)
                    if containerRegex.firstMatch(in: result, range: afterParen) != nil {
                        continue
                    }
                }
            }

            let rawQty = String(result[qtyRange])
            let unit = String(result[unitRange])
            // Avoid scaling bare single-letter `g` or `l` when preceded by something weird — already guarded by `\s+`
            guard let scaledQty = scaleQuantityOrRange(rawQty, factor: factor) else { continue }
            let space = String(result[spaceRange])
            let primaryVal = parsePrimaryScaledValue(rawQty, factor: factor)
            let adjustedUnit = adjustUnitPlurality(unit, for: primaryVal)

            result.replaceSubrange(fullRange, with: "\(scaledQty)\(space)\(adjustedUnit)")
        }

        return result
    }

    /// Formats a scaled numeric quantity into a clean culinary string using unicode fractions
    /// (e.g. `1.5` -> `"1½"`, `0.25` -> `"¼"`, `2.0` -> `"2"`).
    static func formatQuantity(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0" }
        let whole = Int(floor(value))
        let frac = value - Double(whole)

        if frac < 0.04 {
            return "\(max(whole, 0))"
        }
        if frac > 0.96 {
            return "\(whole + 1)"
        }

        // Snap to nearest kitchen fraction within tolerance
        var bestGlyph: String? = nil
        var bestDiff = 0.045
        for entry in culinaryFractionTable {
            let diff = abs(frac - entry.value)
            if diff < bestDiff {
                bestDiff = diff
                bestGlyph = entry.glyph
            }
        }

        if let glyph = bestGlyph {
            return whole > 0 ? "\(whole)\(glyph)" : glyph
        }

        // Otherwise round to 1 decimal place (strip trailing .0)
        let rounded = (value * 10.0).rounded() / 10.0
        if abs(rounded - rounded.rounded()) < 0.001 {
            return "\(Int(rounded.rounded()))"
        }
        return String(format: "%.1f", rounded)
    }

    // MARK: - Internal Parsing Helpers

    static func parseQuantity(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Single unicode fraction: "½"
        if trimmed.count == 1, let first = trimmed.first, let val = unicodeFractions[first] {
            return val
        }

        // Mixed integer + unicode fraction: "1½" or "1 ½"
        if let last = trimmed.last, let fracVal = unicodeFractions[last] {
            let prefix = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
            if let whole = Double(prefix) {
                return whole + fracVal
            }
        }

        // Mixed integer + ASCII fraction: "1 1/2" or "1-1/2"
        let mixedPattern = #"^(\d+)\s*[- ]\s*(\d+)\s*/\s*(\d+)$"#
        if let regex = try? NSRegularExpression(pattern: mixedPattern) {
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let m = regex.firstMatch(in: trimmed, range: nsRange),
               let r1 = Range(m.range(at: 1), in: trimmed),
               let r2 = Range(m.range(at: 2), in: trimmed),
               let r3 = Range(m.range(at: 3), in: trimmed),
               let whole = Double(trimmed[r1]),
               let num = Double(trimmed[r2]),
               let den = Double(trimmed[r3]),
               den > 0 {
                return whole + (num / den)
            }
        }

        // Plain ASCII fraction: "1/2"
        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0 {
                return num / den
            }
        }

        return Double(trimmed)
    }

    private static func scaleQuantityOrRange(_ raw: String, factor: Double) -> String? {
        let rangePattern = #"^(\#(singleQtyPattern))(\s*(?:to|–|—|-)\s*)(\#(singleQtyPattern))$"#
        if let regex = try? NSRegularExpression(pattern: rangePattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            if let m = regex.firstMatch(in: raw, range: nsRange),
               let r1 = Range(m.range(at: 1), in: raw),
               let sepR = Range(m.range(at: 2), in: raw),
               let r2 = Range(m.range(at: 3), in: raw),
               let v1 = parseQuantity(String(raw[r1])),
               let v2 = parseQuantity(String(raw[r2])) {
                // Distinguish mixed number `1-1/2` (already matched by singleQtyPattern) from range `1-2`
                let sep = String(raw[sepR])
                return "\(formatQuantity(v1 * factor))\(sep)\(formatQuantity(v2 * factor))"
            }
        }

        guard let val = parseQuantity(raw) else { return nil }
        return formatQuantity(val * factor)
    }

    private static func parsePrimaryScaledValue(_ raw: String, factor: Double) -> Double {
        let rangePattern = #"^(\#(singleQtyPattern))(?:\s*(?:to|–|—|-)\s*(\#(singleQtyPattern)))?$"#
        if let regex = try? NSRegularExpression(pattern: rangePattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            if let m = regex.firstMatch(in: raw, range: nsRange) {
                if m.range(at: 2).location != NSNotFound,
                   let r2 = Range(m.range(at: 2), in: raw),
                   let v2 = parseQuantity(String(raw[r2])) {
                    return v2 * factor
                }
                if let r1 = Range(m.range(at: 1), in: raw),
                   let v1 = parseQuantity(String(raw[r1])) {
                    return v1 * factor
                }
            }
        }
        return (parseQuantity(raw) ?? 1.0) * factor
    }

    private static func adjustUnitPlurality(_ unit: String, for value: Double) -> String {
        let lower = unit.lowercased()
        let isPlural = value > 1.001
        let pairs: [(singular: String, plural: String)] = [
            ("cup", "cups"),
            ("tablespoon", "tablespoons"),
            ("teaspoon", "teaspoons"),
            ("ounce", "ounces"),
            ("pound", "pounds"),
            ("gram", "grams"),
            ("kilogram", "kilograms"),
            ("milliliter", "milliliters"),
            ("liter", "liters"),
            ("pint", "pints"),
            ("quart", "quarts"),
            ("gallon", "gallons"),
            ("clove", "cloves"),
            ("stick", "sticks"),
            ("can", "cans"),
            ("jar", "jars"),
            ("package", "packages"),
            ("bag", "bags"),
            ("box", "boxes"),
            ("bottle", "bottles"),
            ("slice", "slices"),
            ("sprig", "sprigs"),
            ("stalk", "stalks"),
            ("head", "heads"),
            ("bunch", "bunches"),
            ("sheet", "sheets")
        ]
        for pair in pairs {
            if lower == pair.singular || lower == pair.plural {
                let target = isPlural ? pair.plural : pair.singular
                // Preserve initial capitalization if original was capitalized
                if let first = unit.first, first.isUppercase {
                    return target.prefix(1).uppercased() + target.dropFirst()
                }
                return target
            }
        }
        return unit
    }
}
