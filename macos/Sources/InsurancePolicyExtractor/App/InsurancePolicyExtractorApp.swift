import SwiftUI
import AppKit

@main
public struct InsurancePolicyExtractorApp: App {
    @StateObject private var appState = AppState.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    public init() {}

    public var body: some Scene {
        // Main Application Window
        WindowGroup {
            MainWindow(appState: appState)
                .preferredColorScheme(appState.appearanceMode.colorScheme)
                .onAppear {
                    appDelegate.appState = appState
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open PDFs…") {
                    appState.openPdfPicker()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(appState.geminiState == .noKey)

                Button("Open Folder…") {
                    appState.openFolderPicker()
                }
                .disabled(appState.geminiState == .noKey)
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Export Results…") {
                    appState.exportAllRows()
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(appState.rows.isEmpty)
            }

            CommandMenu("Navigate") {
                Button("Extract") { appState.selectedTab = .extract }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Folder Watcher") { appState.selectedTab = .watcher }
                    .keyboardShortcut("2", modifiers: .command)
                Button("History") { appState.selectedTab = .history }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Usage") { appState.selectedTab = .usage }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Settings") { appState.selectedTab = .settings }
                    .keyboardShortcut("5", modifiers: .command)

                Divider()

                Button("Refresh Gemini Connection") {
                    Task { await appState.checkGemini() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }

        // Native Settings Window (⌘,)
        Settings {
            SettingsView(appState: appState, isStandaloneWindow: true)
                .preferredColorScheme(appState.appearanceMode.colorScheme)
        }

        // Menu Bar Item (Tray)
        MenuBarExtra(
            "Insurance Policy Extractor",
            systemImage: appState.watchStatus.isRunning ? "bolt.horizontal.circle.fill" : "doc.text.viewfinder"
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Insurance Policy Extractor")
                    .font(.headline)
                Text(menuBarSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Divider()

            if let current = appState.watchStatus.currentFile {
                Text("Processing: \(current)")
                    .font(.caption)
            }

            if appState.watchStatus.pausedFor > 0 {
                Text("Rate limit pause: \(appState.watchStatus.pausedFor)s remaining")
                    .font(.caption)
            }

            if !appState.watchStatus.failures.isEmpty {
                Text("\(appState.watchStatus.failures.count) failed file(s)")
                    .font(.caption)
            }

            Button(appState.watchStatus.isRunning ? "Stop Folder Watcher" : "Start Folder Watcher") {
                appState.folderWatcher.configure(enabled: !appState.watchStatus.isRunning)
            }
            .disabled(appState.watchStatus.settings.folder.isEmpty)

            if !appState.watchStatus.settings.folder.isEmpty {
                Button("Open Watch Folder in Finder") {
                    let url = URL(fileURLWithPath: appState.watchStatus.settings.folder)
                    NSWorkspace.shared.open(url)
                }
            }

            if !appState.watchStatus.settings.excel.isEmpty,
               FileManager.default.fileExists(atPath: appState.watchStatus.settings.excel) {
                Button("Open Destination Workbook") {
                    let url = URL(fileURLWithPath: appState.watchStatus.settings.excel)
                    NSWorkspace.shared.open(url)
                }
            }

            Divider()

            Button("Open Main Window") {
                bringMainWindowToFront()
            }

            Divider()

            Button("Quit") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    private var menuBarSummary: String {
        if appState.watchStatus.isRunning {
            return "Watcher Active • \(appState.watchStatus.processedSession) processed"
        }
        return "Watcher Stopped • \(appState.rows.count) in session"
    }

    private func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain }) {
            mainWindow.makeKeyAndOrderFront(nil)
        }
    }
}

public final class AppDelegate: NSObject, NSApplicationDelegate {
    public weak var appState: AppState?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Task { @MainActor in
            AppState.shared.applyAppearance()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in menu bar if folder watcher is active
        if let state = appState, state.watchStatus.isRunning {
            return false
        }
        return true
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }
}
