import SwiftUI

public enum NavigationTab: String, Hashable, CaseIterable {
    case extract = "Extract"
    case watcher = "Folder Watcher"
    case history = "History"
    case usage = "Usage"
    case settings = "Settings"

    public var systemImage: String {
        switch self {
        case .extract: return "doc.text.viewfinder"
        case .watcher: return "folder.badge.gearshape"
        case .history: return "clock.arrow.circlepath"
        case .usage: return "chart.bar.xaxis"
        case .settings: return "gearshape"
        }
    }
}

public struct MainWindow: View {
    @ObservedObject var appState: AppState
    @State private var selectedTab: NavigationTab = .extract

    public var body: some View {
        NavigationSplitView {
            List(NavigationTab.allCases, id: \.self, selection: $selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.systemImage)
                    .badge(badgeForTab(tab))
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            ZStack(alignment: .bottom) {
                switch selectedTab {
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
                    UsageView()
                case .settings:
                    SettingsView(appState: appState)
                }

                if let toast = appState.toastMessage {
                    ToastView(message: toast, isError: appState.isToastError)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 8) {
                    // Gemini Status Pill
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor(appState.geminiState))
                            .frame(width: 8, height: 8)

                        Text(appState.geminiState.title)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(12)

                    // Model Picker
                    if appState.geminiState == .ok && !appState.geminiModels.isEmpty {
                        Picker("", selection: $appState.selectedModel) {
                            ForEach(appState.geminiModels) { m in
                                Text(m.displayName).tag(m.name)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 170)
                    }
                }
            }
        }
        .frame(minWidth: 900, minHeight: 620)
    }

    private func badgeForTab(_ tab: NavigationTab) -> String? {
        switch tab {
        case .extract:
            let count = appState.rows.count
            return count > 0 ? "\(count)" : nil
        case .watcher:
            return appState.watchStatus.isRunning ? "ON" : nil
        default:
            return nil
        }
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
