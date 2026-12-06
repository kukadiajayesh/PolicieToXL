import Foundation

public enum AppPaths {
    public static let appFolderName = "InsurancePolicyExtractor"

    /// Application support directory: ~/Library/Application Support/InsurancePolicyExtractor
    public static var dataDir: URL {
        if let custom = ProcessInfo.processInfo.environment["PDFXL_DATA_DIR"], !custom.isEmpty {
            let url = URL(fileURLWithPath: custom)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent(appFolderName)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var configFile: URL { dataDir.appendingPathComponent("config.json") }
    public static var usageFile: URL { dataDir.appendingPathComponent("usage.json") }
    public static var historyFile: URL { dataDir.appendingPathComponent("history.json") }

    /// Legacy Python configuration paths for automatic migration.
    public static var legacyConfigFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pdfxl_config.json")
    }

    public static var legacyUsageFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".pdfxl_usage.json")
    }

    /// Safely writes data to a temporary file and atomically renames to the destination.
    public static func atomicWrite(to destination: URL, data: Data) throws {
        let tempURL = destination.appendingPathExtension("tmp.\(UUID().uuidString)")
        try data.write(to: tempURL, options: .atomic)
        _ = try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
    }

    /// Safely writes string text atomically.
    public static func atomicWrite(to destination: URL, string: String) throws {
        guard let data = string.data(using: .utf8) else { return }
        try atomicWrite(to: destination, data: data)
    }
}
