import os

/// Keeps a container event subscription alive for as long as its caller needs it.
@MainActor public final class OverlayObservation {
    var handler: OverlayEventHandler?

    init(_ handler: OverlayEventHandler?) {
        self.handler = handler
    }

    public func updateHandler(_ handler: @escaping OverlayEventHandler) {
        if self.handler != nil { self.handler = handler }
    }

    public func cancel() {
        handler = nil
    }
}

struct WeakOverlayObservation {
    weak var value: OverlayObservation?
}

/// Protects the process-wide fallback controller across isolation domains.
enum OverlaySharedStorage {
    nonisolated private static let storage = OSAllocatedUnfairLock(
        initialState: OverlayController(clocks: .system))

    nonisolated static var current: OverlayController {
        storage.withLock { $0 }
    }

    nonisolated static func replaceIfCurrent(_ old: OverlayController) {
        storage.withLock {
            if $0 === old { $0 = OverlayController(clocks: .system) }
        }
    }
}
