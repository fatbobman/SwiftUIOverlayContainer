import Foundation

/// Supplies monotonic time and cancellable wakeups for overlay scheduling.
nonisolated protocol OverlayClock: Sendable {
    @MainActor var now: Duration { get }
    @MainActor func schedule(at deadline: Duration, _ action: @escaping @MainActor () -> Void)
        -> OverlayTimer
}

/// Separates pausable scene timers from elapsed-time debounce.
nonisolated struct OverlayClockPair: Sendable {
    let active: any OverlayClock
    let elapsed: any OverlayClock

    static let system = Self(active: OverlaySystemClock(), elapsed: OverlaySystemClock())
}

nonisolated private struct OverlaySystemClock: OverlayClock {
    let origin = ContinuousClock.now

    var now: Duration { origin.duration(to: .now) }

    @MainActor
    func schedule(at deadline: Duration, _ action: @escaping @MainActor () -> Void) -> OverlayTimer
    {
        let timer = OverlayTimer()
        timer.task = Task { @MainActor in
            do {
                let remaining = deadline - now
                if remaining > .zero { try await Task.sleep(for: remaining) }
                try Task.checkCancellation()
                action()
            } catch is CancellationError {
                // Cancellation leaves the countdown's updated budget with its owner.
            } catch {
                assertionFailure("ContinuousClock failed: \(error)")
            }
        }
        return timer
    }
}

final class OverlayTimer {
    var task: Task<Void, Never>?
    private(set) var isCancelled = false

    func cancel() {
        isCancelled = true
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

/// Tracks a timer budget that can pause while its scene is inactive.
final class OverlayCountdown {
    private var remaining: Duration
    private var deadline: Duration?
    private var timer: OverlayTimer?

    init(_ duration: Duration) {
        remaining = duration
    }

    func resume(on clock: any OverlayClock, action: @escaping @MainActor () -> Void) {
        guard deadline == nil else { return }
        let deadline = clock.now + remaining
        self.deadline = deadline
        timer = clock.schedule(at: deadline, action)
    }

    func pause(on clock: any OverlayClock) {
        guard let deadline else { return }
        remaining = max(.zero, deadline - clock.now)
        cancel()
    }

    func isDue(on clock: any OverlayClock) -> Bool {
        deadline.map { clock.now >= $0 } ?? (remaining == .zero)
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        deadline = nil
    }
}

extension OverlayQueue {
    var refillDelay: Duration {
        switch self {
        case .oneByOne: .zero
        case .oneByOneWaitFinish(let delay), .multiple(_, let delay): delay
        }
    }

    func matchesPolicy(of other: Self) -> Bool {
        switch (self, other) {
        case (.oneByOne, .oneByOne), (.oneByOneWaitFinish, .oneByOneWaitFinish),
            (.multiple, .multiple):
            true
        default:
            false
        }
    }
}

extension OverlayController {
    func submit(_ record: OverlayRecord, in lane: OverlayLane) {
        let previous = lane.debounceCandidate
        lane.debounceCountdown?.cancel()
        lane.debounceCountdown = nil
        lane.debounceCandidate = nil
        if let previous, let old = lane.records[previous] {
            old.handle.presentationReceipt.resolve(.supersededByDebounce)
            finish(old, in: lane, result: .supersededByDebounce, phase: .supersededByDebounce)
        }
        guard let interval = lane.configuration.debounce, interval > .zero else {
            admit(record, in: lane)
            return
        }

        let countdown = OverlayCountdown(interval)
        lane.debounceCountdown = countdown
        lane.debounceCandidate = record.handle.token
        record.handle.updateState(.debouncing)
        countdown.resume(on: clocks.elapsed) { [weak self, weak lane, weak countdown] in
            guard let self, let lane, lane.debounceCountdown === countdown else { return }
            self.admitDueCandidate(in: lane)
            self.publish(lane)
        }
    }

    func admitDueCandidate(in lane: OverlayLane, reconnecting: Bool = false) {
        guard !lane.tearingDown, lane.host != nil || reconnecting,
            let countdown = lane.debounceCountdown,
            countdown.isDue(on: clocks.elapsed),
            let token = lane.debounceCandidate, let record = lane.records[token]
        else { return }
        guard !withdrawIfNeeded(record, in: lane) else { return }
        countdown.cancel()
        lane.debounceCountdown = nil
        lane.debounceCandidate = nil
        admit(record, in: lane)
    }

    func startReading(_ record: OverlayRecord, in lane: OverlayLane) {
        if case .after(let budget) = record.style.autoDismiss {
            record.reading = OverlayCountdown(budget)
            resumeReading(record, in: lane)
        }
    }

    func resumeReading(_ record: OverlayRecord, in lane: OverlayLane) {
        guard lane.isActive, let mount = lane.host?.mount, record.mountedIn == mount,
            let countdown = record.reading
        else { return }
        countdown.resume(on: clocks.active) { [weak self, weak record] in
            guard let self, let record else { return }
            self.dismiss(record.handle, animated: true)
        }
    }

    func pauseActiveClocks(in lane: OverlayLane) {
        lane.refillCountdown?.pause(on: clocks.active)
        for record in lane.records.values {
            record.reading?.pause(on: clocks.active)
        }
    }

    // A vacancy created while requests wait incurs a delay. Requests held
    // only by scene inactivity already have a usable slot and no initial delay.
    func startRefillDelay(in lane: OverlayLane) {
        let delay = lane.configuration.queue.refillDelay
        guard delay > .zero, !lane.waiting.isEmpty, lane.refillCountdown == nil else { return }
        lane.refillCountdown = OverlayCountdown(delay)
    }

    func refillWithDelay(_ lane: OverlayLane) {
        guard !lane.waiting.isEmpty, lane.hasCapacity else {
            lane.refillCountdown?.cancel()
            lane.refillCountdown = nil
            return
        }
        guard lane.isActive else { return }

        if let countdown = lane.refillCountdown {
            if !countdown.isDue(on: clocks.active) {
                resumeRefill(countdown, in: lane)
                return
            }
            countdown.cancel()
            lane.refillCountdown = nil
        }

        while lane.hasCapacity, let next = nextWaiting(in: lane) {
            lane.waiting.removeFirst()
            schedule(next, in: lane)
            if lane.hasCapacity && nextWaiting(in: lane) != nil {
                startRefillDelay(in: lane)
                if let countdown = lane.refillCountdown {
                    resumeRefill(countdown, in: lane)
                    return
                }
            }
        }
    }

    private func resumeRefill(_ countdown: OverlayCountdown, in lane: OverlayLane) {
        countdown.resume(on: clocks.active) { [weak self, weak lane, weak countdown] in
            guard let self, let lane, lane.refillCountdown === countdown else { return }
            self.refillWithDelay(lane)
            self.publish(lane)
        }
    }
}
