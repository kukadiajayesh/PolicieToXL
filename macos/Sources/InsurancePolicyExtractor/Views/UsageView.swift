import SwiftUI

public struct UsageView: View {
    @State private var snapshot: UsageSnapshotData = UsageTracker.shared.getSnapshot()

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gemini API Usage")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("Daily usage resets at midnight Pacific Time (Google Quota boundary).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button("Refresh") {
                    snapshot = UsageTracker.shared.getSnapshot()
                }
            }

            HStack(spacing: 16) {
                let totalReqs = snapshot.models.values.reduce(0) { $0 + $1.requestsToday }
                let totalTokens = snapshot.models.values.reduce(0) { $0 + $1.tokensToday }

                StatCard(title: "Requests Today", value: "\(totalReqs)", icon: "arrow.up.circle.fill", color: .blue)
                StatCard(title: "Input Tokens Today", value: formatTokens(totalTokens), icon: "chart.bar.xaxis", color: .purple)
                StatCard(title: "Active Models", value: "\(snapshot.models.count)", icon: "cpu", color: .green)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Usage by Model (Pacific Day: \(snapshot.day))")
                    .font(.headline)

                if snapshot.models.isEmpty {
                    Text("No requests recorded today yet.")
                        .foregroundColor(.secondary)
                        .padding(.vertical, 12)
                } else {
                    List {
                        ForEach(Array(snapshot.models.keys.sorted()), id: \.self) { model in
                            if let stats = snapshot.models[model] {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model)
                                            .font(.body)
                                            .fontWeight(.medium)
                                        Text("\(stats.requestsLastMinute) req/min currently")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }

                                    Spacer()

                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text("\(stats.requestsToday) requests")
                                            .font(.subheadline)
                                        Text("\(formatTokens(stats.tokensToday)) tokens")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
            }

            Spacer()
        }
        .padding(16)
        .onAppear {
            snapshot = UsageTracker.shared.getSnapshot()
        }
    }

    private func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2f M", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1f k", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

public struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundColor(color)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.title3)
                    .fontWeight(.bold)
            }
            Spacer()
        }
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
    }
}
