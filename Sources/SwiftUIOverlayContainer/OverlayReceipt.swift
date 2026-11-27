import Foundation

/// Stores one lifecycle result and resumes each registered waiter exactly once.
final class OverlayReceipt<Value: Sendable> {
    private var result: Value?
    private var waiters: [UUID: CheckedContinuation<Value, any Error>] = [:]

    #if compiler(<6.4)
        // Avoid an optimizer crash when back-deploying the synthesized isolated
        // deinitializer of a generic class (swiftlang/swift#85308 and #87462).
        deinit {}
    #endif

    var waitingCount: Int { waiters.count }

    func resolve(_ value: Value) {
        guard result == nil else { return }
        result = value
        let continuations = waiters.values
        waiters.removeAll()
        for waiter in continuations {
            waiter.resume(returning: value)
        }
    }

    func wait() async throws -> Value {
        try Task.checkCancellation()
        if let result { return result }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if let result {
                    continuation.resume(returning: result)
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }
}
