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
    private var cachedModels: [GeminiModelInfo] = []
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
        lock.withLock {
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
    }

    public func configure(
        folder: String? = nil,
        excel: String? = nil,
        enabled: Bool? = nil,
        model: String? = nil,
        columnOrder: [String: [String]]? = nil
    ) {
        let shouldRun = lock.withLock {
            if let f = folder {
                settings.folder = f
                if excel == nil { settings.excel = FolderWatcher.defaultExcelPath(for: f) }
            }
            if let e = excel { settings.excel = e }
            if let en = enabled { settings.enabled = en }
            if let m = model { settings.model = m }
            if let co = columnOrder { settings.columnOrder = co }

            saveSettings()
            return settings.enabled && !settings.folder.isEmpty
        }

        if shouldRun {
            start()
        } else {
            stop()
        }
        // start()/stop() only notify on a state change; settings may have changed regardless.
        notifyStatus()
    }

    public func start() {
        let alreadyRunning = lock.withLock { () -> Bool in
            guard !isRunning else { return true }
            isRunning = true
            return false
        }
        guard !alreadyRunning else { return }

        addEvent(kind: "info", name: "Watcher", detail: "Folder watching started")
        notifyStatus()

        watchTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    public func stop() {
        let wasRunning = lock.withLock { () -> Bool in
            guard isRunning else { return false }
            isRunning = false
            watchTask?.cancel()
            watchTask = nil
            currentFile = nil
            currentModel = nil
            return true
        }
        guard wasRunning else { return }

        addEvent(kind: "info", name: "Watcher", detail: "Folder watching stopped")
        notifyStatus()
    }

    public func retryFailed() {
        let count = lock.withLock { () -> Int in
            let n = failedFiles.count
            failedFiles.removeAll()
            seenFiles.removeAll()
            lastError = ""
            pausedUntil = .distantPast
            return n
        }
        if count > 0 {
            addEvent(kind: "info", name: "Watcher", detail: "Retrying \(count) failed file(s)")
        }
        notifyStatus()
    }

    public func clearFailures() {
        lock.withLock {
            failedFiles.removeAll()
            lastError = ""
        }
        notifyStatus()
    }

    public func dismissError() {
        lock.withLock {
            lastError = ""
        }
        notifyStatus()
    }

    public func clearEvents() {
        lock.withLock {
            recentEvents.removeAll()
        }
        notifyStatus()
    }

    private func runLoop() async {
        while !Task.isCancelled {
            do {
                try await pollFolder()
            } catch {
                // Surface it (e.g. an unreadable workbook): without this the watcher stalls silently.
                let message = error.localizedDescription
                let isNew = lock.withLock { () -> Bool in
                    defer { lastError = message }
                    return lastError != message
                }
                if isNew { addEvent(kind: "error", name: "Watcher", detail: message) }
                notifyStatus()
            }

            try? await Task.sleep(nanoseconds: 5 * 1_000_000_000) // 5 seconds
        }
    }

    private func pollFolder() async throws {
        let (folderPath, excelPath, configuredModel, existingModels) = lock.withLock {
            (settings.folder, settings.excel, settings.model, cachedModels)
        }

        guard !folderPath.isEmpty, FileManager.default.fileExists(atPath: folderPath) else { return }

        // Check if paused for rate limiting
        let isPaused = lock.withLock {
            Date() < pausedUntil
        }
        if isPaused { return }

        let folderUrl = URL(fileURLWithPath: folderPath)
        let contents = (try? FileManager.default.contentsOfDirectory(at: folderUrl, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        let pdfUrls = contents.filter { $0.pathExtension.lowercased() == "pdf" }
        // Nothing to look at: don't unpack the workbook every 5 seconds for no reason.
        guard !pdfUrls.isEmpty else { return }

        // Determine processed files from existing destination workbook or memory
        // Throws if the workbook can't be read, so nothing is extracted (and nothing overwritten).
        let processedNames = try getProcessedNames(excelPath: excelPath)

        let now = Date()
        var candidate: URL?

        for url in pdfUrls {
            let filename = url.lastPathComponent
            if processedNames.contains(filename) { continue }

            let isFailed = lock.withLock {
                failedFiles[filename] != nil
            }
            if isFailed { continue }

            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            let mtime = (attrs?[.modificationDate] as? Date) ?? now

            let isReady = lock.withLock { () -> Bool in
                if let prev = seenFiles[filename], prev.size == size, prev.mtime == mtime {
                    // Unchanged for >= 3 seconds: the copy has settled and the file is ready.
                    return now.timeIntervalSince(prev.firstSeen) >= 3.0
                }
                // New, or still changing (e.g. mid-copy): restart the settle timer.
                seenFiles[filename] = (size: size, mtime: mtime, firstSeen: now)
                return false
            }

            if isReady {
                candidate = url
                break
            }
        }

        guard let targetPdf = candidate else { return }

        // Process candidate
        let filename = targetPdf.lastPathComponent
        let apiKey = KeychainService.shared.getApiKey()
        guard !apiKey.isEmpty else {
            lock.withLock {
                lastError = "No Gemini API key configured"
                currentFile = nil
            }
            notifyStatus()
            return
        }

        // Refresh latest available models if cache is empty
        var discoveredModels = existingModels
        if discoveredModels.isEmpty, let fetched = try? await GeminiClient.shared.fetchAvailableModels(apiKey: apiKey), !fetched.isEmpty {
            discoveredModels = fetched
            lock.withLock { cachedModels = fetched }
        }

        let chain = GeminiModelRanker.buildFallbackChain(preferred: configuredModel, discovered: discoveredModels)
        let primaryModel = chain.first ?? GeminiConstants.defaultModel

        lock.withLock {
            currentFile = filename
            currentModel = primaryModel
        }

        addEvent(kind: "found", name: filename, detail: "Extracting with \(primaryModel)", model: primaryModel)
        notifyStatus()

        do {
            let readResult = PDFDocumentReader.read(from: targetPdf, wantWords: false)
            let (values, modelUsed) = try await GeminiClient.shared.extractFields(
                pdfUrl: targetPdf,
                text: readResult.text,
                preferredModel: primaryModel,
                fallbackChain: Array(chain.dropFirst()),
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

            // The user may have turned the watcher off while Gemini was working.
            let stillRunning = lock.withLock { isRunning }
            guard stillRunning, !Task.isCancelled else {
                lock.withLock { seenFiles.removeValue(forKey: filename) }
                return
            }

            // Append to destination file
            try appendRow(row, to: URL(fileURLWithPath: excelPath))

            lock.withLock {
                sessionProcessedCount += 1
                currentFile = nil
                currentModel = nil
                seenFiles.removeValue(forKey: filename)
            }

            addEvent(kind: "done", name: filename, detail: "\(docType) extracted successfully", model: modelUsed)
            onNotification?("Extraction Complete", "\(filename) saved to \(URL(fileURLWithPath: excelPath).lastPathComponent)")
            notifyStatus()

        } catch where Task.isCancelled || !lock.withLock({ isRunning }) {
            // Stopped mid-request: not the file's fault, so don't mark it failed.
            lock.withLock {
                currentFile = nil
                currentModel = nil
                seenFiles.removeValue(forKey: filename)
            }
            notifyStatus()
        } catch let err as GeminiError {
            var isRateLimited = false
            lock.withLock {
                currentFile = nil
                currentModel = nil
                lastError = err.localizedDescription
                if case .rateLimited = err {
                    pausedUntil = Date().addingTimeInterval(60) // Pause for 60s
                    isRateLimited = true
                } else {
                    failedFiles[filename] = WatchFailure(name: filename, error: err.localizedDescription)
                }
            }
            if isRateLimited {
                addEvent(kind: "pause", name: filename, detail: "Rate limit reached. Pausing for 60s.")
            } else {
                addEvent(kind: "error", name: filename, detail: err.localizedDescription)
            }
            notifyStatus()
        } catch {
            lock.withLock {
                currentFile = nil
                currentModel = nil
                failedFiles[filename] = WatchFailure(name: filename, error: error.localizedDescription)
                lastError = error.localizedDescription
            }
            addEvent(kind: "error", name: filename, detail: error.localizedDescription)
            notifyStatus()
        }
    }

    /// Source files already recorded in the destination; the destination itself is the record,
    /// so deleting a row there makes the watcher extract that PDF again.
    private func getProcessedNames(excelPath: String) throws -> Set<String> {
        var names = Set<String>()
        guard !excelPath.isEmpty, FileManager.default.fileExists(atPath: excelPath) else { return names }

        if !excelPath.lowercased().hasSuffix(".csv") {
            let rows = try ExcelExportService.readXlsxRows(from: URL(fileURLWithPath: excelPath))
            return Set(rows.map(\.sourceFile).filter { !$0.isEmpty })
        }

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

        // Full workbook write: keep what is already there, never replace it with one row.
        if destination.pathExtension.lowercased() != "csv" {
            allRows = try ExcelExportService.readXlsxRows(from: destination) + [row]
        }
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
