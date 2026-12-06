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
    public static let fallbackModels: [String] = [
        "gemini-2.5-flash",
        "gemini-2.0-flash",
        "gemini-1.5-flash",
        "gemini-1.5-pro"
    ]
}
