public import SwiftUI

nonisolated private struct OverlayControllerKey: EnvironmentKey {
    static let defaultValue: OverlayController? = nil
}

nonisolated extension EnvironmentValues {
    public var overlayController: OverlayController {
        injectedOverlayController ?? OverlaySharedStorage.current
    }
}

nonisolated extension EnvironmentValues {
    var injectedOverlayController: OverlayController? {
        get { self[OverlayControllerKey.self] }
        set { self[OverlayControllerKey.self] = newValue }
    }
}

/// Dismisses the specific presentation that supplied this environment action.
nonisolated public struct DismissOverlayAction: Sendable {
    private let perform: @MainActor @Sendable (Bool) -> Void

    init(_ perform: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.perform = perform
    }

    @MainActor public func callAsFunction(animated: Bool = true) {
        perform(animated)
    }
}

nonisolated private struct OverlayContextKey: EnvironmentKey {
    static let defaultValue: OverlayContext? = nil
}

nonisolated private struct DismissOverlayKey: EnvironmentKey {
    static let defaultValue = DismissOverlayAction { _ in }
}

nonisolated extension EnvironmentValues {
    public var overlayContext: OverlayContext? { self[OverlayContextKey.self] }
    public var dismissOverlay: DismissOverlayAction { self[DismissOverlayKey.self] }
}

nonisolated extension EnvironmentValues {
    var presentationContext: OverlayContext? {
        get { self[OverlayContextKey.self] }
        set { self[OverlayContextKey.self] = newValue }
    }

    var presentationDismiss: DismissOverlayAction {
        get { self[DismissOverlayKey.self] }
        set { self[DismissOverlayKey.self] = newValue }
    }
}
