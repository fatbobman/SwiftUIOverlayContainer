import SwiftUI
import SwiftUIOverlayContainer

/// Opens independent controllers for each window using the same container addresses.
@main
struct OverlayDemoApp: App {
    var body: some Scene {
        WindowGroup("Overlay Container", id: "overlay-demo") {
            DemoView()
                .overlayContainerScope()
        }
    }
}

/// Presents the three public API workflows in the same window scope.
private struct DemoView: View {
    private enum Scenario: String, CaseIterable {
        case bindings = "Bindings"
        case queue = "Queue"
        case toast = "Toast"
    }

    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.openWindow) private var openWindow
    @State private var scenario = Scenario.bindings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Overlay Container")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if supportsMultipleWindows {
                        Button("New Window", systemImage: "plus.rectangle") {
                            openWindow(id: "overlay-demo")
                        }
                        .labelStyle(.iconOnly)
                    }
                }
                Picker("Scenario", selection: $scenario) {
                    ForEach(Scenario.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                switch scenario {
                case .bindings: BindingDemo()
                case .queue: QueueDemo()
                case .toast: ToastDemo()
                }
            }
            .frame(maxWidth: 560)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        #if os(macOS)
            .frame(minWidth: 420, minHeight: 490)
        #endif
    }
}

/// Makes the card region visible without handling interaction in its empty area.
struct DemoCanvas: View {
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(Color.secondary.opacity(0.09))
            .frame(height: height)
    }
}

/// Shows an optional queue position and dismisses through the card's own environment.
struct DemoCard: View {
    @Environment(\.overlayContext) private var context
    @Environment(\.dismissOverlay) private var dismiss
    @State private var expanded = false

    let title: String
    let symbol: String
    var showsPosition = false
    var allowsExpansion = false

    var body: some View {
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                if showsPosition, let context {
                    Text("Position \(context.index + 1)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if allowsExpansion {
                    Button(expanded ? "Collapse \(title)" : "Expand \(title)") {
                        expanded.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    if expanded {
                        Text("Additional details")
                            .font(.caption)
                    }
                }
            }
            Button("Dismiss \(title)", systemImage: "xmark.circle") { dismiss() }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.vertical, 4)
        .padding(.leading, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
    }
}
