import SwiftUI
import PDFKit

public struct DocumentVerifyView: View {
    @ObservedObject var appState: AppState
    let row: ExtractedRow
    @Environment(\.dismiss) private var dismiss

    @State private var values: [String: String]
    @State private var selectedField: String? = nil

    public init(appState: AppState, row: ExtractedRow) {
        self.appState = appState
        self.row = row
        self._values = State(initialValue: row.values)
    }

    private var columns: [String] {
        DocumentFields.columns(for: row.documentType)
    }

    private var highlightLocation: FieldLocation? {
        guard let field = selectedField else { return nil }
        return row.locations[field]
    }

    public var body: some View {
        HSplitView {
            // Left: Native PDF View
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(row.sourceFile)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    if let field = selectedField, let loc = row.locations[field] {
                        Label("Page \(loc.page + 1)", systemImage: "doc.text.magnifyingglass")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(NSColor.controlBackgroundColor))

                Divider()

                PDFKitRepresentable(
                    url: URL(fileURLWithPath: row.sourcePath),
                    highlightLocation: highlightLocation
                )
            }
            .frame(minWidth: 450)

            // Right: Fields inspection & editing
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Extracted Fields")
                            .font(.headline)
                        Text(row.documentType)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Done") {
                        saveAndDismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(NSColor.controlBackgroundColor))

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(columns.filter { $0 != DocumentFields.sourceFile }, id: \.self) { field in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(field)
                                        .font(.subheadline)
                                        .foregroundColor(selectedField == field ? .accentColor : .primary)
                                    Spacer()
                                    if row.locations[field] != nil {
                                        Image(systemName: "viewfinder")
                                            .foregroundColor(.accentColor)
                                            .font(.caption)
                                    }
                                }

                                TextField(field, text: Binding(
                                    get: { values[field] ?? "" },
                                    set: { values[field] = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .onTapGesture {
                                    selectedField = field
                                }
                            }
                            .padding(8)
                            .background(selectedField == field ? Color.accentColor.opacity(0.08) : Color.clear)
                            .cornerRadius(6)
                        }
                    }
                    .padding(16)
                }
            }
            .frame(minWidth: 320, maxWidth: 450)
        }
        .frame(minWidth: 850, minHeight: 600)
    }

    private func saveAndDismiss() {
        for (field, value) in values {
            appState.updateValue(rowId: row.id, field: field, value: value)
        }
        dismiss()
    }
}
