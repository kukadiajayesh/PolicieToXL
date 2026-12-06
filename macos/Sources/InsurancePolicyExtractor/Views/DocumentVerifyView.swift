import SwiftUI
import AppKit
import PDFKit

public struct DocumentVerifyView: View {
    @ObservedObject var appState: AppState
    @State private var currentRow: ExtractedRow
    @Environment(\.dismiss) private var dismiss

    @StateObject private var pdfController = PDFViewerController()
    @State private var values: [String: String]
    @State private var docType: String
    @State private var selectedField: String? = nil
    @FocusState private var focusedField: String?

    public init(appState: AppState, row: ExtractedRow) {
        self.appState = appState
        self._currentRow = State(initialValue: row)
        self._values = State(initialValue: row.values)
        self._docType = State(initialValue: row.documentType)
    }

    private var columns: [String] {
        DocumentFields.columns(for: docType)
    }

    private var highlightLocation: FieldLocation? {
        guard let field = selectedField else { return nil }
        return currentRow.locations[field]
    }

    private var hasUnsavedChanges: Bool {
        values != currentRow.values || docType != currentRow.documentType
    }

    private var currentRowIndex: Int? {
        appState.rows.firstIndex(where: { $0.id == currentRow.id })
    }

    private var canGoPreviousRow: Bool {
        guard let idx = currentRowIndex else { return false }
        return idx > 0
    }

    private var canGoNextRow: Bool {
        guard let idx = currentRowIndex else { return false }
        return idx + 1 < appState.rows.count
    }

    public var body: some View {
        HSplitView {
            // Left: Native PDF View + Controls
            VStack(alignment: .leading, spacing: 0) {
                pdfToolbar
                Divider()
                PDFKitRepresentable(
                    url: URL(fileURLWithPath: currentRow.sourcePath),
                    highlightLocation: highlightLocation,
                    controller: pdfController
                )
            }
            .frame(minWidth: 500)

            // Right: Fields Inspection & Editing
            VStack(alignment: .leading, spacing: 0) {
                inspectorHeader
                Divider()
                inspectorMetadataBar
                Divider()
                fieldsScrollList
                Divider()
                inspectorFooter
            }
            .frame(minWidth: 340, idealWidth: 390, maxWidth: 460)
        }
        .frame(minWidth: 880, idealWidth: 1120, minHeight: 620, idealHeight: 740)
        .onChange(of: focusedField) { newFocus in
            if let field = newFocus {
                selectedField = field
            }
        }
    }

    // MARK: - PDF Toolbar

    private var pdfToolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.richtext")
                .foregroundColor(.accentColor)

            Text(currentRow.sourceFile)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if pdfController.pageCount > 0 {
                HStack(spacing: 4) {
                    Button(action: { pdfController.previousPage() }) {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .disabled(pdfController.currentPage <= 1)
                    .help("Previous page")

                    Text("Page \(pdfController.currentPage) / \(pdfController.pageCount)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(minWidth: 74)

                    Button(action: { pdfController.nextPage() }) {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.borderless)
                    .disabled(pdfController.currentPage >= pdfController.pageCount)
                    .help("Next page")
                }

                Divider().frame(height: 14)
            }

            HStack(spacing: 4) {
                Button(action: { pdfController.zoomOut() }) {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Zoom out")

                Button(action: { pdfController.fitToWidth() }) {
                    Text("Fit")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Fit to width")

                Button(action: { pdfController.zoomIn() }) {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Zoom in")
            }

            Divider().frame(height: 14)

            Button(action: {
                let url = URL(fileURLWithPath: currentRow.sourcePath)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }) {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Reveal PDF in Finder")

            Button(action: {
                let url = URL(fileURLWithPath: currentRow.sourcePath)
                NSWorkspace.shared.open(url)
            }) {
                Image(systemName: "arrow.up.forward.square")
            }
            .buttonStyle(.borderless)
            .help("Open in Preview")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(NSColor.controlBackgroundColor))
    }

    // MARK: - Inspector Header

    private var inspectorHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Verify & Edit Fields")
                    .font(.headline)
                if let idx = currentRowIndex {
                    Text("Document \(idx + 1) of \(appState.rows.count)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 4) {
                Button(action: { stepRow(delta: -1) }) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canGoPreviousRow)
                .keyboardShortcut("[", modifiers: .command)
                .help("Previous document (⌘[)")

                Button(action: { stepRow(delta: 1) }) {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canGoNextRow)
                .keyboardShortcut("]", modifiers: .command)
                .help("Next document (⌘])")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(NSColor.controlBackgroundColor))
    }

    // MARK: - Inspector Metadata Bar

    private var inspectorMetadataBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Type")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Picker("Document Type", selection: $docType) {
                    Text(DocumentFields.insurance).tag(DocumentFields.insurance)
                    Text(DocumentFields.vehicleFitness).tag(DocumentFields.vehicleFitness)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                if !currentRow.modelUsed.isEmpty {
                    Label(currentRow.modelUsed, systemImage: "sparkles")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text(currentRow.extractedAt, style: .time)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45))
    }

    // MARK: - Editable Fields List

    private var fieldsScrollList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(columns.filter { $0 != DocumentFields.sourceFile }, id: \.self) { field in
                    let isSelected = selectedField == field
                    let loc = currentRow.locations[field]
                    let fieldVal = values[field] ?? ""

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(field)
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundColor(isSelected ? .accentColor : .secondary)

                            Spacer()

                            if let loc {
                                Label("p. \(loc.page + 1)", systemImage: "viewfinder")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                            } else if !fieldVal.isEmpty {
                                Text("Not located")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary.opacity(0.7))
                            }
                        }

                        TextField("Enter \(field)…", text: Binding(
                            get: { values[field] ?? "" },
                            set: { values[field] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: field)
                        .onTapGesture {
                            selectedField = field
                            focusedField = field
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.08) : Color(NSColor.controlBackgroundColor).opacity(0.5))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selectedField = field
                        focusedField = field
                    }
                }
            }
            .padding(14)
        }
    }

    // MARK: - Inspector Footer

    private var inspectorFooter: some View {
        HStack(spacing: 10) {
            if hasUnsavedChanges {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                    Text("Unsaved changes")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                Text("Tab to step & highlight fields")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("Save & Done") {
                commitCurrentRowChanges()
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(NSColor.controlBackgroundColor))
    }

    // MARK: - Actions

    private func commitCurrentRowChanges() {
        for (field, value) in values {
            appState.updateValue(rowId: currentRow.id, field: field, value: value)
        }
        if docType != currentRow.documentType {
            appState.updateDocumentType(rowId: currentRow.id, docType: docType)
        }
    }

    private func stepRow(delta: Int) {
        guard let idx = currentRowIndex else { return }
        let nextIdx = idx + delta
        guard nextIdx >= 0 && nextIdx < appState.rows.count else { return }

        // Auto-save edits when stepping between documents
        if hasUnsavedChanges {
            commitCurrentRowChanges()
        }

        let nextRow = appState.rows[nextIdx]
        currentRow = nextRow
        values = nextRow.values
        docType = nextRow.documentType
        selectedField = nil
        focusedField = nil
    }
}
