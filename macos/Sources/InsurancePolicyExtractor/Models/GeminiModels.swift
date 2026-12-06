import Foundation

public struct GeminiModelInfo: Identifiable, Hashable, Codable, Sendable {
    public var id: String { name }
    public let name: String
    public let displayName: String
    public let isVision: Bool
    public let isRecommended: Bool

    public init(name: String, displayName: String = "", isVision: Bool = true, isRecommended: Bool = false) {
        self.name = name
        self.displayName = displayName.isEmpty ? name : displayName
        self.isVision = isVision
        self.isRecommended = isRecommended
    }
}

public enum GeminiConnectionState: String, Sendable {
    case checking = "checking"
    case ok = "ok"
    case noKey = "no-key"
    case error = "error"

    public var title: String {
        switch self {
        case .checking: return "Checking Gemini…"
        case .ok: return "Ready"
        case .noKey: return "API Key Required"
        case .error: return "Connection Error"
        }
    }
}

public struct GeminiStatus: Sendable {
    public let ok: Bool
    public let error: String
    public let models: [GeminiModelInfo]

    public static func fail(_ message: String) -> GeminiStatus {
        GeminiStatus(ok: false, error: message, models: [])
    }

    public static func success(_ models: [GeminiModelInfo]) -> GeminiStatus {
        GeminiStatus(ok: true, error: "", models: models)
    }
}

public enum GeminiConstants {
    public static let defaultModel = "gemini-2.5-flash"

    /// Static safety-net fallback chain ordered newest-first when dynamic model discovery is unavailable.
    public static let fallbackModels: [String] = [
        "gemini-3.0-flash",
        "gemini-2.5-flash",
        "gemini-2.5-pro",
        "gemini-2.5-flash-lite",
        "gemini-2.0-flash",
        "gemini-2.0-flash-lite",
        "gemini-1.5-flash",
        "gemini-1.5-pro"
    ]
}

/// Filters and ranks Gemini models so the latest, most suitable extraction model is always tried first.
public enum GeminiModelRanker {
    private static let excludedTokens: [String] = [
        "embedding", "imagen", "veo", "aqa", "lyria", "learnlm", "gemma",
        "tts", "audio", "live", "image", "robotics", "computer-use",
        "deep-research", "transcribe", "dialog", "thinking-exp"
    ]

    /// Returns true if a model ID is a Gemini generation model suitable for PDF/text JSON extraction.
    public static func isExtractionCandidate(_ modelId: String) -> Bool {
        let lower = modelId.lowercased()
        guard lower.hasPrefix("gemini-") else { return false }
        for token in excludedTokens where lower.contains(token) {
            return false
        }
        return true
    }

    /// Extracts (major, minor) version tuple from model IDs like `gemini-3.0-flash`, `gemini-2.5-pro`, `gemini-3-flash`.
    public static func version(of modelId: String) -> (major: Int, minor: Int) {
        let lower = modelId.lowercased()
        guard lower.hasPrefix("gemini-") else { return (0, 0) }
        let rest = String(lower.dropFirst("gemini-".count))

        // Handle aliases like `gemini-flash-latest` / `gemini-pro-latest`
        if rest.hasSuffix("-latest") || rest == "latest" {
            return (99, 0)
        }

        let parts = rest.split(separator: "-")
        guard let first = parts.first else { return (0, 0) }
        let verParts = first.split(separator: ".")
        guard let major = Int(verParts[0]) else { return (0, 0) }
        let minor = verParts.count > 1 ? (Int(verParts[1]) ?? 0) : 0
        return (major, minor)
    }

    /// Higher tier score = preferred within the same version (flash > pro > flash-lite > other).
    private static func tierScore(of modelId: String) -> Int {
        let lower = modelId.lowercased()
        if lower.contains("flash") && !lower.contains("lite") { return 40 }
        if lower.contains("pro") { return 30 }
        if lower.contains("flash") && lower.contains("lite") { return 20 }
        return 10
    }

    /// Higher stability score = preferred within the same version & tier (GA stable > preview > exp > old numbered snapshot).
    private static func stabilityScore(of modelId: String) -> Int {
        let lower = modelId.lowercased()
        if lower.contains("-exp") { return 10 }
        if lower.contains("-preview") { return 20 }
        // Numbered legacy snapshots like -001, -002
        if let last = lower.split(separator: "-").last,
           last.count == 3, last.allSatisfy(\.isNumber) {
            return 15
        }
        return 30
    }

    /// Returns true if `lhs` should be preferred before `rhs` (latest version first, then best tier & stability).
    public static func isPreferred(_ lhs: String, before rhs: String) -> Bool {
        let vL = version(of: lhs)
        let vR = version(of: rhs)
        if vL.major != vR.major { return vL.major > vR.major }
        if vL.minor != vR.minor { return vL.minor > vR.minor }

        let tL = tierScore(of: lhs)
        let tR = tierScore(of: rhs)
        if tL != tR { return tL > tR }

        let sL = stabilityScore(of: lhs)
        let sR = stabilityScore(of: rhs)
        if sL != sR { return sL > sR }

        return lhs > rhs
    }

    /// Sorts models latest-first and marks the top-ranked model(s) as recommended.
    public static func rank(_ models: [GeminiModelInfo]) -> [GeminiModelInfo] {
        let filtered = models.filter { isExtractionCandidate($0.name) }
        let source = filtered.isEmpty ? models : filtered
        let sorted = source.sorted { isPreferred($0.name, before: $1.name) }
        return sorted.enumerated().map { idx, m in
            GeminiModelInfo(
                name: m.name,
                displayName: m.displayName,
                isVision: m.isVision,
                isRecommended: idx == 0
            )
        }
    }

    /// Builds an ordered fallback chain starting with `preferred` (if non-empty), followed by discovered models
    /// in latest-first order, followed by the static safety-net chain (deduplicated).
    public static func buildFallbackChain(preferred: String?, discovered: [GeminiModelInfo]) -> [String] {
        var chain: [String] = []
        if let pref = preferred?.trimmingCharacters(in: .whitespacesAndNewlines), !pref.isEmpty {
            chain.append(pref)
        }
        for model in discovered where !chain.contains(model.name) {
            chain.append(model.name)
        }
        for fallback in GeminiConstants.fallbackModels where !chain.contains(fallback) {
            chain.append(fallback)
        }
        return chain
    }
}
