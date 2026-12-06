import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct IntakeView: View {
    @ObservedObject var appState: AppState
    @State private var isTargeted = false

    public var body: some View {
        VStack(spacing: 12) {
            // Drop target card
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(
                        isTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                        style: StrokeStyle(lineWidth: 2, dash: isTargeted ? [] : [6, 4])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(isTargeted ? Color.accentColor.opacity(0.06) : Color(NSColor.controlBackgroundColor).opacity(0.5))
                    )

                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 32))
                        .foregroundColor(isTargeted ? .accentColor : .secondary)

                    Text("Drag & Drop Insurance / Fitness PDFs Here")
                        .font(.headline)

                    Text("or use the buttons below to select files or an entire folder")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack(spacing: 12) {
                        Button(action: { browseFiles() }) {
                            Label("Select PDFs…", systemImage: "doc.badge.plus")
                        }
                        .disabled(appState.geminiState == .noKey)

                        Button(action: { browseFolder() }) {
                            Label("Select Folder…", systemImage: "folder.badge.plus")
                        }
                        .disabled(appState.geminiState == .noKey)
                    }
                    .padding(.top, 4)

                    if appState.geminiState == .noKey {
                        Text("Gemini API Key required to extract policies")
                            .font(.caption)
                            .foregroundColor(.orange)
                            .padding(.top, 2)
                    }
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 24)
            }
            .frame(height: 140)
            .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                handleDrop(providers)
            }

            // Queue status and items (if any)
            if !appState.queue.isEmpty {
                VStack(spacing: 0) {
                    HStack {
                        let pending = appState.queue.filter { $0.status == .pending }.count
                        let extracting = appState.queue.filter { $0.status == .extracting }.count
                        let errors = appState.queue.filter { $0.status == .error }.count
                        let done = appState.queue.filter { $0.status == .done }.count

                        Text("Queue: \(appState.queue.count) items (\(done) done\(extracting > 0 ? ", \(extracting) reading" : "")\(errors > 0 ? ", \(errors) failed" : ""))")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        Spacer()

                        if errors > 0 {
                            Button("Retry Failed") {
                                appState.retryAllErrors()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if done > 0 {
                            Button("Clear Done") {
                                appState.clearDone()
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 6)

                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(appState.queue) { item in
                                QueueItemRow(item: item, appState: appState)
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func browseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false

        if panel.runModal() == .OK {
            appState.addUrls(panel.urls)
        }
    }

    private func browseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let url = panel.url {
            appState.addUrls([url])
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()

        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    urls.append(url)
                } else if let url = item as? URL {
                    urls.append(url)
                }
            }
        }

        group.notify(queue: .main) {
            appState.addUrls(urls)
        }
        return true
    }
}

public struct QueueItemRow: View {
    let item: QueueItem
    @ObservedObject var appState: AppState

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.status.systemImage)
                .foregroundColor(item.status.color)
                .frame(width: 16)

            Text(item.filename)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)

            Spacer()

            if let err = item.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundColor(.red)
                    .lineLimit(1)
                    .help(err)
            }

            if item.status == .error {
                Button(action: { appState.retryItem(item) }) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Retry extraction")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(6)
    }
}
