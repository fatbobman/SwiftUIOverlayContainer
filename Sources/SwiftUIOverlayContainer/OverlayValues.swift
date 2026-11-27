public import Foundation
public import SwiftUI

/// Names one container within an overlay controller.
nonisolated public struct OverlayContainerID: Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(value) }
}

/// Reports a presentation milestone with the presentation ID and container address.
nonisolated public struct OverlayEvent: Sendable, Equatable {
    public let id: UUID
    public let containerID: OverlayContainerID
    public let phase: Phase

    nonisolated public enum Phase: Sendable, Equatable {
        case mounted, presented
        case cancelledBeforeMount, supersededByDebounce, replacedBeforeMount, invalidatedBeforeMount
        case removed(OverlayHandle.RemovalReason)
    }
}

public typealias OverlayEventHandler = @MainActor (OverlayEvent) -> Void

/// Controls the two cards during an explicit slot handoff.
nonisolated public enum OverlayReplacementTransition: Sendable, Equatable, Hashable {
    case crossfade, fadeIn, fadeOut, identity
}
/// Describes why a presentation request could not be accepted.
nonisolated public enum OverlayRequestError: Error, Sendable, Equatable {
    case containerUnavailable, containerInactive
    case idInUse(UUID)
    case presentationQueued, presentationUnavailable
}

/// Chooses stacking or an axis along which the occupied slots are arranged.
nonisolated public enum OverlayLayout: Sendable, Equatable {
    case stacking
    case vertical(alignment: HorizontalAlignment = .center, spacing: CGFloat = 10)
    case horizontal(alignment: VerticalAlignment = .center, spacing: CGFloat = 10)
}
/// Defines when a waiting presentation can occupy a slot.
nonisolated public enum OverlayQueue: Sendable, Equatable, Hashable {
    case oneByOne
    case oneByOneWaitFinish(delay: Duration = .milliseconds(500))
    case multiple(maxVisible: UInt? = nil, delay: Duration = .milliseconds(500))
}
/// Chooses which presentation becomes index zero.
nonisolated public enum OverlayDisplayOrder: Sendable, Equatable, Hashable {
    case newestFirst, oldestFirst
}
/// Sets the reading budget after a presentation finishes entering.
nonisolated public enum OverlayAutoDismiss: Sendable, Equatable, Hashable {
    case disabled
    case after(Duration)
}
/// Controls whether the ordinary card transition is animated.
nonisolated public enum OverlayAnimation: Sendable, Equatable {
    case disabled
    case animated(Animation)
}
/// Specifies how the backdrop responds to input outside the card.
nonisolated public enum OverlayBackdropInteraction: Sendable, Equatable, Hashable {
    case passThrough, block, dismiss
}
/// Describes an optional shadow applied to a composited card.
nonisolated public struct OverlayShadow: Sendable, Equatable {
    enum Style: Sendable, Equatable {
        case disabled
        case radius(CGFloat)
        case custom(Color, CGFloat, CGFloat, CGFloat)
    }

    let style: Style

    private init(style: Style) {
        self.style = style
    }

    public init(radius: CGFloat) {
        self.init(style: .radius(radius))
    }

    public init(color: Color, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) {
        self.init(style: .custom(color, radius, x, y))
    }

    public static var disabled: Self { Self(style: .disabled) }
}
/// Chooses safe-area regions and edges that the canvas content may extend into.
nonisolated public struct OverlaySafeArea: Sendable, Equatable {
    public let regions: SafeAreaRegions
    public let edges: Edge.Set
    public init(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) {
        self.regions = regions
        self.edges = edges
    }
}
/// Selects the controller addresses affected by a bulk command.
nonisolated public enum OverlayContainerSelection: Sendable, Equatable, Hashable,
    ExpressibleByArrayLiteral
{
    case containers([OverlayContainerID])
    case all
    case allExcept([OverlayContainerID])
    public init(arrayLiteral elements: OverlayContainerID...) { self = .containers(elements) }
}
/// Captures the queues, occupied slot count, and host status at one instant.
nonisolated public struct OverlaySnapshot: Sendable, Equatable {
    nonisolated public struct Entry: Sendable, Equatable {
        public let id: UUID
        public let state: OverlayHandle.State
    }
    public let presented: [Entry]
    public let queued: [Entry]
    public let occupiedCount: Int
    /// Whether the container currently has a mounted host.
    public let isMounted: Bool
    /// Whether the mounted host is active according to the container's queue rules.
    /// On macOS, this accounts for AppKit window focus as well as SwiftUI scene phase.
    /// `false` while disconnected.
    public let isActive: Bool
}
/// Exposes the address, slot index, and canvas geometry to a rendered presentation.
nonisolated public struct OverlayContext: Sendable, Equatable {
    public let containerID: OverlayContainerID
    public let id: UUID
    public let index: Int
    public let layout: OverlayLayout
    public let queue: OverlayQueue
    public let containerFrame: CGRect
    public init(
        containerID: OverlayContainerID, id: UUID, index: Int,
        layout: OverlayLayout, queue: OverlayQueue, containerFrame: CGRect
    ) {
        self.containerID = containerID
        self.id = id
        self.index = index
        self.layout = layout
        self.queue = queue
        self.containerFrame = containerFrame
    }
}
