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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard

                if !status.lastError.isEmpty {
                    errorBanner
                }

                if status.pausedFor > 0 {
                    rateLimitBanner
                }

                telemetryGrid
                configurationCard

                if !status.failures.isEmpty {
                    failuresCard
                }

                recentActivityCard
            }
            .padding(16)
        }
        .onAppear {
            syncFromSettings()
        }
    }

    // MARK: - Header Card

    private var headerCard: some View {
        SurfaceCard {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((status.isRunning ? Color.green : Color.secondary).opacity(0.14))
                        .frame(width: 42, height: 42)
                    Image(systemName: status.isRunning ? "bolt.horizontal.circle.fill" : "folder.badge.gearshape")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(status.isRunning ? .green : .secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Folder Watcher")
                            .font(.title3)
                            .fontWeight(.bold)
                        StatusPill(
                            status.isRunning ? "Active" : "Stopped",
                            color: status.isRunning ? .green : .secondary
                        )
                    }
                    Text("Automatically watch a folder for new PDF policies and append extracted rows to your workbook.")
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
        }
    }

    // MARK: - Error & Rate Limit Banners

    private var errorBanner: some View {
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
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.red.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.28), lineWidth: 1)
        )
    }

    private var rateLimitBanner: some View {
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
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    // MARK: - Telemetry Grid

    private var telemetryGrid: some View {
        HStack(spacing: 12) {
            metricTile(
                title: "Session Extracted",
                value: "\(status.processedSession)",
                icon: "checkmark.circle.fill",
                color: .green
            )

            metricTile(
                title: "Current File",
                value: status.currentFile ?? (status.isRunning ? "Watching…" : "Idle"),
                icon: status.currentFile != nil ? "doc.text.magnifyingglass" : "clock",
                color: status.currentFile != nil ? .blue : .secondary,
                isSpinning: status.currentFile != nil
            )

            metricTile(
                title: "Failed Files",
                value: "\(status.failures.count)",
                icon: "exclamationmark.triangle.fill",
                color: status.failures.isEmpty ? .secondary : .red
            )
        }
    }

    private func metricTile(
        title: String,
        value: String,
        icon: String,
        color: Color,
        isSpinning: Bool = false
    ) -> some View {
        SurfaceCard(padding: 12, cornerRadius: 10) {
            HStack(spacing: 10) {
                if isSpinning {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 22)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 18))
                        .foregroundColor(color)
                        .frame(width: 22)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(value)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Configuration Card

    private var configurationCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("Configuration")
                    .font(.headline)

                // Watch Folder Picker (with drag-and-drop)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Watch Folder")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("Drop a folder here or browse")
                            .font(.caption2)
                            .foregroundColor(.secondary.opacity(0.75))
                    }

                    HStack(spacing: 8) {
                        TextField("Select a folder to monitor…", text: $folderPath)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { commitPaths() }

                        Button("Browse…") {
                            pickWatchFolder()
                        }

                        Button(action: {
                            guard !folderPath.isEmpty else { return }
                            NSWorkspace.shared.open(URL(fileURLWithPath: folderPath))
                        }) {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.bordered)
                        .disabled(folderPath.isEmpty || !FileManager.default.fileExists(atPath: folderPath))
                        .help("Open Watch Folder in Finder")
                    }
                    .padding(isFolderDropTargeted ? 4 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isFolderDropTargeted ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    )
                    .onDrop(of: [.fileURL], isTargeted: $isFolderDropTargeted) { providers in
                        handleFolderDrop(providers)
                    }
                }

                // Output Excel Picker
                VStack(alignment: .leading, spacing: 5) {
                    Text("Destination Workbook (.xlsx or .csv)")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        TextField("Path to output workbook…", text: $excelPath)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { commitPaths() }

                        Button("Browse…") {
                            pickExcelDestination()
                        }

                        Button(action: {
                            guard !excelPath.isEmpty else { return }
                            NSWorkspace.shared.open(URL(fileURLWithPath: excelPath))
                        }) {
                            Image(systemName: "arrow.up.forward.square")
                        }
                        .buttonStyle(.bordered)
                        .disabled(excelPath.isEmpty || !FileManager.default.fileExists(atPath: excelPath))
                        .help("Open Workbook")
                    }
                }

                // Model selection
                VStack(alignment: .leading, spacing: 5) {
                    Text("Extraction Model")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)

                    Picker("Extraction Model", selection: $selectedModel) {
                        Text("Auto (Latest Available)").tag("")
                        ForEach(appState.geminiModels) { m in
                            Text(m.displayName + (m.isRecommended ? " ★" : "")).tag(m.name)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 320, alignment: .leading)
                    .onChange(of: selectedModel) { newVal in
                        appState.folderWatcher.configure(model: newVal)
                    }
                }
            }
        }
    }

    // MARK: - Failures Card

    private var failuresCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Failed Files (\(status.failures.count))", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundColor(.red)

                    Spacer()

                    Button("Retry All") {
                        appState.folderWatcher.retryFailed()
                        appState.flashToast("Queued failed files for retry", style: .info)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Clear") {
                        appState.folderWatcher.clearFailures()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundColor(.secondary)
                }

                VStack(spacing: 6) {
                    ForEach(status.failures) { failure in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "doc.badge.ellipsis")
                                .foregroundColor(.red)
                                .font(.caption)
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.name)
                                    .font(.system(.caption, design: .monospaced))
                                    .fontWeight(.medium)
                                Text(failure.error)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.red.opacity(0.06))
                        )
                    }
                }
            }
        }
    }

    // MARK: - Recent Activity Card

    private var recentActivityCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Recent Activity")
                        .font(.headline)

                    Spacer()

                    if !status.events.isEmpty {
                        Button("Clear Log") {
                            appState.folderWatcher.clearEvents()
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .foregroundColor(.secondary)
                    }
                }

                if status.events.isEmpty {
                    Text("No watcher activity yet. Start watching a folder to see live events here.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 10)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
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
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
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
