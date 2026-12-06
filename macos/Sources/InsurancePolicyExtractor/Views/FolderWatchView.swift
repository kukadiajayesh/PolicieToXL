import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct FolderWatchView: View {
    @ObservedObject var appState: AppState

    @State private var folderPath: String = ""
    @State private var excelPath: String = ""
    @State private var selectedModel: String = ""
    @State private var isFolderDropTargeted = false

    private var status: WatchStatus {
        appState.watchStatus
    }

    public var body: some View {
        Form {
            // MARK: - Watcher Status & Toggle
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Automatic Folder Watching")
                                .font(.headline)
                            StatusPill(
                                status.isRunning ? "Active" : "Stopped",
                                color: status.isRunning ? .green : .secondary,
                                usesGlass: true
                            )
                        }
                        Text("Monitors a folder for new PDF policies and appends extracted rows to your workbook.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    Toggle("Enable Watcher", isOn: Binding(
                        get: { status.isRunning },
                        set: { enabled in
                            commitPaths()
                            appState.folderWatcher.configure(enabled: enabled)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(folderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.vertical, 2)

                if !status.lastError.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(status.lastError)
                            .font(.callout)
                            .foregroundColor(.primary)
                            .lineLimit(3)
                        Spacer()
                        Button(action: { appState.folderWatcher.dismissError() }) {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Dismiss error")
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.red.opacity(0.1)))
                }

                if status.pausedFor > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "clock.badge.exclamationmark")
                                .foregroundColor(.orange)
                            Text("Gemini rate limit reached — resuming automatically in \(status.pausedFor)s")
                                .font(.callout)
                                .fontWeight(.medium)
                            Spacer()
                        }
                        ProgressView(value: Double(max(0, 60 - status.pausedFor)), total: 60.0)
                            .tint(.orange)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.1)))
                }

                LabeledContent("Session Extracted") {
                    Text("\(status.processedSession) \(status.processedSession == 1 ? "policy" : "policies")")
                        .monospacedDigit()
                        .fontWeight(.medium)
                }

                LabeledContent("Current File") {
                    HStack(spacing: 6) {
                        if status.currentFile != nil {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(status.currentFile ?? (status.isRunning ? "Watching for new PDFs…" : "Idle"))
                            .foregroundColor(status.currentFile != nil ? .accentColor : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            } header: {
                Text("Status")
            }

            // MARK: - Configuration
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Watch Folder")
                            .font(.subheadline)
                        Spacer()
                        Text("Drop a folder here or browse")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    HStack(spacing: 8) {
                        TextField("Select a folder to monitor…", text: $folderPath)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { commitPaths() }

                        Button("Browse…") {
                            pickWatchFolder()
                        }
                        .nativeGlassButton()

                        Button(action: {
                            guard !folderPath.isEmpty else { return }
                            NSWorkspace.shared.open(URL(fileURLWithPath: folderPath))
                        }) {
                            Image(systemName: "folder")
                        }
                        .nativeGlassButton()
                        .disabled(folderPath.isEmpty || !FileManager.default.fileExists(atPath: folderPath))
                        .help("Open Watch Folder in Finder")
                    }
                }
                .padding(isFolderDropTargeted ? 6 : 0)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isFolderDropTargeted ? Color.accentColor : Color.clear, lineWidth: 1.5)
                )
                .onDrop(of: [.fileURL], isTargeted: $isFolderDropTargeted) { providers in
                    handleFolderDrop(providers)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Destination Workbook (.xlsx or .csv)")
                        .font(.subheadline)

                    HStack(spacing: 8) {
                        TextField("Path to output workbook…", text: $excelPath)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { commitPaths() }

                        Button("Browse…") {
                            pickExcelDestination()
                        }
                        .nativeGlassButton()

                        Button(action: {
                            guard !excelPath.isEmpty else { return }
                            NSWorkspace.shared.open(URL(fileURLWithPath: excelPath))
                        }) {
                            Image(systemName: "arrow.up.forward.square")
                        }
                        .nativeGlassButton()
                        .disabled(excelPath.isEmpty || !FileManager.default.fileExists(atPath: excelPath))
                        .help("Open Workbook")
                    }
                }

                Picker("Extraction Model", selection: $selectedModel) {
                    Text("Auto (Latest Available)").tag("")
                    ForEach(appState.geminiModels) { m in
                        Text(m.displayName + (m.isRecommended ? " ★" : "")).tag(m.name)
                    }
                }
                .onChange(of: selectedModel) { newVal in
                    appState.folderWatcher.configure(model: newVal)
                }
            } header: {
                Text("Configuration")
            }

            // MARK: - Failed Files
            if !status.failures.isEmpty {
                Section {
                    ForEach(status.failures) { failure in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.red)
                                .font(.caption)
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.name)
                                    .font(.system(.callout, design: .monospaced))
                                    .fontWeight(.medium)
                                Text(failure.error)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                    }

                    HStack {
                        Spacer()
                        Button("Clear Failures") {
                            appState.folderWatcher.clearFailures()
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.secondary)

                        Button("Retry All") {
                            appState.folderWatcher.retryFailed()
                            appState.flashToast("Queued failed files for retry", style: .info)
                        }
                        .nativeGlassButton(prominent: true)
                        .controlSize(.small)
                    }
                } header: {
                    Text("Failed Files (\(status.failures.count))")
                }
            }

            // MARK: - Recent Activity
            Section {
                if status.events.isEmpty {
                    Text("No watcher activity yet. Enable watching to see live events here.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(status.events) { event in
                        HStack(spacing: 10) {
                            Image(systemName: eventIcon(event.kind))
                                .font(.system(size: 12))
                                .foregroundColor(eventColor(event.kind))
                                .frame(width: 16)

                            Text(event.time, style: .time)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: 58, alignment: .leading)

                            Text(event.name)
                                .font(.caption)
                                .fontWeight(.semibold)
                                .lineLimit(1)

                            Text(event.detail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer()

                            if !event.model.isEmpty {
                                Text(event.model)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                            }
                        }
                    }

                    HStack {
                        Spacer()
                        Button("Clear Activity Log") {
                            appState.folderWatcher.clearEvents()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                }
            } header: {
                Text("Recent Activity")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            syncFromSettings()
        }
    }

    // MARK: - Helpers

    private func syncFromSettings() {
        let s = appState.watchStatus.settings
        folderPath = s.folder
        excelPath = s.excel
        selectedModel = s.model
    }

    private func commitPaths() {
        let cleanFolder = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanExcel = excelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanFolder.isEmpty && cleanExcel.isEmpty {
            cleanExcel = FolderWatcher.defaultExcelPath(for: cleanFolder)
            excelPath = cleanExcel
        }
        appState.folderWatcher.configure(folder: cleanFolder, excel: cleanExcel)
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
        var types: [UTType] = [.commaSeparatedText]
        if let xlsx = UTType(filenameExtension: "xlsx") {
            types.insert(xlsx, at: 0)
        }
        panel.allowedContentTypes = types
        panel.nameFieldStringValue = FolderWatcher.defaultWorkbookName
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            excelPath = url.path
            appState.folderWatcher.configure(excel: excelPath)
        }
    }

    private func handleFolderDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var droppedUrl: URL?
            if let data = item as? Data {
                droppedUrl = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                droppedUrl = url
            }
            guard let url = droppedUrl else { return }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                DispatchQueue.main.async {
                    folderPath = url.path
                    if excelPath.isEmpty {
                        excelPath = FolderWatcher.defaultExcelPath(for: url.path)
                    }
                    appState.folderWatcher.configure(folder: folderPath, excel: excelPath)
                }
            }
        }
        return true
    }

    private func eventIcon(_ kind: String) -> String {
        switch kind {
        case "done": return "checkmark.circle.fill"
        case "error": return "xmark.circle.fill"
        case "pause": return "pause.circle.fill"
        case "found": return "doc.text.magnifyingglass"
        default: return "info.circle.fill"
        }
    }

    private func eventColor(_ kind: String) -> Color {
        switch kind {
        case "done": return .green
        case "error": return .red
        case "pause": return .orange
        case "found": return .blue
        default: return .secondary
        }
    }
}
