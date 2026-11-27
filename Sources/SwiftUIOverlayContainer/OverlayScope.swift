public import SwiftUI

@MainActor extension View {
    public func overlayContainerScope() -> some View {
        OverlayOwnedScope(content: self)
    }

    public func overlayContainerScope(_ controller: OverlayController) -> some View {
        environment(\.injectedOverlayController, controller)
    }
}

private struct OverlayOwnedScope<Content: View>: View {
    let content: Content

    var body: some View {
        // The stateful child is created inside each WindowGroup's content.
        OverlayScopeStorage(content: content)
    }
}

/// Creates an independent controller inside the retained identity of a window scope.
private struct OverlayScopeStorage<Content: View>: View {
    let content: Content
    @State private var controller: OverlayController?

    var body: some View {
        // Keep the content at the same structural position once its scope exists.
        if let controller {
            content.environment(\.injectedOverlayController, controller)
        } else {
            Color.clear
                .allowsHitTesting(false)
                .onAppear {
                    if controller == nil { controller = OverlayController() }
                }
        }
    }
}
