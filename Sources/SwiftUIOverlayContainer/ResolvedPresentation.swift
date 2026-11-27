import SwiftUI
import os

enum OverlayLogger {
    private static let logger = Logger(
        subsystem: "SwiftUIOverlayContainer", category: "Configuration")

    #if DEBUG
        @TaskLocal static var diagnosticHandler: (@MainActor @Sendable (String) -> Void)?
    #endif

    static func debug(_ message: String) {
        #if DEBUG
            diagnosticHandler?(message)
            logger.debug("\(message, privacy: .public)")
        #endif
    }

    static func clamp(_ duration: Duration, field: String) -> Duration {
        if duration >= .zero { return duration }
        debug("\(field) was clamped to zero")
        return .zero
    }
}

/// Provides the paint, hit policy, and transition for an enabled backdrop.
struct ResolvedBackdrop {
    let content: @MainActor () -> AnyView
    let identity: AnyHashable
    let interaction: OverlayBackdropInteraction
    let transition: AnyTransition

    init?(
        _ backdrop: OverlayBackdrop?,
        interaction: OverlayBackdropInteraction? = nil,
        transition: AnyTransition? = nil
    ) {
        guard let backdrop, let content = backdrop.content else { return nil }
        self.content = content
        self.identity = backdrop.identity
        self.interaction = interaction ?? backdrop.interaction ?? .passThrough
        self.transition = transition ?? backdrop.transition ?? .opacity
    }
}

/// Captures presentation defaults and explicit overrides at admission time.
struct ResolvedPresentation {
    let transition: AnyTransition
    let autoDismiss: OverlayAutoDismiss
    let animation: OverlayAnimation
    let gesture: OverlayGesture
    let alignment: Alignment
    let alignmentOverride: Alignment?
    let backdrop: ResolvedBackdrop?
    let shadow: OverlayShadow

    init(container: OverlayContainerConfiguration, item: OverlayPresentationConfiguration) {
        let defaults = container.presentationDefaults
        self.transition = item.transition ?? defaults.transition ?? .identity
        switch item.autoDismiss ?? defaults.autoDismiss ?? .disabled {
        case .disabled:
            self.autoDismiss = .disabled
        case .after(let duration):
            self.autoDismiss = .after(OverlayLogger.clamp(duration, field: "auto dismiss"))
        }
        self.animation = item.animation ?? defaults.animation ?? .animated(.default)
        self.gesture = item.dismissGesture ?? defaults.dismissGesture ?? .disabled
        self.shadow = item.shadow ?? defaults.shadow ?? .disabled
        switch container.layout {
        case .stacking:
            let alignmentOverride = item.alignment ?? defaults.alignment
            self.alignmentOverride = alignmentOverride
            self.alignment = alignmentOverride ?? container.canvasAlignment
            let backdrop = item.backdrop ?? defaults.backdrop
            let hasItemFields = item.backdropInteraction != nil || item.backdropTransition != nil
            let hasDefaultFields =
                defaults.backdropInteraction != nil || defaults.backdropTransition != nil
            if backdrop?.content == nil, hasItemFields || (item.backdrop == nil && hasDefaultFields)
            {
                OverlayLogger.debug("Backdrop interaction or transition requires a backdrop")
            }
            self.backdrop = ResolvedBackdrop(
                backdrop,
                interaction: item.backdropInteraction ?? item.backdrop?.interaction
                    ?? defaults.backdropInteraction ?? defaults.backdrop?.interaction,
                transition: item.backdropTransition ?? item.backdrop?.transition
                    ?? defaults.backdropTransition ?? defaults.backdrop?.transition
            )
        case .vertical, .horizontal:
            if item.alignment != nil || item.backdrop != nil || item.backdropInteraction != nil
                || item.backdropTransition != nil
            {
                OverlayLogger.debug(
                    "Linear layouts use the container alignment and shared backdrop")
            }
            self.alignment = container.canvasAlignment
            self.alignmentOverride = nil
            self.backdrop = nil
        }
    }
}

extension OverlayContainerConfiguration {
    var normalized: Self {
        var diagnostics: [String] = []
        return normalized(diagnostics: &diagnostics)
    }

    func normalized(
        preservingPolicyOf previousQueue: OverlayQueue? = nil, diagnostics previous: inout [String]
    ) -> Self {
        var configuration = self
        var diagnostics: [String] = []
        if let debounce, debounce < .zero {
            configuration.debounce = .zero
            diagnostics.append("debounce was clamped to zero")
        }
        if queue.refillDelay < .zero {
            switch queue {
            case .oneByOne: break
            case .oneByOneWaitFinish: configuration.queue = .oneByOneWaitFinish(delay: .zero)
            case .multiple(let maxVisible, _):
                configuration.queue = .multiple(maxVisible: maxVisible, delay: .zero)
            }
            diagnostics.append("refill was clamped to zero")
        }
        if let previousQueue, !queue.matchesPolicy(of: previousQueue) {
            configuration.queue = previousQueue
            diagnostics.append("A registered container cannot change its queue policy")
        }

        let defaults = presentationDefaults
        switch layout {
        case .stacking:
            if alignment != nil && defaults.alignment != nil {
                diagnostics.append(
                    "Stacking uses presentationDefaults.alignment over container alignment")
            }
            if sharedBackdrop != nil {
                diagnostics.append("Stacking uses presentationDefaults.backdrop")
            }
        case .vertical, .horizontal:
            if defaults.alignment != nil || defaults.backdrop != nil
                || defaults.backdropInteraction != nil || defaults.backdropTransition != nil
            {
                diagnostics.append("Linear layouts use the container alignment and shared backdrop")
            }
        }
        for message in diagnostics where !previous.contains(message) {
            OverlayLogger.debug(message)
        }
        previous = diagnostics
        return configuration
    }

    func hasSameCanvas(as other: Self) -> Bool {
        guard layout == other.layout, queue == other.queue,
            canvasAlignment == other.canvasAlignment, displayOrder == other.displayOrder,
            contentInsets == other.contentInsets, clipsToBounds == other.clipsToBounds,
            contentIgnoresSafeArea == other.contentIgnoresSafeArea,
            backdropIgnoresSafeArea == other.backdropIgnoresSafeArea
        else { return false }

        if layout == .stacking { return true }
        let left = sharedBackdrop.flatMap { ResolvedBackdrop($0) }
        let right = other.sharedBackdrop.flatMap { ResolvedBackdrop($0) }
        guard let left, let right else { return left == nil && right == nil }
        // AnyTransition is opaque. Treat an explicit change as possible so the
        // live shared backdrop always receives the caller's latest transition.
        return left.identity == right.identity && left.interaction == right.interaction
            && sharedBackdrop?.transition == nil && other.sharedBackdrop?.transition == nil
    }
}
