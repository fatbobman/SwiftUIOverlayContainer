public import Foundation
public import Observation
public import SwiftUI

/// Identifies one accepted presentation, including its state and completion receipts.
@Observable @MainActor public final class OverlayHandle {
    nonisolated public enum State: Sendable, Equatable {
        case debouncing, queued, scheduled, presenting, presented, dismissing
        case finished(FinishResult)
    }
    nonisolated public enum PresentationResult: Sendable, Equatable {
        case presented, cancelledBeforeMount, supersededByDebounce, replacedBeforeMount
        case dismissedBeforePresentation, replacedBeforePresentation, invalidatedBeforePresentation
    }
    nonisolated public enum FinishResult: Sendable, Equatable {
        case cancelledBeforeMount, supersededByDebounce, replacedBeforeMount, invalidatedBeforeMount
        case removed(RemovalReason)
    }
    nonisolated public enum RemovalReason: Sendable, Equatable {
        case dismissed, replaced, invalidated
    }

    nonisolated public let id: UUID
    public var state: State {
        access(keyPath: \.state)
        return currentState
    }

    @ObservationIgnored private(set) var currentState: State

    func updateState(_ state: State) {
        guard currentState != state else { return }
        currentState = state
        controller?.observeStateChange(of: self)
    }

    func publishStateChange() {
        withMutation(keyPath: \.state) {}
    }

    @ObservationIgnored let token = UUID()
    @ObservationIgnored let containerID: OverlayContainerID
    @ObservationIgnored weak var controller: OverlayController?
    @ObservationIgnored let presentationReceipt = OverlayReceipt<PresentationResult>()
    @ObservationIgnored let finishReceipt = OverlayReceipt<FinishResult>()

    init(id: UUID, containerID: OverlayContainerID, controller: OverlayController) {
        self.id = id
        self.containerID = containerID
        self.controller = controller
        self.currentState = .scheduled
    }

    public func dismiss(animated: Bool = true) {
        controller?.dismiss(self, animated: animated)
    }

    public func waitUntilPresented() async throws -> PresentationResult {
        try await presentationReceipt.wait()
    }

    public func waitUntilFinished() async throws -> FinishResult {
        try await finishReceipt.wait()
    }
    @discardableResult
    public func replace<Content: View>(
        id: UUID = UUID(), includingQueued: Bool = false,
        transition: OverlayReplacementTransition = .crossfade,
        presentation: OverlayPresentationConfiguration = .init(),
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) throws(OverlayRequestError) -> OverlayHandle {
        guard let controller else { throw .containerUnavailable }
        return try controller.replace(
            self, id: id, includingQueued: includingQueued, transition: transition,
            presentation: presentation, onEvent: onEvent, content: { AnyView(content()) })
    }
}
