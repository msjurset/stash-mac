import Foundation

/// Fast, deterministic, zero-cost recipe extractor that extracts structured
/// recipe data from Schema.org JSON-LD, Microdata, and recipe blogs.
/// Also provides an optional AI fallback for unstructured texts.
enum RecipeExtractor {

    // MARK: - Public API

    /// Fetches the webpage at `url` and extracts structured recipe data if present.
    static func extract(from url: URL) async throws -> RecipeData? {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            return nil
        }

        let html = String(decoding: data, as: UTF8.self)
        return extract(html: html, sourceURL: url.absoluteString)
    }

    /// Extracts structured recipe data from HTML source text.
    static func extract(html: String, sourceURL: String? = nil) -> RecipeData? {
        // 1. Try JSON-LD (covers ~95% of recipe websites)
        if let recipe = extractJSONLD(from: html, sourceURL: sourceURL) {
            return enrichMetadata(for: enrichIngredientSections(for: recipe, html: html), html: html)
        }

        // 2. Try Microdata / semantic HTML
        if let recipe = extractMicrodata(from: html, sourceURL: sourceURL) {
            return enrichMetadata(for: enrichIngredientSections(for: recipe, html: html), html: html)
        }

        // 3. Try HTML heuristic extraction (WP Recipe Maker, Tasty Recipes, Create)
        if let recipe = extractHeuristics(from: html, sourceURL: sourceURL) {
            return enrichMetadata(for: recipe, html: html)
        }

        // 4. Try structured plaintext heuristic extraction (on-device NLP/pattern parser)
        let stripped = html
            .replacingOccurrences(of: "<script[^>]*>.*?</script>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<style[^>]*>.*?</style>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<(?:br|p|div|li|h[1-6]|tr)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        if let recipe = extractFromPlaintext(unescapeHTML(stripped), fallbackTitle: extractHTMLTitle(from: html), sourceURL: sourceURL) {
            return recipe
        }

        return nil
    }

    /// Extracts structured recipe data from plain text or Markdown (e.g. `extractedText` or `notes` on a StashItem)
    /// using on-device deterministic section and ingredient/step heuristics. Zero API cost.
    static func extractFromPlaintext(_ text: String, fallbackTitle: String? = nil, sourceURL: String? = nil) -> RecipeData? {
        let rawLines = text.components(separatedBy: .newlines)
        var lines: [String] = []
        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append(trimmed)
            }
        }
        guard lines.count >= 3 else { return nil }

        enum Section {
            case preamble
            case ingredients
            case instructions
            case nutrition
            case notes
        }

        var currentSection: Section = .preamble
        var currentSubSection: String? = nil
        var detectedTitle: String? = nil
        var hasExplicitHeadingTitle = false
        var descriptionLines: [String] = []
        var yield: String? = nil
        var prepTime: String? = nil
        var cookTime: String? = nil
        var totalTime: String? = nil
        var ingredients: [RecipeIngredient] = []
        var instructionStrings: [(title: String?, text: String, section: String?)] = []
        var nutritionLines: [String] = []

        let ingHeaderRegex = try? NSRegularExpression(
            pattern: #"^(?:#+\s*|\*\*|__)?(?:ingredients(?:\s*(?:\([^)]*\)|for\b[^:]*|-.*))?|what you(?:'ll)? need(?:\s*\([^)]*\))?|shopping list(?:\s*\([^)]*\))?)(?:\*\*|__)?\s*:?\s*$"#,
            options: .caseInsensitive
        )
        let instHeaderRegex = try? NSRegularExpression(
            pattern: #"^(?:#+\s*|\*\*|__)?(?:(?:quick|easy|simple|step-by-step)\s+)?(?:instructions|directions|method|preparation|steps|procedure|how to make(?:\s+[^:]*)?)(?:\s*\([^)]*\))?(?:\*\*|__)?\s*:?\s*$"#,
            options: .caseInsensitive
        )
        let nutritionHeaderRegex = try? NSRegularExpression(
            pattern: #"^(?:#+\s*|\*\*|__)?nutrition(?:\s+(?:facts|info(?:rmation)?|per\s+serving))?(?:\*\*|__)?\s*:?(?:\s+(.*))?$"#,
            options: .caseInsensitive
        )
        let stopHeaderRegex = try? NSRegularExpression(
            pattern: #"^(?:#+\s*|\*\*|__)?(?:notes|recipe notes|chef'?s notes|serving ideas|serving suggestions|ways to serve|to serve|tips(?:\s*(?:and|&|/)\s*variations)?|variations|substitutions|storage|make[- ]ahead|close\s*/\s*call to action|call to action|video|comments|leave a (?:reply|comment)|did you make this)(?:\*\*|__)?\s*:?\s*$"#,
            options: .caseInsensitive
        )
        let numberedStepRegex = try? NSRegularExpression(
            pattern: #"^(?:step\s*\d+[\s:.\-)+]+|\d+\s*[.\)\-:]\s+|\d+\s+(?:put|add|stir|mix|whisk|combine|beat|fold|knead|roll|cut|transfer|bake|cook|heat|preheat|melt|saute|sauté|simmer|boil|bring|pour|season|toss|serve|place|arrange|sprinkle|drizzle|garnish|remove|let|cool|chill|refrigerate|freeze|cover|uncover|drain|rinse|peel|chop|dice|slice|mince|grate|mash|puree|purée|blend|process|rub|brush|coat|dredge|fry|sear|brown|roast|broil|grill|steam|poach|marinate|soak|dissolve|reduce|thicken|strain|sift|grease|line|butter|flour|working|meanwhile|in|using|once|when|gradually|slowly|carefully)\b)\S*"#,
            options: .caseInsensitive
        )
        let bulletPrefixRegex = try? NSRegularExpression(
            pattern: #"^(?:[-*•▪◦▢]|\[\s*[xX]?\s*\])\s+"#,
            options: []
        )
        let measuredIngRegex = try? NSRegularExpression(
            pattern: #"^(?:[-*•▪◦▢]\s*)?(?:(?:about|approx\.?|approximately)\s+)?(?:(?:\d+\s+)?\d+/\d+|\d+(?:\.\d+)?(?:\s*[-–]\s*\d+(?:\.\d+)?)?|[½⅓⅔¼¾⅛⅜⅝⅞]+|\d+\s*[½⅓⅔¼¾⅛⅜⅝⅞]|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|a|an)\s*(?:\([^)]+\)\s*)?(?:cups?|c\.|tbsp\.?|tablespoons?|tsp\.?|teaspoons?|oz\.?|ounces?|lbs?\.?|pounds?|g|grams?|kg|ml|l|liters?|pinch(?:es)?|dash(?:es)?|cloves?|cans?|slices?|pieces?|stalks?|bunches?|heads?|sprigs?|packages?|pkgs?|jars?|bottles?|boxes?|bags?|sticks?|ears?|fillets?|breasts?|thighs?|medium|large|small|fresh|whole|eggs?|egg\s+yolks?|egg\s+whites?|lemons?|limes?|oranges?|onions?|shallots?|avocados?|apples?|bananas?|potatoes?|sweet\s+potatoes?|carrots?|peppers?|jalape[ñn]os?|chil(?:i|e|ies)|tomatoes?|cucumbers?|zucchinis?|tortillas?|rolls?|buns?|bay\s+lea(?:f|ves))\b"#,
            options: .caseInsensitive
        )
        let saltOrOptionalRegex = try? NSRegularExpression(
            pattern: #"^(?:[-*•▪◦▢]\s*)?(?:(?:kosher\s+|sea\s+|fine\s+|coarse\s+|flaky\s+)?salt(?:\s+and\s+(?:(?:freshly\s+ground|cracked|coarse)\s+)?(?:black\s+|white\s+)?pepper)?\b|freshly\s+ground\s+(?:black\s+)?pepper\b|optional\s*:|to taste\b|for\s+(?:serving|garnish|dusting|greasing|the\s+pan)\b|cooking\s+spray\b|(?:extra-virgin\s+)?olive\s+oil\b|vegetable\s+oil\b|canola\s+oil\b|melted\s+butter\b|water\b)"#,
            options: .caseInsensitive
        )
        let ingContinuationStartRegex = try? NSRegularExpression(
            pattern: #"^(?:\([^)]*\)|or\b|and\b|plus\b|to\s+taste\b|for\s+(?:dusting|sprinkling|serving|garnish|greasing|the\s+pan|rolling)\b|extra\b|more\b|divided\b|optional\b|at\s+room\s+temperature\b|room\s+temperature\b|softened\b|melted\b|diced\b|chopped\b|minced\b|sliced\b|grated\b|shredded\b|beaten\b|peeled\b|seeded\b|halved\b|quartered\b|rinsed\b|drained\b|undrained\b|packed\b|sifted\b|trimmed\b|scrubbed\b|cored\b|pitted\b|crushed\b|toasted\b|warmed\b|chilled\b| thawed\b|cut\s+into\b|broken\s+into\b|torn\s+into\b|such\s+as\b|preferably\b|see\s+note\b|if\s+desired\b|if\s+using\b|adjusted\b)"#,
            options: .caseInsensitive
        )
        let ingPrevContinuationEndRegex = try? NSRegularExpression(
            pattern: #"(?:\b(?:plus|and|or|with|into|for|of|to|from|in|on|at|as|about|approx\.?)|[,/\-&])$"#,
            options: .caseInsensitive
        )

        var instructionsUseNumberedSteps = false

        func isIngredientContinuation(previousText: String, rawCandidateLine: String, cleanedCandidate: String) -> Bool {
            let nsRaw = NSRange(rawCandidateLine.startIndex..<rawCandidateLine.endIndex, in: rawCandidateLine)
            // Explicit bullet or checkbox always starts a new ingredient
            if bulletPrefixRegex?.firstMatch(in: rawCandidateLine, range: nsRaw) != nil {
                return false
            }
            // Line starting with a measured quantity or standalone salt/optional starter starts a new ingredient
            // unless the previous line explicitly ended mid-phrase (e.g. "plus", "or", ",", unclosed "(").
            let openParens = previousText.filter { $0 == "(" }.count
            let closeParens = previousText.filter { $0 == ")" }.count
            let hasUnclosedParen = openParens > closeParens
            let nsPrev = NSRange(previousText.startIndex..<previousText.endIndex, in: previousText)
            let prevEndsWithConnector = hasUnclosedParen || (ingPrevContinuationEndRegex?.firstMatch(in: previousText, range: nsPrev) != nil)

            if prevEndsWithConnector {
                return true
            }
            if measuredIngRegex?.firstMatch(in: rawCandidateLine, range: nsRaw) != nil ||
               saltOrOptionalRegex?.firstMatch(in: rawCandidateLine, range: nsRaw) != nil {
                return false
            }
            let nsClean = NSRange(cleanedCandidate.startIndex..<cleanedCandidate.endIndex, in: cleanedCandidate)
            if ingContinuationStartRegex?.firstMatch(in: cleanedCandidate, range: nsClean) != nil {
                return true
            }
            return false
        }

        var lineIdx = 0
        while lineIdx < lines.count {
            let line = lines[lineIdx]
            lineIdx += 1

            // Skip horizontal divider lines (e.g. "----------------" or "- - - - -")
            if line.range(of: #"^[-_=•·*~\s]{4,}$"#, options: .regularExpression) != nil {
                continue
            }

            let cleanHeaderCandidate = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*_-•▪◦▢▫: \t"))
            let nsLine = NSRange(line.startIndex..<line.endIndex, in: line)

            if let r = ingHeaderRegex, r.firstMatch(in: line, range: nsLine) != nil {
                currentSection = .ingredients
                currentSubSection = nil
                continue
            }
            if let r = instHeaderRegex, r.firstMatch(in: line, range: nsLine) != nil {
                currentSection = .instructions
                currentSubSection = nil
                continue
            }
            if let r = nutritionHeaderRegex, let m = r.firstMatch(in: line, range: nsLine) {
                currentSection = .nutrition
                currentSubSection = nil
                if m.numberOfRanges > 1, let restR = Range(m.range(at: 1), in: line) {
                    let rest = String(line[restR]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty {
                        nutritionLines.append(rest)
                    }
                }
                continue
            }
            if let r = stopHeaderRegex, r.firstMatch(in: line, range: nsLine) != nil {
                if !ingredients.isEmpty && !instructionStrings.isEmpty {
                    currentSection = .notes
                    continue
                }
            }

            // Metadata line detection (Prep Time, Cook Time, Total Time, Yield/Servings)
            // 1. Check multi-column header row paired with values on the next line
            //    e.g. "PREP TIME    COOK TIME    TOTAL TIME" / "5 MINS    10 MINS    15 MINS"
            if lineIdx < lines.count,
               let colLabels = parseMetaColumnLabels(from: line),
               colLabels.count >= 2,
               let colValues = parseMetaColumnValues(from: lines[lineIdx], expectedCount: colLabels.count) {
                for (label, val) in zip(colLabels, colValues) {
                    applyMetaValue(label: label, value: val, prepTime: &prepTime, cookTime: &cookTime, totalTime: &totalTime, yield: &yield)
                }
                lineIdx += 1
                continue
            }

            // 2. Check inline multi-field metadata lines separated by "|" or "•"
            //    e.g. "Prep Time: 5 mins | Cook Time: 10 mins | Total Time: 15 mins"
            if (line.contains("|") || line.contains("•")) && line.contains(":") {
                let segments = line
                    .components(separatedBy: CharacterSet(charactersIn: "|•"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                var matchedAny = false
                for seg in segments {
                    if let (label, val) = parseSingleLineMeta(seg) {
                        applyMetaValue(label: label, value: val, prepTime: &prepTime, cookTime: &cookTime, totalTime: &totalTime, yield: &yield)
                        matchedAny = true
                    }
                }
                if matchedAny { continue }
            }

            // 3. Single-line "Label: Value" or "Label : Value"
            if let (label, val) = parseSingleLineMeta(line) {
                applyMetaValue(label: label, value: val, prepTime: &prepTime, cookTime: &cookTime, totalTime: &totalTime, yield: &yield)
                continue
            }

            // 4. Stacked two-line "LABEL\nVALUE" (common in recipe cards & OCR)
            //    e.g. "PREP TIME\n5 MINS", "COOK TIME\n10 MINS", "TOTAL TIME\n15 MINS", "SERVINGS\n4 SERVINGS"
            if lineIdx < lines.count,
               let standaloneLabel = parseStandaloneMetaLabel(cleanHeaderCandidate) {
                let nextLine = lines[lineIdx].trimmingCharacters(in: CharacterSet(charactersIn: "#*_-•▪◦▢▫: \t"))
                if isPlausibleMetaValue(nextLine, for: standaloneLabel) {
                    applyMetaValue(label: standaloneLabel, value: nextLine, prepTime: &prepTime, cookTime: &cookTime, totalTime: &totalTime, yield: &yield)
                    lineIdx += 1
                    continue
                }
            }

            // 5. Inline uncolonized metadata (e.g. "Prep and cook 30 mins", "Serves 4")
            let lower = cleanHeaderCandidate.lowercased()
            if lower.hasPrefix("prep and cook") || lower.hasPrefix("prep & cook") {
                let rest = cleanHeaderCandidate.replacingOccurrences(of: #"^(?:prep\s*(?:and|&)\s*cook(?:\s+time)?)\s*"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty && rest.count <= 32 && rest.contains(where: { $0.isNumber }) {
                    totalTime = normalizeMetaValue(rest)
                    continue
                }
            } else if currentSection == .preamble && cleanHeaderCandidate.count <= 32 &&
                        (lower.hasPrefix("servings ") || lower.hasPrefix("yield ") || lower.hasPrefix("serves ") || lower.hasPrefix("makes ")) {
                let rest = cleanHeaderCandidate.replacingOccurrences(of: #"^(?:servings|yield|serves|makes)\s+"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty && rest != cleanHeaderCandidate && rest.contains(where: { $0.isNumber }) {
                    yield = normalizeMetaValue(cleanHeaderCandidate)
                    continue
                }
            }

            switch currentSection {
            case .preamble:
                if line.hasPrefix("#") && !hasExplicitHeadingTitle && !cleanHeaderCandidate.isEmpty {
                    detectedTitle = cleanHeaderCandidate
                    hasExplicitHeadingTitle = true
                } else if detectedTitle == nil && line.count <= 70 && !line.hasSuffix(".") && !line.hasSuffix("!") && !line.hasPrefix("#") {
                    detectedTitle = cleanHeaderCandidate
                } else if descriptionLines.count < 2 && line.count > 20 && line.count < 280 && !line.hasPrefix("#") {
                    descriptionLines.append(cleanText(line))
                }
            case .ingredients:
                // If numbered steps begin directly after bulleted ingredients without an explicit instructions header, switch to instructions
                if ingredients.count >= 2,
                   let stepRe = numberedStepRegex, stepRe.firstMatch(in: line, range: nsLine) != nil,
                   (measuredIngRegex?.firstMatch(in: line, range: nsLine) == nil) {
                    currentSection = .instructions
                    currentSubSection = nil
                    instructionsUseNumberedSteps = true
                    let stepText = FractionFormatter.format(
                        stripStepNumberPrefix(
                            line.replacingOccurrences(of: #"^[-*•▪◦▢]\s*"#, with: "", options: .regularExpression)
                        )
                    )
                    if !stepText.isEmpty {
                        let split = splitStepTitleAndText(stepText)
                        instructionStrings.append((title: split.title, text: split.text, section: nil))
                    }
                    continue
                }
                let lowerLine = line.lowercased()
                if (lowerLine.hasPrefix("for ") || line.hasSuffix(":") || line.hasPrefix("###"))
                    && line.count < 45 && !line.contains(where: { $0.isNumber }) && !lowerLine.hasPrefix("optional:") {
                    currentSubSection = cleanHeaderCandidate
                    continue
                }
                let itemText = FractionFormatter.format(
                    line.replacingOccurrences(of: #"^(?:[-*•▪◦▢]|\[\s*[xX]?\s*\])\s*"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
                if !itemText.isEmpty && itemText.count < 200 {
                    if let lastIng = ingredients.last,
                       lastIng.section == currentSubSection,
                       isIngredientContinuation(previousText: lastIng.text, rawCandidateLine: line, cleanedCandidate: itemText) {
                        ingredients[ingredients.count - 1].text = FractionFormatter.format("\(lastIng.text) \(itemText)")
                    } else {
                        ingredients.append(RecipeIngredient(text: itemText, section: currentSubSection))
                    }
                }
            case .instructions:
                let lowerLine = line.lowercased()
                if (lowerLine.hasPrefix("for ") || (line.hasSuffix(":") && line.count < 40) || line.hasPrefix("###"))
                    && !line.contains(where: { $0.isNumber }) {
                    currentSubSection = cleanHeaderCandidate
                    continue
                }
                let isNumberedStepLine = numberedStepRegex?.firstMatch(in: line, range: nsLine) != nil
                let isBulletedStepLine = bulletPrefixRegex?.firstMatch(in: line, range: nsLine) != nil
                if isNumberedStepLine {
                    instructionsUseNumberedSteps = true
                }
                if !isNumberedStepLine && !isBulletedStepLine && !instructionStrings.isEmpty,
                   instructionStrings.last?.section == currentSubSection {
                    let prevText = instructionStrings[instructionStrings.count - 1].text
                    let prevEndsSentence = prevText.hasSuffix(".") || prevText.hasSuffix("!") || prevText.hasSuffix("?") || prevText.hasSuffix("\"") || prevText.hasSuffix("”")
                    if instructionsUseNumberedSteps || !prevEndsSentence {
                        let continuationText = FractionFormatter.format(line.trimmingCharacters(in: .whitespacesAndNewlines))
                        if !continuationText.isEmpty {
                            instructionStrings[instructionStrings.count - 1].text = "\(prevText) \(continuationText)"
                        }
                        continue
                    }
                }
                let stepText = FractionFormatter.format(
                    stripStepNumberPrefix(
                        line.replacingOccurrences(of: #"^[-*•▪◦▢]\s*"#, with: "", options: .regularExpression)
                    )
                )
                if !stepText.isEmpty {
                    let split = splitStepTitleAndText(stepText)
                    instructionStrings.append((title: split.title, text: split.text, section: currentSubSection))
                }
            case .nutrition:
                nutritionLines.append(line)
            case .notes:
                break
            }
        }

        // Fallback for headerless recipes (e.g., TikTok/YouTube video notes with measured/bulleted ingredients + numbered steps)
        if ingredients.count < 2 || instructionStrings.isEmpty {
            var fallbackIngs: [RecipeIngredient] = []
            var fallbackSteps: [(title: String?, text: String, section: String?)] = []
            var seenStep = false
            for line in lines {
                let nsLine = NSRange(line.startIndex..<line.endIndex, in: line)
                if let stopRe = stopHeaderRegex, stopRe.firstMatch(in: line, range: nsLine) != nil,
                   fallbackIngs.count >= 2 && !fallbackSteps.isEmpty {
                    break
                }
                let isNumberedStep = numberedStepRegex?.firstMatch(in: line, range: nsLine) != nil
                let isMeasuredIng = measuredIngRegex?.firstMatch(in: line, range: nsLine) != nil
                let isSaltOrOpt = saltOrOptionalRegex?.firstMatch(in: line, range: nsLine) != nil
                if isNumberedStep && (!isMeasuredIng || seenStep || fallbackIngs.count >= 2) {
                    seenStep = true
                    let stepText = FractionFormatter.format(
                        stripStepNumberPrefix(
                            line.replacingOccurrences(of: #"^[-*•▪◦▢]\s*"#, with: "", options: .regularExpression)
                        )
                    )
                    if stepText.count >= 8 {
                        let split = splitStepTitleAndText(stepText)
                        fallbackSteps.append((title: split.title, text: split.text, section: nil))
                    }
                    continue
                }
                if seenStep && !isNumberedStep && !fallbackSteps.isEmpty {
                    let cont = FractionFormatter.format(line.trimmingCharacters(in: .whitespacesAndNewlines))
                    if !cont.isEmpty {
                        fallbackSteps[fallbackSteps.count - 1].text += " \(cont)"
                    }
                    continue
                }
                if !seenStep {
                    let itemText = FractionFormatter.format(
                        line.replacingOccurrences(of: #"^(?:[-*•▪◦▢]|\[\s*[xX]?\s*\])\s*"#, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    if !fallbackIngs.isEmpty,
                       isIngredientContinuation(previousText: fallbackIngs[fallbackIngs.count - 1].text, rawCandidateLine: line, cleanedCandidate: itemText) {
                        fallbackIngs[fallbackIngs.count - 1].text = FractionFormatter.format("\(fallbackIngs[fallbackIngs.count - 1].text) \(itemText)")
                    } else if (isMeasuredIng || isSaltOrOpt) && !itemText.isEmpty && itemText.count < 180 {
                        fallbackIngs.append(RecipeIngredient(text: itemText, section: nil))
                    }
                }
            }
            if fallbackIngs.count >= 2 && !fallbackSteps.isEmpty {
                ingredients = fallbackIngs
                instructionStrings = fallbackSteps
            }
        }

        guard !ingredients.isEmpty, !instructionStrings.isEmpty else {
            return nil
        }

        let instructions = instructionStrings.enumerated().map { idx, item in
            RecipeInstruction(
                stepNumber: idx + 1,
                title: item.title,
                text: item.text,
                section: item.section
            )
        }

        let trimmedFallback = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle: String
        if let dt = detectedTitle, !dt.isEmpty {
            finalTitle = dt
        } else if let fb = trimmedFallback, !fb.isEmpty {
            finalTitle = fb
        } else {
            finalTitle = "Recipe"
        }
        let desc = descriptionLines.isEmpty ? nil : descriptionLines.joined(separator: " ")

        let parsedNutrition = parseNutritionMap(from: nutritionLines)

        return RecipeData(
            title: finalTitle,
            description: desc,
            imageURL: nil,
            author: nil,
            sourceURL: sourceURL,
            yield: yield,
            prepTime: prepTime,
            cookTime: cookTime,
            totalTime: totalTime,
            category: nil,
            cuisine: nil,
            ingredients: ingredients,
            instructions: instructions,
            nutrition: parsedNutrition.isEmpty ? nil : parsedNutrition
        )
    }

    /// Optional AI fallback for extracting a recipe from unstructured text or notes when deterministic
    /// extraction finds no schema or clear headings. Uses a single text-only call to the active AI provider
    /// (or `stash` CLI AI) with a strict token cap on input to keep costs under $0.001.
    @MainActor
    static func extractWithAI(
        text: String,
        fallbackTitle: String?,
        sourceURL: String?,
        prefs: AIPrefsStore
    ) async throws -> RecipeData? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cappedInput = String(trimmed.prefix(12_000))

        let prompt = """
        Extract the recipe from the following text into a single JSON object. Strip all blog preamble, life stories, ads, andunrelated commentary.
        Return ONLY valid JSON (no markdown code fences) matching this exact structure:
        {
          "title": "Recipe Title",
          "description": "Short 1-2 sentence appetizing summary",
          "yield": "e.g. 4 servings",
          "prep_time": "e.g. 15 mins",
          "cook_time": "e.g. 30 mins",
          "total_time": "e.g. 45 mins",
          "category": "e.g. Dinner",
          "cuisine": "e.g. Italian",
          "ingredients": [
            {"text": "2 cups flour", "section": null}
          ],
          "instructions": [
            {"step_number": 1, "title": "Mix dry ingredients", "text": "Whisk together the flour and salt.", "section": null}
          ],
          "nutrition": {"calories": "420 kcal", "protein": "28g", "carbs": "35g", "fat": "18g"}
        }
        Omit or set "nutrition" to null if no nutrition facts appear in the source text.

        SOURCE TEXT:
        \(cappedInput)
        """

        guard prefs.hasKey else { return nil }
        let resolvedKey = try await AIKeyResolver.resolve(prefs.apiKey)
        let resolvedPaidKey = prefs.hasPaidKey ? try? await AIKeyResolver.resolve(prefs.paidApiKey) : nil
        let rawJSON: String

        switch prefs.activeID {
        case .gemini:
            rawJSON = try await generateGeminiText(
                apiKey: resolvedKey,
                paidApiKey: resolvedPaidKey,
                isFailoverApproved: prefs.isFailoverApproved,
                prompt: prompt
            )
        case .claude:
            rawJSON = try await generateClaudeText(apiKey: resolvedKey, prompt: prompt)
        }

        let cleanedJSON = rawJSON
            .replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let data = cleanedJSON.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if var decoded = try? decoder.decode(RecipeData.self, from: data) {
            if decoded.title.isEmpty, let ft = fallbackTitle, !ft.isEmpty {
                decoded.title = ft
            }
            if decoded.sourceURL == nil {
                decoded.sourceURL = sourceURL
            }
            return decoded
        }
        return nil
    }

    private static func generateGeminiText(
        apiKey: String,
        paidApiKey: String?,
        isFailoverApproved: Bool,
        prompt: String
    ) async throws -> String {
        do {
            return try await postGeminiText(apiKey: apiKey, model: "gemini-3.5-flash-lite", prompt: prompt)
        } catch let err as GeminiProvider.GeminiError {
            if case .http(let status, let body) = err {
                let lower = body.lowercased()
                let isFailoverCandidate =
                    (status == 429 && (lower.contains("quota") || lower.contains("free_tier") || lower.contains("resource_exhausted") || lower.contains("billing"))) ||
                    (status == 503 && (lower.contains("unavailable") || lower.contains("high demand")))
                if isFailoverCandidate, let paidKey = paidApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !paidKey.isEmpty {
                    if isFailoverApproved {
                        return try await postGeminiText(apiKey: paidKey, model: "gemini-3.5-flash-lite", prompt: prompt)
                    } else {
                        throw GeminiFailoverApprovalRequiredError(operation: "recipe_extract")
                    }
                }
            }
            throw err
        }
    }

    private static func postGeminiText(apiKey: String, model: String, prompt: String) async throws -> String {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "contents": [
                ["parts": [["text": prompt]]]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200...299).contains(status) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw GeminiProvider.GeminiError.http(status: status, body: bodyText)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let usage = json["usageMetadata"] as? [String: Any] {
                let promptTokens = usage["promptTokenCount"] as? Int
                let candidateTokens = usage["candidatesTokenCount"] as? Int
                await MainActor.run {
                    GeminiUsageStore.shared.record(
                        model: model,
                        promptTokens: promptTokens,
                        candidateTokens: candidateTokens
                    )
                }
            }
            if let candidates = json["candidates"] as? [[String: Any]],
               let content = candidates.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]],
               let text = parts.first?["text"] as? String {
                return text
            }
        }
        return ""
    }

    private static func generateClaudeText(apiKey: String, prompt: String) async throws -> String {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let payload: [String: Any] = [
            "model": "claude-sonnet-4-6",
            "max_tokens": 2048,
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let content = json["content"] as? [[String: Any]],
           let text = content.first?["text"] as? String {
            return text
        }
        return ""
    }

    private static func extractHTMLTitle(from html: String) -> String? {
        if let match = firstRegexMatch(pattern: #"<title[^>]*>(.*?)</title>"#, in: html) {
            let cleaned = cleanText(match)
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    private static func extractMetaColonValue(from line: String) -> String? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let after = line[line.index(after: colonIdx)...]
            .trimmingCharacters(in: CharacterSet(charactersIn: "*_ \t"))
        return after.isEmpty ? nil : after
    }

    private enum MetaFieldKind {
        case prepTime
        case cookTime
        case totalTime
        case yield
    }

    private static func normalizeMetaValue(_ raw: String) -> String {
        let trimmed = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "*_: \t"))
        guard !trimmed.isEmpty else { return trimmed }
        // Convert ALL-CAPS values like "5 MINS" or "4 SERVINGS" into clean lowercase ("5 mins", "4 servings")
        let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        if !letters.isEmpty && letters.allSatisfy({ CharacterSet.uppercaseLetters.contains($0) }) {
            return trimmed.lowercased()
        }
        return trimmed
    }

    private static func applyMetaValue(
        label: MetaFieldKind,
        value: String,
        prepTime: inout String?,
        cookTime: inout String?,
        totalTime: inout String?,
        yield: inout String?
    ) {
        let cleaned = normalizeMetaValue(value)
        guard !cleaned.isEmpty else { return }
        switch label {
        case .prepTime:
            if prepTime == nil { prepTime = cleaned }
        case .cookTime:
            if cookTime == nil { cookTime = cleaned }
        case .totalTime:
            if totalTime == nil { totalTime = cleaned }
        case .yield:
            if yield == nil { yield = cleaned }
        }
    }

    private static func parseStandaloneMetaLabel(_ candidate: String) -> MetaFieldKind? {
        let normalized = candidate
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ": \t"))
        switch normalized {
        case "prep time", "prep", "preparation time":
            return .prepTime
        case "cook time", "cook", "cooking time", "bake time", "active time":
            return .cookTime
        case "total time", "total", "prep and cook", "prep & cook", "prep and cook time", "prep & cook time":
            return .totalTime
        case "servings", "serving", "serving size", "yield", "yields", "serves", "makes":
            return .yield
        default:
            return nil
        }
    }

    private static func parseSingleLineMeta(_ line: String) -> (MetaFieldKind, String)? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let before = String(line[..<colonIdx])
            .trimmingCharacters(in: CharacterSet(charactersIn: "#*_-•▪◦▢▫ \t"))
        guard let kind = parseStandaloneMetaLabel(before) else { return nil }
        let after = String(line[line.index(after: colonIdx)...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "*_ \t"))
        guard !after.isEmpty && isPlausibleMetaValue(after, for: kind) else { return nil }
        return (kind, after)
    }

    private static func isPlausibleMetaValue(_ value: String, for kind: MetaFieldKind) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty && trimmed.count <= 40 else { return false }
        // Must contain a digit (e.g. "5 MINS", "1 hr 15 mins", "4 SERVINGS", "4-6")
        guard trimmed.contains(where: { $0.isNumber }) else { return false }
        switch kind {
        case .prepTime, .cookTime, .totalTime:
            // Require a duration unit (min/mins/minute/m/hr/hrs/hour/h/sec/day)
            return trimmed.range(of: #"(?i)\b(?:mins?|minutes?|hrs?|hours?|secs?|seconds?|days?|m|h)\b|\d+\s*[mh]\b"#, options: .regularExpression) != nil
        case .yield:
            return true
        }
    }

    private static func parseMetaColumnLabels(from line: String) -> [MetaFieldKind]? {
        let parts = line
            .replacingOccurrences(of: "|", with: "   ")
            .replacingOccurrences(of: "\t", with: "   ")
            .components(separatedBy: "  ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*_-•▪◦▢▫: \t")) }
            .filter { !$0.isEmpty }
        guard parts.count >= 2 && parts.count <= 4 else { return nil }
        let kinds = parts.compactMap { parseStandaloneMetaLabel($0) }
        guard kinds.count == parts.count else { return nil }
        return kinds
    }

    private static func parseMetaColumnValues(from line: String, expectedCount: Int) -> [String]? {
        let parts = line
            .replacingOccurrences(of: "|", with: "   ")
            .replacingOccurrences(of: "\t", with: "   ")
            .components(separatedBy: "  ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*_-•▪◦▢▫: \t")) }
            .filter { !$0.isEmpty }
        guard parts.count == expectedCount else { return nil }
        guard parts.allSatisfy({ $0.count <= 32 && $0.contains(where: { $0.isNumber }) }) else { return nil }
        return parts
    }

    /// Backfills missing `yield`, `prepTime`, `cookTime`, or `totalTime` from visible HTML card markup
    /// (WPRM, Tasty Recipes, Mediavine Create, or stacked/tabular card headers) when JSON-LD / Microdata omitted them.
    static func enrichMetadata(for recipe: RecipeData, html: String) -> RecipeData {
        let needYield = (recipe.yield?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let needPrep = (recipe.prepTime?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let needCook = (recipe.cookTime?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let needTotal = (recipe.totalTime?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let needNutrition = (recipe.nutrition?.isEmpty ?? true)
        guard needYield || needPrep || needCook || needTotal || needNutrition else { return recipe }

        var foundYield: String? = nil
        var foundPrep: String? = nil
        var foundCook: String? = nil
        var foundTotal: String? = nil

        // 1. Check structured plugin DOM classes first (WPRM, Tasty Recipes, Mediavine Create)
        if needYield {
            let yieldPattern = #"class=[\"'][^\"']*(?:wprm-recipe-servings-container|wprm-recipe-servings|tasty-recipes-yield|mv-create-yield)[^\"']*[\"'][^>]*>(.*?)</(?:div|span|p|dd)>"#
            if let raw = firstRegexMatch(pattern: yieldPattern, in: html) {
                let cleaned = cleanText(raw).replacingOccurrences(of: #"(?i)^(?:servings|yield)\s*:?\s*"#, with: "", options: .regularExpression)
                if isPlausibleMetaValue(cleaned, for: .yield) {
                    foundYield = normalizeMetaValue(cleaned)
                }
            }
        }
        if needPrep {
            let prepPattern = #"class=[\"'][^\"']*(?:wprm-recipe-prep-time-container|wprm-recipe-prep_time|tasty-recipes-prep-time|mv-create-time-prep)[^\"']*[\"'][^>]*>(.*?)</(?:div|span|p|dd)>"#
            if let raw = firstRegexMatch(pattern: prepPattern, in: html) {
                let cleaned = cleanText(raw).replacingOccurrences(of: #"(?i)^(?:prep(?:\s+time)?)\s*:?\s*"#, with: "", options: .regularExpression)
                if isPlausibleMetaValue(cleaned, for: .prepTime) {
                    foundPrep = normalizeMetaValue(cleaned)
                }
            }
        }
        if needCook {
            let cookPattern = #"class=[\"'][^\"']*(?:wprm-recipe-cook-time-container|wprm-recipe-cook_time|tasty-recipes-cook-time|mv-create-time-active)[^\"']*[\"'][^>]*>(.*?)</(?:div|span|p|dd)>"#
            if let raw = firstRegexMatch(pattern: cookPattern, in: html) {
                let cleaned = cleanText(raw).replacingOccurrences(of: #"(?i)^(?:cook(?:\s+time)?|active(?:\s+time)?)\s*:?\s*"#, with: "", options: .regularExpression)
                if isPlausibleMetaValue(cleaned, for: .cookTime) {
                    foundCook = normalizeMetaValue(cleaned)
                }
            }
        }
        if needTotal {
            let totalPattern = #"class=[\"'][^\"']*(?:wprm-recipe-total-time-container|wprm-recipe-total_time|tasty-recipes-total-time|mv-create-time-total)[^\"']*[\"'][^>]*>(.*?)</(?:div|span|p|dd)>"#
            if let raw = firstRegexMatch(pattern: totalPattern, in: html) {
                let cleaned = cleanText(raw).replacingOccurrences(of: #"(?i)^(?:total(?:\s+time)?)\s*:?\s*"#, with: "", options: .regularExpression)
                if isPlausibleMetaValue(cleaned, for: .totalTime) {
                    foundTotal = normalizeMetaValue(cleaned)
                }
            }
        }

        // 2. Fall back to scanning stripped visible HTML text (handles custom theme cards like
        //    "SERVINGS : 4 SERVINGS" + stacked "PREP TIME / 5 MINS / COOK TIME / 10 MINS / TOTAL TIME / 15 MINS")
        if (needYield && foundYield == nil) || (needPrep && foundPrep == nil) || (needCook && foundCook == nil) || (needTotal && foundTotal == nil) {
            let stripped = html
                .replacingOccurrences(of: "<script[^>]*>.*?</script>", with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "<style[^>]*>.*?</style>", with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "</?(?:br|p|div|li|h[1-6]|tr|td|th|dt|dd|span|strong|b|label)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            let strippedLines = unescapeHTML(stripped)
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            var i = 0
            while i < strippedLines.count {
                let line = strippedLines[i]
                i += 1
                if let (kind, val) = parseSingleLineMeta(line) {
                    applyMetaValue(label: kind, value: val, prepTime: &foundPrep, cookTime: &foundCook, totalTime: &foundTotal, yield: &foundYield)
                    continue
                }
                let cleanedLabel = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*_-•▪◦▢▫: \t"))
                if i < strippedLines.count, let kind = parseStandaloneMetaLabel(cleanedLabel) {
                    let nextVal = strippedLines[i].trimmingCharacters(in: CharacterSet(charactersIn: "#*_-•▪◦▢▫: \t"))
                    if isPlausibleMetaValue(nextVal, for: kind) {
                        applyMetaValue(label: kind, value: nextVal, prepTime: &foundPrep, cookTime: &foundCook, totalTime: &foundTotal, yield: &foundYield)
                        i += 1
                    }
                }
            }
        }

        var updated = recipe
        if needYield, let y = foundYield { updated.yield = y }
        if needPrep, let p = foundPrep { updated.prepTime = p }
        if needCook, let c = foundCook { updated.cookTime = c }
        if needTotal, let t = foundTotal { updated.totalTime = t }
        if needNutrition, let nut = extractNutritionFromHTML(html), !nut.isEmpty {
            updated.nutrition = nut
        }
        return updated
    }

    /// Parses key-value nutrition facts (calories, protein, carbs, fat, sat fat, fiber, sugar,
    /// sodium, cholesterol, serving size) from plaintext/OCR lines or stripped HTML blocks.
    static func parseNutritionMap(from lines: [String]) -> [String: String] {
        guard !lines.isEmpty else { return [:] }
        var map: [String: String] = [:]

        let keyAliases: [(pattern: String, canonical: String)] = [
            (#"(?:total\s+)?calories?"#, "calories"),
            (#"protein"#, "protein"),
            (#"(?:total\s+)?carb(?:ohydrate)?s?"#, "carbs"),
            (#"saturated\s+fat|sat\.?\s*fat"#, "sat fat"),
            (#"(?:total\s+)?fat"#, "fat"),
            (#"(?:dietary\s+)?fiber"#, "fiber"),
            (#"(?:total\s+)?sugars?"#, "sugar"),
            (#"sodium"#, "sodium"),
            (#"cholesterol"#, "cholesterol"),
            (#"serving\s+size"#, "serving size")
        ]

        // Split multi-field lines on pipes/bullets/semicolons or commas between metrics.
        var segments: [String] = []
        for raw in lines {
            let cleaned = raw
                .replacingOccurrences(of: #"^[-*•▪◦]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty { continue }
            let parts = cleaned.components(separatedBy: CharacterSet(charactersIn: "|•·;"))
            for p in parts {
                let sub = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sub.isEmpty { segments.append(sub) }
            }
        }

        // Also handle standalone "Label" followed by value on the next line (common in HTML tables/cards).
        var idx = 0
        while idx < segments.count {
            let seg = segments[idx]
            idx += 1

            var matchedInline = false
            for (pat, canonical) in keyAliases {
                if map[canonical] != nil { continue }
                let valuePattern = canonical == "serving size"
                    ? #"(?i)\b(?:\#(pat))\s*[:\-]?\s*([0-9][^,;|\n]{0,28})"#
                    : #"(?i)\b(?:\#(pat))\s*[:\-]?\s*(\d+(?:\.\d+)?\s*(?:k?cal|calories?|mg|mcg|g|%)?)"#
                if let re = try? NSRegularExpression(pattern: valuePattern),
                   let m = re.firstMatch(in: seg, range: NSRange(seg.startIndex..<seg.endIndex, in: seg)),
                   m.numberOfRanges > 1,
                   let r = Range(m.range(at: 1), in: seg) {
                    let val = String(seg[r]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-"))
                    if !val.isEmpty {
                        map[canonical] = val
                        matchedInline = true
                    }
                }
            }

            if !matchedInline && idx < segments.count {
                let labelNorm = seg.trimmingCharacters(in: CharacterSet(charactersIn: ": -•*")).lowercased()
                let nextVal = segments[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                if nextVal.count <= 24 && nextVal.contains(where: { $0.isNumber }) {
                    for (pat, canonical) in keyAliases where map[canonical] == nil {
                        if labelNorm.range(of: #"^(?:\#(pat))$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                            map[canonical] = nextVal
                            idx += 1
                            break
                        }
                    }
                }
            }
        }

        return map
    }

    /// Backfills nutrition facts from common recipe plugin HTML containers or a visible Nutrition
    /// section when Schema.org JSON-LD omitted `nutrition`.
    static func extractNutritionFromHTML(_ html: String) -> [String: String]? {
        let containerPatterns = [
            #"<div[^>]*class=[\"'][^\"']*wprm-nutrition-label[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*wprm-recipe-nutrition[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*tasty-recipes?-nutrition[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*mv-create-nutrition[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*recipe-nutrition[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*nutrition-(?:facts|info|card|panel)[^\"']*[\"'][^>]*>"#
        ]
        for pat in containerPatterns {
            if let block = extractBalancedDivBlock(matchingOpeningPattern: pat, in: html) {
                let text = block
                    .replacingOccurrences(of: "<(?:br|p|div|li|tr|td|th|dt|dd|span)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                let lines = unescapeHTML(text)
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let parsed = parseNutritionMap(from: lines)
                if parsed.count >= 2 || parsed["calories"] != nil {
                    return parsed
                }
            }
        }

        // Generic fallback: look for a Nutrition heading in the stripped HTML and parse the next ~20 lines.
        let stripped = html
            .replacingOccurrences(of: "<script[^>]*>.*?</script>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<style[^>]*>.*?</style>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<(?:br|p|div|li|h[1-6]|tr|td|th|dt|dd)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let lines = unescapeHTML(stripped)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for (idx, line) in lines.enumerated() {
            let lower = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": -•*"))
            if lower == "nutrition" || lower == "nutrition facts" || lower == "nutrition information" || lower == "nutrition per serving" {
                let windowEnd = min(lines.count, idx + 24)
                let slice = Array(lines[(idx + 1)..<windowEnd])
                let parsed = parseNutritionMap(from: slice)
                if parsed.count >= 2 || parsed["calories"] != nil {
                    return parsed
                }
            }
        }
        return nil
    }

    // MARK: - JSON-LD Extraction

    /// Extracts recipe from `<script type="application/ld+json">` blocks.
    static func extractJSONLD(from html: String, sourceURL: String? = nil) -> RecipeData? {
        let pattern = #"<script[^>]*type=[\"']application/ld\+json[\"'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return nil
        }

        let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, options: [], range: nsRange)

        for match in matches {
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: html) else { continue }
            let jsonString = html[range].trimmingCharacters(in: .whitespacesAndNewlines)

            let parsedJSON: Any? = {
                if let data = jsonString.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                    return obj
                }
                let sanitized = sanitizeJSONControlCharacters(jsonString)
                if let data = sanitized.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                    return obj
                }
                return nil
            }()

            if let json = parsedJSON,
               let recipeDict = findRecipeDictionary(in: json),
               let parsed = parseRecipeDictionary(recipeDict, sourceURL: sourceURL) {
                return parsed
            }
        }

        return nil
    }

    /// Escapes raw unescaped control characters (`\n`, `\r`, `\t`) that occur inside
    /// JSON string literals — a common bug in WordPress recipe plugins.
    static func sanitizeJSONControlCharacters(_ raw: String) -> String {
        var out = String()
        out.reserveCapacity(raw.count)
        var inString = false
        var escaped = false

        for ch in raw {
            if escaped {
                out.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inString {
                out.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" {
                inString.toggle()
                out.append(ch)
                continue
            }
            if inString {
                if ch == "\n" {
                    out.append("\\n")
                    continue
                } else if ch == "\r" {
                    out.append("\\r")
                    continue
                } else if ch == "\t" {
                    out.append("\\t")
                    continue
                }
            }
            out.append(ch)
        }
        return out
    }

    private static func findRecipeDictionary(in json: Any) -> [String: Any]? {
        if let dict = json as? [String: Any] {
            if isRecipeType(dict["@type"]) {
                return dict
            }
            if let graph = dict["@graph"] as? [Any] {
                for item in graph {
                    if let found = findRecipeDictionary(in: item) {
                        return found
                    }
                }
            }
            for (_, value) in dict {
                if let found = findRecipeDictionary(in: value) {
                    return found
                }
            }
        } else if let array = json as? [Any] {
            for item in array {
                if let found = findRecipeDictionary(in: item) {
                    return found
                }
            }
        }
        return nil
    }

    private static func isRecipeType(_ typeValue: Any?) -> Bool {
        guard let typeValue else { return false }
        if let typeStr = typeValue as? String {
            let lower = typeStr.lowercased()
            return lower == "recipe" || lower.hasSuffix("/recipe") || lower.hasSuffix("#recipe")
        } else if let typeArray = typeValue as? [String] {
            return typeArray.contains { isRecipeType($0) }
        }
        return false
    }

    private static func parseRecipeDictionary(_ dict: [String: Any], sourceURL: String?) -> RecipeData? {
        let rawTitle = (dict["name"] as? String) ?? (dict["headline"] as? String) ?? ""
        let title = cleanText(rawTitle)
        guard !title.isEmpty else { return nil }

        let description = (dict["description"] as? String).map { cleanText($0) }

        // Image (prefer full-size URL without -NNNxNNN WordPress thumbnail suffix when an array is given)
        var imageURL: String? = nil
        if let imgStr = dict["image"] as? String {
            imageURL = imgStr
        } else if let imgArray = dict["image"] as? [Any] {
            let strings = imgArray.compactMap { item -> String? in
                if let s = item as? String { return s }
                if let d = item as? [String: Any] { return (d["url"] as? String) ?? (d["contentUrl"] as? String) }
                return nil
            }
            imageURL = strings.last(where: { $0.range(of: #"-\d+x\d+\.[a-zA-Z]+$"#, options: .regularExpression) == nil })
                ?? strings.last
        } else if let imgDict = dict["image"] as? [String: Any] {
            imageURL = (imgDict["url"] as? String) ?? (imgDict["contentUrl"] as? String)
        }

        // Author
        var author: String? = nil
        if let authStr = dict["author"] as? String {
            author = cleanText(authStr)
        } else if let authDict = dict["author"] as? [String: Any] {
            author = (authDict["name"] as? String).map { cleanText($0) }
        } else if let authArray = dict["author"] as? [[String: Any]], let first = authArray.first {
            author = (first["name"] as? String).map { cleanText($0) }
        }

        // Yield / Servings
        var yield: String? = nil
        if let yStr = dict["recipeYield"] as? String {
            yield = cleanText(yStr)
        } else if let yArr = dict["recipeYield"] as? [Any] {
            let strings = yArr.compactMap { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if let mostDescriptive = strings.max(by: { $0.count < $1.count }) {
                yield = cleanText(mostDescriptive)
            }
        } else if let yNum = dict["recipeYield"] as? NSNumber {
            yield = "\(yNum) servings"
        }

        // Durations
        let prepTime = parseDuration(dict["prepTime"])
        let cookTime = parseDuration(dict["cookTime"])
        let totalTime = parseDuration(dict["totalTime"])

        // Category & Cuisine
        let category = parseStringOrArray(dict["recipeCategory"])
        let cuisine = parseStringOrArray(dict["recipeCuisine"])

        // Ingredients
        var ingredients: [RecipeIngredient] = []
        if let ingList = dict["recipeIngredient"] as? [Any] {
            var currentSection: String? = nil
            for item in ingList {
                let raw = "\(item)".trimmingCharacters(in: .whitespacesAndNewlines)
                let cleaned = cleanText(raw)
                guard !cleaned.isEmpty else { continue }

                // Detect section headers within ingredients list (e.g. "For the crust:")
                if (cleaned.hasPrefix("For ") || cleaned.hasPrefix("For the ") || cleaned.hasSuffix(":") || cleaned.hasPrefix("##"))
                    && cleaned.count < 40 && !cleaned.contains(where: { $0.isNumber }) {
                    currentSection = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ":#* -"))
                    continue
                }

                ingredients.append(RecipeIngredient(text: cleaned, section: currentSection))
            }
        }

        // Instructions
        var instructions: [RecipeInstruction] = []
        if let rawInst = dict["recipeInstructions"] {
            instructions = parseInstructions(rawInst)
        }

        guard !ingredients.isEmpty || !instructions.isEmpty else {
            return nil
        }

        // Nutrition
        var nutrition: [String: String]? = nil
        if let nutDict = dict["nutrition"] as? [String: Any] {
            var map: [String: String] = [:]
            let keys = [
                ("calories", "calories"),
                ("proteinContent", "protein"),
                ("carbohydrateContent", "carbs"),
                ("fatContent", "fat"),
                ("saturatedFatContent", "sat fat"),
                ("fiberContent", "fiber"),
                ("sugarContent", "sugar"),
                ("sodiumContent", "sodium"),
                ("servingSize", "serving size")
            ]
            for (schemaKey, label) in keys {
                if let val = nutDict[schemaKey] as? String {
                    let cleaned = cleanText(val)
                    if !cleaned.isEmpty { map[label] = cleaned }
                } else if let num = nutDict[schemaKey] as? NSNumber {
                    let formatted = num.doubleValue.truncatingRemainder(dividingBy: 1) == 0
                        ? "\(num.intValue)"
                        : String(format: "%.1f", num.doubleValue)
                    map[label] = formatted
                }
            }
            if !map.isEmpty { nutrition = map }
        }

        return RecipeData(
            title: title,
            description: description,
            imageURL: imageURL,
            author: author,
            sourceURL: sourceURL,
            yield: yield,
            prepTime: prepTime,
            cookTime: cookTime,
            totalTime: totalTime,
            category: category,
            cuisine: cuisine,
            ingredients: ingredients,
            instructions: instructions,
            nutrition: nutrition
        )
    }

    // MARK: - Instruction Parsing

    private static func parseInstructions(_ raw: Any) -> [RecipeInstruction] {
        var steps: [RecipeInstruction] = []
        var stepCounter = 1

        func addStep(text: String, title: String? = nil, section: String? = nil) {
            let cleaned = stripStepNumberPrefix(cleanText(text))
            guard !cleaned.isEmpty else { return }
            let rawTitle = title.map { cleanText($0) }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle: String?
            if let t = rawTitle,
               !t.isEmpty,
               t.range(of: #"^(?:step\s*#?\s*\d+|\d+)[\s:.\-)*]*$"#, options: [.regularExpression, .caseInsensitive]) == nil,
               !cleaned.lowercased().hasPrefix(t.lowercased()) {
                finalTitle = t
            } else {
                finalTitle = nil
            }
            steps.append(RecipeInstruction(
                stepNumber: stepCounter,
                title: finalTitle,
                text: cleaned,
                section: section
            ))
            stepCounter += 1
        }

        if let str = raw as? String {
            // Multiline string
            let lines = str.components(separatedBy: .newlines)
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { addStep(text: trimmed) }
            }
        } else if let arr = raw as? [Any] {
            for item in arr {
                if let str = item as? String {
                    addStep(text: str)
                } else if let dict = item as? [String: Any] {
                    let type = (dict["@type"] as? String)?.lowercased() ?? ""
                    if type.contains("howtosection") {
                        let secName = (dict["name"] as? String).map { cleanText($0) }
                        if let subList = dict["itemListElement"] as? [Any] {
                            for sub in subList {
                                if let subDict = sub as? [String: Any] {
                                    let text = (subDict["text"] as? String) ?? (subDict["name"] as? String) ?? ""
                                    let title = subDict["name"] as? String
                                    addStep(text: text, title: title != text ? title : nil, section: secName)
                                } else if let subStr = sub as? String {
                                    addStep(text: subStr, section: secName)
                                }
                            }
                        }
                    } else {
                        // HowToStep
                        let text = (dict["text"] as? String) ?? (dict["name"] as? String) ?? ""
                        let title = dict["name"] as? String
                        addStep(text: text, title: (title != nil && title != text) ? title : nil)
                    }
                }
            }
        }

        return steps
    }

    // MARK: - Microdata Extraction Fallback

    static func extractMicrodata(from html: String, sourceURL: String? = nil) -> RecipeData? {
        guard html.lowercased().contains("schema.org/recipe") else { return nil }

        func extractItemProp(_ prop: String) -> String? {
            if let metaVal = firstRegexMatch(pattern: #"itemprop=[\"']\#(prop)[\"'][^>]*content=[\"']([^\"']+)[\"']"#, in: html) {
                let cleaned = cleanText(metaVal)
                if !cleaned.isEmpty { return cleaned }
            }
            if let metaValRev = firstRegexMatch(pattern: #"content=[\"']([^\"']+)[\"'][^>]*itemprop=[\"']\#(prop)[\"']"#, in: html) {
                let cleaned = cleanText(metaValRev)
                if !cleaned.isEmpty { return cleaned }
            }
            if let tagVal = firstRegexMatch(pattern: #"itemprop=[\"']\#(prop)[\"'][^>]*>(.*?)</"#, in: html) {
                let cleaned = cleanText(tagVal)
                if !cleaned.isEmpty { return cleaned }
            }
            return nil
        }

        // Find recipe title
        guard let title = extractItemProp("name"), !title.isEmpty else { return nil }
        let description = extractItemProp("description")
        let yield = extractItemProp("recipeYield")
        let prepTime = parseDuration(extractItemProp("prepTime"))
        let cookTime = parseDuration(extractItemProp("cookTime"))
        let totalTime = parseDuration(extractItemProp("totalTime"))

        // Ingredients
        let ingPattern = #"itemprop=[\"'](?:recipeIngredient|ingredients)[\"'][^>]*>(.*?)</"#
        let rawIngredients = allRegexMatches(pattern: ingPattern, in: html)
        let ingredients = rawIngredients.map { RecipeIngredient(text: cleanText($0), section: nil) }
            .filter { !$0.text.isEmpty }

        // Instructions: capture enclosing tag content (or individual itemprop="recipeInstructions" elements)
        let blockPattern = #"<([a-zA-Z0-9]+)[^>]*itemprop=[\"']recipeInstructions[\"'][^>]*>(.*?)</\1>"#
        var rawSteps: [String] = []
        if let regex = try? NSRegularExpression(pattern: blockPattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) {
            let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
            for match in regex.matches(in: html, range: nsRange) {
                if match.numberOfRanges > 2, let r = Range(match.range(at: 2), in: html) {
                    let inner = String(html[r])
                    let subItems = allRegexMatches(pattern: #"<(?:li|p)[^>]*>(.*?)</(?:li|p)>"#, in: inner)
                    if !subItems.isEmpty {
                        rawSteps.append(contentsOf: subItems)
                    } else {
                        let lines = inner.components(separatedBy: .newlines)
                        rawSteps.append(contentsOf: lines)
                    }
                }
            }
        }
        if rawSteps.isEmpty {
            let fallbackPattern = #"itemprop=[\"']recipeInstructions[\"'][^>]*>(.*?)</"#
            rawSteps = allRegexMatches(pattern: fallbackPattern, in: html)
        }

        var instructions: [RecipeInstruction] = []
        for step in rawSteps {
            let cleaned = stripStepNumberPrefix(cleanText(step))
            if !cleaned.isEmpty {
                instructions.append(RecipeInstruction(stepNumber: instructions.count + 1, title: nil, text: cleaned, section: nil))
            }
        }

        guard !ingredients.isEmpty || !instructions.isEmpty else { return nil }

        return RecipeData(
            title: title,
            description: description,
            imageURL: nil,
            author: nil,
            sourceURL: sourceURL,
            yield: yield,
            prepTime: prepTime,
            cookTime: cookTime,
            totalTime: totalTime,
            category: nil,
            cuisine: nil,
            ingredients: ingredients,
            instructions: instructions,
            nutrition: nil
        )
    }

    // MARK: - Heuristic Extraction Fallback

    static func extractHeuristics(from html: String, sourceURL: String? = nil) -> RecipeData? {
        // Look for WP Recipe Maker or Tasty Recipes container
        let isWPRM = html.contains("wprm-recipe")
        let isTasty = html.contains("tasty-recipes")
        guard isWPRM || isTasty else { return nil }

        let titlePattern = #"(?:wprm-recipe-name|tasty-recipes-title)[^>]*>(.*?)</"#
        let rawTitle = firstRegexMatch(pattern: titlePattern, in: html) ?? ""
        let title = cleanText(rawTitle)
        guard !title.isEmpty else { return nil }

        let descPattern = #"(?:wprm-recipe-summary|tasty-recipes-description)[^>]*>(.*?)</(?:div|p|span)>"#
        let description = firstRegexMatch(pattern: descPattern, in: html).map { cleanText($0) }.flatMap { $0.isEmpty ? nil : $0 }

        var ingredients = extractDOMIngredientGroups(from: html)
        if ingredients.isEmpty {
            let ingPattern = #"<li[^>]*class=[\"'][^\"']*(?:wprm-recipe-ingredient|tasty-recipes-ingredients)[^\"']*[\"'][^>]*>(.*?)</li>"#
            var rawIngs = allRegexMatches(pattern: ingPattern, in: html)
            if rawIngs.isEmpty {
                if let container = firstRegexMatch(pattern: #"tasty-recipes-ingredients[^>]*>(.*?)</(?:div|ul)>"#, in: html) {
                    rawIngs = allRegexMatches(pattern: #"<li[^>]*>(.*?)</li>"#, in: container)
                }
            }
            ingredients = rawIngs.map { RecipeIngredient(text: cleanText($0), section: nil) }
                .filter { !$0.text.isEmpty }
        }

        let instPattern = #"<(?:li|div|span)[^>]*class=[\"'][^\"']*(?:wprm-recipe-instruction-text|wprm-recipe-instruction|tasty-recipes-instructions)[^\"']*[\"'][^>]*>(.*?)</(?:li|div|span)>"#
        var rawSteps = allRegexMatches(pattern: instPattern, in: html)
        if rawSteps.isEmpty {
            if let container = firstRegexMatch(pattern: #"tasty-recipes-instructions[^>]*>(.*?)</(?:div|ol|ul)>"#, in: html) {
                rawSteps = allRegexMatches(pattern: #"<li[^>]*>(.*?)</li>"#, in: container)
            }
        }
        var instructions: [RecipeInstruction] = []
        for step in rawSteps {
            let cleaned = stripStepNumberPrefix(cleanText(step))
            if !cleaned.isEmpty {
                instructions.append(RecipeInstruction(stepNumber: instructions.count + 1, title: nil, text: cleaned, section: nil))
            }
        }

        guard !ingredients.isEmpty || !instructions.isEmpty else { return nil }

        return RecipeData(
            title: title,
            description: description,
            imageURL: nil,
            author: nil,
            sourceURL: sourceURL,
            yield: nil,
            prepTime: nil,
            cookTime: nil,
            totalTime: nil,
            category: nil,
            cuisine: nil,
            ingredients: ingredients,
            instructions: instructions,
            nutrition: nil
        )
    }

    // MARK: - DOM Ingredient Section Backfill

    /// Backfills ingredient `section` headers from the HTML DOM when JSON-LD or Microdata
    /// returned a flat, ungrouped ingredient list (Schema.org `recipeIngredient` has no group structure).
    static func enrichIngredientSections(for recipe: RecipeData, html: String) -> RecipeData {
        guard !recipe.ingredients.isEmpty,
              !recipe.ingredients.contains(where: { !($0.section ?? "").isEmpty }) else {
            return recipe
        }
        let domItems = extractDOMIngredientGroups(from: html)
        let enriched: [RecipeIngredient]
        if domItems.contains(where: { !($0.section ?? "").isEmpty }) {
            enriched = applyDOMIngredientSections(to: recipe.ingredients, domItems: domItems)
        } else {
            enriched = extractAnchoredDOMIngredientSections(for: recipe.ingredients, html: html)
        }
        guard enriched.contains(where: { !($0.section ?? "").isEmpty }) else {
            return recipe
        }
        var updated = recipe
        updated.ingredients = enriched
        return updated
    }

    /// Generic fallback for custom recipe sites (not using WPRM / Tasty / Mediavine / `.recipe-ingredients`)
    /// that group ingredients under headings in arbitrary containers or checklist labels. Anchors directly
    /// on the known JSON-LD ingredient texts in document order and only applies when >= 2 distinct section
    /// headers are found interspersed with the matched ingredients.
    private static func extractAnchoredDOMIngredientSections(
        for ingredients: [RecipeIngredient],
        html: String
    ) -> [RecipeIngredient] {
        guard ingredients.count >= 2, !html.isEmpty else { return ingredients }

        let cleanedHTML = html.replacingOccurrences(
            of: #"<(?:script|style|svg|noscript)\b[^>]*>.*?</(?:script|style|svg|noscript)>"#,
            with: " ",
            options: [.regularExpression, .caseInsensitive]
        )

        enum TokenKind: Int {
            case heading = 0
            case item = 1
        }
        var events: [(location: Int, kind: TokenKind, text: String)] = []
        let nsRange = NSRange(cleanedHTML.startIndex..<cleanedHTML.endIndex, in: cleanedHTML)

        let headingPatterns: [(pattern: String, group: Int, rejectNestedBlocks: Bool)] = [
            (#"<h([2-6])[^>]*>(.*?)</h\1>"#, 2, false),
            (#"<p[^>]*>\s*<(?:strong|b)[^>]*>(.*?)</(?:strong|b)>\s*</p>"#, 1, false),
            (#"<(?:div|p|span)[^>]*class=[\"'][^\"']*(?:heading|header|title|group[-_]?name|subheading|section[-_]?label|section[-_]?name)[^\"']*[\"'][^>]*>(.*?)</(?:div|p|span)>"#, 1, true)
        ]
        let nestedBlockRe = try? NSRegularExpression(
            pattern: #"<(?:div|ul|ol|li|section|article|table|tr|td|form|nav|header|footer|h[1-6])\b"#,
            options: [.caseInsensitive]
        )

        for spec in headingPatterns {
            guard let re = try? NSRegularExpression(pattern: spec.pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
                continue
            }
            for m in re.matches(in: cleanedHTML, range: nsRange) {
                guard m.numberOfRanges > spec.group, let r = Range(m.range(at: spec.group), in: cleanedHTML) else {
                    continue
                }
                let inner = String(cleanedHTML[r])
                if spec.rejectNestedBlocks, let nestedBlockRe {
                    let innerRange = NSRange(inner.startIndex..<inner.endIndex, in: inner)
                    if nestedBlockRe.firstMatch(in: inner, range: innerRange) != nil {
                        continue
                    }
                }
                if let name = cleanDOMSectionHeader(inner) {
                    events.append((m.range.location, .heading, name))
                }
            }
        }

        var seenItemLocations: Set<Int> = []
        let itemPatterns = [
            #"<li[^>]*>(.*?)</li>"#,
            #"<label[^>]*>(.*?)</label>"#,
            #"<(?:p|div|span)[^>]*>([^<]*(?:<(?:b|strong|i|em|sup|sub|small|a|span)\b[^>]*>[^<]*</(?:b|strong|i|em|sup|sub|small|a|span)>[^<]*)*)</(?:p|div|span)>"#
        ]
        for pattern in itemPatterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
                continue
            }
            for m in re.matches(in: cleanedHTML, range: nsRange) {
                guard !seenItemLocations.contains(m.range.location),
                      m.numberOfRanges > 1,
                      let r = Range(m.range(at: 1), in: cleanedHTML) else {
                    continue
                }
                let text = cleanText(String(cleanedHTML[r]))
                guard !text.isEmpty, text.count <= 260 else { continue }
                seenItemLocations.insert(m.range.location)
                events.append((m.range.location, .item, text))
            }
        }

        guard !events.isEmpty else { return ingredients }
        events.sort {
            if $0.location != $1.location { return $0.location < $1.location }
            return $0.kind.rawValue < $1.kind.rawValue
        }

        let ingWords = ingredients.map { normalizedMatchWords($0.text) }
        let eventWords: [Set<String>] = events.map { ev in
            ev.kind == .item ? normalizedMatchWords(ev.text) : []
        }

        var matchedEventIdx = Array(repeating: -1, count: ingredients.count)
        var matchedCount = 0
        var cursor = 0
        for i in 0..<ingredients.count {
            guard !ingWords[i].isEmpty else { continue }
            for j in cursor..<events.count {
                guard events[j].kind == .item else { continue }
                if wordOverlapScore(ingWords[i], eventWords[j]) >= 0.5 {
                    matchedEventIdx[i] = j
                    matchedCount += 1
                    cursor = j + 1
                    break
                }
            }
        }

        guard matchedCount >= 2, Double(matchedCount) / Double(ingredients.count) >= 0.6 else {
            return ingredients
        }

        var assigned: [String?] = Array(repeating: nil, count: ingredients.count)
        var prevMatchEvent = -1
        var currentSection: String? = nil
        for i in 0..<ingredients.count {
            let evIdx = matchedEventIdx[i]
            guard evIdx >= 0 else { continue }
            let scanStart = prevMatchEvent < 0 ? max(0, evIdx - 12) : (prevMatchEvent + 1)
            if scanStart < evIdx {
                for k in stride(from: evIdx - 1, through: scanStart, by: -1) {
                    if events[k].kind == .heading {
                        currentSection = events[k].text
                        break
                    }
                }
            }
            assigned[i] = currentSection
            prevMatchEvent = evIdx
        }

        for i in 0..<assigned.count where assigned[i] == nil {
            if i > 0, let prev = assigned[i - 1] {
                assigned[i] = prev
            } else if i + 1 < assigned.count, let next = assigned[i + 1] {
                assigned[i] = next
            }
        }

        let distinctSections = Set(assigned.compactMap { $0 }.filter { !$0.isEmpty })
        guard distinctSections.count >= 2 else {
            return ingredients
        }

        return ingredients.enumerated().map { idx, ing in
            RecipeIngredient(text: ing.text, section: assigned[idx])
        }
    }

    /// Extracts `(text, section)` pairs from common recipe plugin DOM structures:
    /// WP Recipe Maker (`.wprm-recipe-ingredient-group`), Tasty Recipes (`.tasty-recipes-ingredients`),
    /// Mediavine Create (`.mv-create-ingredients`), and generic `.recipe-ingredients` containers.
    static func extractDOMIngredientGroups(from html: String) -> [RecipeIngredient] {
        // Strategy A: WP Recipe Maker explicit ingredient groups
        if html.range(of: "wprm-recipe-ingredient-group", options: .caseInsensitive) != nil {
            let wprm = extractWPRMIngredientGroups(from: html)
            if !wprm.isEmpty {
                return wprm
            }
        }

        // Strategy B: Tasty Recipes, Mediavine Create, and generic ingredient containers
        // with interleaved headings (h2-h6 or <p><strong>...</strong></p>) and <li> items.
        let containerPatterns = [
            #"<div[^>]*class=[\"'][^\"']*tasty-recipes?-ingredients-body[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*tasty-recipes?-ingredients[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*mv-create-ingredients[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*ersIngredients[^\"']*[\"'][^>]*>"#,
            #"<div[^>]*class=[\"'][^\"']*recipe-ingredients[^\"']*[\"'][^>]*>"#
        ]
        for pattern in containerPatterns {
            if let block = extractBalancedDivBlock(matchingOpeningPattern: pattern, in: html) {
                let items = extractHeadingGroupedListItems(from: block)
                if items.contains(where: { !($0.section ?? "").isEmpty }) {
                    return items
                }
            }
        }

        return []
    }

    private static func extractWPRMIngredientGroups(from html: String) -> [RecipeIngredient] {
        // Narrow to the WPRM ingredients container if present so instruction group names never leak in.
        let slice: String
        if let ingBlock = extractBalancedDivBlock(
            matchingOpeningPattern: #"<div[^>]*class=[\"'][^\"']*wprm-recipe-ingredients-container[^\"']*[\"'][^>]*>"#,
            in: html
        ) {
            slice = ingBlock
        } else if let startRange = html.range(of: "wprm-recipe-ingredient-group", options: .caseInsensitive) {
            // Back up to the opening `<div` of the first group
            let prefix = html[..<startRange.lowerBound]
            let blockStart = prefix.range(of: "<div", options: [.backwards, .caseInsensitive])?.lowerBound ?? startRange.lowerBound
            let tail = html[blockStart...]
            if let stopRange = tail.range(of: "wprm-recipe-instructions-container", options: .caseInsensitive)
                ?? tail.range(of: "wprm-recipe-instruction-group", options: .caseInsensitive)
                ?? tail.range(of: "wprm-recipe-notes-container", options: .caseInsensitive) {
                slice = String(tail[..<stopRange.lowerBound])
            } else {
                slice = String(tail)
            }
        } else {
            return []
        }

        enum Token {
            case groupStart
            case groupName(String)
            case ingredient(String)
        }

        var events: [(location: Int, token: Token)] = []
        let nsRange = NSRange(slice.startIndex..<slice.endIndex, in: slice)

        if let groupRe = try? NSRegularExpression(
            pattern: #"<div[^>]*class=[\"'][^\"']*wprm-recipe-ingredient-group\b[^\"']*[\"'][^>]*>"#,
            options: [.caseInsensitive]
        ) {
            for m in groupRe.matches(in: slice, range: nsRange) {
                events.append((m.range.location, .groupStart))
            }
        }

        if let nameRe = try? NSRegularExpression(
            pattern: #"<([a-zA-Z0-9]+)[^>]*class=[\"'][^\"']*wprm-recipe-group-name[^\"']*[\"'][^>]*>(.*?)</\1>"#,
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) {
            for m in nameRe.matches(in: slice, range: nsRange) {
                if m.numberOfRanges > 2, let r = Range(m.range(at: 2), in: slice) {
                    let cleaned = cleanDOMSectionHeader(String(slice[r]))
                    if let cleaned {
                        events.append((m.range.location, .groupName(cleaned)))
                    }
                }
            }
        }

        if let ingRe = try? NSRegularExpression(
            pattern: #"<li[^>]*class=[\"'][^\"']*wprm-recipe-ingredient\b[^\"']*[\"'][^>]*>(.*?)</li>"#,
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) {
            for m in ingRe.matches(in: slice, range: nsRange) {
                if m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: slice) {
                    let text = cleanText(String(slice[r]))
                    if !text.isEmpty {
                        events.append((m.range.location, .ingredient(text)))
                    }
                }
            }
        }

        events.sort { $0.location < $1.location }

        var result: [RecipeIngredient] = []
        var currentSection: String? = nil
        for event in events {
            switch event.token {
            case .groupStart:
                currentSection = nil
            case .groupName(let name):
                currentSection = name
            case .ingredient(let text):
                result.append(RecipeIngredient(text: text, section: currentSection))
            }
        }
        return result
    }

    private static func extractHeadingGroupedListItems(from containerHTML: String) -> [RecipeIngredient] {
        enum Token {
            case heading(String)
            case item(String)
        }

        var events: [(location: Int, token: Token)] = []
        let nsRange = NSRange(containerHTML.startIndex..<containerHTML.endIndex, in: containerHTML)

        if let hRe = try? NSRegularExpression(
            pattern: #"<h([2-6])[^>]*>(.*?)</h\1>"#,
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) {
            for m in hRe.matches(in: containerHTML, range: nsRange) {
                if m.numberOfRanges > 2, let r = Range(m.range(at: 2), in: containerHTML) {
                    if let name = cleanDOMSectionHeader(String(containerHTML[r])) {
                        events.append((m.range.location, .heading(name)))
                    }
                }
            }
        }

        if let pStrongRe = try? NSRegularExpression(
            pattern: #"<p[^>]*>\s*<(?:strong|b)[^>]*>(.*?)</(?:strong|b)>\s*</p>"#,
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) {
            for m in pStrongRe.matches(in: containerHTML, range: nsRange) {
                if m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: containerHTML) {
                    if let name = cleanDOMSectionHeader(String(containerHTML[r])) {
                        events.append((m.range.location, .heading(name)))
                    }
                }
            }
        }

        if let liRe = try? NSRegularExpression(
            pattern: #"<li[^>]*>(.*?)</li>"#,
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) {
            for m in liRe.matches(in: containerHTML, range: nsRange) {
                if m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: containerHTML) {
                    let text = cleanText(String(containerHTML[r]))
                    if !text.isEmpty {
                        events.append((m.range.location, .item(text)))
                    }
                }
            }
        }

        events.sort { $0.location < $1.location }

        var result: [RecipeIngredient] = []
        var currentSection: String? = nil
        for event in events {
            switch event.token {
            case .heading(let name):
                currentSection = name
            case .item(let text):
                result.append(RecipeIngredient(text: text, section: currentSection))
            }
        }
        return result
    }

    /// Extracts the balanced `<div>...</div>` substring starting at the first match of `pattern`.
    private static func extractBalancedDivBlock(matchingOpeningPattern pattern: String, in html: String) -> String? {
        guard let openRe = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let divTagRe = try? NSRegularExpression(pattern: #"<(/?)div\b[^>]*>"#, options: [.caseInsensitive]) else {
            return nil
        }
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let firstMatch = openRe.firstMatch(in: html, range: fullRange),
              let startIdx = Range(firstMatch.range, in: html)?.lowerBound else {
            return nil
        }
        let searchRange = NSRange(startIdx..<html.endIndex, in: html)
        var depth = 0
        for m in divTagRe.matches(in: html, range: searchRange) {
            let isClosing = m.range(at: 1).length > 0
            depth += isClosing ? -1 : 1
            if depth == 0, let endIdx = Range(m.range, in: html)?.upperBound {
                return String(html[startIdx..<endIdx])
            }
        }
        return nil
    }

    private static func cleanDOMSectionHeader(_ rawHTML: String) -> String? {
        let cleaned = cleanText(rawHTML)
            .trimmingCharacters(in: CharacterSet(charactersIn: ":#* -–—\t"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 65 else { return nil }
        let lower = cleaned.lowercased()
        let ignored: Set<String> = [
            "ingredients", "ingredient", "shopping list", "gather as you go",
            "instructions", "directions", "method", "preparation", "steps",
            "notes", "nutrition", "equipment", "tools", "servings", "yield"
        ]
        if ignored.contains(lower) {
            return nil
        }
        return cleaned
    }

    /// Maps DOM-extracted ingredient sections onto a flat ingredient list from JSON-LD or Microdata.
    static func applyDOMIngredientSections(
        to ingredients: [RecipeIngredient],
        domItems: [RecipeIngredient]
    ) -> [RecipeIngredient] {
        guard !ingredients.isEmpty,
              domItems.contains(where: { !($0.section ?? "").isEmpty }) else {
            return ingredients
        }

        let ingWords = ingredients.map { normalizedMatchWords($0.text) }
        let domWords = domItems.map { normalizedMatchWords($0.text) }

        // Fast path: identical count -> verify overall similarity then zip sections directly.
        if ingredients.count == domItems.count {
            var matches = 0
            for i in ingredients.indices {
                if ingredientWordsMatch(ingWords[i], domWords[i]) {
                    matches += 1
                }
            }
            if Double(matches) / Double(ingredients.count) >= 0.6 {
                return ingredients.indices.map { i in
                    RecipeIngredient(text: ingredients[i].text, section: domItems[i].section)
                }
            }
        }

        // Fallback path: forward-cursor best match when DOM and JSON-LD counts differ slightly.
        var assigned: [String?] = Array(repeating: nil, count: ingredients.count)
        var matchedCount = 0
        var domCursor = 0

        for i in ingredients.indices {
            let windowEnd = min(domItems.count, domCursor + 5)
            var bestIdx: Int? = nil
            var bestScore: Double = 0.0

            if domCursor < windowEnd {
                for j in domCursor..<windowEnd {
                    let score = wordOverlapScore(ingWords[i], domWords[j])
                    if score > bestScore {
                        bestScore = score
                        bestIdx = j
                    }
                }
            }

            if let j = bestIdx, bestScore >= 0.4 {
                assigned[i] = domItems[j].section
                matchedCount += 1
                domCursor = j + 1
            }
        }

        guard Double(matchedCount) / Double(ingredients.count) >= 0.5 else {
            return ingredients
        }

        // Fill isolated unmatched gaps that are sandwiched inside the same section.
        for i in assigned.indices where assigned[i] == nil {
            let prev = i > 0 ? assigned[i - 1] : nil
            let next = i + 1 < assigned.count ? assigned[i + 1] : nil
            if let prev, prev == next {
                assigned[i] = prev
            }
        }

        return ingredients.indices.map { i in
            RecipeIngredient(text: ingredients[i].text, section: assigned[i])
        }
    }

    private static func normalizedMatchWords(_ text: String) -> Set<String> {
        let lower = text.lowercased()
        let scalars = lower.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        let words = String(scalars)
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 2 }
        return Set(words)
    }

    private static func wordOverlapScore(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0.0 }
        let inter = a.intersection(b).count
        guard inter > 0 else { return 0.0 }
        let denom = min(a.count, b.count)
        return Double(inter) / Double(denom)
    }

    private static func ingredientWordsMatch(_ a: Set<String>, _ b: Set<String>) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        return wordOverlapScore(a, b) >= 0.4
    }

    // MARK: - Duration Helpers

    /// Converts ISO 8601 duration string (e.g. "PT15M", "PT1H30M", "P0DT1H") to friendly string ("15 mins", "1 hr 30 mins").
    static func parseDuration(_ val: Any?) -> String? {
        guard let val else { return nil }
        let raw = "\(val)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        if raw.hasPrefix("P") || raw.hasPrefix("PT") || raw.hasPrefix("-P") {
            if raw.contains("-") { return nil }
            // ISO 8601 Duration parser
            let pattern = #"^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            if let match = regex.firstMatch(in: raw, options: [], range: nsRange) {
                var days = 0, hours = 0, mins = 0
                if match.range(at: 1).location != NSNotFound, let r = Range(match.range(at: 1), in: raw) {
                    days = Int(raw[r]) ?? 0
                }
                if match.range(at: 2).location != NSNotFound, let r = Range(match.range(at: 2), in: raw) {
                    hours = Int(raw[r]) ?? 0
                }
                if match.range(at: 3).location != NSNotFound, let r = Range(match.range(at: 3), in: raw) {
                    mins = Int(raw[r]) ?? 0
                }

                // Guard negative/crazy values (like corrupted timestamps sometimes seen in Yoast bugs)
                if days < 0 || hours < 0 || mins < 0 || hours > 200 { return nil }

                var parts: [String] = []
                if days > 0 { parts.append("\(days) \(days == 1 ? "day" : "days")") }
                if hours > 0 { parts.append("\(hours) \(hours == 1 ? "hr" : "hrs")") }
                if mins > 0 { parts.append("\(mins) \(mins == 1 ? "min" : "mins")") }

                return parts.isEmpty ? nil : parts.joined(separator: " ")
            }
            return nil
        }

        let cleaned = cleanText(raw)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func parseStringOrArray(_ val: Any?) -> String? {
        guard let val else { return nil }
        if let str = val as? String {
            let cleaned = cleanText(str)
            return cleaned.isEmpty ? nil : cleaned
        } else if let arr = val as? [String] {
            let cleaned = arr.map { cleanText($0) }.filter { !$0.isEmpty }
            return cleaned.isEmpty ? nil : cleaned.joined(separator: ", ")
        }
        return nil
    }

    // MARK: - Cleaning & Normalization Helpers

    /// Strips HTML tags, unescapes entities, and collapses excess whitespace.
    static func cleanText(_ str: String) -> String {
        // Strip HTML tags
        var cleaned = str.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        // Unescape HTML entities
        cleaned = unescapeHTML(cleaned)
        // Normalize multiple spaces/newlines
        cleaned = cleaned.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips leading step prefixes like "1. ", "Step 1: ", "1) ", "1 ".
    static func stripStepNumberPrefix(_ str: String) -> String {
        let pattern = #"^(?:Step\s*\d+[\s:.-]*|\d+\s*[.):-]\s*|\d+\s+)"#
        return str.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits a step line like `"Prepare the spice mixture: In a small bowl, mix..."` or `"**Sear**: Brown the ribs..."`
    /// into an optional short `title` (<= 48 chars, no digits) and the remaining instruction `text`.
    static func splitStepTitleAndText(_ stepLine: String) -> (title: String?, text: String) {
        let trimmed = stepLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colonIdx = trimmed.firstIndex(of: ":") else {
            return (nil, trimmed)
        }
        let rawPrefix = trimmed[..<colonIdx]
            .trimmingCharacters(in: CharacterSet(charactersIn: "*_ \t"))
        let remainder = trimmed[trimmed.index(after: colonIdx)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPrefix.isEmpty,
              rawPrefix.count <= 48,
              remainder.count >= 12,
              !rawPrefix.contains(where: { $0.isNumber }),
              !rawPrefix.lowercased().hasPrefix("note") else {
            return (nil, trimmed)
        }
        return (rawPrefix, remainder)
    }

    /// Unescapes common and decimal/hex HTML entities.
    static func unescapeHTML(_ str: String) -> String {
        var result = str
        let table: [String: String] = [
            "&quot;": "\"",
            "&amp;": "&",
            "&apos;": "'",
            "&lt;": "<",
            "&gt;": ">",
            "&#39;": "'",
            "&#8217;": "'",
            "&#8216;": "'",
            "&#8220;": "\"",
            "&#8221;": "\"",
            "&nbsp;": " ",
            "&#160;": " ",
            "&frac12;": "½",
            "&#189;": "½",
            "&frac14;": "¼",
            "&#188;": "¼",
            "&frac34;": "¾",
            "&#190;": "¾",
            "&frac13;": "⅓",
            "&frac23;": "⅔",
            "&deg;": "°",
            "&#176;": "°",
            "&ndash;": "–",
            "&mdash;": "—",
            "&#8211;": "–",
            "&#8212;": "—",
            "&hellip;": "…"
        ]
        for (entity, replacement) in table {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }

        // Numeric decimal entities &#123;
        let decPattern = #"&#(\d+);"#
        if let decRegex = try? NSRegularExpression(pattern: decPattern) {
            let nsRange = NSRange(result.startIndex..<result.endIndex, in: result)
            let matches = decRegex.matches(in: result, range: nsRange).reversed()
            for m in matches {
                guard let numRange = Range(m.range(at: 1), in: result),
                      let fullRange = Range(m.range, in: result),
                      let code = UInt32(result[numRange]),
                      let scalar = UnicodeScalar(code) else { continue }
                result.replaceSubrange(fullRange, with: String(Character(scalar)))
            }
        }

        return result
    }

    private static func firstRegexMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func allRegexMatches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return []
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: nsRange)
        return matches.compactMap { m in
            guard m.numberOfRanges > 1, let range = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }
}
