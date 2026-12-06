import SwiftUI

public struct HistoryView: View {
    @ObservedObject var appState: AppState
    @State private var searchText: String = ""

    private var filteredRows: [ExtractedRow] {
        if searchText.isEmpty {
            return appState.rows
        }
        return appState.rows.filter { row in
            let terms = [row.sourceFile, row["Party Name"], row["Policy No."], row["Reg Number"], row["Vehicle No"]]
            return terms.contains { $0.localizedCaseInsensitiveContains(searchText) }
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Session History")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("\(appState.rows.count) policies extracted this session.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("Search file, name, policy or reg…", text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(width: 220)
                }
                .padding(6)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)
            }

            if filteredRows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary.opacity(0.5))
                    Text(searchText.isEmpty ? "No documents extracted in this session yet." : "No matching policies found.")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(filteredRows) { row in
                        HStack(spacing: 12) {
                            Image(systemName: row.documentType == DocumentFields.insurance ? "shield.fill" : "car.fill")
                                .font(.system(size: 20))
                                .foregroundColor(row.documentType == DocumentFields.insurance ? .blue : .orange)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(row.sourceFile)
                                        .font(.subheadline)
                                        .fontWeight(.semibold)

                                    Text(row.documentType)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.15))
                                        .cornerRadius(4)
                                }

                                HStack(spacing: 14) {
                                    if !row["Party Name"].isEmpty {
                                        Label(row["Party Name"], systemImage: "person")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    if !row["Policy No."].isEmpty {
                                        Label(row["Policy No."], systemImage: "number")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    if !row["Reg Number"].isEmpty {
                                        Label(row["Reg Number"], systemImage: "car")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    if !row["Vehicle No"].isEmpty {
                                        Label(row["Vehicle No"], systemImage: "car")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 4) {
                                Text(row.extractedAt, style: .time)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)

                                Button(action: { appState.inspectingRow = row }) {
                                    Label("Inspect", systemImage: "doc.text.magnifyingglass")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .padding(16)
    }
}
