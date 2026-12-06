import Foundation

public struct WatchSettings: Codable, Hashable, Sendable {
    public var folder: String
    public var excel: String
    public var enabled: Bool
    public var model: String
    public var columnOrder: [String: [String]]

    public init(
        folder: String = "",
        excel: String = "",
        enabled: Bool = false,
        model: String = "",
        columnOrder: [String: [String]] = [:]
    ) {
        self.folder = folder
        self.excel = excel
        self.enabled = enabled
        self.model = model
        self.columnOrder = columnOrder
    }
}

public struct WatchEvent: Identifiable, Hashable, Sendable {
    public let id: UUID = UUID()
    public let time: Date
    public let kind: String // "found", "done", "error", "pause"
    public let name: String
    public let detail: String
    public let model: String

    public init(time: Date = Date(), kind: String, name: String, detail: String = "", model: String = "") {
        self.time = time
        self.kind = kind
        self.name = name
        self.detail = detail
        self.model = model
    }
}

public struct WatchFailure: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let error: String

    public init(name: String, error: String) {
        self.name = name
        self.error = error
    }
}

public struct WatchStatus: Sendable {
    public var settings: WatchSettings
    public var isRunning: Bool
    public var currentFile: String?
    public var currentModel: String?
    public var queuedCount: Int
    public var failures: [WatchFailure]
    public var unsavedRows: Int
    public var pausedFor: Int
    public var lastError: String
    public var processedSession: Int
    public var events: [WatchEvent]

    public init(
        settings: WatchSettings = WatchSettings(),
        isRunning: Bool = false,
        currentFile: String? = nil,
        currentModel: String? = nil,
        queuedCount: Int = 0,
        failures: [WatchFailure] = [],
        unsavedRows: Int = 0,
        pausedFor: Int = 0,
        lastError: String = "",
        processedSession: Int = 0,
        events: [WatchEvent] = []
    ) {
        self.settings = settings
        self.isRunning = isRunning
        self.currentFile = currentFile
        self.currentModel = currentModel
        self.queuedCount = queuedCount
        self.failures = failures
        self.unsavedRows = unsavedRows
        self.pausedFor = pausedFor
        self.lastError = lastError
        self.processedSession = processedSession
        self.events = events
    }
}
