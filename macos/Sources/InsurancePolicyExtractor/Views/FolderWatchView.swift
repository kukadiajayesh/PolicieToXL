import SwiftUI
import AppKit

public struct FolderWatchView: View {
    @ObservedObject var appState: AppState

    @State private var folderPath: String = ""
    @State private var excelPath: String = ""
    @State private var selectedModel: String = ""

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header Card
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Folder Watcher")
                            .font(.title2)
                            .fontWeight(.bold)
                        Text("Automatically extract newly downloaded policies and append them to an Excel workbook.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { appState.watchStatus.isRunning },
                        set: { enabled in
                            appState.folderWatcher.configure(enabled: enabled)
                        }
                    ))
                    .toggleStyle(.switch)
                    .disabled(folderPath.isEmpty)
                }
            }
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(10)

            // Configuration Form
            VStack(alignment: .leading, spacing: 12) {
                Text("Configuration")
                    .font(.headline)

                // Watch Folder Picker
                VStack(alignment: .leading, spacing: 4) {
                    Text("Watch Folder")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack {
                        TextField("Select a folder to monitor…", text: $folderPath)
                            .textFieldStyle(.roundedBorder)

                        Button("Browse…") {
                            pickWatchFolder()
                        }
                    }
                }

                // Output Excel Picker
                VStack(alignment: .leading, spacing: 4) {
                    Text("Destination Workbook (.xlsx or .csv)")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack {
                        TextField("Path to output workbook…", text: $excelPath)
                            .textFieldStyle(.roundedBorder)

                        Button("Browse…") {
                            pickExcelDestination()
                        }
                    }
                }

                // Model selection
                VStack(alignment: .leading, spacing: 4) {
                    Text("Extraction Model")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Picker("", selection: $selectedModel) {
                        Text("Default (\(GeminiConstants.defaultModel))").tag("")
                        ForEach(appState.geminiModels) { m in
                            Text(m.displayName + (m.isRecommended ? " (Recommended)" : "")).tag(m.name)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: selectedModel) { newVal in
                        appState.folderWatcher.configure(model: newVal)
                    }
                }
            }
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(10)

            // Live Status Card
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Status")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.watchStatus.isRunning ? Color.green : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(appState.watchStatus.isRunning ? "Watching Active" : "Stopped")
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Session Extracted")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("\(appState.watchStatus.processedSession) policies")
                        .font(.subheadline)
                        .fontWeight(.medium)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Current File")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(appState.watchStatus.currentFile ?? "Idle")
                        .font(.subheadline)
                        .foregroundColor(appState.watchStatus.currentFile != nil ? .accentColor : .secondary)
                        .lineLimit(1)
                }

                if appState.watchStatus.pausedFor > 0 {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Rate Limit Pause")
                            .font(.caption)
                            .foregroundColor(.orange)
                        Text("\(appState.watchStatus.pausedFor)s remaining")
                            .font(.subheadline)
                            .foregroundColor(.orange)
                    }
                }

                Spacer()
            }
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(10)

            // Recent Events Log
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent Activity")
                    .font(.headline)

                if appState.watchStatus.events.isEmpty {
                    Text("No activity yet.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(appState.watchStatus.events) { event in
                                HStack(spacing: 8) {
                                    Text(event.time, style: .time)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .frame(width: 50, alignment: .leading)

                                    Text(event.name)
                                        .font(.caption)
                                        .fontWeight(.medium)

                                    Text(event.detail)
                                        .font(.caption)
                                        .foregroundColor(.secondary)

                                    Spacer()
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
            }
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(10)

            Spacer()
        }
        .padding(16)
        .onAppear {
            let s = appState.watchStatus.settings
            folderPath = s.folder
            excelPath = s.excel
            selectedModel = s.model
        }
    }

    private func pickWatchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let url = panel.url {
            folderPath = url.path
            if excelPath.isEmpty {
                excelPath = FolderWatcher.defaultExcelPath(for: url.path)
            }
            appState.folderWatcher.configure(folder: folderPath, excel: excelPath)
        }
    }

    private func pickExcelDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "xlsx")!, .commaSeparatedText]
        panel.nameFieldStringValue = FolderWatcher.defaultWorkbookName
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            excelPath = url.path
            appState.folderWatcher.configure(excel: excelPath)
        }
    }
}
