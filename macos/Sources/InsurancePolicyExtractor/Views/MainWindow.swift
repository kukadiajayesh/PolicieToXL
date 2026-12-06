import SwiftUI

public struct MainWindow: View {
    @ObservedObject var appState: AppState
    @State private var showGeminiPopover = false

    public var body: some View {
        NavigationSplitView {
            List(selection: $appState.selectedTab) {
                Section("Workspace") {
                    ForEach(NavigationTab.workspaceTabs) { tab in
                        sidebarRow(for: tab)
                            .tag(tab)
                    }
                }

                Section("System") {
                    ForEach(NavigationTab.systemTabs) { tab in
                        sidebarRow(for: tab)
                            .tag(tab)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 250)
        } detail: {
            ZStack(alignment: .bottom) {
                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let toast = appState.toast {
                    ToastView(toast: toast, onDismiss: { appState.dismissToast() })
                        .zIndex(100)
                }
            }
        }
        .navigationTitle(appState.selectedTab.rawValue)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                // Quick Add PDFs
                Button(action: { appState.openPdfPicker() }) {
                    Label("Add PDFs", systemImage: "doc.badge.plus")
                }
                .disabled(appState.geminiState == .noKey)
                .help("Add PDF files to extract (⌘O)")

                // Interactive Gemini Status Pill
                Button(action: handleStatusPillTap) {
                    HStack(spacing: 6) {
                        if appState.geminiState == .checking {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Circle()
                                .fill(statusColor(appState.geminiState))
                                .frame(width: 7, height: 7)
                        }
                        Text(appState.geminiState.title)
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(appState.geminiState == .ok ? .secondary : statusColor(appState.geminiState))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(statusColor(appState.geminiState).opacity(appState.geminiState == .ok ? 0.1 : 0.14))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(statusColor(appState.geminiState).opacity(0.25), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(statusTooltip)
                .popover(isPresented: $showGeminiPopover, arrowEdge: .bottom) {
                    geminiStatusPopover
                }

                // Model Picker with Recommended & Daily Usage Count
                if appState.geminiState == .ok && !appState.geminiModels.isEmpty {
                    let usageSnapshot = UsageTracker.shared.getSnapshot()
                    Picker("Model", selection: $appState.selectedModel) {
                        ForEach(appState.geminiModels) { model in
                            let reqs = usageSnapshot.models[model.name]?.requestsToday ?? 0
                            let label = modelPickerLabel(model: model, requestsToday: reqs)
                            Text(label).tag(model.name)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(minWidth: 165, maxWidth: 220)
                    .id(appState.usageVersion)
                    .help("Select Gemini model for extraction")
                }
            }
        }
        .frame(minWidth: 920, minHeight: 620)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedTab {
        case .extract:
            VStack(spacing: 0) {
                IntakeView(appState: appState)
                ResultsGridView(appState: appState)
            }
        case .watcher:
            FolderWatchView(appState: appState)
        case .history:
            HistoryView(appState: appState)
        case .usage:
            UsageView(appState: appState)
        case .settings:
            SettingsView(appState: appState, isStandaloneWindow: false)
        }
    }

    @ViewBuilder
    private func sidebarRow(for tab: NavigationTab) -> some View {
        HStack(spacing: 8) {
            Label(tab.rawValue, systemImage: tab.systemImage)

            Spacer()

            switch tab {
            case .extract:
                if appState.isExtracting {
                    ProgressView()
                        .controlSize(.mini)
                } else if !appState.rows.isEmpty {
                    sidebarBadge("\(appState.rows.count)", color: .secondary)
                }
            case .watcher:
                if !appState.watchStatus.failures.isEmpty {
                    sidebarBadge("\(appState.watchStatus.failures.count)", color: .red)
                } else if appState.watchStatus.isRunning {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                        Text("ON")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.green)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.14)))
                }
            case .history:
                if !appState.rows.isEmpty {
                    sidebarBadge("\(appState.rows.count)", color: .secondary)
                }
            case .settings:
                if appState.geminiState == .noKey || appState.geminiState == .error {
                    Circle()
                        .fill(appState.geminiState == .noKey ? Color.orange : Color.red)
                        .frame(width: 7, height: 7)
                }
            default:
                EmptyView()
            }
        }
    }

    private func sidebarBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundColor(color == .secondary ? .secondary : color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                Capsule()
                    .fill(color.opacity(0.14))
            )
    }

    private var geminiStatusPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor(appState.geminiState))
                    .frame(width: 9, height: 9)
                Text("Gemini API: \(appState.geminiState.title)")
                    .font(.headline)
            }

            if !appState.geminiError.isEmpty {
                Text(appState.geminiError)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if appState.geminiState == .ok {
                Text("\(appState.geminiModels.count) models available. Active: \(appState.selectedModel)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                Button("Retry Connection") {
                    showGeminiPopover = false
                    Task { await appState.checkGemini() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Open Settings") {
                    showGeminiPopover = false
                    appState.selectedTab = .settings
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    private func handleStatusPillTap() {
        switch appState.geminiState {
        case .noKey:
            appState.selectedTab = .settings
        case .error, .ok:
            showGeminiPopover.toggle()
        case .checking:
            break
        }
    }

    private var statusTooltip: String {
        switch appState.geminiState {
        case .ok: return "Gemini API connected. Click for details."
        case .checking: return "Checking Gemini API connection…"
        case .noKey: return "API key missing. Click to configure in Settings."
        case .error: return "Connection error. Click for details or retry."
        }
    }

    private func modelPickerLabel(model: GeminiModelInfo, requestsToday: Int) -> String {
        var parts = model.displayName
        if model.isRecommended {
            parts += " ★"
        }
        if requestsToday > 0 {
            parts += " (\(requestsToday))"
        }
        return parts
    }

    private func statusColor(_ state: GeminiConnectionState) -> Color {
        switch state {
        case .ok: return .green
        case .checking: return .blue
        case .noKey: return .orange
        case .error: return .red
        }
    }
}
