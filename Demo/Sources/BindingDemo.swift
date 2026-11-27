import SwiftUI
import SwiftUIOverlayContainer

/// Drives two independent attached canvases with Bool and item bindings.
struct BindingDemo: View {
    private struct Notice: Identifiable {
        let id: Int
        var title: String { "Notice \(id)" }
    }

    private enum BackdropMode: String, CaseIterable {
        case passThrough = "Pass through"
        case block = "Block"
        case dismiss = "Dismiss"

        var interaction: OverlayBackdropInteraction {
            switch self {
            case .passThrough: .passThrough
            case .block: .block
            case .dismiss: .dismiss
            }
        }
    }

    @Environment(\.overlayController) private var controller
    @State private var isPresented = false
    @State private var notice: Notice?
    @State private var nextID = 1
    @State private var skipAnimations = false
    @State private var backdropMode = BackdropMode.passThrough
    @State private var canvasTaps = 0
    private let boolAddress: OverlayContainerID = "bool"
    private let itemAddress: OverlayContainerID = "item"

    private let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .oneByOne,
        presentationDefaults: .init(
            transition: .move(edge: .bottom).combined(with: .opacity),
            animation: .animated(.easeInOut(duration: 0.4)),
            shadow: .init(radius: 4)))

    private var noticeConfiguration: OverlayContainerConfiguration {
        var configuration = configuration
        configuration.alignment = .top
        configuration.contentInsets.top = 6
        configuration.presentationDefaults.dismissGesture = .tap(count: 2)
        return configuration
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Skip transitions for binding changes", isOn: $skipAnimations)
                .accessibilityIdentifier("skip-binding-transitions")
            Button(isPresented ? "Hide Boolean card" : "Show Boolean card") {
                updateBinding { isPresented.toggle() }
            }
            .accessibilityIdentifier("toggle-boolean-card")
            DemoCanvas(height: 76)
                .overlayContainer(boolAddress, configuration: configuration)
                .overlayPresentation(isPresented: $isPresented, in: boolAddress) {
                    DemoCard(title: "Boolean card", symbol: "checkmark")
                }

            Picker("Backdrop for new notices", selection: $backdropMode) {
                ForEach(BackdropMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Button("Next notice") {
                    updateBinding {
                        notice = Notice(id: nextID)
                        nextID += 1
                    }
                }
                .accessibilityIdentifier("next-notice")
                Button("Clear notice") { updateBinding { notice = nil } }
                    .disabled(notice == nil)
            }
            DemoCanvas(height: 112)
                .overlay(alignment: .bottom) {
                    Button("Canvas taps: \(canvasTaps)") { canvasTaps += 1 }
                        .accessibilityIdentifier("notice-canvas-button")
                        .padding(.bottom, 6)
                }
                .overlayContainer(itemAddress, configuration: noticeConfiguration)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlayPresentation(
                    item: $notice, in: itemAddress,
                    presentation: .init(
                        backdrop: OverlayBackdrop(Color.black.opacity(0.15)),
                        backdropInteraction: backdropMode.interaction)
                ) { notice in
                    DemoCard(title: notice.title, symbol: "bell")
                }
        }
        .buttonStyle(.bordered)
        .onDisappear {
            controller.invalidate(in: boolAddress)
            controller.invalidate(in: itemAddress)
        }
    }

    private func updateBinding(_ update: () -> Void) {
        if skipAnimations {
            withTransaction(\.disablesAnimations, true, update)
        } else {
            update()
        }
    }
}
