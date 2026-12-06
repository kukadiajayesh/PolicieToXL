import Foundation
import SwiftUI
import Combine

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    // ── Intake & Queue ──────────────────────────────────────────────────────
    @Published public var queue: [QueueItem] = []
    @Published public var rows: [ExtractedRow] = []
    @Published public var activeDocType: String = DocumentFields.insurance
    @Published public var isExtracting: Bool = false

    // ── Gemini & Models ─────────────────────────────────────────────────────
    @Published public var geminiState: GeminiConnectionState = .checking
    @Published public var geminiError: String = ""
    @Published public var geminiModels: [GeminiModelInfo] = []
    @Published public var selectedModel: String = GeminiConstants.defaultModel

    // ── Watcher ─────────────────────────────────────────────────────────────
    public let folderWatcher = FolderWatcher()
    @Published public var watchStatus: WatchStatus = WatchStatus()

    // ── Document Verify / Inspection ────────────────────────────────────────
    @Published public var inspectingRow: ExtractedRow? = nil

    // ── Toast notification ──────────────────────────────────────────────────
    @Published public var toastMessage: String? = nil
    @Published public var isToastError: Bool = false
    private var toastWorkItem: DispatchWorkItem?

    // ── Worker concurrency ──────────────────────────────────────────────────
    private let maxConcurrency = 2
    private var activeWorkers = 0

    public init() {
        self.watchStatus = folderWatcher.getStatus()

        folderWatcher.onStatusChanged = { [weak self] status in
            DispatchQueue.main.async {
                self?.watchStatus = status
            }
        }

        folderWatcher.onNotification = { title, body in
            NotificationHelper.shared.post(title: title, body: body)
        }

        NotificationHelper.shared.requestAuthorization()
        Task {
            await checkGemini()
        }
    }

    public func flashToast(_ message: String, isError: Bool = false) {
        toastWorkItem?.cancel()
        toastMessage = message
        isToastError = isError

        let item = DispatchWorkItem { [weak self] in
            self?.toastMessage = nil
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: item)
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
            if !status.models.contains(where: { $0.name == selectedModel }) {
                selectedModel = status.models.first(where: \.isRecommended)?.name ?? status.models.first?.name ?? GeminiConstants.defaultModel
            }
        } else {
            geminiState = .error
            geminiError = status.error
        }
    }

    // ── Adding files to intake ──────────────────────────────────────────────
    public func addUrls(_ urls: [URL]) {
        var addedAny = false
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                    for file in files where file.pathExtension.lowercased() == "pdf" {
                        if !queue.contains(where: { $0.url == file }) {
                            queue.append(QueueItem(url: file))
                            addedAny = true
                        }
                    }
                } else if url.pathExtension.lowercased() == "pdf" {
                    if !queue.contains(where: { $0.url == url }) {
                        queue.append(QueueItem(url: url))
                        addedAny = true
                    }
                }
            }
        }
        if addedAny {
            drainQueue()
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
            let readResult = PDFDocumentReader.read(from: item.url, wantWords: true)
            let (values, modelUsed) = try await GeminiClient.shared.extractFields(
                pdfUrl: item.url,
                text: readResult.text,
                preferredModel: selectedModel,
                fallbackChain: GeminiConstants.fallbackModels,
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

            if let idx = queue.firstIndex(where: { $0.id == item.id }) {
                queue[idx].status = .done
                queue[idx].extractedRow = row
            }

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

    public func clearDone() {
        queue.removeAll { $0.status == .done }
    }

    public func clearAll() {
        queue.removeAll()
        rows.removeAll()
    }

    // ── Results grid actions ────────────────────────────────────────────────
    public func deleteRow(_ row: ExtractedRow) {
        rows.removeAll { $0.id == row.id }
        queue.removeAll { $0.extractedRow?.id == row.id }
        if inspectingRow?.id == row.id {
            inspectingRow = nil
        }
    }

    public func updateValue(rowId: UUID, field: String, value: String) {
        if let idx = rows.firstIndex(where: { $0.id == rowId }) {
            rows[idx].values[field] = value
        }
    }

    public func copyAsCsv() {
        let cols = DocumentFields.columns(for: activeDocType)
        let filtered = rows.filter { $0.documentType == activeDocType }
        ExcelExportService.copyCsvToClipboard(rows: filtered, columns: cols)
        flashToast("Copied \(filtered.count) rows as CSV")
    }
}
