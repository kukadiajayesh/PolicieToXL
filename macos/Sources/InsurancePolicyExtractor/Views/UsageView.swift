import SwiftUI
import Charts
import Combine

public struct UsageView: View {
    public enum ChartMetric: String, CaseIterable, Identifiable {
        case requests = "Requests"
        case tokens = "Input Tokens"
        public var id: String { rawValue }
    }

    @ObservedObject var appState: AppState
    @State private var snapshot: UsageSnapshotData = UsageTracker.shared.getSnapshot()
    @State private var chartMetric: ChartMetric = .requests
    @State private var resetCountdown: String = ""

    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private struct ModelChartEntry: Identifiable {
        let id: String
        let model: String
        let requests: Int
        let tokens: Int
        let rpm: Int
    }

    private var entries: [ModelChartEntry] {
        snapshot.models.keys.sorted().compactMap { key in
            guard let stats = snapshot.models[key] else { return nil }
            return ModelChartEntry(
                id: key,
                model: key,
                requests: stats.requestsToday,
                tokens: stats.tokensToday,
                rpm: stats.requestsLastMinute
            )
        }
    }

    private var totalRequests: Int {
        snapshot.models.values.reduce(0) { $0 + $1.requestsToday }
    }

    private var totalTokens: Int {
        snapshot.models.values.reduce(0) { $0 + $1.tokensToday }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Gemini API Usage")
                            .font(.title2)
                            .fontWeight(.bold)
                        HStack(spacing: 8) {
                            Text("Pacific Day: \(snapshot.day)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if !resetCountdown.isEmpty {
                                StatusPill("Resets in \(resetCountdown)", color: .blue, systemImage: "clock")
                            }
                        }
                    }

                    Spacer()

                    Button(action: refresh) {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }

                // KPI Cards
                HStack(spacing: 12) {
                    StatCard(
                        title: "Requests Today",
                        value: "\(totalRequests)",
                        subtitle: totalRequests > 0 ? "Avg \(UIFormatters.formatTokens(totalTokens / max(1, totalRequests))) tok/req" : "No activity",
                        icon: "arrow.up.circle.fill",
                        color: .blue
                    )
                    StatCard(
                        title: "Input Tokens Today",
                        value: UIFormatters.formatTokens(totalTokens),
                        subtitle: "Across all models",
                        icon: "chart.bar.xaxis",
                        color: .purple
                    )
                    StatCard(
                        title: "Active Models",
                        value: "\(snapshot.models.count)",
                        subtitle: "Used today",
                        icon: "cpu",
                        color: .green
                    )
                }

                if entries.isEmpty {
                    SurfaceCard {
                        EmptyStateView(
                            icon: "chart.bar.xaxis",
                            title: "No API Usage Recorded Today",
                            subtitle: "Extract a PDF policy or enable Folder Watcher to track requests, tokens, and rate-limit headroom here."
                        )
                        .frame(minHeight: 220)
                    }
                } else {
                    // Swift Charts Visualization
                    SurfaceCard {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Usage Breakdown by Model")
                                    .font(.headline)
                                Spacer()
                                Picker("Metric", selection: $chartMetric) {
                                    ForEach(ChartMetric.allCases) { metric in
                                        Text(metric.rawValue).tag(metric)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 220)
                            }

                            Chart(entries) { entry in
                                BarMark(
                                    x: .value(
                                        chartMetric.rawValue,
                                        chartMetric == .requests ? entry.requests : entry.tokens
                                    ),
                                    y: .value("Model", entry.model)
                                )
                                .foregroundStyle(chartMetric == .requests ? Color.blue.gradient : Color.purple.gradient)
                                .cornerRadius(5)
                                .annotation(position: .trailing) {
                                    Text(
                                        chartMetric == .requests
                                            ? "\(entry.requests)"
                                            : UIFormatters.formatTokens(entry.tokens)
                                    )
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                                }
                            }
                            .chartYAxis {
                                AxisMarks { _ in
                                    AxisValueLabel()
                                }
                            }
                            .frame(height: CGFloat(max(130, entries.count * 44)))
                        }
                    }

                    // Detailed Model Table
                    SurfaceCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Model Details")
                                .font(.headline)

                            VStack(spacing: 6) {
                                ForEach(entries) { entry in
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 8) {
                                                Text(entry.model)
                                                    .font(.system(.body, design: .monospaced))
                                                    .fontWeight(.medium)

                                                if entry.rpm > 0 {
                                                    StatusPill("\(entry.rpm) req/min", color: .orange)
                                                }
                                            }
                                            let avgTokens = entry.requests > 0 ? entry.tokens / entry.requests : 0
                                            Text("Avg \(UIFormatters.formatTokens(avgTokens)) tokens per request")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }

                                        Spacer()

                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text("\(entry.requests) \(entry.requests == 1 ? "request" : "requests")")
                                                .font(.subheadline)
                                                .fontWeight(.semibold)
                                            Text("\(UIFormatters.formatTokens(entry.tokens)) tokens")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .padding(10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color(NSColor.textBackgroundColor).opacity(0.55))
                                    )
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .onAppear {
            refresh()
        }
        .onChange(of: appState.usageVersion) { _ in
            refresh()
        }
        .onReceive(timer) { _ in
            updateCountdown()
        }
    }

    private func refresh() {
        snapshot = UsageTracker.shared.getSnapshot()
        updateCountdown()
    }

    private func updateCountdown() {
        guard let tz = TimeZone(identifier: "America/Los_Angeles") else {
            resetCountdown = ""
            return
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let now = Date()
        guard let nextMidnight = cal.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0, second: 0),
            matchingPolicy: .nextTime
        ) else {
            resetCountdown = ""
            return
        }
        let secs = max(0, Int(nextMidnight.timeIntervalSince(now)))
        let hours = secs / 3600
        let mins = (secs % 3600) / 60
        resetCountdown = "\(hours)h \(mins)m"
    }
}

public struct StatCard: View {
    let title: String
    let value: String
    let subtitle: String
    let icon: String
    let color: Color

    public init(title: String, value: String, subtitle: String = "", icon: String, color: Color) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.icon = icon
        self.color = color
    }

    public var body: some View {
        SurfaceCard(padding: 14, cornerRadius: 11) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(color.opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(color)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(value)
                        .font(.title3)
                        .fontWeight(.bold)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}
