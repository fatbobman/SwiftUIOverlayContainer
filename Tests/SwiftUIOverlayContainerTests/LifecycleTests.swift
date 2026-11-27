import Foundation
import SwiftUI
import Testing

@testable import SwiftUIOverlayContainer

#if os(macOS)
    import AppKit
#endif

@MainActor
struct TestHost {
    let id: OverlayContainerID
    let controller: OverlayController
    let mount = OverlayMount(registrationID: UUID())

    init(
        _ controller: OverlayController, id: OverlayContainerID = "toast",
        configuration: OverlayContainerConfiguration = .init(layout: .stacking, queue: .oneByOne),
        phase: ScenePhase = .active,
        onEvent: OverlayEventHandler? = nil
    ) {
        self.id = id
        self.controller = controller
        controller.register(
            id, configuration: configuration,
            host: OverlayHost(
                mount: mount, scenePhase: phase, onEvent: onEvent, changed: {}, clear: { _ in })
        )
    }

    func report(_ phase: OverlayHostSignal.Phase, _ handle: OverlayHandle) {
        controller.receive(
            .init(mount: mount, presentationToken: handle.token, phase: phase), in: id)
    }

    func present(_ handle: OverlayHandle) {
        report(.mounted, handle)
        report(.presented, handle)
    }
}

@MainActor @Test func singlePresentationLifecycle() async throws {
    let controller = OverlayController()
    var phases: [OverlayEvent.Phase] = []
    let host = TestHost(controller)
    let handle = try controller.show(
        in: host.id, onEvent: { phases.append($0.phase) }, content: { Text("Toast") }
    )

    #expect(handle.state == .scheduled)
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 1)
    #expect(phases.isEmpty)
    host.report(.mounted, handle)
    #expect(handle.state == .presenting)
    host.report(.presented, handle)
    #expect(try await handle.waitUntilPresented() == .presented)
    handle.dismiss()
    #expect(handle.state == .dismissing)
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 1)
    #expect(controller.snapshot(in: host.id)?.presented.isEmpty == true)
    host.report(.removed, handle)
    #expect(try await handle.waitUntilFinished() == .removed(.dismissed))
    #expect(phases == [.mounted, .presented, .removed(.dismissed)])
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 0)
}

@MainActor @Test func dismissBeforeMountAndIgnoreStaleSignals() async throws {
    let controller = OverlayController()
    var phases: [OverlayEvent.Phase] = []
    let host = TestHost(controller, onEvent: { phases.append($0.phase) })
    let handle = try controller.show(in: host.id, animated: false) { Text("Toast") }
    let staleMount = OverlayMount(registrationID: host.mount.registrationID)
    controller.receive(
        .init(mount: staleMount, presentationToken: handle.token, phase: .mounted), in: host.id)
    #expect(handle.state == .scheduled)
    handle.dismiss(animated: false)
    host.present(handle)
    #expect(try await handle.waitUntilPresented() == .cancelledBeforeMount)
    #expect(try await handle.waitUntilFinished() == .cancelledBeforeMount)
    #expect(phases == [.cancelledBeforeMount])
}

@MainActor @Test func duplicateUUIDIsScopedAndCannotDisplaceOriginal() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let id = UUID()
    let handle = try controller.show(id: id, in: host.id) { Text("Original") }
    #expect(throws: OverlayRequestError.containerUnavailable) {
        try controller.show(id: id, in: "unregistered") { Text("Unavailable") }
    }
    #expect(throws: OverlayRequestError.idInUse(id)) {
        try controller.show(id: id, in: host.id) { Text("Duplicate") }
    }
    controller.lanes[host.id]?.host = nil
    #expect(throws: OverlayRequestError.containerUnavailable) {
        try controller.show(id: id, in: host.id) { Text("No current host") }
    }
    #expect(handle.state == .scheduled)
}

@MainActor @Test(arguments: [false, true])
func ordinarySuccessorLeavesThePreviousBackdropAtItsCurrentOpacity(matching: Bool) throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let lane = try #require(controller.lanes[host.id])
    func card(backdrop: OverlayBackdrop) -> OverlayRenderCard {
        OverlayRenderCard(
            controller.makeRecord(
                id: UUID(), in: lane, style: .init(backdrop: backdrop),
                animated: true, onEvent: nil, content: { AnyView(EmptyView()) }))
    }

    let original = card(backdrop: .init(.black.opacity(0.3)))
    original.contentVisible = true
    let replacement = card(backdrop: .init(.blue, transition: .move(edge: .bottom)))
    let handoff = OverlayBackdropHandoff(
        from: OverlayBackdropPaint.ordinary([original]), to: replacement,
        previousOwner: original.id)
    handoff.revealDestination()
    let successor = card(backdrop: matching ? .init(.blue) : .disabled)
    handoff.admitOrdinary(successor)
    #expect(handoff.hasReachedTarget)

    handoff.revealDestination()
    handoff.removeOrdinaryContent(of: replacement)
    let departing = try #require(handoff.layers.first { $0.presentation == replacement.id })
    #expect(departing.opacity == 1)
    #expect(!departing.contentVisible)
    #expect(handoff.layers.first { $0.presentation == original.id }?.opacity == 0)
    if matching {
        successor.contentVisible = true
        let arriving = try #require(handoff.layers.first { $0.presentation == successor.id })
        #expect(arriving.style.identity == departing.style.identity)
        #expect(arriving.id != departing.id)
        #expect(arriving.contentVisible)
        #expect(OverlayBackdropPaint.ordinary([replacement, successor]).count == 2)
    }
}

@MainActor @Test func explicitReplacementOnlyReusesTheImmediateOwnersBackdrop() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let lane = try #require(controller.lanes[host.id])
    func card(backdrop: OverlayBackdrop) -> OverlayRenderCard {
        OverlayRenderCard(
            controller.makeRecord(
                id: UUID(), in: lane, style: .init(backdrop: backdrop),
                animated: true, onEvent: nil, content: { AnyView(EmptyView()) }))
    }

    let older = card(backdrop: .init(.blue))
    let owner = card(backdrop: .init(.blue))
    let replacement = card(backdrop: .init(.blue))
    let handoff = OverlayBackdropHandoff(
        from: OverlayBackdropPaint.ordinary([older, owner]), to: replacement,
        previousOwner: owner.id)
    handoff.revealDestination()

    #expect(replacement.backdropPaintID == owner.backdropPaintID)
    #expect(replacement.backdropPaintID != older.backdropPaintID)
    #expect(handoff.layers.first { $0.presentation == older.id }?.opacity == 0)
    #expect(handoff.layers.first { $0.presentation == replacement.id }?.opacity == 1)
}

@MainActor @Test func configurationUsesIndependentBackdropFieldsAndClampsInput() {
    let defaults = OverlayPresentationConfiguration(
        autoDismiss: .after(.seconds(3)), animation: .disabled, dismissGesture: .tap(count: -1),
        alignment: .bottom, backdrop: OverlayBackdrop(.blue, interaction: .dismiss),
        shadow: .init(radius: 4))
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(delay: .seconds(-1)), alignment: .top,
        debounce: .seconds(-2), presentationDefaults: defaults
    ).normalized

    let changedInteraction = ResolvedPresentation(
        container: configuration,
        item: .init(
            autoDismiss: .after(.seconds(-4)), backdropInteraction: .block, shadow: .disabled))
    let changedStyle = ResolvedPresentation(
        container: configuration,
        item: .init(animation: .animated(.linear), backdrop: OverlayBackdrop(.red)))
    let disabled = ResolvedPresentation(
        container: configuration, item: .init(backdrop: .disabled, backdropInteraction: .block))
    let missing = ResolvedPresentation(
        container: .init(layout: .stacking, queue: .oneByOne),
        item: .init(backdropInteraction: .block, backdropTransition: .scale))
    let linear = ResolvedPresentation(
        container: .init(
            layout: .vertical(), queue: .oneByOne, alignment: .leading,
            presentationDefaults: defaults),
        item: .init(alignment: .trailing, shadow: .disabled))

    #expect(configuration.queue == .multiple(delay: .zero))
    #expect(configuration.debounce == .zero)
    #expect(changedInteraction.backdrop?.identity == defaults.backdrop?.identity)
    #expect(changedInteraction.backdrop?.interaction == .block)
    #expect(changedInteraction.alignment == .bottom)
    #expect(changedInteraction.autoDismiss == .after(.zero))
    #expect(changedInteraction.animation == .disabled)
    #expect(changedInteraction.shadow == .disabled)
    if case .tap(let count) = changedInteraction.gesture.kind {
        #expect(count == 1)
    } else {
        Issue.record("Expected a tap gesture")
    }
    #expect(changedStyle.backdrop?.identity != defaults.backdrop?.identity)
    #expect(changedStyle.backdrop?.interaction == .dismiss)
    #expect(changedStyle.autoDismiss == .after(.seconds(3)))
    #expect(changedStyle.animation == .animated(.linear))
    #expect(changedStyle.shadow == .init(radius: 4))
    #expect(disabled.backdrop == nil)
    #expect(missing.backdrop == nil)
    #expect(linear.alignment == .leading)
    #expect(linear.backdrop == nil)
    #expect(linear.shadow == .disabled)
}

@MainActor @Test func eagerHostMountsOnlyAfterShowReturns() async throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let mount = host.mount
    let container = host.id
    let lane = try #require(controller.lanes[container])
    var phases: [OverlayEvent.Phase] = []
    var returned = false
    await confirmation { rendered in
        lane.host?.changed = { [weak controller, weak lane] in
            guard let controller, let lane else { return }
            for record in lane.records.values where record.handle.state == .scheduled {
                let token = record.handle.token
                controller.receive(
                    .init(mount: mount, presentationToken: token, phase: .mounted), in: container)
                controller.receive(
                    .init(mount: mount, presentationToken: token, phase: .presented), in: container)
                rendered()
            }
        }
        do {
            let cancelled = try controller.show(
                in: container, animated: false, onEvent: { phases.append($0.phase) },
                content: { Text("Cancel") })
            cancelled.dismiss(animated: false)
            let handle = try controller.show(
                in: container, animated: false,
                onEvent: {
                    #expect(returned)
                    phases.append($0.phase)
                },
                content: { Text("Mount") })
            #expect(phases == [.cancelledBeforeMount])
            returned = true
            let result = try await handle.waitUntilPresented()
            #expect(result == .presented)
            #expect(phases == [.cancelledBeforeMount, .mounted, .presented])
        } catch {
            Issue.record(error)
        }
    }
}

#if DEBUG
    @MainActor @Test func invalidConfigurationEmitsDebugDiagnostics() {
        var messages: [String] = []
        let capture: @MainActor @Sendable (String) -> Void = { messages.append($0) }
        OverlayLogger.$diagnosticHandler.withValue(capture) {
            let configuration = OverlayContainerConfiguration(
                layout: .stacking, queue: .oneByOne, alignment: .top,
                presentationDefaults: .init(alignment: .bottom)
            ).normalized
            _ = ResolvedPresentation(
                container: configuration, item: .init(backdropInteraction: .dismiss))
            _ = OverlayGesture.tap(count: 0)
            let gesture = OverlayGesture.longPress(minimumDuration: .seconds(-1))
            if case .longPress(let duration) = gesture.kind {
                #expect(duration == .zero)
            } else {
                Issue.record("Expected a long press gesture")
            }
            _ =
                OverlayContainerConfiguration(
                    layout: .horizontal(), queue: .oneByOne,
                    presentationDefaults: .init(alignment: .top, backdrop: .disabled)
                ).normalized
            let backdropConfiguration = OverlayContainerConfiguration(
                layout: .stacking, queue: .oneByOne,
                presentationDefaults: .init(backdrop: OverlayBackdrop(.blue, interaction: .dismiss))
            )
            _ = ResolvedPresentation(
                container: backdropConfiguration, item: .init(backdrop: .disabled))
        }
        #expect(messages.count == 5)
        #expect(messages.contains { $0.contains("long press was clamped") })
        #expect(messages.contains { $0.contains("Linear layouts") })
        #expect(messages.contains { $0.contains("presentationDefaults.alignment") })
        #expect(messages.contains { $0.contains("requires a backdrop") })
        #expect(messages.contains { $0.contains("tap count") })
    }
#endif

@MainActor @Test func dismissalFromMountedCallbackSuppressesPresented() async throws {
    let controller = OverlayController()
    var phases: [OverlayEvent.Phase] = []
    var handle: OverlayHandle?
    let host = TestHost(controller) { event in
        phases.append(event.phase)
        if event.phase == .mounted { handle?.dismiss(animated: false) }
    }
    let shown = try controller.show(in: host.id, animated: false) { Text("Dismiss on mount") }
    handle = shown
    host.present(shown)
    #expect(try await shown.waitUntilPresented() == .dismissedBeforePresentation)
    host.report(.removed, shown)
    #expect(phases == [.mounted, .removed(.dismissed)])
}

#if DEBUG
    @MainActor @Test func refreshingHostConfigurationDeduplicatesDiagnosticsAndCanvasChanges()
        throws
    {
        let controller = OverlayController()
        let id: OverlayContainerID = "canvas-style"
        var messages: [String] = []
        let capture: @MainActor @Sendable (String) -> Void = { messages.append($0) }
        try OverlayLogger.$diagnosticHandler.withValue(capture) {
            var configuration = OverlayContainerConfiguration(
                layout: .vertical(), queue: .multiple(),
                presentationDefaults: .init(alignment: .top))
            let host = TestHost(controller, id: id, configuration: configuration)
            let lane = try #require(controller.lanes[id])
            let revision = lane.configurationRevision
            for _ in 0..<30 {
                configuration.presentationDefaults.transition = .move(edge: .top)
                controller.updateConfiguration(configuration, in: id, mount: host.mount)
            }
            #expect(lane.configurationRevision == revision)
            #expect(messages.count == 1)
            #expect(lane.configuration.presentationDefaults.transition != nil)
            var callback: OverlayEvent.Phase?
            controller.updateHostHandler({ callback = $0.phase }, in: id, mount: host.mount)
            let entry = try controller.show(in: id) { Text("Refreshed callback") }
            host.report(.mounted, entry)
            #expect(callback == .mounted)

            configuration.contentInsets.bottom = 12
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            #expect(lane.configurationRevision != revision)
            #expect(messages.count == 1)

            configuration.presentationDefaults.alignment = nil
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            configuration.presentationDefaults.alignment = .top
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            #expect(messages.count == 2)

            configuration.sharedBackdrop = OverlayBackdrop(.blue, interaction: .block)
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            let colorRevision = lane.configurationRevision

            configuration.sharedBackdrop = OverlayBackdrop(.blue, interaction: .block)
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            #expect(lane.configurationRevision == colorRevision)

            configuration.sharedBackdrop = OverlayBackdrop(.red, interaction: .block)
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            let redRevision = lane.configurationRevision
            #expect(redRevision != colorRevision)

            configuration.sharedBackdrop = OverlayBackdrop(
                .red, interaction: .block, transition: .scale)
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            let transitionRevision = lane.configurationRevision
            #expect(transitionRevision != redRevision)

            configuration.sharedBackdrop = OverlayBackdrop(.thinMaterial, interaction: .block)
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            let materialRevision = lane.configurationRevision
            #expect(materialRevision != transitionRevision)

            configuration.sharedBackdrop = OverlayBackdrop(.thinMaterial, interaction: .block)
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            #expect(lane.configurationRevision == materialRevision)

            configuration.sharedBackdrop = OverlayBackdrop(.thickMaterial, interaction: .block)
            controller.updateConfiguration(configuration, in: id, mount: host.mount)
            #expect(lane.configurationRevision != materialRevision)
        }
    }
#endif

@MainActor @Test func backdropHandoffPrunesRetiredPaintsAndSkipsUnactivatedOrdinaryCard() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let lane = try #require(controller.lanes[host.id])
    func card(backdrop: OverlayBackdrop) -> OverlayRenderCard {
        OverlayRenderCard(
            controller.makeRecord(
                id: UUID(), in: lane, style: .init(backdrop: backdrop),
                animated: true, onEvent: nil, content: { AnyView(EmptyView()) }))
    }

    let first = card(backdrop: .init(.red))
    first.activated = true
    first.shellVisible = true
    first.contentVisible = true

    let second = card(backdrop: .init(.blue))
    let handoff = OverlayBackdropHandoff(
        from: OverlayBackdropPaint.ordinary([first]), to: second, previousOwner: first.id)
    handoff.revealDestination()

    // An ordinary incoming card that was never activated must not be retained as a live paint.
    let unactivated = card(backdrop: .init(.green))
    handoff.admitOrdinary(unactivated)
    let third = card(backdrop: .init(.orange))
    handoff.replace(to: third, from: unactivated.id)
    #expect(!handoff.layers.contains { $0.presentation == unactivated.id })

    // Retired paints from rapid replacements are pruned once no longer retained and faded out.
    handoff.animationRevision = UUID()
    handoff.revealDestination()
    let start = ContinuousClock.now
    handoff.pruneRetiredPaints(retaining: [third.id], now: start)
    #expect(handoff.layers.contains { $0.presentation == first.id })

    handoff.pruneRetiredPaints(retaining: [third.id], now: start.advanced(by: .milliseconds(350)))
    #expect(handoff.layers.map(\.presentation) == [third.id])
}

#if os(macOS)
    private final class FocusTestPanel: NSPanel {
        override var canBecomeKey: Bool { false }
    }

    @MainActor @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func nativeWindowFocusDefersForNonKeyPanelsAndClearsOnDetach(usesKeyWindow: Bool) async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        let window: NSWindow
        if usesKeyWindow {
            window = NSWindow(
                contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        } else {
            window = FocusTestPanel(
                contentRect: frame, styleMask: [.titled, .nonactivatingPanel], backing: .buffered,
                defer: false)
        }
        window.isReleasedWhenClosed = false
        let (reports, emit) = AsyncStream<OverlayWindowFocus.Status?>.makeStream()
        let focus = OverlayWindowFocus.FocusView { emit.yield($0) }
        defer {
            emit.finish()
            window.close()
        }
        let content = try #require(window.contentView)
        content.addSubview(focus)
        var iterator = reports.makeAsyncIterator()
        let attached = try #require(await iterator.next())
        #expect((attached != nil) == usesKeyWindow)
        #expect(!window.isKeyWindow)
        focus.removeFromSuperview()
        let detached = try #require(await iterator.next())
        #expect(detached == nil)
    }
#endif
