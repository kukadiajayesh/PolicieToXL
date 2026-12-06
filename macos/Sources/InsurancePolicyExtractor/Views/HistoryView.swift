import SwiftUI
import AppKit

public struct HistoryView: View {
    public enum DocFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case insurance = "Insurance"
        case fitness = "Vehicle Fitness"
        public var id: String { rawValue }
    }

    public enum SortOption: String, CaseIterable, Identifiable {
        case newest = "Newest First"
        case oldest = "Oldest First"
        case filename = "Filename (A–Z)"
        public var id: String { rawValue }
    }

    @ObservedObject var appState: AppState
    @State private var searchText: String = ""
    @State private var docFilter: DocFilter = .all
    @State private var sortOption: SortOption = .newest

    private var filteredRows: [ExtractedRow] {
        var result = appState.rows

        switch docFilter {
        case .all: break
        case .insurance:
            result = result.filter { $0.documentType == DocumentFields.insurance }
        case .fitness:
            result = result.filter { $0.documentType == DocumentFields.vehicleFitness }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { row in
                if row.sourceFile.localizedCaseInsensitiveContains(query) { return true }
                return row.values.values.contains { $0.localizedCaseInsensitiveContains(query) }
            }
        }

        switch sortOption {
        case .newest:
            result.sort { $0.extractedAt > $1.extractedAt }
        case .oldest:
            result.sort { $0.extractedAt < $1.extractedAt }
        case .filename:
            result.sort { $0.sourceFile.localizedCaseInsensitiveCompare($1.sourceFile) == .orderedAscending }
        }

        return result
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top Header
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Session History")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("\(appState.rows.count) \(appState.rows.count == 1 ? "document" : "documents") extracted in this session.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Picker("Sort", selection: $sortOption) {
                    ForEach(SortOption.allCases) { opt in
                        Text(opt.rawValue).tag(opt)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 145)

                SearchField("Search file, party, policy, reg…", text: $searchText)
                    .frame(width: 230)
            }

            // Filter Pills
            HStack(spacing: 8) {
                Picker("Filter", selection: $docFilter) {
                    ForEach(DocFilter.allCases) { filter in
                        Text(filterLabel(filter)).tag(filter)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 340)

                Spacer()

                if !filteredRows.isEmpty {
                    Text("\(filteredRows.count) shown")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if appState.rows.isEmpty {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    title: "No Session History Yet",
                    subtitle: "Documents you extract in this session will appear here for quick lookup and verification.",
                    actionTitle: "Go to Extract",
                    action: { appState.selectedTab = .extract }
                )
            } else if filteredRows.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "No Matching Policies",
                    subtitle: "Try adjusting your search query or document type filter.",
                    actionTitle: "Reset Filters",
                    action: {
                        searchText = ""
                        docFilter = .all
                    }
                )
            } else {
                List {
                    ForEach(filteredRows) { row in
                        HistoryRowCard(row: row, appState: appState)
                            .contextMenu {
                                Button("Inspect PDF & Fields") {
                                    appState.inspectingRow = row
                                }
                                Button("Reveal PDF in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.sourcePath)])
                                }
                                Divider()
                                Button("Copy Row as CSV") {
                                    appState.copyRowsAsCsv(ids: [row.id])
                                }
                                Divider()
                                Button("Delete", role: .destructive) {
                                    appState.deleteRow(row)
                                }
                            }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
        }
        .padding(16)
    }

    private func filterLabel(_ filter: DocFilter) -> String {
        switch filter {
        case .all:
            return "All (\(appState.rows.count))"
        case .insurance:
            let n = appState.rows.filter { $0.documentType == DocumentFields.insurance }.count
            return "Insurance (\(n))"
        case .fitness:
            let n = appState.rows.filter { $0.documentType == DocumentFields.vehicleFitness }.count
            return "Fitness (\(n))"
        }
    }
}

private struct HistoryRowCard: View {
    let row: ExtractedRow
    @ObservedObject var appState: AppState
    @State private var isHovered = false

    private var isInsurance: Bool {
        row.documentType == DocumentFields.insurance
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((isInsurance ? Color.blue : Color.orange).opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: isInsurance ? "shield.fill" : "car.fill")
                    .font(.system(size: 16))
                    .foregroundColor(isInsurance ? .blue : .orange)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(row.sourceFile)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    StatusPill(row.documentType, color: isInsurance ? .blue : .orange)

                    if !row.modelUsed.isEmpty {
                        Text(row.modelUsed)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }

                HStack(spacing: 12) {
                    if !row["Party Name"].isEmpty {
                        Label(row["Party Name"], systemImage: "person")
                    }
                    if !row["Policy No."].isEmpty {
                        Label(row["Policy No."], systemImage: "number")
                    }
                    if !row["Reg Number"].isEmpty {
                        Label(row["Reg Number"], systemImage: "car")
                    }
                    if !row["Vehicle No"].isEmpty {
                        Label(row["Vehicle No"], systemImage: "car")
                    }
                    if !row["Premium"].isEmpty {
                        Label(UIFormatters.formatCurrency(row["Premium"]), systemImage: "indianrupeesign.circle")
                    }
                    if !row["End Date"].isEmpty {
                        Label("Ends \(row["End Date"])", systemImage: "calendar")
                    } else if !row["Expiry Date"].isEmpty {
                        Label("Expires \(row["Expiry Date"])", systemImage: "calendar")
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 5) {
                Text(row.extractedAt, style: .time)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)

                HStack(spacing: 6) {
                    if isHovered {
                        Button(action: {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.sourcePath)])
                        }) {
                            Image(systemName: "folder")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Reveal PDF in Finder")

                        Button(action: { appState.copyRowsAsCsv(ids: [row.id]) }) {
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Copy Row as CSV")
                    }

                    Button(action: { appState.inspectingRow = row }) {
                        Label("Inspect", systemImage: "doc.text.magnifyingglass")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 5)
        .onHover { isHovered = $0 }
    }
}
