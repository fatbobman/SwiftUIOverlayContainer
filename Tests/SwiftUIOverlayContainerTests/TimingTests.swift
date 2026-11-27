import Foundation
import SwiftUI
import Testing

@testable import SwiftUIOverlayContainer

@MainActor
final class ManualOverlayClock: OverlayClock {
    private struct Entry {
        let deadline: Duration
        weak var timer: OverlayTimer?
        let action: @MainActor () -> Void
    }

    private var entries: [Entry] = []
    private(set) var now: Duration = .zero

    func schedule(at deadline: Duration, _ action: @escaping @MainActor () -> Void) -> OverlayTimer
    {
        let timer = OverlayTimer()
        entries.append(Entry(deadline: deadline, timer: timer, action: action))
        return timer
    }

    func advance(_ duration: Duration, runTimers: Bool = true) {
        now += duration
        if runTimers {
            while let due = entries.indices.filter({ entries[$0].deadline <= now })
                .min(by: { entries[$0].deadline < entries[$1].deadline })
            {
                let entry = entries.remove(at: due)
                if entry.timer?.isCancelled == false { entry.action() }
            }
        }
    }
}

@MainActor @Test func readingStartsAtPresentedAndPausesWhileSceneIsInactive() throws {
    let active = ManualOverlayClock()
    let elapsed = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: active, elapsed: elapsed))
    let host = TestHost(
        controller,
        configuration: .init(
            layout: .stacking, queue: .oneByOne,
            presentationDefaults: .init(autoDismiss: .after(.seconds(3)))))
    let a = try controller.show(in: host.id) { Text("A") }
    host.report(.mounted, a)
    active.advance(.seconds(10))
    #expect(a.state == .presenting)
    host.report(.presented, a)
    active.advance(.seconds(1))
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    active.advance(.seconds(20))
    elapsed.advance(.seconds(20))
    #expect(a.state == .presented)
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    active.advance(.milliseconds(1999))
    #expect(a.state == .presented)
    active.advance(.milliseconds(1))
    #expect(a.state == .dismissing)
}

@MainActor @Test func refillKeepsPendingDelayAcrossExpansionAndDelayChanges() throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    let initial = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 1, delay: .milliseconds(500)))
    let host = TestHost(controller, configuration: initial)
    let a = try controller.show(in: host.id) { Text("A") }
    let b = try controller.show(in: host.id) { Text("B") }
    let c = try controller.show(in: host.id) { Text("C") }
    let d = try controller.show(in: host.id) { Text("D") }
    var configuration = initial
    configuration.queue = .multiple(maxVisible: 4, delay: .milliseconds(500))
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    clock.advance(.milliseconds(200))
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    clock.advance(.seconds(5))
    configuration.queue = .multiple(maxVisible: 4, delay: .milliseconds(100))
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    #expect([b.state, c.state, d.state] == [.queued, .queued, .queued])
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    clock.advance(.milliseconds(299))
    #expect(b.state == .queued)
    clock.advance(.milliseconds(1))
    #expect([a.state, b.state, c.state, d.state] == [.scheduled, .scheduled, .queued, .queued])
    clock.advance(.milliseconds(100))
    #expect([c.state, d.state] == [.scheduled, .queued])
    clock.advance(.milliseconds(100))
    #expect(d.state == .scheduled)
}

@MainActor @Test func clearingWaitingQueueCancelsRefillAndNewRequestsStillAdvance() async throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    let initial = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 1, delay: .seconds(1)))
    let host = TestHost(controller, configuration: initial)
    let first = try controller.show(in: host.id) { Text("First") }
    let waiting = try controller.show(in: host.id) { Text("Waiting") }
    host.present(first)
    first.dismiss()
    host.report(.removed, first)
    controller.dismissAll(in: host.id)
    clock.advance(.seconds(1))
    #expect(try await waiting.waitUntilFinished() == .cancelledBeforeMount)
    let next = try controller.show(in: host.id) { Text("Next") }
    let later = try controller.show(in: host.id) { Text("Later") }
    #expect(next.state == .scheduled)
    next.dismiss()
    clock.advance(.seconds(1))
    #expect(later.state == .scheduled)
}

@MainActor @Test func debounceUsesElapsedClockAndReplacementPreservesDeadline() async throws {
    let active = ManualOverlayClock()
    let elapsed = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: active, elapsed: elapsed))
    let host = TestHost(
        controller,
        configuration: .init(layout: .stacking, queue: .oneByOne, debounce: .seconds(1)),
        phase: .inactive)
    let a = try controller.show(in: host.id) { Text("A") }
    #expect(throws: OverlayRequestError.idInUse(a.id)) {
        try controller.show(id: a.id, in: host.id) { Text("Conflict") }
    }
    #expect(throws: OverlayRequestError.presentationQueued) {
        try a.replace(id: a.id) { Text("Default replacement") }
    }
    elapsed.advance(.milliseconds(300))
    let b = try controller.show(in: host.id) { Text("B") }
    #expect(try await a.waitUntilFinished() == .supersededByDebounce)
    elapsed.advance(.milliseconds(300))
    let c = try b.replace(includingQueued: true) { Text("C") }
    #expect(try await b.waitUntilFinished() == .replacedBeforeMount)
    active.advance(.seconds(100))
    elapsed.advance(.milliseconds(699))
    #expect(c.state == .debouncing)
    elapsed.advance(.milliseconds(1))
    #expect(c.state == .queued)
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    #expect(c.state == .scheduled)
}

@MainActor @Test func resumingChecksExpiredCandidateBeforeAdmittingInactiveQueue() async throws {
    let active = ManualOverlayClock()
    let elapsed = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: active, elapsed: elapsed))
    let host = TestHost(
        controller,
        configuration: .init(layout: .stacking, queue: .oneByOne, debounce: .seconds(1)),
        phase: .inactive)
    let a = try controller.show(in: host.id) { Text("A") }
    elapsed.advance(.seconds(1))
    #expect(a.state == .queued)
    let b = try controller.show(in: host.id) { Text("B") }
    elapsed.advance(.seconds(1), runTimers: false)
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    #expect(try await a.waitUntilFinished() == .replacedBeforeMount)
    #expect(b.state == .scheduled)
}

@MainActor @Test func inactiveDismissAndBackgroundSettleDeparturesWithoutHostCompletion()
    async throws
{
    let controller = OverlayController()
    let host = TestHost(controller)
    let a = try controller.show(in: host.id) { Text("A") }
    host.present(a)
    let b = try a.replace { Text("B") }
    host.report(.mounted, b)
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    b.dismiss()
    #expect(try await b.waitUntilPresented() == .dismissedBeforePresentation)
    #expect(try await b.waitUntilFinished() == .removed(.dismissed))
    #expect(try await a.waitUntilFinished() == .removed(.replaced))
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    let c = try controller.show(in: host.id) { Text("C") }
    host.present(c)
    c.dismiss()
    controller.setScenePhase(.background, in: host.id, mount: host.mount)
    #expect(try await c.waitUntilFinished() == .removed(.dismissed))
    host.report(.removed, c)
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 0)
}

@MainActor @Test func loweringLimitKeepsExistingSlotsAndCannotChangeQueuePolicy() throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    var configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 2, delay: .seconds(1)))
    let host = TestHost(controller, configuration: configuration)
    let a = try controller.show(in: host.id) { Text("A") }
    let b = try controller.show(in: host.id) { Text("B") }
    let c = try controller.show(in: host.id) { Text("C") }
    configuration.queue = .multiple(maxVisible: 1, delay: .seconds(1))
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 2)
    configuration.queue = .oneByOne
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    a.dismiss()
    clock.advance(.seconds(10))
    #expect(c.state == .queued)
    b.dismiss()
    clock.advance(.seconds(1))
    #expect(c.state == .scheduled)
}

@MainActor
@Test(arguments: [
    OverlayQueue.oneByOneWaitFinish(delay: .seconds(5)),
    .multiple(maxVisible: 2, delay: .seconds(5)),
])
func inactiveRequestWithAvailableSlotStartsImmediatelyOnActivation(_ queue: OverlayQueue)
    throws
{
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    let configuration = OverlayContainerConfiguration(layout: .stacking, queue: queue)
    let host = TestHost(controller, configuration: configuration, phase: .inactive)
    let first = try controller.show(in: host.id) { Text("First") }
    let second = try controller.show(in: host.id) { Text("Second") }
    #expect(first.state == .queued)
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    #expect(first.state == .scheduled)
    #expect(second.state == .queued)

    if case .oneByOneWaitFinish = queue { first.dismiss(animated: false) }
    clock.advance(.milliseconds(4999))
    #expect(second.state == .queued)
    clock.advance(.milliseconds(1))
    #expect(second.state == .scheduled)
}

@MainActor @Test func reconnectAdmitsImmediatelyWhenNoRefillWasOwed() throws {
    let controller = OverlayController()
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .oneByOneWaitFinish(delay: .seconds(5)))
    let original = TestHost(controller, configuration: configuration, phase: .inactive)
    let entry = try controller.show(in: original.id) { Text("Waiting") }
    controller.unregister(original.id, mount: original.mount)
    #expect(entry.state == .queued)
    _ = TestHost(controller, configuration: configuration)
    #expect(entry.state == .scheduled)
}

@MainActor @Test func vacancyCreatedWhileInactiveOwesFullDelayAfterActivation() throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .oneByOneWaitFinish(delay: .seconds(5)))
    let host = TestHost(controller, configuration: configuration)
    let first = try controller.show(in: host.id) { Text("First") }
    let second = try controller.show(in: host.id) { Text("Second") }
    host.present(first)
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    first.dismiss()
    clock.advance(.seconds(20))
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    clock.advance(.milliseconds(4999))
    #expect(second.state == .queued)
    clock.advance(.milliseconds(1))
    #expect(second.state == .scheduled)
}

@MainActor @Test func shrinkingToZeroDiscardsRefillAndExpansionStartsNewDelay() throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    var configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 0, delay: .seconds(5)))
    let host = TestHost(controller, configuration: configuration)
    let waiting = try controller.show(in: host.id) { Text("Waiting") }
    clock.advance(.seconds(10))
    #expect(waiting.state == .queued)

    configuration.queue = .multiple(maxVisible: 1, delay: .seconds(5))
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    clock.advance(.seconds(2))
    configuration.queue = .multiple(maxVisible: 0, delay: .seconds(5))
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    clock.advance(.seconds(10))
    #expect(waiting.state == .queued)
    configuration.queue = .multiple(maxVisible: 1, delay: .seconds(5))
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    clock.advance(.milliseconds(4999))
    #expect(waiting.state == .queued)
    clock.advance(.milliseconds(1))
    #expect(waiting.state == .scheduled)
}

@MainActor @Test func eachRequestRetainsAutoDismissDefaultFromAdmission() throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    var configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .oneByOneWaitFinish(delay: .zero),
        presentationDefaults: .init(autoDismiss: .after(.seconds(3))))
    let host = TestHost(controller, configuration: configuration)
    let a = try controller.show(in: host.id) { Text("Already presented") }
    host.present(a)
    let b = try controller.show(in: host.id) { Text("Waiting") }
    clock.advance(.seconds(1))
    configuration.presentationDefaults.autoDismiss = .after(.seconds(6))
    controller.updateConfiguration(configuration, in: host.id, mount: host.mount)
    let c = try controller.show(in: host.id) { Text("New default") }

    clock.advance(.seconds(2))
    #expect(a.state == .dismissing)
    host.report(.removed, a)
    host.present(b)
    clock.advance(.seconds(3))
    #expect(b.state == .dismissing)
    host.report(.removed, b)
    host.present(c)
    clock.advance(.milliseconds(5999))
    #expect(c.state == .presented)
    clock.advance(.milliseconds(1))
    #expect(c.state == .dismissing)
}

@MainActor @Test func failedDebounceCollisionDoesNotRestartCandidateDeadline() throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: ManualOverlayClock(), elapsed: clock))
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .oneByOne, debounce: .seconds(1))
    let host = TestHost(controller, configuration: configuration)
    let candidate = try controller.show(in: host.id) { Text("Candidate") }
    clock.advance(.milliseconds(750))
    #expect(throws: OverlayRequestError.idInUse(candidate.id)) {
        try controller.show(id: candidate.id, in: host.id) { Text("Duplicate") }
    }
    clock.advance(.milliseconds(249))
    #expect(candidate.state == .debouncing)
    clock.advance(.milliseconds(1))
    #expect(candidate.state == .scheduled)
}

@MainActor @Test func occupiedLaneWithAnIdleSlotAdmitsWaitingRequestOnActivation() throws {
    let controller = OverlayController()
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 2, delay: .seconds(5)))
    let host = TestHost(controller, configuration: configuration)
    let first = try controller.show(in: host.id) { Text("Visible") }
    host.present(first)
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    let second = try controller.show(in: host.id) { Text("Waiting") }
    #expect(second.state == .queued)
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    #expect(first.state == .presented && second.state == .scheduled)
}
