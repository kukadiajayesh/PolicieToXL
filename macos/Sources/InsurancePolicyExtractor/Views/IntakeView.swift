import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct IntakeView: View {
    @ObservedObject var appState: AppState
    @State private var isTargeted = false
    @State private var isQueueExpanded = true

    private var isCompact: Bool {
        !appState.rows.isEmpty
    }

    public var body: some View {
        VStack(spacing: 10) {
            if isCompact {
                compactDropBar
            } else {
                heroDropCard
            }

            if !appState.queue.isEmpty {
                queuePanel
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: - Hero Drop Target (Empty State)

    private var heroDropCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.28),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1.5, dash: isTargeted ? [] : [7, 5])
                )
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            isTargeted
                                ? Color.accentColor.opacity(0.08)
                                : Color(NSColor.controlBackgroundColor).opacity(0.55)
                        )
                )

            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill((isTargeted ? Color.accentColor : Color.secondary).opacity(0.12))
                        .frame(width: 48, height: 48)
                    Image(systemName: isTargeted ? "arrow.down.circle.fill" : "arrow.down.doc.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(isTargeted ? .accentColor : .secondary)
                }

                Text(isTargeted ? "Drop PDFs or Folders to Extract" : "Drag & Drop Insurance or Vehicle Fitness PDFs")
                    .font(.headline)

                Text("Drop individual PDFs or an entire folder — documents are classified automatically.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                if appState.geminiState == .noKey {
                    HStack(spacing: 10) {
                        Label("Gemini API Key required", systemImage: "key.fill")
                            .font(.caption)
                            .foregroundColor(.orange)

                        Button("Configure API Key…") {
                            appState.selectedTab = .settings
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.top, 4)
                } else {
                    HStack(spacing: 10) {
                        Button(action: { appState.openPdfPicker() }) {
                            Label("Select PDFs…", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button(action: { appState.openFolderPicker() }) {
                            Label("Select Folder…", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 18)
            .padding(.horizontal, 24)
        }
        .frame(height: 156)
        .animation(.easeInOut(duration: 0.15), value: isTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Compact Drop Bar (When Rows Exist)

    private var compactDropBar: some View {
        HStack(spacing: 12) {
            Image(systemName: isTargeted ? "arrow.down.circle.fill" : "arrow.down.doc")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(isTargeted ? .accentColor : .secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(isTargeted ? "Release to add PDFs to queue" : "Drop more PDFs or folders here")
                    .font(.subheadline)
                    .fontWeight(.medium)
                if appState.geminiState == .noKey {
                    Text("Gemini API key required to extract")
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
            }

            Spacer()

            if appState.geminiState == .noKey {
                Button("Configure API Key…") {
                    appState.selectedTab = .settings
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button(action: { appState.openPdfPicker() }) {
                    Label("Add PDFs…", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: { appState.openFolderPicker() }) {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isTargeted
                        ? Color.accentColor.opacity(0.08)
                        : Color(NSColor.controlBackgroundColor).opacity(0.65)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.primary.opacity(0.09),
                    style: StrokeStyle(lineWidth: isTargeted ? 1.5 : 1, dash: isTargeted ? [] : [5, 4])
                )
        )
        .animation(.easeInOut(duration: 0.15), value: isTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Queue Panel

    private var queuePanel: some View {
        let total = appState.queue.count
        let pending = appState.queue.filter { $0.status == .pending }.count
        let extracting = appState.queue.filter { $0.status == .extracting }.count
        let errors = appState.queue.filter { $0.status == .error }.count
        let done = appState.queue.filter { $0.status == .done }.count

        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button(action: { withAnimation(.easeInOut(duration: 0.18)) { isQueueExpanded.toggle() } }) {
                    HStack(spacing: 6) {
                        Image(systemName: isQueueExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                        Text("Queue")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.plain)

                if extracting > 0 {
                    StatusPill("\(extracting) reading", color: .blue)
                }
                if pending > 0 {
                    StatusPill("\(pending) pending", color: .secondary)
                }
                if done > 0 {
                    StatusPill("\(done) done", color: .green)
                }
                if errors > 0 {
                    StatusPill("\(errors) failed", color: .red)
                }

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
                    .foregroundColor(.secondary)
                }
            }

            if appState.isExtracting || (done > 0 && done < total) {
                ProgressView(value: Double(done + errors), total: Double(max(1, total)))
                    .progressViewStyle(.linear)
                    .tint(errors > 0 ? .orange : .accentColor)
            }

            if isQueueExpanded {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(appState.queue) { item in
                            QueueItemRow(item: item, appState: appState)
                        }
                    }
                }
                .frame(maxHeight: 132)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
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
    @State private var isHovered = false
    @State private var showErrorPopover = false

    public var body: some View {
        HStack(spacing: 10) {
            Group {
                if item.status == .extracting {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: item.status.systemImage)
                        .font(.system(size: 13))
                        .foregroundColor(item.status.color)
                }
            }
            .frame(width: 16)

            Text(item.filename)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if item.status == .done, let row = item.extractedRow {
                Button(action: { appState.inspectingRow = row }) {
                    Label("Inspect", systemImage: "doc.text.magnifyingglass")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundColor(.accentColor)
            }

            if let err = item.errorMessage, item.status == .error {
                Button(action: { showErrorPopover.toggle() }) {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .lineLimit(1)
                        .frame(maxWidth: 260, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showErrorPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Extraction Failed", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundColor(.red)
                        Text(item.filename)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(err)
                            .font(.callout)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(width: 320)
                }

                Button(action: { appState.retryItem(item) }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Retry extraction")
            }

            if item.status != .extracting && isHovered {
                Button(action: { appState.removeQueueItem(item) }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove from queue")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.05) : Color(NSColor.textBackgroundColor).opacity(0.55))
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
