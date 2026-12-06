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
                .onAppear {
                    appDelegate.appState = appState
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open PDFs…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.pdf]
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK {
                        appState.addUrls(panel.urls)
                    }
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }

        // Settings Window (⌘,)
        Settings {
            SettingsView(appState: appState)
        }

        // Menu Bar Item (Tray)
        MenuBarExtra("Insurance Policy Extractor", systemImage: appState.watchStatus.isRunning ? "bolt.horizontal.circle.fill" : "doc.text") {
            Text("Insurance Policy Extractor")
                .font(.headline)

            Divider()

            HStack {
                Text("Folder Watcher:")
                Text(appState.watchStatus.isRunning ? "Active" : "Stopped")
                    .fontWeight(.bold)
                    .foregroundColor(appState.watchStatus.isRunning ? .green : .secondary)
            }

            if let current = appState.watchStatus.currentFile {
                Text("Processing: \(current)")
                    .font(.caption)
            }

            Divider()

            Button(appState.watchStatus.isRunning ? "Stop Watching" : "Start Watching") {
                appState.folderWatcher.configure(enabled: !appState.watchStatus.isRunning)
            }
            .disabled(appState.watchStatus.settings.folder.isEmpty)

            if !appState.watchStatus.settings.folder.isEmpty {
                Button("Open Watch Folder in Finder") {
                    let url = URL(fileURLWithPath: appState.watchStatus.settings.folder)
                    NSWorkspace.shared.open(url)
                }
            }

            Divider()

            Button("Bring Window to Front") {
                NSApp.activate(ignoringOtherApps: true)
                for window in NSApp.windows where window.canBecomeMain {
                    window.makeKeyAndOrderFront(nil)
                }
            }

            Divider()

            Button("Quit") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}

public final class AppDelegate: NSObject, NSApplicationDelegate {
    public weak var appState: AppState?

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
