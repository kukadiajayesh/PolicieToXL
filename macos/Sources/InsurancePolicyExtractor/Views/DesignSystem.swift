import SwiftUI
import AppKit

// MARK: - Appearance & Preferences

public enum AppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

public enum ExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case xlsx = "xlsx"
    case csv = "csv"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .xlsx: return "Excel Workbook (.xlsx)"
        case .csv: return "CSV Spreadsheet (.csv)"
        }
    }

    public var defaultFilename: String {
        switch self {
        case .xlsx: return "Extracted Policies.xlsx"
        case .csv: return "Extracted Policies.csv"
        }
    }
}

// MARK: - Toast Model

public enum ToastStyle: Sendable {
    case success
    case info
    case warning
    case error

    public var icon: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    public var color: Color {
        switch self {
        case .success: return .green
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }
}

public struct ToastData: Identifiable {
    public let id = UUID()
    public let message: String
    public let style: ToastStyle
    public let actionTitle: String?
    public let action: (() -> Void)?

    public init(
        message: String,
        style: ToastStyle = .success,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.message = message
        self.style = style
        self.actionTitle = actionTitle
        self.action = action
    }
}

// MARK: - Navigation Tabs

public enum NavigationTab: String, Hashable, CaseIterable, Identifiable {
    case extract = "Extract"
    case watcher = "Folder Watcher"
    case history = "History"
    case usage = "Usage"
    case settings = "Settings"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .extract: return "doc.text.viewfinder"
        case .watcher: return "folder.badge.gearshape"
        case .history: return "clock.arrow.circlepath"
        case .usage: return "chart.bar.xaxis"
        case .settings: return "gearshape"
        }
    }

    public static var workspaceTabs: [NavigationTab] {
        [.extract, .watcher, .history]
    }

    public static var systemTabs: [NavigationTab] {
        [.usage, .settings]
    }
}

// MARK: - Formatting Helpers

public enum UIFormatters {
    /// Formats a numeric premium string as Indian Rupee currency (e.g. ₹12,450).
    public static func formatCurrency(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let cleaned = trimmed
            .replacingOccurrences(of: "₹", with: "")
            .replacingOccurrences(of: "Rs.", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "Rs", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "INR", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(cleaned) else { return trimmed }
        return formatIndianRupees(value)
    }

    public static func parseAmount(_ raw: String) -> Double? {
        let cleaned = raw
            .replacingOccurrences(of: "₹", with: "")
            .replacingOccurrences(of: "Rs.", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "Rs", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "INR", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Double(cleaned)
    }

    public static func formatIndianRupees(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_IN")
        formatter.maximumFractionDigits = 0
        formatter.minimumFractionDigits = 0
        let rounded = value.rounded()
        if let str = formatter.string(from: NSNumber(value: rounded)) {
            return "₹\(str)"
        }
        return "₹\(Int(rounded))"
    }

    public static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2f M", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1f k", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

// MARK: - Liquid Glass & Native macOS Modifiers (macOS 26+ with macOS 13–15 Material Fallback)

public extension View {
    /// Applies native Liquid Glass on macOS 26+ (Tahoe) and translucent material with subtle hairline on macOS 13–15.
    @ViewBuilder
    func nativeGlassSurface<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(macOS 26.0, *) {
            let baseGlass: Glass = {
                var g = Glass.regular
                if let color = tint {
                    g = g.tint(color.opacity(0.18))
                }
                if interactive {
                    g = g.interactive()
                }
                return g
            }()
            self.glassEffect(baseGlass, in: shape)
        } else {
            self
                .background(shape.fill(.regularMaterial))
                .overlay(
                    shape.strokeBorder(
                        (tint ?? Color.primary).opacity(tint != nil ? 0.24 : 0.1),
                        lineWidth: 0.75
                    )
                )
        }
    }

    /// Applies native `.glass` / `.glassProminent` button style on macOS 26+, falling back to `.bordered` / `.borderedProminent`.
    @ViewBuilder
    func nativeGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}

/// Wraps floating Liquid Glass controls in `GlassEffectContainer` on macOS 26+ so adjacent glass shapes blend smoothly.
public struct NativeGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        } else {
            HStack(spacing: spacing) {
                content()
            }
        }
    }
}

// MARK: - Behind-Window Translucent Sidebar Backdrop

public struct BehindWindowVisualEffect: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode

    public init(
        material: NSVisualEffectView.Material = .sidebar,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) {
        self.material = material
        self.blendingMode = blendingMode
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .followsWindowActiveState
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .followsWindowActiveState
    }
}

/// Configures the host NSWindow for a full-bleed translucent sidebar extending behind the traffic lights (Fork-style).
public struct FullBleedSidebarWindowConfigurator: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(window: view.window)
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(window: nsView.window)
        }
    }

    private func configure(window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false
        if window.toolbar == nil {
            let toolbar = NSToolbar(identifier: "UnifiedHeaderSpacer")
            toolbar.showsBaselineSeparator = false
            window.toolbar = toolbar
        }
        window.toolbarStyle = .unified
    }
}

/// Applies a Fork-style full-bleed translucent behind-window sidebar backdrop (edge-to-edge, no floating inner card).
public struct TransparentLiquidGlassSidebarModifier: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(
                BehindWindowVisualEffect(material: .sidebar, blendingMode: .behindWindow)
                    .ignoresSafeArea()
            )
    }
}

// MARK: - Reusable Native Surface & Badge Components

public struct SurfaceCard<Content: View>: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    @ViewBuilder let content: () -> Content

    public init(padding: CGFloat = 14, cornerRadius: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.content = content
    }

    public var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.quaternary.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.75)
            )
    }
}

public struct StatusPill: View {
    let text: String
    let color: Color
    let systemImage: String?
    let usesGlass: Bool

    public init(_ text: String, color: Color, systemImage: String? = nil, usesGlass: Bool = false) {
        self.text = text
        self.color = color
        self.systemImage = systemImage
        self.usesGlass = usesGlass
    }

    public var body: some View {
        let pillContent = HStack(spacing: 5) {
            if let icon = systemImage {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6.5, height: 6.5)
            }
            Text(text)
                .font(.caption)
                .fontWeight(.medium)
        }
        .foregroundColor(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)

        if usesGlass {
            pillContent
                .nativeGlassSurface(in: Capsule(), tint: color, interactive: false)
        } else {
            pillContent
                .background(Capsule().fill(color.opacity(0.12)))
                .overlay(Capsule().strokeBorder(color.opacity(0.2), lineWidth: 0.5))
        }
    }
}

public struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    public init(
        icon: String,
        title: String,
        subtitle: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        if #available(macOS 14.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: icon)
            } description: {
                Text(subtitle)
            } actions: {
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .nativeGlassButton(prominent: true)
                        .controlSize(.regular)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundColor(.secondary.opacity(0.75))

                Text(title)
                    .font(.headline)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

public struct SearchField: View {
    let placeholder: String
    @Binding var text: String

    public init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundColor(.secondary)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.subheadline)

            if !text.isEmpty {
                Button(action: { text = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(NSColor.textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.75)
        )
    }
}
