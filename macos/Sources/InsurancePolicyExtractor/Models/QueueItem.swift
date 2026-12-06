import Foundation
import SwiftUI

public enum QueueStatus: String, Codable, Sendable {
    case pending = "pending"
    case extracting = "extracting"
    case done = "done"
    case error = "error"

    public var title: String {
        switch self {
        case .pending: return "Pending"
        case .extracting: return "Reading"
        case .done: return "Done"
        case .error: return "Error"
        }
    }

    public var systemImage: String {
        switch self {
        case .pending: return "clock"
        case .extracting: return "arrow.triangle.2.circlepath"
        case .done: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    public var color: Color {
        switch self {
        case .pending: return .secondary
        case .extracting: return .blue
        case .done: return .green
        case .error: return .red
        }
    }
}

public struct QueueItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let url: URL
    public var filename: String
    public var status: QueueStatus
    public var errorMessage: String?
    public var extractedRow: ExtractedRow?
    public var retryCount: Int

    public init(
        id: UUID = UUID(),
        url: URL,
        status: QueueStatus = .pending,
        errorMessage: String? = nil,
        extractedRow: ExtractedRow? = nil,
        retryCount: Int = 0
    ) {
        self.id = id
        self.url = url
        self.filename = url.lastPathComponent
        self.status = status
        self.errorMessage = errorMessage
        self.extractedRow = extractedRow
        self.retryCount = retryCount
    }
}
