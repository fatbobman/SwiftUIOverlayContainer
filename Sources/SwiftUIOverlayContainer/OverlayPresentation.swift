import Foundation
public import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

@MainActor extension View {
    public func overlayPresentation<Content: View>(
        isPresented: Binding<Bool>, in container: OverlayContainerID,
        presentation: OverlayPresentationConfiguration = .init(), animated: Bool = true,
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) -> some View {
        modifier(
            OverlayBindingModifier(
                container: container, configuration: presentation, animated: animated,
                onEvent: onEvent,
                read: {
                    guard isPresented.wrappedValue else { return nil }
                    return OverlayBindingRequest(key: true, content: { AnyView(content()) })
                },
                reset: { _ in
                    if isPresented.wrappedValue { isPresented.wrappedValue = false }
                }))
    }

    public func overlayPresentation<Item: Identifiable, Content: View>(
        item: Binding<Item?>, in container: OverlayContainerID,
        presentation: OverlayPresentationConfiguration = .init(), animated: Bool = true,
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor (Item) -> Content
    ) -> some View {
        modifier(
            OverlayBindingModifier(
                container: container, configuration: presentation, animated: animated,
                onEvent: onEvent,
                read: {
                    guard let value = item.wrappedValue else { return nil }
                    return OverlayBindingRequest(
                        key: AnyHashable(value.id), content: { AnyView(content(value)) })
                },
                reset: { key in
                    if let value = item.wrappedValue, AnyHashable(value.id) == key {
                        item.wrappedValue = nil
                    }
                }))
    }
}

/// Supplies the identity and latest content of a bound presentation.
struct OverlayBindingRequest {
    let key: AnyHashable
    let content: @MainActor () -> AnyView
}

/// Carries one binding change and its animation choice across delayed admission.
final class OverlayBindingIntent {
    let key: AnyHashable?
    let container: OverlayContainerID
    private(set) weak var controller: OverlayController?
    var animatedByDefault: Bool
    private var disablesAnimations: Bool?
    var isRetired = false

    init(
        key: AnyHashable?, container: OverlayContainerID, controller: OverlayController,
        animated: Bool, awaitsTransaction: Bool
    ) {
        self.key = key
        self.container = container
        self.controller = controller
        self.animatedByDefault = animated
        self.disablesAnimations = awaitsTransaction ? nil : false
    }

    var animated: Bool { animatedByDefault && disablesAnimations != true }
    var awaitsTransaction: Bool { disablesAnimations == nil }

    @discardableResult
    func sample(disablesAnimations: Bool) -> Bool {
        guard awaitsTransaction, !isRetired else { return false }
        self.disablesAnimations = disablesAnimations
        return true
    }
}

/// Samples the source transaction even when the modified content is static.
private struct OverlayBindingTransactionReader {
    let intent: OverlayBindingIntent?
    let source: OverlayBindingSource?
    // A changed revision asks SwiftUI to update the native view on reappearance.
    let revision: Bool

    func sample(_ transaction: Transaction) {
        // Repeated native updates cannot resample a settled intent.
        if intent?.sample(disablesAnimations: transaction.disablesAnimations) == true {
            source?.schedulePendingUpdate()
        }
    }
}

#if os(macOS)
    extension OverlayBindingTransactionReader: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { NSView() }

        func updateNSView(_ view: NSView, context: Context) {
            sample(context.transaction)
        }
    }
#else
    extension OverlayBindingTransactionReader: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView { UIView() }

        func updateUIView(_ view: UIView, context: Context) {
            sample(context.transaction)
        }
    }
#endif

/// Reads a SwiftUI binding and stages its latest intent for the controller.
private struct OverlayBindingModifier: ViewModifier {
    @Environment(\.injectedOverlayController) private var injectedController
    @State private var source: OverlayBindingSource?
    @State private var readerRevision = false
    let container: OverlayContainerID
    let configuration: OverlayPresentationConfiguration
    let animated: Bool
    let onEvent: OverlayEventHandler?
    let read: @MainActor () -> OverlayBindingRequest?
    let reset: @MainActor (AnyHashable) -> Void

    func body(content: Content) -> some View {
        // Read the bound value during rendering even when its ID has not changed.
        let key = read()?.key
        let revision = readerRevision
        let intent: OverlayBindingIntent?
        if let source, let controller = injectedController ?? source.fallbackController {
            _ = controller.hasHost(in: container)
            intent = stageUpdate(for: source, controller: controller, key: key)
        } else {
            intent = nil
        }
        return
            content
            .background {
                OverlayBindingTransactionReader(intent: intent, source: source, revision: revision)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onAppear {
                let source: OverlayBindingSource
                if let retained = self.source {
                    source = retained
                } else {
                    source = OverlayBindingSource()
                    self.source = source
                }
                if source.appear(
                    controller: injectedController ?? source.fallbackController,
                    container: container, configuration: configuration, animated: animated,
                    onEvent: onEvent, read: read, reset: reset)
                {
                    // Refresh the reader if a retained render is still waiting for a sample.
                    readerRevision.toggle()
                }
            }
            .onDisappear { source?.disappear() }
    }

    private func stageUpdate(
        for source: OverlayBindingSource, controller: OverlayController, key: AnyHashable?
    ) -> OverlayBindingIntent {
        let intent = source.intent(
            for: key, in: container, controller: controller, animated: animated)
        source.stage(
            controller: controller, intent: intent, configuration: configuration,
            onEvent: onEvent, read: read, reset: reset)
        return intent
    }
}

/// Keeps one declarative source bound to its presentation and controller identities.
final class OverlayBindingSource {
    private struct Tracked {
        let handle: OverlayHandle
        let key: AnyHashable
    }

    private var tracked: Tracked?
    private weak var controller: OverlayController?
    private var latestIntent: OverlayBindingIntent?
    private let events = OverlayEventReference()
    private(set) weak var fallbackController = OverlaySharedStorage.current
    private var read: (@MainActor () -> OverlayBindingRequest?)?
    private var reset: (@MainActor (AnyHashable) -> Void)?
    var isMounted = false
    private var pendingUpdate: (intent: OverlayBindingIntent, apply: @MainActor () -> Void)?
    private var scheduled = false

    /// Stages the live value and reports whether a retained intent needs a reader update.
    func appear(
        controller: OverlayController?, container: OverlayContainerID,
        configuration: OverlayPresentationConfiguration, animated: Bool,
        onEvent: OverlayEventHandler?, read: @escaping @MainActor () -> OverlayBindingRequest?,
        reset: @escaping @MainActor (AnyHashable) -> Void
    ) -> Bool {
        isMounted = true
        guard let controller else { return false }
        // An appearance-only intent has no render transaction to sample.
        let intent = intent(
            for: read()?.key, in: container, controller: controller, animated: animated,
            awaitsTransactionOnCreation: false)
        stage(
            controller: controller, intent: intent, configuration: configuration,
            onEvent: onEvent, read: read, reset: reset)
        return intent.awaitsTransaction
    }

    func disappear() {
        isMounted = false
        pendingUpdate = nil
    }

    func intent(
        for key: AnyHashable?, in container: OverlayContainerID, controller: OverlayController,
        animated: Bool, awaitsTransactionOnCreation: Bool = true
    ) -> OverlayBindingIntent {
        if let latestIntent, latestIntent.key == key, latestIntent.container == container,
            latestIntent.controller === controller, !latestIntent.isRetired
        {
            latestIntent.animatedByDefault = animated
            return latestIntent
        }
        // Initial values and address-only changes use the modifier default.
        let changedKey = latestIntent.map { $0.key != key || $0.isRetired } ?? false
        let intent = OverlayBindingIntent(
            key: key, container: container, controller: controller, animated: animated,
            awaitsTransaction: awaitsTransactionOnCreation && changedKey)
        latestIntent = intent
        return intent
    }

    func stage(
        controller: OverlayController, intent: OverlayBindingIntent,
        configuration: OverlayPresentationConfiguration,
        onEvent: OverlayEventHandler?, read: @escaping @MainActor () -> OverlayBindingRequest?,
        reset: @escaping @MainActor (AnyHashable) -> Void
    ) {
        guard isMounted || tracked != nil else { return }
        events.handler = onEvent
        // SwiftUI can evaluate a retained modifier without dispatching a subsequent
        // onChange or view task. Stage its latest inputs during evaluation and
        // reconcile them after the render has returned to the main actor.
        pendingUpdate = (
            intent,
            { [weak self, weak controller] in
                guard let self, let controller, self.isMounted || self.tracked != nil else {
                    return
                }
                self.update(
                    controller: controller, intent: intent, configuration: configuration,
                    read: read, reset: reset)
            }
        )
        schedulePendingUpdate()
    }

    func schedulePendingUpdate() {
        guard !scheduled, pendingUpdate != nil else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.flushPendingUpdate()
        }
    }

    func flushPendingUpdate() {
        guard let latest = pendingUpdate else { return }
        // A visible source must wait for its native child to supply the transaction.
        // Detached sources still reconcile old records via their live binding.
        guard !isMounted || !latest.intent.awaitsTransaction else { return }
        pendingUpdate = nil
        latest.apply()
    }

    private func update(
        controller: OverlayController, intent: OverlayBindingIntent,
        configuration: OverlayPresentationConfiguration,
        read: @escaping @MainActor () -> OverlayBindingRequest?,
        reset: @escaping @MainActor (AnyHashable) -> Void
    ) {
        let request = read()
        guard latestIntent === intent, !intent.isRetired, request?.key == intent.key else { return }
        self.read = read
        self.reset = reset
        let container = intent.container
        let animated = intent.animated

        if let request, self.controller === controller,
            let tracked, tracked.handle.containerID == container, tracked.key == request.key,
            let record = controller.lanes[container]?.records[tracked.handle.token],
            record.removalReason == nil
        {
            record.content = request.content
            record.contentRevision = UUID()
            if let lane = controller.lanes[container] { controller.notifyHost(lane) }
            return
        }

        // Forget the old identity before asking the controller to withdraw it.
        // Its reset must not write to the source now used by the new intent.
        revokeCurrent(animated: animated)
        self.controller = controller
        guard isMounted, controller.hasHost(in: container) else { return }
        // A synchronous withdrawal callback can set a new value before SwiftUI
        // delivers its transaction. Leave that value for the next sampled update.
        guard latestIntent === intent, let latest = read(), latest.key == intent.key else {
            return
        }
        do {
            try controller.submitPresentation(
                in: container, configuration: configuration, animated: animated,
                onEvent: nil, content: latest.content,
                prepare: { record in
                    record.eventReference = events
                    let token = record.handle.token
                    tracked = Tracked(handle: record.handle, key: latest.key)
                    record.resetBinding = { [self] in
                        guard tracked?.handle.token == token else { return }
                        tracked = nil
                        // A setter can reopen this same key before SwiftUI renders the reset.
                        if let latestIntent, latestIntent.key == latest.key,
                            latestIntent.container == intent.container,
                            latestIntent.controller === intent.controller
                        {
                            latestIntent.isRetired = true
                        }
                        self.reset?(latest.key)
                    }
                    let refresh: @MainActor () -> Bool = { [self, weak record] in
                        guard tracked?.handle.token == token, let request = self.read?(),
                            request.key == latest.key, let record
                        else { return false }
                        record.content = request.content
                        record.contentRevision = UUID()
                        return true
                    }
                    record.refreshAdmission = refresh
                    record.reconcileBinding = { [self] in
                        // The controller calls this before reconnecting its canvas.
                        if tracked?.handle.token == token, !refresh() {
                            revokeCurrent(animated: false)
                        }
                    }
                }
            )
        } catch .containerUnavailable {
            // A still-mounted source will re-evaluate on the next registration.
        } catch {
            OverlayLogger.debug("Declarative request could not be admitted: \(error)")
        }
    }

    private func revokeCurrent(animated: Bool) {
        let prior = tracked
        tracked = nil
        prior?.handle.dismiss(animated: animated)
    }
}
