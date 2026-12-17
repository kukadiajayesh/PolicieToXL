import Foundation
import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    // ── Navigation ──────────────────────────────────────────────────────────
    @Published public var selectedTab: NavigationTab = .extract
    @Published public var searchText: String = ""
    @Published public var isQuickInspectorPresented: Bool = false

    // ── Preferences (persisted via UserDefaults) ────────────────────────────
    @Published public var appearanceMode: AppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: "pdfxl.appearance")
            applyAppearance()
        }
    }
    @Published public var defaultExportFormat: ExportFormat {
        didSet { UserDefaults.standard.set(defaultExportFormat.rawValue, forKey: "pdfxl.exportFormat") }
    }
    @Published public var notificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "pdfxl.notificationsEnabled") }
    }

    // ── Intake & Queue ──────────────────────────────────────────────────────
    @Published public var queue: [QueueItem] = []
    @Published public var rows: [ExtractedRow] = []
    @Published public var activeDocType: String = DocumentFields.insurance
    @Published public var isExtracting: Bool = false

    // ── Gemini & Models ─────────────────────────────────────────────────────
    @Published public var geminiState: GeminiConnectionState = .checking
    @Published public var geminiError: String = ""
    @Published public var geminiModels: [GeminiModelInfo] = []
    @Published public var selectedModel: String = ""
    @Published public var usageVersion: Int = 0
    private var hasAutoSelectedModel = false

    // ── Watcher ─────────────────────────────────────────────────────────────
    public let folderWatcher = FolderWatcher()
    @Published public var watchStatus: WatchStatus = WatchStatus()

    // ── Document Verify / Inspection ────────────────────────────────────────
    @Published public var inspectingRow: ExtractedRow? = nil

    // ── Toast notification ──────────────────────────────────────────────────
    @Published public var toast: ToastData? = nil
    private var toastWorkItem: DispatchWorkItem?

    // ── Worker concurrency ──────────────────────────────────────────────────
    private let maxConcurrency = 2
    private var activeWorkers = 0

    public init() {
        let savedAppearance = UserDefaults.standard.string(forKey: "pdfxl.appearance") ?? AppearanceMode.system.rawValue
        self.appearanceMode = AppearanceMode(rawValue: savedAppearance) ?? .system

        let savedFormat = UserDefaults.standard.string(forKey: "pdfxl.exportFormat") ?? ExportFormat.xlsx.rawValue
        self.defaultExportFormat = ExportFormat(rawValue: savedFormat) ?? .xlsx

        if UserDefaults.standard.object(forKey: "pdfxl.notificationsEnabled") == nil {
            self.notificationsEnabled = true
        } else {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: "pdfxl.notificationsEnabled")
        }

        self.watchStatus = folderWatcher.getStatus()

        folderWatcher.onStatusChanged = { [weak self] status in
            DispatchQueue.main.async {
                self?.watchStatus = status
                self?.usageVersion += 1
            }
        }

        folderWatcher.onNotification = { [weak self] title, body in
            DispatchQueue.main.async {
                guard self?.notificationsEnabled ?? true else { return }
                NotificationHelper.shared.post(title: title, body: body)
            }
        }

        NotificationHelper.shared.requestAuthorization()
        applyAppearance()
        Task {
            await checkGemini()
        }
    }

    /// Syncs AppKit NSApp.appearance with the user's preference (nil = follow macOS System Appearance & Liquid Glass theme).
    public func applyAppearance() {
        switch appearanceMode {
        case .system:
            NSApp?.appearance = nil
        case .light:
            NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // ── Toast helpers ───────────────────────────────────────────────────────
    public func flashToast(
        _ message: String,
        style: ToastStyle = .success,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        toastWorkItem?.cancel()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            toast = ToastData(message: message, style: style, actionTitle: actionTitle, action: action)
        }

        let item = DispatchWorkItem { [weak self] in
            self?.dismissToast()
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (action != nil ? 6.0 : 4.0), execute: item)
    }

    public func flashToast(_ message: String, isError: Bool) {
        flashToast(message, style: isError ? .error : .success)
    }

    public func dismissToast() {
        toastWorkItem?.cancel()
        toastWorkItem = nil
        withAnimation(.easeOut(duration: 0.2)) {
            toast = nil
        }
    }

    // ── Gemini status check ─────────────────────────────────────────────────
    public func checkGemini() async {
        geminiState = .checking
        let apiKey = KeychainService.shared.getApiKey()

        guard !apiKey.isEmpty else {
            geminiState = .noKey
            geminiError = "No API key configured."
            return
        }

        let status = await GeminiClient.shared.checkStatus(apiKey: apiKey)
        if status.ok {
            geminiState = .ok
            geminiError = ""
            geminiModels = status.models
            let isSelectedAvailable = !selectedModel.isEmpty && status.models.contains(where: { $0.name == selectedModel })
            if !hasAutoSelectedModel || !isSelectedAvailable {
                selectedModel = status.models.first?.name ?? GeminiConstants.defaultModel
                hasAutoSelectedModel = true
            }
        } else {
            geminiState = .error
            geminiError = status.error
        }
    }

    // ── Adding files to intake ──────────────────────────────────────────────
    public func openPdfPicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            selectedTab = .extract
            addUrls(panel.urls)
        }
    }

    public func openFolderPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            selectedTab = .extract
            addUrls([url])
        }
    }

    public func addUrls(_ urls: [URL]) {
        var addedCount = 0
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                    for file in files where file.pathExtension.lowercased() == "pdf" {
                        if !queue.contains(where: { $0.url == file }) {
                            queue.append(QueueItem(url: file))
                            addedCount += 1
                        }
                    }
                } else if url.pathExtension.lowercased() == "pdf" {
                    if !queue.contains(where: { $0.url == url }) {
                        queue.append(QueueItem(url: url))
                        addedCount += 1
                    }
                }
            }
        }
        if addedCount > 0 {
            drainQueue()
        } else if !urls.isEmpty {
            flashToast("No new PDF files found to add", style: .info)
        }
    }

    // ── Queue Processing ────────────────────────────────────────────────────
    public func drainQueue() {
        guard activeWorkers < maxConcurrency else { return }

        guard let nextIndex = queue.firstIndex(where: { $0.status == .pending }) else {
            isExtracting = queue.contains(where: { $0.status == .extracting })
            return
        }

        queue[nextIndex].status = .extracting
        isExtracting = true
        activeWorkers += 1
        let item = queue[nextIndex]

        Task {
            await extractItem(item)
            self.activeWorkers -= 1
            self.drainQueue()
        }
    }

    private func extractItem(_ item: QueueItem) async {
        let apiKey = KeychainService.shared.getApiKey()
        guard !apiKey.isEmpty else {
            if let idx = queue.firstIndex(where: { $0.id == item.id }) {
                queue[idx].status = .error
                queue[idx].errorMessage = "API key missing"
            }
            return
        }

        do {
            // Parse off the main actor: large PDFs would otherwise freeze the window.
            let url = item.url
            let readResult = await Task.detached(priority: .userInitiated) {
                PDFDocumentReader.read(from: url, wantWords: true)
            }.value
            let chain = GeminiModelRanker.buildFallbackChain(preferred: selectedModel, discovered: geminiModels)
            let primaryModel = chain.first ?? GeminiConstants.defaultModel
            let (values, modelUsed) = try await GeminiClient.shared.extractFields(
                pdfUrl: item.url,
                text: readResult.text,
                preferredModel: primaryModel,
                fallbackChain: Array(chain.dropFirst()),
                apiKey: apiKey
            )

            let docType = DocumentFields.docTypeOf(values: values)
            let locations = FieldLocator.locate(fields: values, pagesWords: readResult.words)

            var finalValues = values
            finalValues[DocumentFields.sourceFile] = item.filename

            let row = ExtractedRow(
                sourceFile: item.filename,
                sourcePath: item.url.path,
                documentType: docType,
                values: finalValues,
                locations: locations,
                modelUsed: modelUsed
            )

            usageVersion += 1 // the Gemini call happened either way
            // The item may have been removed (Clear All / remove) while Gemini was working;
            // don't bring a cleared row back.
            guard let idx = queue.firstIndex(where: { $0.id == item.id }) else { return }
            queue[idx].status = .done
            queue[idx].extractedRow = row

            rows.insert(row, at: 0)

            // Auto-switch tab if there are fitness rows and no insurance rows
            if docType == DocumentFields.vehicleFitness && !rows.contains(where: { $0.documentType == DocumentFields.insurance }) {
                activeDocType = DocumentFields.vehicleFitness
            }

        } catch {
            if let idx = queue.firstIndex(where: { $0.id == item.id }) {
                queue[idx].status = .error
                queue[idx].errorMessage = error.localizedDescription
            }
        }
    }

    public func retryItem(_ item: QueueItem) {
        if let idx = queue.firstIndex(where: { $0.id == item.id }) {
            queue[idx].status = .pending
            queue[idx].errorMessage = nil
            queue[idx].retryCount += 1
            drainQueue()
        }
    }

    public func retryAllErrors() {
        for idx in 0..<queue.count where queue[idx].status == .error {
            queue[idx].status = .pending
            queue[idx].errorMessage = nil
            queue[idx].retryCount += 1
        }
        drainQueue()
    }

    public func removeQueueItem(_ item: QueueItem) {
        queue.removeAll { $0.id == item.id }
    }

    public func clearDone() {
        queue.removeAll { $0.status == .done }
    }

    public func clearAll() {
        queue.removeAll()
        rows.removeAll()
        inspectingRow = nil
    }

    // ── Results grid actions ────────────────────────────────────────────────
    public func deleteRow(_ row: ExtractedRow) {
        rows.removeAll { $0.id == row.id }
        queue.removeAll { $0.extractedRow?.id == row.id }
        if inspectingRow?.id == row.id {
            inspectingRow = nil
        }
    }

    public func deleteRows(ids: Set<ExtractedRow.ID>) {
        guard !ids.isEmpty else { return }
        rows.removeAll { ids.contains($0.id) }
        queue.removeAll { item in
            guard let rId = item.extractedRow?.id else { return false }
            return ids.contains(rId)
        }
        if let current = inspectingRow, ids.contains(current.id) {
            inspectingRow = nil
        }
        flashToast("Deleted \(ids.count) row\(ids.count == 1 ? "" : "s")", style: .info)
    }

    public func updateValue(rowId: UUID, field: String, value: String) {
        if let idx = rows.firstIndex(where: { $0.id == rowId }) {
            rows[idx].values[field] = value
            if inspectingRow?.id == rowId {
                inspectingRow = rows[idx]
            }
        }
    }

    public func updateDocumentType(rowId: UUID, docType: String) {
        if let idx = rows.firstIndex(where: { $0.id == rowId }) {
            rows[idx].documentType = docType
            rows[idx].values[DocumentFields.documentType] = docType
            if inspectingRow?.id == rowId {
                inspectingRow = rows[idx]
            }
        }
    }

    /// Copies `visibleRows` (the grid's filtered, sorted rows) or, if nil, every row of the active type.
    public func copyAsCsv(visibleRows: [ExtractedRow]? = nil) {
        let cols = DocumentFields.columns(for: activeDocType)
        let filtered = visibleRows ?? rows.filter { $0.documentType == activeDocType }
        guard !filtered.isEmpty else { return }
        ExcelExportService.copyCsvToClipboard(rows: filtered, columns: cols)
        flashToast("Copied \(filtered.count) row\(filtered.count == 1 ? "" : "s") as CSV", style: .success)
    }

    public func copyRowsAsCsv(ids: Set<ExtractedRow.ID>) {
        let selected = rows.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return }
        let docType = selected.first?.documentType ?? activeDocType
        let cols = DocumentFields.columns(for: docType)
        ExcelExportService.copyCsvToClipboard(rows: selected, columns: cols)
        flashToast("Copied \(selected.count) selected row\(selected.count == 1 ? "" : "s") as CSV", style: .success)
    }

    public func exportAllRows() {
        guard !rows.isEmpty else { return }
        let panel = NSSavePanel()
        var types: [UTType] = []
        if let xlsxType = UTType(filenameExtension: "xlsx") {
            if defaultExportFormat == .xlsx {
                types = [xlsxType, .commaSeparatedText]
            } else {
                types = [.commaSeparatedText, xlsxType]
            }
        } else {
            types = [.commaSeparatedText]
        }
        panel.allowedContentTypes = types
        panel.nameFieldStringValue = defaultExportFormat.defaultFilename
        panel.canCreateDirectories = true

        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try ExcelExportService.export(
                    rows: self.rows,
                    to: url,
                    customColumns: self.watchStatus.settings.columnOrder
                )
                self.flashToast(
                    "Saved \(url.lastPathComponent)",
                    style: .success,
                    actionTitle: "Reveal in Finder",
                    action: {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                )
            } catch {
                self.flashToast("Export failed: \(error.localizedDescription)", style: .error)
            }
        }
    }
}
