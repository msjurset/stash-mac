import Foundation

/// Minimal REST client for Google's Generative Language API — the
/// `AIProvider` implementation for `.gemini`. Mirrors the
/// droid_stash Gemini client shape so the prompts and parser
/// behave identically across devices: a "Identify with Gemini"
/// action on the Mac produces the same Title/Notes split that the
/// phone does.
///
/// Each device holds its own key (stored in UserDefaults); no
/// server round-trip to the phone is needed and Mac use works
/// offline of the user's home LAN.
struct GeminiProvider: AIProvider {
    var id: AIProviderID { .gemini }
    var displayName: String { "Google Gemini" }
    var iconName: String { "sparkle" }
    var keyPlaceholder: String { "AIza…" }
    var keyURL: URL { URL(string: "https://aistudio.google.com/app/apikey")! }
    var defaultPrompt: String { AIPrompts.defaultIdentify }

    var model: String = "gemini-4-hydrogen"
    var timeout: TimeInterval { 30.0 }
    var urlSession: URLSession = .shared

    enum GeminiError: LocalizedError {
        case missingKey
        case http(status: Int, body: String)
        case emptyResponse
        case decode(String)

        var errorDescription: String? {
            switch self {
            case .missingKey:
                return "Set a Gemini API key in Settings → AI first."
            case .http(let status, let body):
                let snippet = body.count > 200 ? String(body.prefix(200)) + "…" : body
                return "Gemini HTTP \(status): \(snippet)"
            case .emptyResponse:
                return "Gemini returned an empty response."
            case .decode(let msg):
                return "Couldn't decode Gemini response: \(msg)"
            }
        }
    }

    /// Cheap key-validity probe — sends a tiny text-only generate.
    func testKey(_ apiKey: String) async throws {
        struct PingBody: Encodable {
            let contents: [Content]
            let generationConfig: GenerationConfig?
        }
        let body = PingBody(
            contents: [Content(parts: [Part(text: "ping", inlineData: nil)])],
            generationConfig: generationConfigForCurrentModel()
        )
        _ = try await postGenerate(apiKey: apiKey, body: body)
    }

    /// Send the media bytes + prompt, return parsed Title / Notes.
    /// When `media` has more than one entry the prompt is prefixed
    /// with a multi-image hint so the model treats them as one
    /// subject. Single-image requests keep the original prompt.
    func identify(
        apiKey: String,
        media: [AIMedia],
        promptText: String
    ) async throws -> AIIdentifyResult {
        try await identify(
            apiKey: apiKey,
            paidApiKey: nil,
            isFailoverApproved: false,
            media: media,
            promptText: promptText
        )
    }

    func identify(
        apiKey: String,
        paidApiKey: String?,
        isFailoverApproved: Bool,
        media: [AIMedia],
        promptText: String
    ) async throws -> AIIdentifyResult {
        guard !media.isEmpty else { throw GeminiError.emptyResponse }
        struct IdBody: Encodable {
            let contents: [Content]
            let generationConfig: GenerationConfig?
        }
        let effectivePrompt = media.count > 1
            ? AIPrompts.multiImageHint(count: media.count) + promptText
            : promptText
        var parts: [Part] = [Part(text: effectivePrompt, inlineData: nil)]
        for m in media {
            parts.append(Part(
                text: nil,
                inlineData: InlineData(
                    mimeType: m.mimeType,
                    data: m.data.base64EncodedString()
                )
            ))
        }
        let body = IdBody(
            contents: [Content(parts: parts)],
            generationConfig: generationConfigForCurrentModel()
        )
        let nonVerbatimParts: [Part] = [Part(text: Self.nonVerbatimIdentifyPrompt, inlineData: nil)] + parts.dropFirst()
        let nonVerbatimBody = IdBody(
            contents: [Content(parts: nonVerbatimParts)],
            generationConfig: generationConfigForCurrentModel()
        )
        func runWithRecitationFallback(using key: String) async throws -> AIIdentifyResult {
            let result = try await postGenerateDetailed(apiKey: key, body: body)
            if !result.text.isEmpty {
                return AIResponseParser.parse(result.text)
            }
            if result.shouldRetryNonVerbatim {
                logGemini("Empty/recitation response (finishReason=\(result.finishReason ?? "nil")); retrying once with non-verbatim recipe prompt")
                let retry = try await postGenerateDetailed(apiKey: key, body: nonVerbatimBody)
                if !retry.text.isEmpty {
                    return AIResponseParser.parse(retry.text)
                }
            }
            throw GeminiError.emptyResponse
        }
        do {
            return try await runWithRecitationFallback(using: apiKey)
        } catch let error as GeminiError {
            if shouldFailover(error) {
                if let paidKey = paidApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !paidKey.isEmpty {
                    if isFailoverApproved {
                        logGemini("Free-tier quota or capacity reached on primary key. Failing over immediately to paid key on pass 1...")
                        return try await runWithRecitationFallback(using: paidKey)
                    } else {
                        throw GeminiFailoverApprovalRequiredError(operation: "identify")
                    }
                }
            }
            throw error
        }
    }

    private func shouldFailover(_ error: GeminiError) -> Bool {
        switch error {
        case .http(let status, let body):
            let lower = body.lowercased()
            if status == 429 {
                if lower.contains("quota") || lower.contains("free_tier") || lower.contains("resource_exhausted") || lower.contains("billing") {
                    return true
                }
            }
            if status == 503 {
                if lower.contains("unavailable") || lower.contains("high demand") {
                    return true
                }
            }
            return false
        default:
            return false
        }
    }

    // MARK: - Wire types

    struct GenerationConfig: Encodable {
        let thinkingConfig: ThinkingConfig?
    }

    struct ThinkingConfig: Encodable {
        let thinkingLevel: String
    }

    private func generationConfigForCurrentModel() -> GenerationConfig? {
        if model.contains("gemini-4-hydrogen") || model == "gemini-3.1-flash" || model == "gemini-3.8-flash" {
            return GenerationConfig(thinkingConfig: ThinkingConfig(thinkingLevel: "LOW"))
        } else if model.contains("3.1-pro") || model.contains("argon") || model.contains("carbon") || model.contains("neon") {
            return GenerationConfig(thinkingConfig: ThinkingConfig(thinkingLevel: "MEDIUM"))
        }
        return nil
    }

    struct Content: Encodable {
        let parts: [Part]
    }

    struct Part: Encodable {
        let text: String?
        let inlineData: InlineData?
        enum CodingKeys: String, CodingKey {
            case text
            case inlineData = "inline_data"
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if let text { try c.encode(text, forKey: .text) }
            if let inlineData { try c.encode(inlineData, forKey: .inlineData) }
        }
    }

    struct InlineData: Encodable {
        let mimeType: String
        let data: String
        enum CodingKeys: String, CodingKey {
            case mimeType = "mime_type"
            case data
        }
    }

    private struct GenerateResponse: Decodable {
        let candidates: [Candidate]?
        let usageMetadata: UsageMetadata?
        let promptFeedback: PromptFeedback?
        struct Candidate: Decodable {
            let content: Content?
            let finishReason: String?
            struct Content: Decodable {
                let parts: [Part]?
                struct Part: Decodable {
                    let text: String?
                }
            }
        }
        struct PromptFeedback: Decodable {
            let blockReason: String?
        }
        struct UsageMetadata: Decodable {
            let promptTokenCount: Int?
            let candidatesTokenCount: Int?
            let totalTokenCount: Int?
        }
    }

    private struct DetailedGenerateResult {
        let text: String
        let finishReason: String?
        let blockReason: String?
        let candidatesTokenCount: Int?

        var shouldRetryNonVerbatim: Bool {
            if finishReason?.uppercased() == "RECITATION" { return true }
            return blockReason == nil && (candidatesTokenCount ?? 0) == 0
        }
    }

    private static let nonVerbatimIdentifyPrompt = """
    Identify the subject of these photos. Do NOT quote, copy, or transcribe any published story, headnote, or prose verbatim.

    Respond with exactly these four sections, no preamble, no markdown:

    TITLE: <exact recipe title or subject name>
    NOTES: <If a recipe is visible in any photo, output ONLY a factual structured recipe:
    1. A brief original 1-sentence summary of the dish.
    2. Prep Time / Cook Time / Total Time / Servings (if visible).
    3. "Ingredients:" followed by one "- <quantity> <unit> <ingredient>" bullet per line.
    4. "Instructions:" followed by concise numbered cooking steps paraphrased in your own words (preserving exact temperatures, times, and quantities).
    If not a recipe, write a brief original 2 to 4 sentence summary of the subject.>
    TRANSCRIPT: NONE
    NATURE: NONE
    """

    // MARK: - HTTP

    private func postGenerate<T: Encodable>(apiKey: String, body: T) async throws -> String {
        try await postGenerateDetailed(apiKey: apiKey, body: body).text
    }

    private func postGenerateDetailed<T: Encodable>(apiKey: String, body: T) async throws -> DetailedGenerateResult {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GeminiError.missingKey
        }
        let effectiveModel: String
        switch model {
        case "gemini-3.1-flash", "gemini-3.8-flash":
            effectiveModel = "gemini-4-hydrogen"
        case "gemini-3.1-pro":
            effectiveModel = "gemini-3.1-pro-preview"
        case "gemini-2.5-flash-lite":
            effectiveModel = "gemini-3.5-flash-lite"
        default:
            effectiveModel = model
        }
        let apiVersion = (effectiveModel.contains("4-") || effectiveModel.contains("3.") || effectiveModel.contains("2.")) ? "v1beta" : "v1"
        let urlString =
            "https://generativelanguage.googleapis.com/\(apiVersion)/models/\(effectiveModel):generateContent?key=\(apiKey)"

        guard let url = URL(string: urlString) else {
            throw GeminiError.decode("bad URL")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let enc = JSONEncoder()
        req.httpBody = try enc.encode(body)

        let bodySize = req.httpBody?.count ?? 0
        let keyTail = apiKey.suffix(4)
        let startedAt = Date()
        logGemini("POST \(model) — body=\(bodySize) bytes, key=…\(keyTail)")

        let (data, response) = try await urlSession.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        let elapsed = Date().timeIntervalSince(startedAt)
        if status < 200 || status >= 300 {
            let text = String(data: data, encoding: .utf8) ?? ""
            logGemini("✗ HTTP \(status) after \(String(format: "%.1f", elapsed))s — body head: \(text.prefix(400))")
            throw GeminiError.http(status: status, body: text)
        }
        logGemini("✓ HTTP \(status) after \(String(format: "%.1f", elapsed))s — \(data.count) bytes")
        do {
            let decoded = try JSONDecoder().decode(GenerateResponse.self, from: data)
            // Record billed token usage when present — Gemini puts
            // prompt/candidate counts in usageMetadata for every
            // successful response. Falls back silently when the
            // field is missing (older API versions, errors that
            // came back as 2xx, etc).
            if let usage = decoded.usageMetadata {
                let inputTokens = usage.promptTokenCount
                let outputTokens = usage.candidatesTokenCount
                let modelName = self.model
                Task { @MainActor in
                    GeminiUsageStore.shared.record(
                        model: modelName,
                        promptTokens: inputTokens,
                        candidateTokens: outputTokens
                    )
                }
            }
            let firstCandidate = decoded.candidates?.first
            let firstText = firstCandidate?
                .content?
                .parts?
                .compactMap { $0.text }
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return DetailedGenerateResult(
                text: firstText ?? "",
                finishReason: firstCandidate?.finishReason,
                blockReason: decoded.promptFeedback?.blockReason,
                candidatesTokenCount: decoded.usageMetadata?.candidatesTokenCount
            )
        } catch {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw GeminiError.decode("\(error.localizedDescription) — head: \(text.prefix(160))")
        }
    }
}

/// Diagnostic log helper for the Gemini identify path. Writes to
/// stderr (visible if the app is run from Terminal), to NSLog (lands
/// in Console.app under the StashMac process), AND appends to
/// `/tmp/stash-gemini.log` — that last channel is the surefire one
/// because the user can just `tail -f /tmp/stash-gemini.log` and
/// watch live without fighting Console.app filters. The file
/// rolls implicitly when /tmp gets purged on reboot; no rotation
/// needed.
private func logGemini(_ message: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] [GeminiClient] \(message)\n"
    FileHandle.standardError.write(line.data(using: .utf8) ?? Data())
    NSLog("[GeminiClient] %@", message)
    let path = "/tmp/stash-gemini.log"
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile()
        fh.write(line.data(using: .utf8) ?? Data())
        try? fh.close()
    } else {
        try? line.data(using: .utf8)?.write(to: URL(fileURLWithPath: path))
    }
}
