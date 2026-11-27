import Foundation
import SwiftUI

/// Identifies one attachment so late render callbacks cannot affect a later mount.
nonisolated struct OverlayMount: Equatable, Sendable {
    let registrationID: UUID
    let generation = UUID()
}

/// Reports a render milestone for a presentation in a specific mount.
nonisolated struct OverlayHostSignal: Sendable {
    enum Phase: Sendable {
        case mounted, presented, removed, restored
    }

    let mount: OverlayMount
    let presentationToken: UUID
    let phase: Phase
}

/// Connects a registered canvas to its logical container and scene activity.
struct OverlayHost {
    let mount: OverlayMount
    var scenePhase: ScenePhase
    var onEvent: OverlayEventHandler?
    var changed: @MainActor () -> Void
    // A synchronous visual purge does not emit lifecycle signals.
    var clear: @MainActor (Set<UUID>) -> Void
    var removeImmediately: @MainActor (UUID, OverlayMotion, ResolvedPresentation) -> Bool = {
        _, _, _ in false
    }
}

/// Selects ordinary card motion or a dedicated replacement transition.
enum OverlayMotion {
    case ordinary(animated: Bool)
    case replacement(OverlayReplacementTransition)
}

/// Holds the latest event handler for a retained declarative source.
final class OverlayEventReference {
    var handler: OverlayEventHandler?
}

/// Stores the render inputs, binding hooks, and lifecycle state for one presentation.
final class OverlayRecord {
    let handle: OverlayHandle
    var content: @MainActor () -> AnyView
    let style: ResolvedPresentation
    var onEvent: OverlayEventHandler?
    var eventReference: OverlayEventReference?
    var currentOnEvent: OverlayEventHandler? {
        if let eventReference { return eventReference.handler }
        return onEvent
    }
    var resetBinding: (@MainActor () -> Void)?
    var reconcileBinding: (@MainActor () -> Void)?
    var refreshAdmission: (@MainActor () -> Bool)?
    var contentRevision = UUID()
    var slotID: UUID?
    var mountedIn: OverlayMount?
    var entrance: OverlayMotion
    var exit: OverlayMotion?
    var removalReason: OverlayHandle.RemovalReason?
    var frozenIndex: Int?
    var reading: OverlayCountdown?

    init(
        handle: OverlayHandle,
        content: @escaping @MainActor () -> AnyView,
        style: ResolvedPresentation,
        animated: Bool,
        onEvent: OverlayEventHandler?
    ) {
        self.handle = handle
        self.content = content
        self.style = style
        self.entrance = .ordinary(animated: animated)
        self.onEvent = onEvent
    }
}

/// Keeps capacity assigned until the owner and all departing cards have left.
struct OverlaySlot: Identifiable {
    let id = UUID()
    var owner: UUID?
    var departing: [UUID] = []
}

/// Stores the queue and slot state of one controller address across host attachments.
final class OverlayLane {
    let id: OverlayContainerID
    var configuration: OverlayContainerConfiguration
    var configurationRevision = UUID()
    var configurationDiagnostics: [String]
    var host: OverlayHost?
    var pendingHostUpdate: OverlayMount?
    var tearingDown = false
    var publishedAddress: AddressState?

    struct AddressState: Equatable {
        let mount: OverlayMount?
        let snapshot: OverlaySnapshot
    }
    var records: [UUID: OverlayRecord] = [:]
    var identifiers: [UUID: UUID] = [:]
    var slots: [OverlaySlot] = []
    var waiting: [UUID] = []
    var debounceCandidate: UUID?
    var debounceCountdown: OverlayCountdown?
    var refillCountdown: OverlayCountdown?

    var pendingAdmissions: [UUID] {
        waiting + (debounceCandidate.map { [$0] } ?? [])
    }

    var visible: [OverlayRecord] {
        let ordered = configuration.displayOrder == .newestFirst ? Array(slots.reversed()) : slots
        return ordered.compactMap { $0.owner.flatMap { records[$0] } }
    }

    var hasCapacity: Bool {
        switch configuration.queue {
        case .oneByOne, .oneByOneWaitFinish:
            return slots.isEmpty
        case .multiple(let maxVisible, _):
            return maxVisible.map { UInt(slots.count) < $0 } ?? true
        }
    }

    var isActive: Bool { host?.scenePhase == .active }

    init(id: OverlayContainerID, configuration: OverlayContainerConfiguration, host: OverlayHost) {
        self.id = id
        var diagnostics: [String] = []
        self.configuration = configuration.normalized(diagnostics: &diagnostics)
        self.configurationDiagnostics = diagnostics
        self.host = host
    }

    @discardableResult
    func appendSlot(for record: OverlayRecord) -> UUID {
        let slot = OverlaySlot(owner: record.handle.token)
        record.slotID = slot.id
        slots.append(slot)
        return slot.id
    }

    func removeFromSlot(_ record: OverlayRecord) {
        guard let index = slots.firstIndex(where: { $0.id == record.slotID }) else { return }
        let token = record.handle.token
        if slots[index].owner == token { slots[index].owner = nil }
        slots[index].departing.removeAll { $0 == token }
        if slots[index].owner == nil && slots[index].departing.isEmpty {
            slots.remove(at: index)
        }
    }
}
