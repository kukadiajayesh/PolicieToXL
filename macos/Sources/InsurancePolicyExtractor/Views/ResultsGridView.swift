import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct ResultsGridView: View {
    @ObservedObject var appState: AppState
    @State private var selection = Set<ExtractedRow.ID>()
    @State private var searchText: String = ""
    @State private var sortOrder: [KeyPathComparator<ExtractedRow>] = []
    @State private var showingClearConfirm = false
    @State private var isDropTargeted = false

    private var insuranceCount: Int {
        appState.rows.filter { $0.documentType == DocumentFields.insurance }.count
    }

    private var fitnessCount: Int {
        appState.rows.filter { $0.documentType == DocumentFields.vehicleFitness }.count
    }

    private var filteredRows: [ExtractedRow] {
        var result = appState.rows.filter { $0.documentType == appState.activeDocType }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { row in
                if row.sourceFile.localizedCaseInsensitiveContains(query) { return true }
                return row.values.values.contains { $0.localizedCaseInsensitiveContains(query) }
            }
        }
        if !sortOrder.isEmpty {
            result.sort(using: sortOrder)
        }
        return result
    }

    private var totalPremium: Double {
        filteredRows.reduce(0) { acc, row in
            acc + (UIFormatters.parseAmount(row["Premium"]) ?? 0)
        }
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                headerBar
                Divider()

                if appState.rows.filter({ $0.documentType == appState.activeDocType }).isEmpty {
                    EmptyStateView(
                        icon: "tablecells",
                        title: "No \(appState.activeDocType) Documents Yet",
                        subtitle: "Drop PDF files or folders into the intake bar above to extract structured policy fields automatically."
                    )
                } else if filteredRows.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "No Matching Rows",
                        subtitle: "No \(appState.activeDocType.lowercased()) records match \"\(searchText)\".",
                        actionTitle: "Clear Filter",
                        action: { searchText = "" }
                    )
                } else {
                    tableContent
                }

                Divider()
                footerBar
            }

            // Full-area drop overlay
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    )
                    .overlay(
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 32))
                                .foregroundColor(.accentColor)
                            Text("Drop PDFs to Extract")
                                .font(.headline)
                                .foregroundColor(.accentColor)
                        }
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    )
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(item: $appState.inspectingRow) { row in
            DocumentVerifyView(appState: appState, row: row)
        }
        .confirmationDialog(
            "Clear all extracted rows and queue items?",
            isPresented: $showingClearConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive) {
                selection.removeAll()
                appState.clearAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all \(appState.rows.count) extracted row(s) from the current session. Original PDF files on disk are not affected.")
        }
        .onChange(of: appState.activeDocType) { _ in
            selection.removeAll()
            sortOrder.removeAll()
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            Picker("Document Type", selection: $appState.activeDocType) {
                Text("Insurance (\(insuranceCount))").tag(DocumentFields.insurance)
                Text("Vehicle Fitness (\(fitnessCount))").tag(DocumentFields.vehicleFitness)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 300)

            SearchField("Filter party, policy, vehicle, file…", text: $searchText)
                .frame(minWidth: 180, maxWidth: 280)

            Spacer()

            HStack(spacing: 8) {
                Button(action: {
                    if !selection.isEmpty {
                        appState.copyRowsAsCsv(ids: selection)
                    } else {
                        appState.copyAsCsv()
                    }
                }) {
                    Label(selection.isEmpty ? "Copy CSV" : "Copy Selected (\(selection.count))", systemImage: "doc.on.doc")
                }
                .disabled(filteredRows.isEmpty)
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button(action: { appState.exportAllRows() }) {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .disabled(appState.rows.isEmpty)

                Menu {
                    if !selection.isEmpty {
                        Button("Inspect Selected") {
                            inspectFirstSelected()
                        }
                        Button("Delete Selected (\(selection.count))", role: .destructive) {
                            appState.deleteRows(ids: selection)
                            selection.removeAll()
                        }
                        Divider()
                    }

                    Button(role: .destructive, action: { showingClearConfirm = true }) {
                        Label("Clear All Rows…", systemImage: "trash")
                    }
                    .disabled(appState.rows.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 26)
                .help("More actions")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.65))
    }

    // MARK: - Table Content

    @ViewBuilder
    private var tableContent: some View {
        if appState.activeDocType == DocumentFields.insurance {
            Table(filteredRows, selection: $selection, sortOrder: $sortOrder) {
                sourceFileColumn
                insuranceColumns
            }
            .contextMenu(forSelectionType: ExtractedRow.ID.self) { sel in
                contextMenuContent(for: sel)
            } primaryAction: { sel in
                if let firstId = sel.first,
                   let row = appState.rows.first(where: { $0.id == firstId }) {
                    appState.inspectingRow = row
                }
            }
        } else {
            Table(filteredRows, selection: $selection, sortOrder: $sortOrder) {
                sourceFileColumn
                fitnessColumns
            }
            .contextMenu(forSelectionType: ExtractedRow.ID.self) { sel in
                contextMenuContent(for: sel)
            } primaryAction: { sel in
                if let firstId = sel.first,
                   let row = appState.rows.first(where: { $0.id == firstId }) {
                    appState.inspectingRow = row
                }
            }
        }
    }

    // MARK: - Columns

    @TableColumnBuilder<ExtractedRow, KeyPathComparator<ExtractedRow>>
    private var sourceFileColumn: some TableColumnContent<ExtractedRow, KeyPathComparator<ExtractedRow>> {
        TableColumn("Source File", value: \.sourceFile) { row in
            HStack(spacing: 6) {
                Button(action: { appState.inspectingRow = row }) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .help("Inspect PDF & Fields")

                Text(row.sourceFile)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .width(min: 165, ideal: 210)
    }

    private func makeColumn(
        _ title: String,
        value keyPath: KeyPath<ExtractedRow, String>,
        isCurrency: Bool = false,
        isRequired: Bool = false
    ) -> some TableColumnContent<ExtractedRow, KeyPathComparator<ExtractedRow>> {
        TableColumn(title, value: keyPath) { row in
            EditableTableCell(
                value: row[title],
                isCurrency: isCurrency,
                isRequired: isRequired,
                onCommit: { newVal in
                    appState.updateValue(rowId: row.id, field: title, value: newVal)
                }
            )
        }
        .width(min: 105, ideal: isCurrency ? 115 : 145)
    }

    @TableColumnBuilder<ExtractedRow, KeyPathComparator<ExtractedRow>>
    private var insuranceColumns: some TableColumnContent<ExtractedRow, KeyPathComparator<ExtractedRow>> {
        makeColumn("Party Name", value: \.partyName, isRequired: true)
        makeColumn("Insurance Company", value: \.insuranceCompany, isRequired: true)
        makeColumn("Policy No.", value: \.policyNo, isRequired: true)
        makeColumn("Reg Number", value: \.regNumber)
        makeColumn("Type of Insurance", value: \.typeOfInsurance)
        makeColumn("Premium", value: \.premium, isCurrency: true, isRequired: true)
        makeColumn("Date Start", value: \.dateStart)
        makeColumn("End Date", value: \.endDate)
        makeColumn("NCB (applied this yr)", value: \.ncb)
    }

    @TableColumnBuilder<ExtractedRow, KeyPathComparator<ExtractedRow>>
    private var fitnessColumns: some TableColumnContent<ExtractedRow, KeyPathComparator<ExtractedRow>> {
        makeColumn("Vehicle No", value: \.vehicleNo, isRequired: true)
        makeColumn("Date", value: \.fitnessDate)
        makeColumn("Start Date", value: \.startDate)
        makeColumn("Expiry Date", value: \.expiryDate, isRequired: true)
    }

    // MARK: - Footer Summary Bar

    private var footerBar: some View {
        HStack(spacing: 14) {
            let totalForTab = appState.rows.filter { $0.documentType == appState.activeDocType }.count
            if searchText.isEmpty {
                Text("\(totalForTab) \(totalForTab == 1 ? "record" : "records")")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text("Showing \(filteredRows.count) of \(totalForTab) records")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if !selection.isEmpty {
                Divider().frame(height: 12)
                Text("\(selection.count) selected")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.accentColor)

                Button("Inspect") {
                    inspectFirstSelected()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundColor(.accentColor)

                Button("Delete") {
                    appState.deleteRows(ids: selection)
                    selection.removeAll()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundColor(.red)
            }

            if appState.activeDocType == DocumentFields.insurance && totalPremium > 0 {
                Divider().frame(height: 12)
                HStack(spacing: 4) {
                    Text("Total Premium:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(UIFormatters.formatIndianRupees(totalPremium))
                        .font(.system(.caption, design: .monospaced))
                        .fontWeight(.semibold)
                }
            }

            Spacer()

            Text("Double-click any cell to edit • Double-click row to verify PDF")
                .font(.caption2)
                .foregroundColor(.secondary.opacity(0.8))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45))
    }

    // MARK: - Context Menu & Helpers

    @ViewBuilder
    private func contextMenuContent(for sel: Set<ExtractedRow.ID>) -> some View {
        let targetIds = sel.isEmpty ? selection : sel
        if targetIds.count == 1,
           let firstId = targetIds.first,
           let row = appState.rows.first(where: { $0.id == firstId }) {
            Button("Inspect PDF & Fields") {
                appState.inspectingRow = row
            }
            Button("Reveal PDF in Finder") {
                let url = URL(fileURLWithPath: row.sourcePath)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Divider()
            Button("Copy Row as CSV") {
                appState.copyRowsAsCsv(ids: [row.id])
            }
            Divider()
            Button("Delete Row", role: .destructive) {
                appState.deleteRow(row)
                selection.remove(row.id)
            }
        } else if targetIds.count > 1 {
            Button("Copy \(targetIds.count) Rows as CSV") {
                appState.copyRowsAsCsv(ids: targetIds)
            }
            Divider()
            Button("Delete \(targetIds.count) Rows", role: .destructive) {
                appState.deleteRows(ids: targetIds)
                selection.subtract(targetIds)
            }
        }
    }

    private func inspectFirstSelected() {
        guard let firstId = selection.first,
              let row = appState.rows.first(where: { $0.id == firstId }) else { return }
        appState.inspectingRow = row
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

// MARK: - Editable Table Cell (Synced & Focus-Aware)

public struct EditableTableCell: View {
    let value: String
    let isCurrency: Bool
    let isRequired: Bool
    let onCommit: (String) -> Void

    @State private var isEditing = false
    @State private var draft: String = ""
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    public init(
        value: String,
        isCurrency: Bool = false,
        isRequired: Bool = false,
        onCommit: @escaping (String) -> Void
    ) {
        self.value = value
        self.isCurrency = isCurrency
        self.isRequired = isRequired
        self.onCommit = onCommit
    }

    private var displayString: String {
        if value.isEmpty { return "—" }
        return isCurrency ? UIFormatters.formatCurrency(value) : value
    }

    public var body: some View {
        Group {
            if isEditing {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(isCurrency ? .system(.body, design: .monospaced) : .body)
                    .focused($isFocused)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(NSColor.textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 1.2)
                    )
                    .onSubmit {
                        commitEdit()
                    }
                    .onExitCommand {
                        cancelEdit()
                    }
                    .onChange(of: isFocused) { focused in
                        if !focused && isEditing {
                            commitEdit()
                        }
                    }
            } else {
                HStack(spacing: 4) {
                    if isCurrency { Spacer(minLength: 0) }

                    if value.isEmpty && isRequired {
                        Circle()
                            .fill(Color.orange.opacity(0.75))
                            .frame(width: 5, height: 5)
                            .help("Missing extracted value — double-click to edit")
                    }

                    Text(displayString)
                        .font(isCurrency ? .system(.body, design: .monospaced) : .body)
                        .foregroundColor(value.isEmpty ? .secondary.opacity(0.55) : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if !isCurrency { Spacer(minLength: 0) }
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.05) : Color.clear)
                )
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .onTapGesture(count: 2) {
                    draft = value
                    isEditing = true
                    DispatchQueue.main.async {
                        isFocused = true
                    }
                }
            }
        }
        .onChange(of: value) { newValue in
            if !isEditing {
                draft = newValue
            }
        }
    }

    private func commitEdit() {
        isEditing = false
        isFocused = false
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != value {
            onCommit(trimmed)
        }
    }

    private func cancelEdit() {
        isEditing = false
        isFocused = false
        draft = value
    }
}

private extension ExtractedRow {
    var partyName: String { self["Party Name"] }
    var insuranceCompany: String { self["Insurance Company"] }
    var policyNo: String { self["Policy No."] }
    var regNumber: String { self["Reg Number"] }
    var typeOfInsurance: String { self["Type of Insurance"] }
    var premium: String { self["Premium"] }
    var dateStart: String { self["Date Start"] }
    var endDate: String { self["End Date"] }
    var ncb: String { self["NCB (applied this yr)"] }
    var vehicleNo: String { self["Vehicle No"] }
    var fitnessDate: String { self["Date"] }
    var startDate: String { self["Start Date"] }
    var expiryDate: String { self["Expiry Date"] }
}
