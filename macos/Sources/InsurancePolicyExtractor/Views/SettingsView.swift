import SwiftUI

public struct SettingsView: View {
    @ObservedObject var appState: AppState

    @State private var inputKey: String = ""
    @State private var isKeyVisible = false
    @State private var keyInfo: ApiKeyInfo = KeychainService.shared.getApiKeyInfo()
    @State private var isValidating = false
    @State private var validationMessage: String? = nil
    @State private var isValidationError = false

    public var body: some View {
        Form {
            Section("Gemini API Key") {
                VStack(alignment: .leading, spacing: 8) {
                    if keyInfo.isSet {
                        HStack {
                            Text("Active Key:")
                                .foregroundColor(.secondary)
                            Text(keyInfo.masked)
                                .font(.system(.body, design: .monospaced))
                            Spacer()
                            Text(keyInfo.source.rawValue.uppercased())
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15))
                                .foregroundColor(.accentColor)
                                .cornerRadius(4)
                        }
                    }

                    HStack {
                        if isKeyVisible {
                            TextField("Enter Gemini API Key (AIzaSy…)", text: $inputKey)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("Enter Gemini API Key (AIzaSy…)", text: $inputKey)
                                .textFieldStyle(.roundedBorder)
                        }

                        Button(action: { isKeyVisible.toggle() }) {
                            Image(systemName: isKeyVisible ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 10) {
                        Button("Validate & Save to Keychain") {
                            saveKey()
                        }
                        .disabled(inputKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isValidating)

                        if keyInfo.isSet && keyInfo.source != .env {
                            Button("Remove Key", role: .destructive) {
                                KeychainService.shared.deleteApiKey()
                                keyInfo = KeychainService.shared.getApiKeyInfo()
                                inputKey = ""
                                Task { await appState.checkGemini() }
                            }
                        }

                        if isValidating {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }

                    if let msg = validationMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundColor(isValidationError ? .red : .green)
                    }
                }
            }

            Section("Extraction Model") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Default Model", selection: $appState.selectedModel) {
                        ForEach(appState.geminiModels) { m in
                            Text(m.displayName + (m.isRecommended ? " (Recommended)" : "")).tag(m.name)
                        }
                    }

                    HStack {
                        Button("Refresh Available Models") {
                            Task {
                                await appState.checkGemini()
                            }
                        }
                        .disabled(appState.geminiState == .noKey || appState.geminiState == .checking)

                        Spacer()

                        if appState.geminiState == .checking {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
            }

            Section("About") {
                LabeledContent("App", value: "Insurance Policy Extractor")
                LabeledContent("Target", value: "Native macOS (SwiftUI)")
                LabeledContent("Keychain Service", value: "com.insurancepolicyextractor.gemini-api-key")
                LabeledContent("Config Path", value: AppPaths.configFile.path)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 380)
        .padding()
        .onAppear {
            keyInfo = KeychainService.shared.getApiKeyInfo()
        }
    }

    private func saveKey() {
        let clean = inputKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        isValidating = true
        validationMessage = "Testing key with Gemini API…"
        isValidationError = false

        Task {
            let status = await GeminiClient.shared.checkStatus(apiKey: clean)
            isValidating = false

            if status.ok {
                KeychainService.shared.saveApiKey(clean)
                keyInfo = KeychainService.shared.getApiKeyInfo()
                inputKey = ""
                validationMessage = "Key verified and saved securely to macOS Keychain!"
                isValidationError = false
                await appState.checkGemini()
            } else {
                validationMessage = "Validation failed: \(status.error)"
                isValidationError = true
            }
        }
    }
}
