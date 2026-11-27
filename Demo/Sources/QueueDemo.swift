import SwiftUI
import SwiftUIOverlayContainer

/// Displays a capacity-limited queue in an independent canvas with runtime layout changes.
struct QueueDemo: View {
    private enum Layout: String, CaseIterable {
        case stacked = "Stacked"
        case vertical = "Vertical"
        case horizontal = "Horizontal"

        var value: OverlayLayout {
            switch self {
            case .stacked: .stacking
            case .vertical: .vertical(spacing: 8)
            case .horizontal: .horizontal(spacing: 6)
            }
        }
    }

    @Environment(\.overlayController) private var controller
    @State private var layout = Layout.vertical
    @State private var rightToLeft = false
    @State private var nextNumber = 1
    @State private var error: String?
    private let address: OverlayContainerID = "queue"

    var body: some View {
        let snapshot = controller.snapshot(in: address)
        VStack(alignment: .leading, spacing: 14) {
            Picker("Card layout", selection: $layout) {
                ForEach(Layout.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Right to left", isOn: $rightToLeft)
                .accessibilityIdentifier("queue-rtl")
            HStack {
                Button("Queue three", action: enqueue)
                    .disabled(snapshot == nil)
                    .accessibilityIdentifier("queue-three")
                Button("Dismiss first") { controller.dismissTop(in: address) }
                    .disabled(snapshot?.presented.isEmpty != false)
                    .accessibilityIdentifier("dismiss-first")
                Button("Clear queue") { controller.dismissAll(in: address) }
                    .disabled(snapshot.map { $0.occupiedCount == 0 && $0.queued.isEmpty } ?? true)
            }
            .buttonStyle(.bordered)

            Text(
                "Visible: \(snapshot?.presented.count ?? 0) · Waiting: \(snapshot?.queued.count ?? 0)"
            )
            .accessibilityIdentifier("queue-summary")
            .monospacedDigit()
            if let error {
                Text(error).foregroundStyle(.red)
            }

            DemoCanvas(height: 200)
                .overlay {
                    OverlayContainer(
                        address, layout: layout.value,
                        queue: .multiple(maxVisible: 2, delay: .milliseconds(450)),
                        alignment: .center,
                        presentationDefaults: .init(
                            transition: .opacity, shadow: .init(radius: 4))
                    )
                    .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
                }
        }
        .onDisappear { controller.invalidate(in: address) }
    }

    private func enqueue() {
        error = nil
        for _ in 0..<3 {
            let number = nextNumber
            do {
                try controller.show(in: address) {
                    DemoCard(
                        title: "Card \(number)", symbol: "rectangle", showsPosition: true,
                        allowsExpansion: true)
                }
                nextNumber += 1
            } catch {
                self.error = "Could not queue a card: \(error)"
                break
            }
        }
    }
}
