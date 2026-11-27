import Foundation
import SwiftUI
import SwiftUIOverlayContainer
import Testing

nonisolated func readLifecycle(_ event: OverlayEvent, _ snapshot: OverlaySnapshot) -> Bool {
    event.containerID == "consumer" && event.phase == .presented
        && snapshot.presented.first?.state == .presented
        && snapshot.isMounted && snapshot.isActive
}

@Test func publicValues() {
    let id: OverlayContainerID = "consumer"
    let selection: OverlayContainerSelection = [id]
    #expect(selection == .containers([OverlayContainerID("consumer")]))
    #expect(OverlayQueue.multiple() == .multiple(maxVisible: nil, delay: .milliseconds(500)))
    let context = OverlayContext(
        containerID: id, id: UUID(), index: 0, layout: .stacking, queue: .oneByOne,
        containerFrame: .zero
    )
    #expect(context.containerID.rawValue == "consumer")

    let layouts: [OverlayLayout] = [
        .stacking,
        .vertical(alignment: .leading, spacing: -8),
        .horizontal(alignment: .top, spacing: 12),
    ]
    #expect(layouts[0] == .stacking)
    #expect(layouts[1] != layouts[2])
    #expect(OverlaySafeArea() == OverlaySafeArea(.all, edges: .all))
    #expect(OverlayShadow(radius: 6) != .disabled)
    #expect(OverlayAnimation.disabled != .animated(.default))
    #expect(OverlayBackdropInteraction.dismiss != .block)
}

@MainActor @Test func publicLayoutAndInteractionConfigurationsCompileAcrossModules() {
    let presentation = OverlayPresentationConfiguration(
        transition: .move(edge: .top).combined(with: .opacity),
        autoDismiss: .after(.seconds(3)),
        animation: .animated(.easeInOut(duration: 0.2)),
        dismissGesture: .custom(TapGesture(count: 2)),
        alignment: .bottom,
        backdrop: OverlayBackdrop(.thinMaterial, interaction: .dismiss, transition: .opacity),
        backdropInteraction: .block,
        backdropTransition: .identity,
        shadow: OverlayShadow(color: .black, radius: 6, x: 0, y: 2)
    )
    var configuration = OverlayContainerConfiguration(
        layout: .vertical(alignment: .leading, spacing: 8),
        queue: .multiple(maxVisible: 2, delay: .milliseconds(250)),
        alignment: .bottomLeading,
        displayOrder: .oldestFirst,
        debounce: .milliseconds(100),
        presentationDefaults: presentation,
        sharedBackdrop: OverlayBackdrop(.clear, interaction: .block),
        contentInsets: EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12),
        clipsToBounds: true,
        contentIgnoresSafeArea: OverlaySafeArea(.container, edges: .bottom),
        backdropIgnoresSafeArea: OverlaySafeArea()
    )
    configuration.presentationDefaults.dismissGesture = .tap
    configuration.presentationDefaults.dismissGesture = .tap(count: 2)
    configuration.presentationDefaults.dismissGesture = .longPress
    configuration.presentationDefaults.dismissGesture = .longPress(minimumDuration: .seconds(1))
    configuration.presentationDefaults.dismissGesture = .drag(.leading)
    configuration.presentationDefaults.dismissGesture = .disabled
    #expect(configuration.clipsToBounds)
    #expect(configuration.displayOrder == .oldestFirst)
}

@MainActor
private func submitFromReducer(_ controller: OverlayController) throws(OverlayRequestError)
    -> OverlayHandle
{
    try controller.show(in: "consumer") { Text("Toast") }
}

nonisolated func readID(_ handle: OverlayHandle) -> UUID {
    handle.id
}

@MainActor @Test func commandFailsBeforeHostRegistration() {
    #expect(throws: OverlayRequestError.containerUnavailable) {
        try submitFromReducer(OverlayController())
    }
}

nonisolated func readEnvironment(
    _ environment: EnvironmentValues
) -> (OverlayController, OverlayContext?, DismissOverlayAction) {
    (environment.overlayController, environment.overlayContext, environment.dismissOverlay)
}

@MainActor @Test func defaultEnvironmentIsReadableAndHasNoPresentation() {
    let (controller, context, dismiss) = readEnvironment(EnvironmentValues())
    #expect(controller === OverlayController.shared)
    #expect(context == nil)
    dismiss(animated: false)
}
