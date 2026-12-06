import Foundation

public final class FolderWatcher: @unchecked Sendable {
    public static let defaultWorkbookName = "Extracted Policies.xlsx"

    private let lock = NSLock()
    private var isRunning = false
    private var watchTask: Task<Void, Never>?
    private var settings: WatchSettings

    private var seenFiles: [String: (size: Int64, mtime: Date, firstSeen: Date)] = [:]
    private var failedFiles: [String: WatchFailure] = [:]
    private var recentEvents: [WatchEvent] = []
    private var currentFile: String?
    private var currentModel: String?
    private var lastError: String = ""
    private var sessionProcessedCount = 0
    private var pausedUntil: Date = .distantPast

    public var onStatusChanged: (@Sendable (WatchStatus) -> Void)?
    public var onNotification: (@Sendable (String, String) -> Void)?

    public init(settings: WatchSettings = WatchSettings()) {
        self.settings = settings
        loadSettings()
    }

    public static func defaultExcelPath(for folder: String) -> String {
        return (folder as NSString).appendingPathComponent(defaultWorkbookName)
    }

    public func getStatus() -> WatchStatus {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        let pausedFor = max(0, Int(pausedUntil.timeIntervalSince(now)))

        return WatchStatus(
            settings: settings,
            isRunning: isRunning,
            currentFile: currentFile,
            currentModel: currentModel,
            queuedCount: 0,
            failures: Array(failedFiles.values),
            unsavedRows: 0,
            pausedFor: pausedFor,
            lastError: lastError,
            processedSession: sessionProcessedCount,
            events: recentEvents
        )
    }

    public func configure(
        folder: String? = nil,
        excel: String? = nil,
        enabled: Bool? = nil,
        model: String? = nil,
        columnOrder: [String: [String]]? = nil
    ) {
        lock.lock()
        if let f = folder {
            settings.folder = f
            if excel == nil { settings.excel = FolderWatcher.defaultExcelPath(for: f) }
        }
        if let e = excel { settings.excel = e }
        if let en = enabled { settings.enabled = en }
        if let m = model { settings.model = m }
        if let co = columnOrder { settings.columnOrder = co }

        saveSettings()
        let shouldRun = settings.enabled && !settings.folder.isEmpty
        lock.unlock()

        if shouldRun {
            start()
        } else {
            stop()
        }
    }

    public func start() {
        lock.lock()
        guard !isRunning else {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        addEvent(kind: "info", name: "Watcher", detail: "Folder watching started")
        notifyStatus()

        watchTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    public func stop() {
        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        isRunning = false
        watchTask?.cancel()
        watchTask = nil
        currentFile = nil
        currentModel = nil
        lock.unlock()

        addEvent(kind: "info", name: "Watcher", detail: "Folder watching stopped")
        notifyStatus()
    }

    private func runLoop() async {
        while !Task.isCancelled {
            do {
                try await pollFolder()
            } catch {
                lock.lock()
                lastError = error.localizedDescription
                lock.unlock()
            }

            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000) // 5 seconds
        }
    }

    private func pollFolder() async throws {
        let (folderPath, excelPath, currentModelChoice) = {
            lock.lock()
            defer { lock.unlock() }
            return (settings.folder, settings.excel, settings.model.isEmpty ? GeminiConstants.defaultModel : settings.model)
        }()

        guard !folderPath.isEmpty, FileManager.default.fileExists(atPath: folderPath) else { return }

        // Check if paused for rate limiting
        lock.lock()
        if Date() < pausedUntil {
            lock.unlock()
            return
        }
        lock.unlock()

        let folderUrl = URL(fileURLWithPath: folderPath)
        let contents = (try? FileManager.default.contentsOfDirectory(at: folderUrl, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        let pdfUrls = contents.filter { $0.pathExtension.lowercased() == "pdf" }

        // Determine processed files from existing destination workbook or memory
        let processedNames = getProcessedNames(excelPath: excelPath)

        let now = Date()
        var candidate: URL?

        for url in pdfUrls {
            let filename = url.lastPathComponent
            if processedNames.contains(filename) { continue }

            lock.lock()
            if failedFiles[filename] != nil {
                lock.unlock()
                continue
            }

            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            let mtime = (attrs?[.modificationDate] as? Date) ?? now

            if let prev = seenFiles[filename] {
                // If unchanged for > 3 seconds, it is settled and ready
                if prev.size == size && prev.mtime == mtime && now.timeIntervalSince(prev.firstSeen) >= 3.0 {
                    candidate = url
                    lock.unlock()
                    break
                }
            } else {
                seenFiles[filename] = (size: size, mtime: mtime, firstSeen: now)
            }
            lock.unlock()
        }

        guard let targetPdf = candidate else { return }

        // Process candidate
        let filename = targetPdf.lastPathComponent
        lock.lock()
        currentFile = filename
        currentModel = currentModelChoice
        lock.unlock()

        addEvent(kind: "found", name: filename, detail: "Extracting with \(currentModelChoice)", model: currentModelChoice)
        notifyStatus()

        let apiKey = KeychainService.shared.getApiKey()
        guard !apiKey.isEmpty else {
            lock.lock()
            lastError = "No Gemini API key configured"
            currentFile = nil
            lock.unlock()
            notifyStatus()
            return
        }

        do {
            let readResult = PDFDocumentReader.read(from: targetPdf, wantWords: false)
            let (values, modelUsed) = try await GeminiClient.shared.extractFields(
                pdfUrl: targetPdf,
                text: readResult.text,
                preferredModel: currentModelChoice,
                fallbackChain: GeminiConstants.fallbackModels,
                apiKey: apiKey
            )

            let docType = DocumentFields.docTypeOf(values: values)
            let row = ExtractedRow(
                sourceFile: filename,
                sourcePath: targetPdf.path,
                documentType: docType,
                values: values,
                modelUsed: modelUsed
            )

            // Append to destination file
            try appendRow(row, to: URL(fileURLWithPath: excelPath))

            lock.lock()
            sessionProcessedCount += 1
            currentFile = nil
            currentModel = nil
            seenFiles.removeValue(forKey: filename)
            lock.unlock()

            addEvent(kind: "done", name: filename, detail: "\(docType) extracted successfully", model: modelUsed)
            onNotification?("Extraction Complete", "\(filename) saved to \(URL(fileURLWithPath: excelPath).lastPathComponent)")
            notifyStatus()

        } catch let err as GeminiError {
            lock.lock()
            currentFile = nil
            currentModel = nil
            lastError = err.localizedDescription
            if case .rateLimited = err {
                pausedUntil = Date().addingTimeInterval(60) // Pause for 60s
                addEvent(kind: "pause", name: filename, detail: "Rate limit reached. Pausing for 60s.")
            } else {
                failedFiles[filename] = WatchFailure(name: filename, error: err.localizedDescription)
                addEvent(kind: "error", name: filename, detail: err.localizedDescription)
            }
            lock.unlock()
            notifyStatus()
        } catch {
            lock.lock()
            currentFile = nil
            currentModel = nil
            failedFiles[filename] = WatchFailure(name: filename, error: error.localizedDescription)
            lastError = error.localizedDescription
            lock.unlock()
            addEvent(kind: "error", name: filename, detail: error.localizedDescription)
            notifyStatus()
        }
    }

    private func getProcessedNames(excelPath: String) -> Set<String> {
        var names = Set<String>()
        guard !excelPath.isEmpty, FileManager.default.fileExists(atPath: excelPath) else { return names }

        // If CSV, read Source File column
        if excelPath.lowercased().hasSuffix(".csv") {
            if let contents = try? String(contentsOfFile: excelPath, encoding: .utf8) {
                let lines = contents.components(separatedBy: .newlines)
                guard let header = lines.first else { return names }
                let cols = header.components(separatedBy: ",")
                if let srcIndex = cols.firstIndex(of: DocumentFields.sourceFile) {
                    for line in lines.dropFirst() where !line.isEmpty {
                        let parts = line.components(separatedBy: ",")
                        if parts.count > srcIndex {
                            let name = parts[srcIndex].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                            if !name.isEmpty { names.insert(name) }
                        }
                    }
                }
            }
        }
        return names
    }

    private func appendRow(_ row: ExtractedRow, to destination: URL) throws {
        // Read existing rows if any, append, and export
        var allRows = [row]
        if FileManager.default.fileExists(atPath: destination.path) {
            // If CSV, can simply append
            if destination.pathExtension.lowercased() == "csv" {
                let cols = DocumentFields.columns(for: row.documentType)
                let csvLine = ExcelExportService.generateCsv(rows: [row], columns: cols)
                if let handle = try? FileHandle(forWritingTo: destination) {
                    defer { try? handle.close() }
                    handle.seekToEndOfFile()
                    if let data = csvLine.data(using: .utf8) {
                        handle.write(data)
                    }
                    return
                }
            }
        }

        // Full workbook write
        try ExcelExportService.export(rows: allRows, to: destination, customColumns: settings.columnOrder)
    }

    private func addEvent(kind: String, name: String, detail: String, model: String = "") {
        lock.lock()
        defer { lock.unlock() }
        let event = WatchEvent(time: Date(), kind: kind, name: name, detail: detail, model: model)
        recentEvents.insert(event, at: 0)
        if recentEvents.count > 100 { recentEvents.removeLast() }
    }

    private func notifyStatus() {
        let status = getStatus()
        DispatchQueue.main.async { [weak self] in
            self?.onStatusChanged?(status)
        }
    }

    // ── Persistence ─────────────────────────────────────────────────────────
    private func loadSettings() {
        guard let data = try? Data(contentsOf: AppPaths.configFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        settings.folder = (json["watch_folder"] as? String) ?? ""
        settings.excel = (json["watch_excel"] as? String) ?? ""
        settings.enabled = (json["watch_enabled"] as? Bool) ?? false
        settings.model = (json["watch_model"] as? String) ?? ""
        if let co = json["watch_column_order"] as? [String: [String]] {
            settings.columnOrder = co
        }
    }

    private func saveSettings() {
        var json: [String: Any] = [:]
        if let data = try? Data(contentsOf: AppPaths.configFile),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = existing
        }
        json["watch_folder"] = settings.folder
        json["watch_excel"] = settings.excel
        json["watch_enabled"] = settings.enabled
        json["watch_model"] = settings.model
        json["watch_column_order"] = settings.columnOrder

        if let data = try? JSONSerialization.data(withJSONObject: json, options: .prettyPrinted) {
            try? AppPaths.atomicWrite(to: AppPaths.configFile, data: data)
        }
    }
}
