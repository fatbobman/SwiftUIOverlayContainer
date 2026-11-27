#if os(macOS)
    import AppKit
    import Observation
    import SwiftUI
    import SwiftUIOverlayContainer
    import Testing

    private actor HostedReducer {
        @MainActor
        func show(
            using controller: OverlayController, onEvent: @escaping OverlayEventHandler
        ) throws(OverlayRequestError) -> OverlayHandle {
            try controller.show(in: "consumer", animated: false, onEvent: onEvent) {
                Text("Public consumer")
            }
        }
    }

    private struct ConsumerWindowContent: View {
        @Environment(\.overlayController) private var controller
        let ready: @MainActor (OverlayController) -> Void

        var body: some View {
            let registered = controller.snapshot(in: "consumer") != nil
            Color.clear.frame(width: 180, height: 110)
                .overlayContainer("consumer", layout: .stacking, queue: .oneByOne)
                .onChange(of: registered, initial: true) { _, registered in
                    if registered { ready(controller) }
                }
        }
    }

    private final class ConsumerHostWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func publicHostProvidesRealEventsAndSnapshotsToConsumer() async throws {
        let (connections, ready) = AsyncStream<OverlayController>.makeStream()
        _ = NSApplication.shared
        let window = ConsumerHostWindow(
            contentRect: CGRect(x: 60, y: 60, width: 180, height: 110),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: ConsumerWindowContent { ready.yield($0) }.environment(\.scenePhase, .active))
        window.orderFrontRegardless()
        defer {
            ready.finish()
            window.close()
        }

        var readyIterator = connections.makeAsyncIterator()
        let controller = try #require(await readyIterator.next())
        #expect(controller === OverlayController.shared)
        let (events, emit) = AsyncStream<(OverlayEvent, OverlaySnapshot)>.makeStream()
        let handle = try HostedReducer().show(using: controller) { event in
            if let snapshot = controller.snapshot(in: event.containerID) {
                emit.yield((event, snapshot))
            }
        }
        var iterator = events.makeAsyncIterator()
        let mounted = try #require(await iterator.next())
        let presented = try #require(await iterator.next())
        #expect(mounted.0.phase == .mounted)
        #expect(readLifecycle(presented.0, presented.1))
        #expect(presented.0.id == readID(handle))
        #expect(presented.1.presented.first?.id == handle.id)
        handle.dismiss(animated: false)
        let removed = try #require(await iterator.next())
        #expect(removed.0.phase == .removed(.dismissed))
        #expect(removed.1.occupiedCount == 0)
        emit.finish()
    }

    private let panelAddress: OverlayContainerID = "consumer-panel"

    @MainActor @Observable
    private final class PanelBindings {
        struct Item: Identifiable {
            let id: Int
        }
        var showing = true
        var item: Item?
        var context: OverlayContext?
        var dismiss: DismissOverlayAction?
        var scopedController: OverlayController?
    }

    private struct PanelCard: View {
        @Environment(\.overlayContext) private var context
        @Environment(\.dismissOverlay) private var dismiss
        @Environment(\.overlayController) private var controller
        let label: String
        let bindings: PanelBindings

        var body: some View {
            Text(label)
                .onAppear {
                    bindings.context = context
                    bindings.dismiss = dismiss
                    bindings.scopedController = controller
                }
        }
    }

    private struct PanelContent: View {
        @Bindable var bindings: PanelBindings

        var body: some View {
            Color.clear.frame(width: 180, height: 110)
                .overlayPresentation(
                    isPresented: $bindings.showing, in: panelAddress, animated: false
                ) {
                    PanelCard(label: "Bool", bindings: bindings)
                }
                .overlayPresentation(item: $bindings.item, in: panelAddress, animated: false) {
                    item in
                    PanelCard(label: "Item \(item.id)", bindings: bindings)
                }
                .overlayContainer(panelAddress, layout: .stacking, queue: .oneByOne)
        }
    }

    private final class ConsumerOverlayPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func nonactivatingPanelSupportsScopedBindingsReplacementAndInvalidation() async throws {
        let controller = OverlayController()
        let bindings = PanelBindings()
        let (events, emit) = AsyncStream<OverlayEvent>.makeStream()
        let observation = controller.observeEvents(in: panelAddress) { emit.yield($0) }
        _ = NSApplication.shared
        let panel = ConsumerOverlayPanel(
            contentRect: CGRect(x: 60, y: 60, width: 180, height: 110),
            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentViewController = NSHostingController(
            rootView: PanelContent(bindings: bindings)
                .overlayContainerScope(controller)
                .environment(\.scenePhase, .active))
        panel.orderFrontRegardless()
        defer {
            emit.finish()
            panel.close()
        }

        #expect(!panel.canBecomeKey)
        #expect(!panel.isKeyWindow)
        var iterator = events.makeAsyncIterator()
        let firstMount = try #require(await iterator.next())
        let firstPresented = try #require(await iterator.next())
        #expect(firstMount.phase == .mounted)
        #expect(firstPresented.phase == .presented)
        #expect(bindings.context?.id == firstPresented.id)
        #expect(bindings.context?.containerID == panelAddress)
        #expect(bindings.scopedController === controller)
        let first = try #require(controller.presentation(id: firstPresented.id, in: panelAddress))
        let replacement = try first.replace(transition: .identity) {
            PanelCard(label: "Replacement", bindings: bindings)
        }
        #expect(try await first.waitUntilFinished() == .removed(.replaced))
        #expect(try await replacement.waitUntilPresented() == .presented)
        #expect(!bindings.showing)
        #expect(bindings.context?.id == replacement.id)
        let dismissReplacement = try #require(bindings.dismiss)
        dismissReplacement(animated: false)
        #expect(try await replacement.waitUntilFinished() == .removed(.dismissed))

        bindings.item = .init(id: 1)
        var itemID: UUID?
        while let event = await iterator.next() {
            if event.phase == .presented, event.id != replacement.id {
                itemID = event.id
                break
            }
        }
        let id = try #require(itemID)
        let item = try #require(controller.presentation(id: id, in: panelAddress))
        #expect(bindings.context?.id == item.id)
        controller.invalidate()
        #expect(bindings.item == nil)
        #expect(try await item.waitUntilFinished() == .removed(.invalidated))
        #expect(controller.snapshot(in: panelAddress) == nil)
        withExtendedLifetime(observation) {}
    }
#endif
