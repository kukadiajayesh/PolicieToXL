import Foundation

public struct ModelUsageStats: Codable, Sendable {
    public var requestsToday: Int
    public var tokensToday: Int
    public var requestsLastMinute: Int

    public init(requestsToday: Int = 0, tokensToday: Int = 0, requestsLastMinute: Int = 0) {
        self.requestsToday = requestsToday
        self.tokensToday = tokensToday
        self.requestsLastMinute = requestsLastMinute
    }
}

public struct UsageSnapshotData: Codable, Sendable {
    public var day: String
    public var models: [String: ModelUsageStats]

    public init(day: String = "", models: [String: ModelUsageStats] = [:]) {
        self.day = day
        self.models = models
    }
}

public final class UsageTracker: @unchecked Sendable {
    public static let shared = UsageTracker()

    private let lock = NSLock()
    private var state: UsageSnapshotData
    private var minuteRequests: [String: [(timestamp: Date, tokens: Int)]] = [:]

    public init() {
        self.state = UsageSnapshotData(day: UsageTracker.pacificDay())
        load()
    }

    private static func pacificDay() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? TimeZone(secondsFromGMT: -8 * 3600)!
        return formatter.string(from: Date())
    }

    private func rollDayIfNeeded() {
        let currentDay = UsageTracker.pacificDay()
        if state.day != currentDay {
            state.day = currentDay
            state.models.removeAll()
            save()
        }
    }

    public func record(model: String, inputTokens: Int) {
        lock.lock()
        defer { lock.unlock() }

        rollDayIfNeeded()

        var stats = state.models[model] ?? ModelUsageStats()
        stats.requestsToday += 1
        stats.tokensToday += inputTokens

        let now = Date()
        var q = minuteRequests[model] ?? []
        q.append((timestamp: now, tokens: inputTokens))
        q.removeAll { now.timeIntervalSince($0.timestamp) > 60 }
        minuteRequests[model] = q

        stats.requestsLastMinute = q.count
        state.models[model] = stats

        save()
    }

    public func getSnapshot() -> UsageSnapshotData {
        lock.lock()
        defer { lock.unlock() }
        rollDayIfNeeded()

        let now = Date()
        var copy = state
        for (model, q) in minuteRequests {
            let active = q.filter { now.timeIntervalSince($0.timestamp) <= 60 }
            if var stats = copy.models[model] {
                stats.requestsLastMinute = active.count
                copy.models[model] = stats
            }
        }
        return copy
    }

    private func load() {
        if let data = try? Data(contentsOf: AppPaths.usageFile),
           let loaded = try? JSONDecoder().decode(UsageSnapshotData.self, from: data) {
            state = loaded
            rollDayIfNeeded()
            return
        }

        // Migrate legacy ~/.pdfxl_usage.json if present
        if let data = try? Data(contentsOf: AppPaths.legacyUsageFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let day = (json["day"] as? String) ?? UsageTracker.pacificDay()
            state = UsageSnapshotData(day: day)
            save()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) {
            try? AppPaths.atomicWrite(to: AppPaths.usageFile, data: data)
        }
    }
}
