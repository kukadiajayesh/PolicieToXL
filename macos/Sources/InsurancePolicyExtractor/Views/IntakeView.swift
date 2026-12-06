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
        VStack(spacing: 10) {
            Image(systemName: isTargeted ? "arrow.down.circle.fill" : "doc.badge.arrow.up")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary)

            Text(isTargeted ? "Drop PDFs or Folders to Extract" : "Drop Insurance or Vehicle Fitness PDFs")
                .font(.headline)

            Text("Drop individual PDFs or an entire folder — documents are classified automatically.")
                .font(.subheadline)
                .foregroundColor(.secondary)

            if appState.geminiState == .noKey {
                NativeGlassGroup(spacing: 10) {
                    StatusPill("Gemini API Key required", color: .orange, systemImage: "key.fill", usesGlass: true)

                    Button("Configure API Key…") {
                        appState.selectedTab = .settings
                    }
                    .nativeGlassButton(prominent: true)
                    .controlSize(.regular)
                }
                .padding(.top, 4)
            } else {
                NativeGlassGroup(spacing: 10) {
                    Button(action: { appState.openPdfPicker() }) {
                        Label("Select PDFs…", systemImage: "doc.badge.plus")
                    }
                    .nativeGlassButton(prominent: true)
                    .controlSize(.regular)

                    Button(action: { appState.openFolderPicker() }) {
                        Label("Select Folder…", systemImage: "folder.badge.plus")
                    }
                    .nativeGlassButton()
                    .controlSize(.regular)
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 158)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.28),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1.25, dash: isTargeted ? [] : [7, 5])
                )
        )
        .animation(.snappy(duration: 0.18), value: isTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Compact Drop Bar (When Rows Exist)

    private var compactDropBar: some View {
        HStack(spacing: 12) {
            Image(systemName: isTargeted ? "arrow.down.circle.fill" : "arrow.down.doc")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(isTargeted ? .accentColor : .secondary)

            Text(isTargeted ? "Release to add PDFs to queue" : "Drop more PDFs or folders anywhere to extract")
                .font(.subheadline)
                .foregroundColor(isTargeted ? .accentColor : .secondary)

            Spacer()

            if appState.geminiState == .noKey {
                Button("Configure API Key…") {
                    appState.selectedTab = .settings
                }
                .nativeGlassButton(prominent: true)
                .controlSize(.small)
            } else {
                NativeGlassGroup(spacing: 8) {
                    Button(action: { appState.openPdfPicker() }) {
                        Label("Add PDFs…", systemImage: "doc.badge.plus")
                    }
                    .nativeGlassButton()
                    .controlSize(.small)

                    Button(action: { appState.openFolderPicker() }) {
                        Label("Add Folder…", systemImage: "folder.badge.plus")
                    }
                    .nativeGlassButton()
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .nativeGlassSurface(
            in: RoundedRectangle(cornerRadius: 11, style: .continuous),
            tint: isTargeted ? .accentColor : nil,
            interactive: false
        )
        .animation(.snappy(duration: 0.16), value: isTargeted)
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

        return SurfaceCard(padding: 10, cornerRadius: 11) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button(action: { withAnimation(.snappy(duration: 0.18)) { isQueueExpanded.toggle() } }) {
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
                        .nativeGlassButton()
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
                        LazyVStack(spacing: 4) {
                            ForEach(appState.queue) { item in
                                QueueItemRow(item: item, appState: appState)
                            }
                        }
                    }
                    .frame(maxHeight: 128)
                }
            }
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
                .nativeGlassButton()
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
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.05) : Color.clear)
        )
        .onHover { isHovered = $0 }
    }
}
