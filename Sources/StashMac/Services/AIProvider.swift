import Foundation

/// Identification result returned by any AI provider. The whole
/// pipeline (right-click → Identify with …, store, UI) talks in this
/// shape, so adding a new provider only requires implementing the
/// `AIProvider` protocol — no callers need to change.
struct AIIdentifyResult: Equatable {
    var title: String?
    var notes: String
    /// Verbatim text extracted from the photo when any is readable
    /// — printed, typed, or handwritten. Gemini and Claude both
    /// produce noticeably better OCR than Vision's
    /// VNRecognizeTextRequest on handwriting and stylized print,
    /// so the default prompt now asks for a TRANSCRIPT: section.
    /// Nil when the photo has no meaningful text (prompt instructs
    /// the model to write "NONE" in that case).
    var transcript: String? = nil
    /// Compact validated JSON object from the optional `NATURE:` section
    /// for natural specimens (mushrooms, trees, birds, plants, insects,
    /// wildlife). Nil when `NONE`, absent, or unparseable.
    var natureJSON: String? = nil
}

/// Plug-in surface for AI image-identification backends.
///
/// To add a new provider (e.g. Claude, OpenAI):
///   1. Create a struct conforming to `AIProvider`.
///   2. Add a case to `AIProviderID` and register it inside
///      `AIProviderRegistry.provider(for:)`.
///   3. That's it — the Settings UI's picker, the prefs store,
///      and the right-click menu pick up the new entry
///      automatically.
protocol AIProvider: Sendable {
    /// Stable, lowercase identifier — used as the persistence prefix
    /// (`ai.<id>.apiKey`, `ai.<id>.prompt`) and as the Picker tag.
    var id: AIProviderID { get }
    /// Human-readable name for the Settings picker and the right-
    /// click "Identify with <Name>" menu item.
    var displayName: String { get }
    /// SF Symbol name for this provider's branding.
    var iconName: String { get }
    /// First few characters of a valid key for this provider — shown
    /// as the placeholder inside the API-key field so the user has
    /// a visual cue they pasted something of the right shape.
    var keyPlaceholder: String { get }
    /// Where the user goes to mint a fresh key.
    var keyURL: URL { get }
    /// Default identify prompt for this provider. Stored in prefs on
    /// first launch and offered as a Reset target.
    var defaultPrompt: String { get }

    /// Network timeout for per-request calls (identify / testKey).
    /// Used to prevent runaway hangs when the backend or network
    /// stalls.
    var timeout: TimeInterval { get }

    /// Cheap key-validity probe — implementations should send the
    /// smallest possible request that exercises authentication.
    func testKey(_ apiKey: String) async throws

    /// Send image bytes + prompt, return parsed title/notes.
    /// Multi-image identify: when more than one image is supplied,
    /// the provider should treat them as the same subject from
    /// different angles. Implementations are responsible for
    /// embedding all of them in the request body.
    func identify(
        apiKey: String,
        media: [AIMedia],
        promptText: String
    ) async throws -> AIIdentifyResult

    func identify(
        apiKey: String,
        paidApiKey: String?,
        isFailoverApproved: Bool,
        media: [AIMedia],
        promptText: String
    ) async throws -> AIIdentifyResult
}

extension AIProvider {
    func identify(
        apiKey: String,
        paidApiKey: String?,
        isFailoverApproved: Bool,
        media: [AIMedia],
        promptText: String
    ) async throws -> AIIdentifyResult {
        try await identify(apiKey: apiKey, media: media, promptText: promptText)
    }
}

/// Thrown when free-tier quota is exhausted or model is shedding load (503),
/// a paid key is available, but failover authorization has not been granted.
struct GeminiFailoverApprovalRequiredError: LocalizedError, Equatable {
    let operation: String
    let durationHours: Int

    init(operation: String = "identify", durationHours: Int = 24) {
        self.operation = operation
        self.durationHours = durationHours
    }

    var errorDescription: String? {
        "Paid tier failover approval required for \(operation)"
    }
}

/// Single media payload — used by the multi-item identify API.
/// Plain Data + MIME so both the JPEG-EXIF auto-pull path and the
/// HEIC/PNG/MP4 passthrough work without conversion.
struct AIMedia: Sendable {
    var data: Data
    var mimeType: String
}

/// Concrete provider IDs known to the app. New providers should be
/// added here AND in `AIProviderRegistry.provider(for:)`.
enum AIProviderID: String, CaseIterable, Codable, Hashable, Identifiable {
    case gemini
    case claude
    // case openai   // future — see comment on AIProvider.

    var id: String { rawValue }
}

/// Factory that maps an `AIProviderID` to its concrete
/// implementation. Centralised so the rest of the codebase can stay
/// provider-agnostic — only this function needs editing when new
/// providers come online.
enum AIProviderRegistry {
    static func provider(for id: AIProviderID) -> AIProvider {
        switch id {
        case .gemini:
            return GeminiProvider()
        case .claude:
            return ClaudeProvider()
        }
    }

    /// All registered providers, in picker / menu display order.
    static var all: [AIProvider] {
        AIProviderID.allCases.map { provider(for: $0) }
    }
}

// MARK: - Shared defaults

/// Shared default identify prompt — same shape (TITLE: / NOTES:)
/// across providers so the Mac response parser works on any of
/// them. Mirrors the Android client's default for cross-device
/// consistency. Per-provider overrides live in `AIPrefsStore`.
enum AIPrompts {
    static let legacyDefaultIdentifyV1: String = """
Identify the main subject or summarize the content of this media.

Respond with exactly these three lines, no preamble, no markdown:

TITLE: <common name; include scientific name in parentheses when applicable>
NOTES: <natural prose, three to six sentences. Open by naming the subject in plain language — e.g. "This is the YYYY mushroom (Scientificus nameus), also known as XXXX..." or "This is the eastern bluebird (Sialia sialis), a small thrush native to..." Then cover, where relevant: notable visual characteristics; habitat, range, or season; edibility / toxicity / safety; species commonly confused with it; what specific features visible in this photo helped identify it; and any other interesting facts a curious naturalist would want to know. Be generous with detail — the user will trim what they don't want.

If GPS location or regional context is provided or visible, and there is near-equal probability between visually similar species or candidate species, use the location and regional native range to break the tie.

If the subject falls into any of the following categories, you MUST include this extra information within the NOTES section:
- Mushroom: Include edibility information, preparation info, poison vs. toxic distinction, species commonly confused with it, key visual features in this photo, and health benefits (if edible).
- Insect: Include environmental benefits, what feeds on it, what it feeds on, and whether it is poisonous/venomous.
- Plant: Include edibility information, preparation info, poison vs. toxic distinction, species commonly confused with it, and health benefits (if edible).
- Tree: Include statistics like typical height range, crown characteristics, etc.>
TRANSCRIPT: <for audio or video, transcribe the speech verbatim here. For images, if the photo contains readable text — printed, typed, OR handwritten (including cursive) — transcribe it verbatim here, preserving line breaks where they're meaningful. Cover the entire visible text, not just a sample. If no speech or text is present, write exactly NONE.>

If you can't identify confidently, write TITLE: Unknown and explain your best guess and the reasoning in NOTES.
"""

    static let legacyDefaultIdentifyV2: String = """
Identify the main subject or summarize the content of this media.

Respond with exactly these three sections, no preamble, no markdown:

TITLE: <common name; include scientific name in parentheses when applicable. For a recipe page, use the exact recipe title (and cookbook, magazine, or author in parentheses if visible)>
NOTES: <natural prose, three to six sentences. Open by naming the subject in plain language — e.g. "This is the YYYY mushroom (Scientificus nameus), also known as XXXX..." or "This is the eastern bluebird (Sialia sialis), a small thrush native to..." Then cover, where relevant: notable visual characteristics; habitat, range, or season; edibility / toxicity / safety; species commonly confused with it; what specific features visible in this photo helped identify it; and any other interesting facts a curious naturalist would want to know. Be generous with detail — the user will trim what they don't want.

If GPS location or regional context is provided or visible, and there is near-equal probability between visually similar species or candidate species, use the location and regional native range to break the tie.

If the subject falls into any of the following categories, you MUST include this extra information within the NOTES section:
- Mushroom: Include edibility information, preparation info, poison vs. toxic distinction, species commonly confused with it, key visual features in this photo, and health benefits (if edible).
- Insect: Include environmental benefits, what feeds on it, what it feeds on, and whether it is poisonous/venomous.
- Plant: Include edibility information, preparation info, poison vs. toxic distinction, species commonly confused with it, and health benefits (if edible).
- Tree: Include statistics like typical height range, crown characteristics, etc.
- Recipe (printed cookbook page, magazine clipping, recipe card, or handwritten recipe): Instead of a single paragraph describing the photo, format NOTES as a clean, cook-ready recipe in this exact multi-line structure: a 1-sentence dish summary ending with a period (including source/page if visible), followed by metadata lines when available (Prep Time: ..., Cook Time: ..., Total Time: ..., Servings: ...), then an "Ingredients:" heading with one "- quantity unit ingredient" bullet per line (de-columnized in proper order, using "For the <Component>:" sub-headings if grouped), then an "Instructions:" heading with numbered steps ("1. ...", "2. ..."), and optional "Tips:" lines at the end.>
TRANSCRIPT: <for audio or video, transcribe the speech verbatim here. For images, if the photo contains readable text — printed, typed, OR handwritten (including cursive) — transcribe it verbatim here, preserving line breaks where they're meaningful. Cover the entire visible text, not just a sample. If no speech or text is present, write exactly NONE.>

If you can't identify confidently, write TITLE: Unknown and explain your best guess and the reasoning in NOTES.
"""

    static let legacyDefaultIdentifyV3: String = """
Identify the main subject or summarize the content of this media.

Respond with exactly these three sections, no preamble, no markdown:

TITLE: <common name; include scientific name in parentheses when applicable. If ANY photo shows a recipe page, cookbook page, magazine clipping, or recipe card, use the exact recipe title>
NOTES: <IMPORTANT: First check whether ANY photo in the set contains a recipe (printed cookbook page, magazine clipping, recipe card, or handwritten recipe — even if paired with a photo of the finished dish).
- IF A RECIPE IS PRESENT IN ANY PHOTO: Do NOT write a prose description of the image. You MUST format NOTES as a complete, cook-ready structured recipe in this exact multi-line layout:
  1. A short 1-sentence dish summary ending with a period.
  2. Metadata lines when available:
     Prep Time: <time>
     Cook Time: <time>
     Total Time: <time>
     Servings: <yield>
  3. An exact "Ingredients:" heading followed by one "- <quantity> <unit> <ingredient>" bullet per line (de-columnized in proper reading order, using "For the <Component>:" sub-headings if grouped).
  4. An exact "Instructions:" heading followed by numbered steps ("1. <step>", "2. <step>", ...) extracted from the recipe method paragraphs in chronological cooking order.
  5. Optional "Tips:" heading with cook's notes at the end.
- OTHERWISE (for non-recipe photos): Write natural prose, three to six sentences. Open by naming the subject in plain language — e.g. "This is the YYYY mushroom (Scientificus nameus), also known as XXXX..." or "This is the eastern bluebird (Sialia sialis), a small thrush native to..." Then cover, where relevant: notable visual characteristics; habitat, range, or season; edibility / toxicity / safety; species commonly confused with it; what specific features visible in this photo helped identify it; and any other interesting facts a curious naturalist would want to know.

If GPS location or regional context is provided or visible, and there is near-equal probability between visually similar species or candidate species, use the location and regional native range to break the tie.

For non-recipe natural subjects, you MUST include this extra information within NOTES:
- Mushroom: Include edibility information, preparation info, poison vs. toxic distinction, species commonly confused with it, key visual features in this photo, and health benefits (if edible).
- Insect: Include environmental benefits, what feeds on it, what it feeds on, and whether it is poisonous/venomous.
- Plant: Include edibility information, preparation info, poison vs. toxic distinction, species commonly confused with it, and health benefits (if edible).
- Tree: Include statistics like typical height range, crown characteristics, etc.>
TRANSCRIPT: <for audio or video, transcribe the speech verbatim here. For images, if the photo contains readable text — printed, typed, OR handwritten (including cursive) — transcribe it verbatim here, preserving line breaks where they're meaningful. Cover the entire visible text, not just a sample. If no speech or text is present, write exactly NONE.>

If you can't identify confidently, write TITLE: Unknown and explain your best guess and the reasoning in NOTES.
"""

    static let defaultIdentify: String = """
Identify the main subject or summarize the content of this media.

Respond with exactly these four sections, no preamble, no markdown:

TITLE: <common name; include scientific name in parentheses when applicable. If ANY photo shows a recipe page, cookbook page, magazine clipping, or recipe card, use the exact recipe title>
NOTES: <IMPORTANT: First check whether ANY photo in the set contains a recipe (printed cookbook page, magazine clipping, recipe card, or handwritten recipe — even if paired with a photo of the finished dish).
- IF A RECIPE IS PRESENT IN ANY PHOTO: Do NOT write a prose description of the image. You MUST format NOTES as a complete, cook-ready structured recipe in this exact multi-line layout:
  1. A short 1-sentence dish summary ending with a period.
  2. Metadata lines when available:
     Prep Time: <time>
     Cook Time: <time>
     Total Time: <time>
     Servings: <yield>
  3. An exact "Ingredients:" heading followed by one "- <quantity> <unit> <ingredient>" bullet per line (de-columnized in proper reading order, using "For the <Component>:" sub-headings if grouped).
  4. An exact "Instructions:" heading followed by numbered steps ("1. <step>", "2. <step>", ...) extracted from the recipe method paragraphs in chronological cooking order.
  5. Optional "Tips:" heading with cook's notes at the end.
- OTHERWISE (for non-recipe photos): Write natural prose, three to six sentences. Open by naming the subject in plain language — e.g. "This is the YYYY mushroom (Scientificus nameus), also known as XXXX..." or "This is the eastern bluebird (Sialia sialis), a small thrush native to..." Then cover, where relevant: notable visual characteristics; habitat, range, or season; edibility / toxicity / safety; species commonly confused with it (look-alikes and how to tell them apart); what specific features visible in this photo helped identify it; and any other interesting facts a curious naturalist would want to know.

If GPS location or regional context is provided or visible, and there is near-equal probability between visually similar species or candidate species, use the location and regional native range to break the tie.

For non-recipe natural subjects, you MUST include this extra information within NOTES:
- Mushroom: Include edibility information, preparation info, poison vs. toxic distinction, look-alike species (especially toxic ones) and how to distinguish them, key visual features in this photo, and health benefits (if edible).
- Insect: Include environmental benefits, what feeds on it, what it feeds on, whether it is poisonous/venomous, and common look-alike species and how to distinguish them.
- Plant: Include edibility information, preparation info, poison vs. toxic distinction, look-alike species and how to distinguish them, key visual features in this photo, and health benefits (if edible).
- Tree: Include typical height range, crown/bark/leaf characteristics, native range, and common look-alike species and how to distinguish them.
- Bird / Wildlife: Include native range, seasonal/migration behavior, diet/habitat, key field marks in this photo, and common look-alike species and how to distinguish them.>
TRANSCRIPT: <for audio or video, transcribe the speech verbatim here. For images, if the photo contains readable text — printed, typed, OR handwritten (including cursive) — transcribe it verbatim here, preserving line breaks where they're meaningful. Cover the entire visible text, not just a sample. If no speech or text is present, write exactly NONE.>
NATURE: <For non-recipe natural subjects ONLY (mushroom, tree, bird, plant, insect, wildlife), output a single compact minified JSON object (no markdown fences) with this exact schema so maps and field guides can be built locally:
{"category":"mushroom|tree|bird|plant|insect|wildlife","scientific_name":"...","common_name":"...","safety":{"status":"edible_choice|edible|edible_with_caution|inedible|toxic|deadly|venomous|harmless|unknown","caution":"...","edibility_note":"..."},"biogeography":{"regions":["ISO 3166-2 codes for US/CA e.g. US-NY, US-OR, CA-BC and/or macro-regions like EU-NORTH, EU-CENTRAL, EU-SOUTH, AS-EAST, NA-NE, NA-SE, NA-MW, NA-PNW, NA-SW, NA-MTN"],"ecoregions":["temperate_broadleaf|temperate_conifer|boreal|mediterranean|grassland|wetland|desert|tropical|alpine|coastal"],"elevation_m":[min,max],"habitat":["..."]},"seasonality":{"activity_type":"fruiting|blooming|foliage|breeding|migration|active|year_round","north_months":[12 ints 0-3 Jan..Dec],"south_months":[12 ints 0-3 Jan..Dec],"regional_seasons":{"NA-NE":[12 ints 0-3],"NA-PNW":[12 ints 0-3]},"regional_notes":"..."},"morphology":{"traits":{"key":"value e.g. cap_shape, hymenium, gill_attachment, spore_print, substrate, leaf_shape, bark, plumage"},"key_features":["..."],"lookalikes":[{"name":"Common Name (Scientific name)","toxicity":"deadly|toxic|inedible|venomous|harmless|edible","distinguisher":"concrete visual/structural/habitat difference"}]}}
Include 1 to 3 of the most important look-alike species in lookalikes (prioritizing dangerous/toxic look-alikes). Always populate regional_seasons with a distinct 12-month array for EVERY North American macro-region where the species occurs (using keys from NA-NE, NA-SE, NA-GULF, NA-MW, NA-PNW, NA-CA, NA-MTN, NA-SW, NA-AK) reflecting local climate, frost, and rainfall timing. For evergreen trees/shrubs, chart blooming or fruiting/cone seasonality rather than flat year-round foliage. For recipes, documents, objects, or any non-nature subject, write exactly NONE.>

If you can't identify confidently, write TITLE: Unknown and explain your best guess and the reasoning in NOTES.
"""

    /// Prepended to the user's prompt when multiple images travel
    /// in one identify request. Tells the model to treat the photos
    /// as the same subject from different angles instead of N
    /// unrelated items — fixes the "I can't tell which kind of
    /// Wild Rose without the stem / leaves / thorns" case.
    static func multiImageHint(count: Int) -> String {
        "The following \(count) photos belong to the same capture (for example, a printed recipe page paired with a photo of the finished dish, multiple pages of a document, or multiple angles of a subject). Identify using all photos together. If any photo contains a recipe, format NOTES as a complete structured recipe with Ingredients: and numbered Instructions: steps.\n\n"
    }

    static let defaultTranscribe: String = """
Transcribe this audio recording exactly.

Respond with exactly these three lines, no preamble, no markdown:

TITLE: <a descriptive title for the recording based on its content, maximum 60 characters>
NOTES: <one or two sentences describing the tone, context, or key takeaway of the audio>
TRANSCRIPT: <the verbatim transcript of every word spoken, preserving natural speech flow and line breaks where they're meaningful.

CRITICAL SPEAKER RULES:
1. Carefully analyze if the recording contains only one person speaking, or multiple distinct voices engaged in conversation.
2. If there is ONLY ONE speaker throughout the entire recording (or if you are not absolutely certain there are multiple distinct people talking), you MUST NOT use any speaker labels, names, or prefixes (such as "SPEAKER 1:", "Speaker 1:", "Speaker:", etc.) anywhere in the transcript. Simply transcribe the speech as continuous plain paragraphs.
3. A single speaker pausing, changing their tone, or speaking after a silence must NOT be given a label or split into multiple speakers. Keep them as one continuous stream of text.
4. Only use speaker labels (e.g., "SPEAKER 1:", "SPEAKER 2:") if there is an actual conversation, interview, or Q&A dialogue between two or more different people.>

If the audio is not spoken words (e.g. ambient noise, music, or silence), write TITLE: Audio Capture and describe what you hear in NOTES.
"""

    static let defaultVideoTranscribe: String = """
Identify the subject and transcribe any speech in this video.

Respond with exactly these three lines, no preamble, no markdown:

TITLE: <a descriptive title for the video based on its content, maximum 60 characters>
NOTES: <natural prose, three to six sentences describing the visual subject and context of the video>
TRANSCRIPT: <the verbatim transcript of every word spoken in the video, preserving natural speech flow and line breaks where they're meaningful. If no words are spoken, write NONE.

CRITICAL SPEAKER RULES:
1. Carefully analyze if the recording contains only one person speaking, or multiple distinct voices engaged in conversation.
2. If there is ONLY ONE speaker throughout the entire recording (or if you are not absolutely certain there are multiple distinct people talking), you MUST NOT use any speaker labels, names, or prefixes (such as "SPEAKER 1:", "Speaker 1:", "Speaker:", etc.) anywhere in the transcript. Simply transcribe the speech as continuous plain paragraphs.
3. A single speaker pausing, changing their tone, or speaking after a silence must NOT be given a label or split into multiple speakers. Keep them as one continuous stream of text.
4. Only use speaker labels (e.g., "SPEAKER 1:", "SPEAKER 2:") if there is an actual conversation, interview, or Q&A dialogue between two or more different people.>

If the video is silent and has no clear subject, write TITLE: Video Capture and describe what you see in NOTES.
"""
}

// MARK: - Identify error classification + friendly messaging

/// True when the error is one we expect to clear on its own —
/// model overload (HTTP 503 with "UNAVAILABLE" status), short-
/// window rate limits (HTTP 429 without quota body), and any
/// networking-shaped failure. The identify retry loop in
/// StashStore uses this to decide whether to back off and try
/// again or surface the failure immediately.
///
/// **Quota errors are NOT transient.** Gemini returns HTTP 429
/// for both per-minute rate limits AND daily/free-tier quota
/// exhaustion. We need to distinguish them: quota errors won't
/// clear for hours, so retrying burns more of the user's
/// remaining budget without ever succeeding. The Gemini 429
/// body contains "quota exceeded" / "free_tier_requests" /
/// "current quota" when it's quota; plain rate limits don't.
func isTransientIdentifyError(_ error: Error) -> Bool {
    if error is GeminiFailoverApprovalRequiredError {
        return false
    }
    if case .failoverRequired = (error as? CLIError) {
        return false
    }
    let msg = error.localizedDescription.lowercased()
    if msg.contains("503") || msg.contains("unavailable") || msg.contains("high demand") {
        return true
    }
    if msg.contains("quota") || msg.contains("free_tier") || msg.contains("billing") || msg.contains("resource_exhausted") {
        // 429-with-quota — permanent for the current quota window.
        // Don't retry.
        return false
    }
    if msg.contains("429") || msg.contains("rate limit") || msg.contains("rate-limit") {
        return true
    }
    if error is URLError { return true }
    return false
}

/// Translate a raw identify error into something the user can
/// actually act on. Suppresses the long JSON body for 503s and
/// distinguishes "wait it out" failures from "your key is wrong."
/// Called when the retry loop has given up.
func friendlyIdentifyErrorMessage(provider: String, error: Error?) -> String {
    guard let error else {
        return "\(provider) identify failed."
    }
    let msg = error.localizedDescription
    let lower = msg.lowercased()
    if lower.contains("503") || lower.contains("unavailable") || lower.contains("high demand") {
        return "\(provider) is currently overloaded. Try again in a few minutes."
    }
    // Quota check MUST come before the 429 check — Gemini returns
    // 429 for both per-minute rate limits and daily / free-tier
    // quota exhaustion, and we need to surface the latter as a
    // hard "stop and upgrade or wait until tomorrow" rather than
    // a "try again shortly" that nudges the user into more
    // futile retries.
    if lower.contains("free_tier") || lower.contains("free tier") {
        return "\(provider) free-tier quota exhausted. Wait for the quota window to reset, or add billing on the API key."
    }
    if lower.contains("quota") || lower.contains("billing") {
        return "\(provider) quota exceeded on this key. Add billing or wait for the quota to reset."
    }
    if lower.contains("429") || lower.contains("rate limit") || lower.contains("rate-limit") {
        return "\(provider) rate limit reached. Try again shortly."
    }
    if lower.contains("401") || lower.contains("403") || lower.contains("api key") || lower.contains("api_key") {
        return "\(provider) rejected the API key. Update it in Settings → AI."
    }
    if error is URLError {
        return "Network error while talking to \(provider). Check your connection and try again."
    }
    // Fall through for truly unknown errors — still strip the
    // verbose JSON body to keep the alert readable.
    let trimmed = msg.count > 200 ? String(msg.prefix(200)) + "…" : msg
    return "\(provider) identify failed: \(trimmed)"
}

// MARK: - Image downscaling (identify-only)

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Re-encode an image at a smaller size for AI-identify requests.
/// Used **only** in the identify path when multiple photos are
/// bundled into one request — single-image identify always sends
/// the original full-resolution bytes since one image fits cleanly
/// in Gemini's / Claude's request budget. Stored blobs in stash
/// are never touched by this.
///
/// Falls back to the original data when ImageIO can't decode the
/// source (corrupt file, unsupported format) — the worst case is
/// sending the full bytes.
func downscaleForIdentify(
    _ source: AIMedia,
    maxPixelSize: Int = 1024,
    jpegQuality: CGFloat = 0.85
) -> AIMedia {
    guard let cgSource = CGImageSourceCreateWithData(source.data as CFData, nil) else {
        return source
    }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(cgSource, 0, opts as CFDictionary)
    else { return source }
    let outData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(
        outData, UTType.jpeg.identifier as CFString, 1, nil
    ) else { return source }
    let destOpts: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: jpegQuality,
    ]
    CGImageDestinationAddImage(dest, cgImage, destOpts as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return source }
    return AIMedia(data: outData as Data, mimeType: "image/jpeg")
}

// MARK: - Shared response parsing

/// Robust title/notes extractor shared by every provider. Handles:
///   - explicit "TITLE: ..." / "NOTES: ..." (the format the default
///     prompt asks for)
///   - "Common Name: ..." / "Description: ..." natural fallback
///   - markdown wrappers (`**TITLE:**`)
///
/// If no title marker matches, title returns nil and the entire
/// response goes in notes.
enum AIResponseParser {
    private static let titleMarkers = ["TITLE", "Title", "Common Name", "Common name", "Name", "Subject"]
    private static let notesMarkers = ["NOTES", "Notes", "Description", "Details"]
    private static let summaryMarkers = ["SUMMARY", "Summary"]
    private static let actionItemsMarkers = ["ACTION ITEMS", "Action Items", "ACTION ITEM", "Action Item", "TODO", "Todos", "TASKS", "Tasks"]
    private static let transcriptMarkers = ["TRANSCRIPT", "Transcript", "Text", "OCR"]
    private static let natureMarkers = ["NATURE", "Nature"]

    static func parse(_ raw: String) -> AIIdentifyResult {
        let lines = raw.components(separatedBy: "\n")
        var title: String? = nil
        var summary: String? = nil
        var actionItems: String? = nil

        for line in lines {
            if title == nil, let val = extractValue(line, markers: titleMarkers) {
                title = val.cleanInlineMarkers()
            }
        }

        // Capture multi-line blocks
        let transcriptLines = extractMultilineValue(lines, markers: transcriptMarkers)
        let transcript: String? = transcriptLines.map { lines in
            lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .cleanInlineMarkers()
        }.flatMap { s in
            if s.isEmpty || s.caseInsensitiveCompare("NONE") == .orderedSame { return nil }
            return s
        }

        let natureLines = extractMultilineValue(lines, markers: natureMarkers)
        let natureJSON: String? = natureLines.flatMap { lines in
            extractNatureJSON(lines.joined(separator: "\n"))
        }
        
        let summaryLines = extractMultilineValue(lines, markers: summaryMarkers)
        summary = summaryLines.map { lines in
            lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .cleanInlineMarkers()
        }.flatMap { s in
            s.isEmpty ? nil : s
        }
            
        let actionItemsLines = extractMultilineValue(lines, markers: actionItemsMarkers)
        actionItems = actionItemsLines.map { lines in
            lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .cleanInlineMarkers()
        }.flatMap { s in
            if s.isEmpty || s.caseInsensitiveCompare("NONE") == .orderedSame { return nil }
            return s
        }

        let notesLines = extractMultilineValue(lines, markers: notesMarkers)
        let parsedNotes: String? = notesLines.map { lines in
            lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .cleanInlineMarkers()
        }.flatMap { s in
            s.isEmpty ? nil : s
        }

        let notesText: String
        if summary != nil || actionItems != nil {
            var parts: [String] = []
            if let s = summary { parts.append(s) }
            if let a = actionItems {
                parts.append("#### ACTION ITEMS\n\(a)")
            }
            notesText = parts.joined(separator: "\n\n")
        } else if let pNotes = parsedNotes {
            notesText = pNotes
        } else {
            // Fallback: use lines that aren't markers or transcript
            let transcriptLineSet = Set(transcriptLines ?? [])
            let notesLineSet = Set(notesLines ?? [])
            let natureLineSet = Set(natureLines ?? [])
            let filtered = lines.filter { line in
                extractValue(line, markers: titleMarkers) == nil &&
                extractValue(line, markers: summaryMarkers) == nil &&
                extractValue(line, markers: actionItemsMarkers) == nil &&
                extractValue(line, markers: transcriptMarkers) == nil &&
                extractValue(line, markers: notesMarkers) == nil &&
                extractValue(line, markers: natureMarkers) == nil &&
                !transcriptLineSet.contains(line) &&
                !notesLineSet.contains(line) &&
                !natureLineSet.contains(line)
            }
            let joined = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            notesText = joined.isEmpty ? raw : joined
        }

        return AIIdentifyResult(
            title: title?.isEmpty == false ? title : nil,
            notes: notesText,
            transcript: transcript,
            natureJSON: natureJSON
        )
    }

    /// Capture a multi-line block following a marker line, stopping
    /// at the next known marker or EOF. The value on the marker
    /// line itself (after the colon) is the first element. Returns
    /// nil when no marker line is found.
    private static func extractMultilineValue(_ lines: [String], markers: [String]) -> [String]? {
        guard let startIdx = lines.firstIndex(where: { extractValue($0, markers: markers) != nil })
        else { return nil }
        var out: [String] = []
        if let first = extractValue(lines[startIdx], markers: markers), !first.isEmpty {
            out.append(first)
        }
        for i in (startIdx + 1)..<lines.count {
            let line = lines[i]
            if extractValue(line, markers: titleMarkers) != nil { break }
            if extractValue(line, markers: notesMarkers) != nil { break }
            if extractValue(line, markers: summaryMarkers) != nil { break }
            if extractValue(line, markers: actionItemsMarkers) != nil { break }
            if extractValue(line, markers: transcriptMarkers) != nil { break }
            if extractValue(line, markers: natureMarkers) != nil { break }
            out.append(line)
        }
        return out
    }

    /// Strip optional markdown code fences and validate that the `NATURE:`
    /// payload is a JSON object. Returns compact JSON or nil when `NONE`,
    /// empty, or malformed.
    private static func extractNatureJSON(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.caseInsensitiveCompare("NONE") == .orderedSame {
            return nil
        }
        if s.hasPrefix("```") {
            if let nl = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: nl)...])
            } else {
                s = s.replacingOccurrences(of: "```json", with: "")
                    .replacingOccurrences(of: "```", with: "")
            }
            if let endFence = s.range(of: "```", options: .backwards) {
                s = String(s[..<endFence.lowerBound])
            }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !s.hasPrefix("{") {
            guard let start = s.firstIndex(of: "{"),
                  let end = s.lastIndex(of: "}"),
                  start < end else { return nil }
            s = String(s[start...end])
        }
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let compact = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let out = String(data: compact, encoding: .utf8) else {
            return nil
        }
        return out
    }

    private static func extractValue(_ line: String, markers: [String]) -> String? {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        let stripped = String(trimmed).trimmingCharacters(in: CharacterSet(charactersIn: "*_# "))
        for m in markers {
            let needle = "\(m):"
            if let r = stripped.range(of: needle, options: [.caseInsensitive, .anchored]) {
                let value = String(stripped[r.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "*_"))
                    .trimmingCharacters(in: .whitespaces)
                return value
            }
        }
        return nil
    }
}

extension String {
    /// Strip leading/trailing markdown bold/italic markers off a
    /// single value — the model occasionally wraps the value even
    /// when asked for plain text.
    func cleanInlineMarkers() -> String {
        var s = trimmingCharacters(in: .whitespaces)
        for marker in ["**", "__", "*", "_"] {
            if s.hasPrefix(marker) && s.hasSuffix(marker) && s.count > marker.count * 2 {
                let start = s.index(s.startIndex, offsetBy: marker.count)
                let end = s.index(s.endIndex, offsetBy: -marker.count)
                s = String(s[start..<end]).trimmingCharacters(in: .whitespaces)
            }
        }
        return s
    }
}
