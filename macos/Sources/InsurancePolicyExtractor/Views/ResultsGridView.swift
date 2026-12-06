import SwiftUI
import AppKit

public struct ResultsGridView: View {
    @ObservedObject var appState: AppState
    @State private var selectedRowId: ExtractedRow.ID? = nil
    @State private var showingExportDialog = false

    private var insuranceCount: Int {
        appState.rows.filter { $0.documentType == DocumentFields.insurance }.count
    }

    private var fitnessCount: Int {
        appState.rows.filter { $0.documentType == DocumentFields.vehicleFitness }.count
    }

    private var currentRows: [ExtractedRow] {
        appState.rows.filter { $0.documentType == appState.activeDocType }
    }

    private var columns: [String] {
        DocumentFields.columns(for: appState.activeDocType)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top Bar: Tabs & Action Buttons
            HStack {
                Picker("Document Type", selection: $appState.activeDocType) {
                    Text("Insurance (\(insuranceCount))").tag(DocumentFields.insurance)
                    Text("Vehicle Fitness (\(fitnessCount))").tag(DocumentFields.vehicleFitness)
                }
                .pickerStyle(.segmented)
                .frame(width: 320)

                Spacer()

                HStack(spacing: 8) {
                    Button(action: { appState.copyAsCsv() }) {
                        Label("Copy CSV", systemImage: "doc.on.doc")
                    }
                    .disabled(currentRows.isEmpty)
                    .keyboardShortcut("c", modifiers: [.command, .shift])

                    Button(action: { exportFile() }) {
                        Label("Export…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(currentRows.isEmpty)

                    Menu {
                        Button(role: .destructive, action: { appState.clearAll() }) {
                            Label("Clear All Rows", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 28)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            if currentRows.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tablecells")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary.opacity(0.5))
                    Text("No \(appState.activeDocType) policies extracted yet.")
                        .foregroundColor(.secondary)
                    Text("Drop PDF files into the intake queue above to begin.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Table of Extracted Rows
                Table(currentRows, selection: $selectedRowId) {
                    TableColumn("Source File") { row in
                        HStack(spacing: 6) {
                            Button(action: { appState.inspectingRow = row }) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .foregroundColor(.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help("Inspect in PDF Viewer")

                            Text(row.sourceFile)
                                .font(.system(.body, design: .monospaced))
                                .lineLimit(1)
                        }
                    }
                    .width(min: 160, ideal: 200)

                    ForEach(columns.filter { $0 != DocumentFields.sourceFile }, id: \.self) { col in
                        TableColumn(col) { row in
                            EditableTableCell(
                                initialValue: row[col],
                                onCommit: { newVal in
                                    appState.updateValue(rowId: row.id, field: col, value: newVal)
                                }
                            )
                        }
                        .width(min: 100, ideal: 140)
                    }
                }
                .contextMenu(forSelectionType: ExtractedRow.ID.self) { selection in
                    if let firstId = selection.first,
                       let row = appState.rows.first(where: { $0.id == firstId }) {
                        Button("Inspect PDF & Fields") {
                            appState.inspectingRow = row
                        }
                        Divider()
                        Button("Copy Row as CSV") {
                            let cols = DocumentFields.columns(for: row.documentType)
                            ExcelExportService.copyCsvToClipboard(rows: [row], columns: cols)
                        }
                        Divider()
                        Button("Delete", role: .destructive) {
                            appState.deleteRow(row)
                        }
                    }
                }
            }
        }
        .sheet(item: $appState.inspectingRow) { row in
            DocumentVerifyView(appState: appState, row: row)
        }
    }

    private func exportFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "xlsx")!, .commaSeparatedText]
        panel.nameFieldStringValue = "Extracted Policies.xlsx"
        panel.canCreateDirectories = true

        panel.begin { response in
            if response == .OK, let url = panel.url {
                do {
                    try ExcelExportService.export(rows: appState.rows, to: url)
                    appState.flashToast("Saved workbook to \(url.lastPathComponent)")
                } catch {
                    appState.flashToast("Export failed: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }
}

public struct EditableTableCell: View {
    @State private var isEditing = false
    @State private var text: String
    let onCommit: (String) -> Void

    public init(initialValue: String, onCommit: @escaping (String) -> Void) {
        self._text = State(initialValue: initialValue)
        self.onCommit = onCommit
    }

    public var body: some View {
        Group {
            if isEditing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        isEditing = false
                        onCommit(text)
                    }
            } else {
                Text(text.isEmpty ? "—" : text)
                    .foregroundColor(text.isEmpty ? .secondary.opacity(0.5) : .primary)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        isEditing = true
                    }
            }
        }
    }
}
