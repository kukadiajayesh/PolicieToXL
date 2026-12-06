import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct ResultsGridView: View {
    @ObservedObject var appState: AppState
    @State private var selection = Set<ExtractedRow.ID>()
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
        let query = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private var selectedRow: ExtractedRow? {
        guard let firstId = selection.first else { return nil }
        return appState.rows.first(where: { $0.id == firstId })
    }

    private var totalPremium: Double {
        filteredRows.reduce(0) { acc, row in
            acc + (UIFormatters.parseAmount(row["Premium"]) ?? 0)
        }
    }

    public var body: some View {
        mainContent
            .modifier(NativeQuickInspectorModifier(
                isPresented: $appState.isQuickInspectorPresented,
                appState: appState,
                row: selectedRow
            ))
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

    private var mainContent: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                headerBar
                Divider()

                if appState.rows.filter({ $0.documentType == appState.activeDocType }).isEmpty {
                    EmptyStateView(
                        icon: "tablecells",
                        title: "No \(appState.activeDocType) Documents Yet",
                        subtitle: "Drop PDF files or folders above to extract structured policy fields automatically."
                    )
                } else if filteredRows.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "No Matching Rows",
                        subtitle: "No \(appState.activeDocType.lowercased()) records match \"\(appState.searchText)\".",
                        actionTitle: "Clear Search",
                        action: { appState.searchText = "" }
                    )
                } else {
                    tableContent
                }

                Divider()
                footerBar
            }

            // Floating Liquid Glass Selection Bar
            if !selection.isEmpty {
                floatingSelectionBar
                    .padding(.bottom, 42)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Full-area Liquid Glass drop overlay
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                    )
                    .overlay(
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 30))
                                .foregroundColor(.accentColor)
                            Text("Drop PDFs to Extract")
                                .font(.headline)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 18)
                        .nativeGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), tint: .accentColor)
                    )
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.22), value: selection.isEmpty)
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

            Spacer()

            NativeGlassGroup(spacing: 8) {
                Button(action: {
                    if !selection.isEmpty {
                        appState.copyRowsAsCsv(ids: selection)
                    } else {
                        appState.copyAsCsv()
                    }
                }) {
                    Label(selection.isEmpty ? "Copy CSV" : "Copy Selected", systemImage: "doc.on.doc")
                }
                .nativeGlassButton()
                .disabled(filteredRows.isEmpty)
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button(action: { appState.exportAllRows() }) {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
                .nativeGlassButton(prominent: true)
                .disabled(appState.rows.isEmpty)

                Menu {
                    if !selection.isEmpty {
                        Button("Inspect Selected PDF") {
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
        .padding(.vertical, 8)
    }

    // MARK: - Floating Liquid Glass Selection Bar

    private var floatingSelectionBar: some View {
        HStack(spacing: 12) {
            Text("\(selection.count) selected")
                .font(.subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()

            Divider().frame(height: 14)

            if selection.count == 1 {
                Button(action: { inspectFirstSelected() }) {
                    Label("Inspect PDF", systemImage: "doc.text.magnifyingglass")
                }
                .nativeGlassButton(prominent: true)
                .controlSize(.small)
            }

            Button(action: { appState.copyRowsAsCsv(ids: selection) }) {
                Label("Copy CSV", systemImage: "doc.on.doc")
            }
            .nativeGlassButton()
            .controlSize(.small)

            Button(role: .destructive, action: {
                appState.deleteRows(ids: selection)
                selection.removeAll()
            }) {
                Label("Delete", systemImage: "trash")
            }
            .nativeGlassButton()
            .controlSize(.small)

            Button(action: { selection.removeAll() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Clear selection")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .nativeGlassSurface(in: Capsule(), interactive: true)
        .shadow(color: .black.opacity(0.14), radius: 14, x: 0, y: 6)
    }

    // MARK: - Table Content

    @ViewBuilder
    private var tableContent: some View {
        if appState.activeDocType == DocumentFields.insurance {
            Table(filteredRows, selection: $selection, sortOrder: $sortOrder) {
                sourceFileColumn
                insuranceColumns
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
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
            .tableStyle(.inset(alternatesRowBackgrounds: true))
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
            if appState.searchText.isEmpty {
                Text("\(totalForTab) \(totalForTab == 1 ? "record" : "records")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            } else {
                Text("Showing \(filteredRows.count) of \(totalForTab) records")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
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

            Text("Double-click cell to edit • Double-click row to verify PDF")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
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

// MARK: - Native Trailing Quick Inspector (macOS 14+)

private struct NativeQuickInspectorModifier: ViewModifier {
    @Binding var isPresented: Bool
    @ObservedObject var appState: AppState
    let row: ExtractedRow?

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.inspector(isPresented: $isPresented) {
                QuickRowInspectorView(appState: appState, row: row)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
            }
        } else {
            content
        }
    }
}

private struct QuickRowInspectorView: View {
    @ObservedObject var appState: AppState
    let row: ExtractedRow?

    var body: some View {
        if let row {
            let cols = DocumentFields.columns(for: row.documentType).filter { $0 != DocumentFields.sourceFile }
            Form {
                Section {
                    LabeledContent("File", value: row.sourceFile)
                    LabeledContent("Type", value: row.documentType)
                    if !row.modelUsed.isEmpty {
                        LabeledContent("Model", value: row.modelUsed)
                    }
                    HStack(spacing: 8) {
                        Button(action: { appState.inspectingRow = row }) {
                            Label("Verify PDF…", systemImage: "doc.text.magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .nativeGlassButton(prominent: true)
                        .controlSize(.small)

                        Button(action: {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.sourcePath)])
                        }) {
                            Image(systemName: "folder")
                        }
                        .nativeGlassButton()
                        .controlSize(.small)
                        .help("Reveal PDF in Finder")
                    }
                    .padding(.top, 4)
                } header: {
                    Text("Document")
                }

                Section("Extracted Fields") {
                    ForEach(cols, id: \.self) { field in
                        TextField(
                            field,
                            text: Binding(
                                get: { row[field] },
                                set: { appState.updateValue(rowId: row.id, field: field, value: $0) }
                            )
                        )
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            EmptyStateView(
                icon: "sidebar.trailing",
                title: "No Selection",
                subtitle: "Select a policy row in the table to view or edit its fields here."
            )
        }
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
