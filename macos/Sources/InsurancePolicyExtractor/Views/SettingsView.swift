import SwiftUI
import AppKit

public struct SettingsView: View {
    @ObservedObject var appState: AppState
    public let isStandaloneWindow: Bool

    @State private var inputKey: String = ""
    @State private var isKeyVisible = false
    @State private var keyInfo: ApiKeyInfo = KeychainService.shared.getApiKeyInfo()
    @State private var isValidating = false
    @State private var validationMessage: String? = nil
    @State private var isValidationError = false

    public init(appState: AppState, isStandaloneWindow: Bool = false) {
        self.appState = appState
        self.isStandaloneWindow = isStandaloneWindow
    }

    public var body: some View {
        Group {
            if isStandaloneWindow {
                // Canonical macOS tabbed Settings window (⌘,)
                TabView {
                    Form {
                        apiKeySection
                        extractionModelSection
                    }
                    .formStyle(.grouped)
                    .tabItem {
                        Label("API & Models", systemImage: "key.fill")
                    }

                    Form {
                        generalSection
                    }
                    .formStyle(.grouped)
                    .tabItem {
                        Label("General", systemImage: "gearshape")
                    }

                    Form {
                        aboutSection
                    }
                    .formStyle(.grouped)
                    .tabItem {
                        Label("About", systemImage: "info.circle")
                    }
                }
                .frame(width: 560, height: 420)
            } else {
                // Unified grouped Form inside MainWindow detail pane
                Form {
                    apiKeySection
                    extractionModelSection
                    generalSection
                    aboutSection
                }
                .formStyle(.grouped)
            }
        }
        .onAppear {
            keyInfo = KeychainService.shared.getApiKeyInfo()
        }
    }

    // MARK: - Sections

    private var apiKeySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if keyInfo.isSet {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill")
                            .foregroundColor(.green)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Active API Key")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(keyInfo.masked)
                                .font(.system(.callout, design: .monospaced))
                        }

                        Spacer()

                        StatusPill(keyInfo.source.rawValue.uppercased(), color: .accentColor, usesGlass: true)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.green.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.green.opacity(0.22), lineWidth: 0.75)
                    )
                }

                HStack(spacing: 8) {
                    if isKeyVisible {
                        TextField("Enter Gemini API Key (AIzaSy…)", text: $inputKey)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { saveKey() }
                    } else {
                        SecureField("Enter Gemini API Key (AIzaSy…)", text: $inputKey)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { saveKey() }
                    }

                    Button(action: { isKeyVisible.toggle() }) {
                        Image(systemName: isKeyVisible ? "eye.slash" : "eye")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(isKeyVisible ? "Hide key" : "Show key")
                }

                HStack(spacing: 10) {
                    Button("Validate & Save to Keychain") {
                        saveKey()
                    }
                    .nativeGlassButton(prominent: true)
                    .disabled(inputKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isValidating)

                    if keyInfo.isSet && keyInfo.source != .env {
                        Button("Remove Key", role: .destructive) {
                            KeychainService.shared.deleteApiKey()
                            keyInfo = KeychainService.shared.getApiKeyInfo()
                            inputKey = ""
                            validationMessage = nil
                            Task { await appState.checkGemini() }
                        }
                        .nativeGlassButton()
                    }

                    if isValidating {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Spacer()

                    Link(destination: URL(string: "https://aistudio.google.com/apikey")!) {
                        Label("Get API Key", systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }

                if let msg = validationMessage {
                    HStack(spacing: 6) {
                        Image(systemName: isValidationError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundColor(isValidationError ? .red : .green)
                        Text(msg)
                            .font(.caption)
                            .foregroundColor(isValidationError ? .red : .green)
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Gemini API Key")
        } footer: {
            Text("Stored securely in your macOS Keychain. You can also set GEMINI_API_KEY in your environment.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var extractionModelSection: some View {
        Section {
            Picker("Default Model", selection: $appState.selectedModel) {
                if appState.geminiModels.isEmpty {
                    Text(appState.selectedModel.isEmpty ? "Auto (Latest Available)" : appState.selectedModel)
                        .tag(appState.selectedModel)
                } else {
                    ForEach(appState.geminiModels) { m in
                        Text(m.displayName + (m.isRecommended ? " (Latest)" : "")).tag(m.name)
                    }
                }
            }

            HStack {
                Button("Refresh Available Models") {
                    Task {
                        await appState.checkGemini()
                    }
                }
                .nativeGlassButton()
                .disabled(appState.geminiState == .noKey || appState.geminiState == .checking)

                Spacer()

                if appState.geminiState == .checking {
                    ProgressView()
                        .controlSize(.small)
                } else if !appState.geminiModels.isEmpty {
                    Text("\(appState.geminiModels.count) models available")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        } header: {
            Text("Extraction Model")
        } footer: {
            Text("Automatically picks the latest available Gemini model first and falls back to the next model if unavailable or rate-limited.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var generalSection: some View {
        Section("General") {
            Picker("Appearance", selection: $appState.appearanceMode) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Picker("Default Export Format", selection: $appState.defaultExportFormat) {
                ForEach(ExportFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }

            Toggle("Desktop Notifications for Folder Watcher", isOn: $appState.notificationsEnabled)
        }
    }

    private var aboutSection: some View {
        Section("About & Storage") {
            LabeledContent("Application", value: "Insurance Policy Extractor")
            LabeledContent("Platform", value: "Native macOS (SwiftUI + Liquid Glass)")
            LabeledContent("Keychain Service", value: "com.insurancepolicyextractor.gemini-api-key")

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Config Directory")
                    Text(AppPaths.configFile.deletingLastPathComponent().path)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Reveal in Finder") {
                    let dir = AppPaths.configFile.deletingLastPathComponent()
                    NSWorkspace.shared.open(dir)
                }
                .nativeGlassButton()
                .controlSize(.small)
            }
        }
    }

    private func saveKey() {
        let clean = inputKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isValidating else { return }

        isValidating = true
        validationMessage = "Testing key with Gemini API…"
        isValidationError = false

        Task {
            let status = await GeminiClient.shared.checkStatus(apiKey: clean)
            isValidating = false

            if status.ok {
                guard KeychainService.shared.saveApiKey(clean) else {
                    validationMessage = "The key works, but it could not be saved to the macOS Keychain."
                    isValidationError = true
                    return
                }
                keyInfo = KeychainService.shared.getApiKeyInfo()
                inputKey = ""
                validationMessage = "Key verified and saved securely to macOS Keychain."
                isValidationError = false
                await appState.checkGemini()
            } else {
                validationMessage = "Validation failed: \(status.error)"
                isValidationError = true
            }
        }
    }
}
