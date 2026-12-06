import Foundation

public enum GeminiError: LocalizedError {
    case emptyApiKey
    case invalidResponse(String)
    case rateLimited(String)
    case modelNotFound(String)
    case serverError(Int, String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .emptyApiKey:
            return "No Gemini API key configured."
        case .invalidResponse(let msg):
            return "Invalid Gemini response: \(msg)"
        case .rateLimited(let msg):
            return "Rate limited: \(msg)"
        case .modelNotFound(let msg):
            return "Model not found: \(msg)"
        case .serverError(let code, let msg):
            return "Server error (\(code)): \(msg)"
        case .networkError(let msg):
            return "Network error: \(msg)"
        }
    }

    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .modelNotFound:
            return true
        case .serverError(let code, let msg):
            // Never retry invalid API key / unauthorized across other models
            if code == 401 || msg.localizedCaseInsensitiveContains("API_KEY_INVALID") || msg.localizedCaseInsensitiveContains("API key not valid") {
                return false
            }
            return true
        case .networkError:
            return true
        case .emptyApiKey, .invalidResponse:
            return false
        }
    }
}

public final class GeminiClient: @unchecked Sendable {
    public static let shared = GeminiClient()

    private let session: URLSession
    private let baseUrl: String
    private let maxPromptChars = 30000
    private let maxPdfBytes: Int64 = 20 * 1024 * 1024 // 20 MB

    public init(session: URLSession = .shared, apiUrl: String? = nil) {
        self.session = session
        let envUrl = ProcessInfo.processInfo.environment["GEMINI_API_URL"]
        self.baseUrl = (apiUrl ?? envUrl ?? "https://generativelanguage.googleapis.com/v1beta").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // ── Prompt loading ──────────────────────────────────────────────────────
    private func loadPrompt(named name: String) -> String {
        if let url = Bundle.module.url(forResource: name, withExtension: "txt"),
           let str = try? String(contentsOf: url, encoding: .utf8) {
            return str
        }
        // Fallback embedded strings if resource bundle is unavailable
        if name == "extract" {
            return """
            You are a document parser. Determine if this document is an 'Insurance' policy or a 'Vehicle Fitness' test. Extract the following fields based on the type. Return ONLY a valid JSON object — no markdown, no explanation, just the JSON.
            Required keys: "Document Type", "Party Name", "Insurance Company", "Policy No.", "Reg Number", "Type of Insurance", "Premium", "Date Start", "End Date", "NCB (applied this yr)", "Vehicle No", "Date", "Start Date", "Expiry Date".
            Document text:
            {text}
            """
        }
        return """
        You are a document parser. Look at this document image and determine if it is an 'Insurance' policy or a 'Vehicle Fitness' test. Extract the following fields based on the type. Return ONLY a valid JSON object — no markdown, no explanation, just the JSON.
        Required keys: "Document Type", "Party Name", "Insurance Company", "Policy No.", "Reg Number", "Type of Insurance", "Premium", "Date Start", "End Date", "NCB (applied this yr)", "Vehicle No", "Date", "Start Date", "Expiry Date".
        """
    }

    // ── Model discovery & probing ───────────────────────────────────────────
    public func fetchAvailableModels(apiKey: String) async throws -> [GeminiModelInfo] {
        guard !apiKey.isEmpty else { throw GeminiError.emptyApiKey }

        let endpoint = "\(baseUrl)/models?key=\(apiKey)"
        guard let url = URL(string: endpoint) else { throw GeminiError.invalidResponse("Malformed URL") }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10.0

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GeminiError.networkError("Invalid HTTP response")
        }

        if httpResponse.statusCode != 200 {
            let errorText = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
            throw GeminiError.serverError(httpResponse.statusCode, errorText)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelsList = json["models"] as? [[String: Any]] else {
            throw GeminiError.invalidResponse("Could not parse models array")
        }

        var results: [GeminiModelInfo] = []
        for item in modelsList {
            guard let name = item["name"] as? String else { continue }
            let modelId = name.replacingOccurrences(of: "models/", with: "")

            // Only models supporting generateContent
            if let methods = item["supportedGenerationMethods"] as? [String],
               !methods.contains("generateContent") {
                continue
            }

            let dispName = (item["displayName"] as? String) ?? modelId

            results.append(GeminiModelInfo(
                name: modelId,
                displayName: dispName,
                isVision: true,
                isRecommended: false
            ))
        }

        // Filter to extraction-capable Gemini models and rank latest-first
        return GeminiModelRanker.rank(results)
    }

    public func probeModel(_ model: String, apiKey: String) async -> Bool {
        let endpoint = "\(baseUrl)/models/\(model):generateContent?key=\(apiKey)"
        guard let url = URL(string: endpoint) else { return false }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 4.0

        let payload: [String: Any] = [
            "contents": [["parts": [["text": "1"]]]],
            "generationConfig": ["maxOutputTokens": 1]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        req.httpBody = body

        do {
            let (_, resp) = try await session.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func checkStatus(apiKey: String) async -> GeminiStatus {
        guard !apiKey.isEmpty else {
            return GeminiStatus.fail("No API key configured.")
        }
        do {
            let models = try await fetchAvailableModels(apiKey: apiKey)
            return GeminiStatus.success(models)
        } catch {
            return GeminiStatus.fail(error.localizedDescription)
        }
    }

    // ── Extraction ──────────────────────────────────────────────────────────
    public func extractFields(
        pdfUrl: URL,
        text: String,
        preferredModel: String,
        fallbackChain: [String],
        apiKey: String
    ) async throws -> (values: [String: String], modelUsed: String) {
        guard !apiKey.isEmpty else { throw GeminiError.emptyApiKey }

        var modelsToTry: [String] = []
        let cleanPreferred = preferredModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPreferred.isEmpty {
            modelsToTry.append(cleanPreferred)
        }
        for m in fallbackChain where !m.isEmpty && !modelsToTry.contains(m) {
            modelsToTry.append(m)
        }
        if modelsToTry.isEmpty {
            modelsToTry = GeminiConstants.fallbackModels
        }

        var lastError: Error?

        for model in modelsToTry {
            do {
                let values: [String: String]
                if !PDFDocumentReader.isTextPoor(text) {
                    values = try await extractFromText(text: text, model: model, apiKey: apiKey)
                    // If text extraction yielded nothing, retry with vision
                    let nonBlank = values.values.filter { !$0.isEmpty }.count
                    if nonBlank <= 1 {
                        let visionValues = try await extractFromPdf(pdfUrl: pdfUrl, model: model, apiKey: apiKey)
                        return (values: visionValues, modelUsed: model)
                    }
                    return (values: values, modelUsed: model)
                } else {
                    values = try await extractFromPdf(pdfUrl: pdfUrl, model: model, apiKey: apiKey)
                    return (values: values, modelUsed: model)
                }
            } catch let err as GeminiError {
                lastError = err
                if !err.isRetryable { throw err }
                // Try next model in fallback chain
                continue
            } catch {
                lastError = error
                continue
            }
        }

        throw lastError ?? GeminiError.networkError("All models failed.")
    }

    private func extractFromText(text: String, model: String, apiKey: String) async throws -> [String: String] {
        let promptTemplate = loadPrompt(named: "extract")
        let clampedText = text.count > maxPromptChars ? String(text.prefix(maxPromptChars)) : text
        let prompt = promptTemplate.replacingOccurrences(of: "{text}", with: clampedText)

        let parts: [[String: Any]] = [["text": prompt]]
        return try await generate(parts: parts, model: model, apiKey: apiKey)
    }

    private func extractFromPdf(pdfUrl: URL, model: String, apiKey: String) async throws -> [String: String] {
        let prompt = loadPrompt(named: "vision")
        var parts: [[String: Any]] = [["text": prompt]]

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: pdfUrl.path)[.size] as? Int64) ?? 0

        if fileSize <= maxPdfBytes, let pdfData = try? Data(contentsOf: pdfUrl) {
            let base64 = pdfData.base64EncodedString()
            parts.append([
                "inline_data": [
                    "mime_type": "application/pdf",
                    "data": base64
                ]
            ])
        } else {
            let renderedImages = PDFDocumentReader.renderPagesToJpeg(from: pdfUrl, maxPages: 2)
            guard !renderedImages.isEmpty else {
                throw GeminiError.invalidResponse("Could not render PDF pages for vision extraction")
            }
            for img in renderedImages {
                parts.append([
                    "inline_data": [
                        "mime_type": "image/jpeg",
                        "data": img.base64EncodedString()
                    ]
                ])
            }
        }

        return try await generate(parts: parts, model: model, apiKey: apiKey)
    }

    private func generate(parts: [[String: Any]], model: String, apiKey: String) async throws -> [String: String] {
        let endpoint = "\(baseUrl)/models/\(model):generateContent?key=\(apiKey)"
        guard let url = URL(string: endpoint) else { throw GeminiError.invalidResponse("Malformed URL") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120.0

        let payload: [String: Any] = [
            "contents": [["parts": parts]],
            "generationConfig": [
                "temperature": 0.0,
                "responseMimeType": "application/json"
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GeminiError.networkError("Invalid response")
        }

        if httpResponse.statusCode == 429 {
            let msg = String(data: data, encoding: .utf8) ?? "Quota exceeded"
            throw GeminiError.rateLimited(msg)
        }
        if httpResponse.statusCode == 404 {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown model"
            throw GeminiError.modelNotFound(msg)
        }
        if httpResponse.statusCode != 200 {
            let msg = String(data: data, encoding: .utf8) ?? "Error \(httpResponse.statusCode)"
            throw GeminiError.serverError(httpResponse.statusCode, msg)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GeminiError.invalidResponse("Response was not JSON")
        }

        // Record token usage if present
        if let usage = json["usageMetadata"] as? [String: Any],
           let promptTokens = usage["promptTokenCount"] as? Int {
            UsageTracker.shared.record(model: model, inputTokens: promptTokens)
        }

        // Extract candidate text
        guard let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let resParts = content["parts"] as? [[String: Any]],
              let firstPart = resParts.first,
              let text = firstPart["text"] as? String else {
            throw GeminiError.invalidResponse("No text content returned from model")
        }

        let rawObj = FieldNormalizer.parseLlmJson(text)
        return FieldNormalizer.normalize(fields: rawObj)
    }
}
