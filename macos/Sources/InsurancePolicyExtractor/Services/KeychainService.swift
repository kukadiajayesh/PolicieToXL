import Foundation
import Security

public enum KeySource: String, Sendable {
    case env = "env"
    case keychain = "keychain"
    case saved = "saved"
    case none = ""
}

public struct ApiKeyInfo: Sendable {
    public let isSet: Bool
    public let masked: String
    public let source: KeySource

    public init(isSet: Bool, masked: String, source: KeySource) {
        self.isSet = isSet
        self.masked = masked
        self.source = source
    }
}

public final class KeychainService: @unchecked Sendable {
    public static let shared = KeychainService()

    private let serviceName = "com.insurancepolicyextractor.gemini-api-key"
    private let legacyServiceName = "pdfxl-gemini-api-key"
    private let accountName: String

    public init() {
        self.accountName = ProcessInfo.processInfo.environment["USER"] ?? "InsurancePolicyExtractor"
    }

    /// Retrieves the active Gemini API key according to priority:
    /// 1. Environment variable (GEMINI_API_KEY or GOOGLE_API_KEY)
    /// 2. macOS Keychain
    /// 3. App config.json
    /// 4. Legacy ~/.pdfxl_config.json (migrated to Keychain)
    public func getApiKey() -> String {
        // 1. Environment variable
        if let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !envKey.isEmpty {
            return envKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let envKey = ProcessInfo.processInfo.environment["GOOGLE_API_KEY"], !envKey.isEmpty {
            return envKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 2. Keychain (modern or legacy service name)
        if let key = readKeychain(service: serviceName), !key.isEmpty {
            return key
        }
        if let key = readKeychain(service: legacyServiceName), !key.isEmpty {
            // Migrate to modern service
            saveApiKey(key)
            return key
        }

        // 3. Saved in config.json
        if let configKey = readConfigKey(), !configKey.isEmpty {
            // Migrate to Keychain
            saveApiKey(configKey)
            return configKey
        }

        // 4. Legacy ~/.pdfxl_config.json
        if let legacyKey = readLegacyConfigKey(), !legacyKey.isEmpty {
            saveApiKey(legacyKey)
            return legacyKey
        }

        return ""
    }

    public func getApiKeyInfo() -> ApiKeyInfo {
        let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? ProcessInfo.processInfo.environment["GOOGLE_API_KEY"]
        if let envKey = envKey, !envKey.isEmpty {
            let key = envKey.trimmingCharacters(in: .whitespacesAndNewlines)
            return ApiKeyInfo(isSet: true, masked: maskKey(key), source: .env)
        }

        if let key = readKeychain(service: serviceName), !key.isEmpty {
            return ApiKeyInfo(isSet: true, masked: maskKey(key), source: .keychain)
        }

        if let key = readKeychain(service: legacyServiceName), !key.isEmpty {
            return ApiKeyInfo(isSet: true, masked: maskKey(key), source: .keychain)
        }

        if let key = readConfigKey(), !key.isEmpty {
            return ApiKeyInfo(isSet: true, masked: maskKey(key), source: .saved)
        }

        if let key = readLegacyConfigKey(), !key.isEmpty {
            return ApiKeyInfo(isSet: true, masked: maskKey(key), source: .saved)
        }

        return ApiKeyInfo(isSet: false, masked: "", source: .none)
    }

    @discardableResult
    public func saveApiKey(_ key: String) -> Bool {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            deleteApiKey()
            return true
        }

        guard let data = cleanKey.data(using: .utf8) else { return false }
        let match: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: serviceName,
            kSecAttrAccount: accountName
        ]

        // Update in place first, so a failure never leaves the user with no key at all.
        let updateStatus = SecItemUpdate(match as CFDictionary, [kSecValueData: data] as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        // Not found, or an item we can't update (e.g. created by a differently signed build):
        // replace it. Only now is the old key removed.
        deleteKeychain(service: serviceName)

        var add = match
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public func deleteApiKey() {
        deleteKeychain(service: serviceName)
        deleteKeychain(service: legacyServiceName)
        removeConfigKey()
    }

    // ── Keychain helpers ────────────────────────────────────────────────────
    private func readKeychain(service: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountName,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain(service: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountName
        ]
        SecItemDelete(query as CFDictionary)
    }

    // ── Config file fallbacks ───────────────────────────────────────────────
    private func readConfigKey() -> String? {
        guard let data = try? Data(contentsOf: AppPaths.configFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = json["gemini_api_key"] as? String else {
            return nil
        }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func removeConfigKey() {
        guard let data = try? Data(contentsOf: AppPaths.configFile),
              var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return
        }
        json.removeValue(forKey: "gemini_api_key")
        if let updated = try? JSONSerialization.data(withJSONObject: json, options: .prettyPrinted) {
            try? AppPaths.atomicWrite(to: AppPaths.configFile, data: updated)
        }
    }

    private func readLegacyConfigKey() -> String? {
        guard let data = try? Data(contentsOf: AppPaths.legacyConfigFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = json["gemini_api_key"] as? String else {
            return nil
        }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func maskKey(_ key: String) -> String {
        if key.count > 12 {
            let start = key.prefix(4)
            let end = key.suffix(4)
            return "\(start)…\(end)"
        }
        return "••••••••"
    }
}
