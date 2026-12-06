import SwiftUI

public struct MainWindow: View {
    @ObservedObject var appState: AppState
    @State private var showGeminiPopover = false
    @State private var isSidebarVisible = true

    private var showsSearchField: Bool {
        appState.selectedTab == .extract || appState.selectedTab == .history
    }

    private var navigationSubtitleText: String {
        switch appState.selectedTab {
        case .extract:
            let count = appState.rows.count
            if appState.isExtracting {
                let active = appState.queue.filter { $0.status == .extracting || $0.status == .pending }.count
                return "Extracting \(active) remaining • \(count) extracted"
            }
            if count == 0 {
                return "Drop PDFs or folders to extract"
            }
            return "\(count) \(count == 1 ? "document" : "documents") extracted"
        case .watcher:
            if appState.watchStatus.isRunning {
                return "Active • \(appState.watchStatus.processedSession) processed"
            }
            return "Stopped"
        case .history:
            return "\(appState.rows.count) in session"
        case .usage:
            let snap = UsageTracker.shared.getSnapshot()
            return "Pacific Day \(snap.day)"
        case .settings:
            return "API Key, Model & Preferences"
        }
    }

    public var body: some View {
        HStack(spacing: 0) {
            if isSidebarVisible {
                forkStyleSidebar
                    .frame(width: 215)
                Divider()
                    .ignoresSafeArea()
            }

            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    unifiedContentHeader
                    Divider()
                    detailContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(.background)

                if let toast = appState.toast {
                    ToastView(toast: toast, onDismiss: { appState.dismissToast() })
                        .zIndex(100)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(FullBleedSidebarWindowConfigurator())
        .onChange(of: appState.selectedTab) { _ in
            appState.searchText = ""
        }
        .frame(minWidth: 940, minHeight: 640)
    }

    // MARK: - Unified Single-Row Content Header (Aligned with Traffic Lights)

    private var unifiedContentHeader: some View {
        HStack(spacing: 10) {
            // Collapse / Expand Sidebar button at header level inside content area
            Button(action: {
                withAnimation(.snappy(duration: 0.2)) {
                    isSidebarVisible.toggle()
                }
            }) {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help(isSidebarVisible ? "Collapse Sidebar" : "Show Sidebar")

            Divider()
                .frame(height: 16)

            // Active View Title & Subtitle
            Image(systemName: appState.selectedTab.systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.accentColor)

            Text(appState.selectedTab.rawValue)
                .font(.headline)
                .lineLimit(1)

            Text(navigationSubtitleText)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            // Inline Search Field (Extract & History)
            if showsSearchField {
                SearchField(
                    appState.selectedTab == .extract ? "Filter policies…" : "Search history…",
                    text: $appState.searchText
                )
                .frame(width: 170)
            }

            // Quick Add PDFs
            Button(action: { appState.openPdfPicker() }) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.borderless)
            .disabled(appState.geminiState == .noKey)
            .help("Add PDF files to extract (⌘O)")

            // Model Picker
            if appState.geminiState == .ok && !appState.geminiModels.isEmpty {
                let usageSnapshot = UsageTracker.shared.getSnapshot()
                Picker("Model", selection: $appState.selectedModel) {
                    ForEach(appState.geminiModels) { model in
                        let reqs = usageSnapshot.models[model.name]?.requestsToday ?? 0
                        Text(modelPickerLabel(model: model, requestsToday: reqs)).tag(model.name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 195)
                .id(appState.usageVersion)
                .help("Select Gemini model (latest available is used first)")
            }

            // Gemini Connection Status Pill
            Button(action: handleStatusPillTap) {
                HStack(spacing: 5) {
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
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .nativeGlassSurface(in: Capsule(), tint: appState.geminiState == .ok ? nil : statusColor(appState.geminiState), interactive: true)
            }
            .buttonStyle(.plain)
            .help(statusTooltip)
            .popover(isPresented: $showGeminiPopover, arrowEdge: .bottom) {
                geminiStatusPopover
            }

            // Trailing Quick Inspector Toggle (Extract tab)
            if appState.selectedTab == .extract {
                Button(action: {
                    withAnimation(.snappy(duration: 0.22)) {
                        appState.isQuickInspectorPresented.toggle()
                    }
                }) {
                    Image(systemName: "sidebar.trailing")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(appState.isQuickInspectorPresented ? .accentColor : .primary)
                }
                .buttonStyle(.borderless)
                .help("Toggle Quick Field Inspector")
            }
        }
        .padding(.leading, isSidebarVisible ? 14 : 84)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(.bar)
    }

    // MARK: - Fork-Style Full-Bleed Translucent Left Sidebar

    private var forkStyleSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Space reserved for macOS unified toolbar traffic lights
            Spacer()
                .frame(height: 52)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    sidebarSection(title: "Workspace", tabs: NavigationTab.workspaceTabs)
                    sidebarSection(title: "System", tabs: NavigationTab.systemTabs)
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 14)
            }

            Divider()
                .opacity(0.4)

            // Subtle bottom status footer inside sidebar
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor(appState.geminiState))
                    .frame(width: 7, height: 7)
                Text(appState.geminiState == .ok ? (appState.selectedModel.isEmpty ? "Gemini Ready" : appState.selectedModel) : appState.geminiState.title)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .modifier(TransparentLiquidGlassSidebarModifier())
    }

    private func sidebarSection(title: String, tabs: [NavigationTab]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 3)

            ForEach(tabs) { tab in
                sidebarButton(for: tab)
            }
        }
    }

    private func sidebarButton(for tab: NavigationTab) -> some View {
        let isSelected = appState.selectedTab == tab

        return Button(action: {
            appState.selectedTab = tab
        }) {
            HStack(spacing: 8) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(isSelected ? .accentColor : .secondary)
                    .frame(width: 18)

                Text(tab.rawValue)
                    .font(.subheadline)
                    .fontWeight(isSelected ? .medium : .regular)
                    .foregroundColor(isSelected ? .primary : .primary.opacity(0.88))

                Spacer()

                sidebarTrailingBadge(for: tab)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func sidebarTrailingBadge(for tab: NavigationTab) -> some View {
        switch tab {
        case .extract:
            if appState.isExtracting {
                ProgressView()
                    .controlSize(.mini)
            } else if !appState.rows.isEmpty {
                Text("\(appState.rows.count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
        case .watcher:
            if !appState.watchStatus.failures.isEmpty {
                Text("\(appState.watchStatus.failures.count)")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.red))
            } else if appState.watchStatus.isRunning {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
            }
        case .history:
            if !appState.rows.isEmpty {
                Text("\(appState.rows.count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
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
                Text("\(appState.geminiModels.count) extraction models available. Active: \(appState.selectedModel)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                Button("Retry Connection") {
                    showGeminiPopover = false
                    Task { await appState.checkGemini() }
                }
                .nativeGlassButton()
                .controlSize(.small)

                Button("Open Settings") {
                    showGeminiPopover = false
                    appState.selectedTab = .settings
                }
                .nativeGlassButton(prominent: true)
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
