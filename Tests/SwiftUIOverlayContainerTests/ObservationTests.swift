import Foundation
import Observation
import SwiftUI
import Testing
import os

@testable import SwiftUIOverlayContainer

@MainActor @Test func observationTracksMissingAddressAndIsolatesContainersAndHandles() throws {
    let controller = OverlayController()
    let aChanges = OSAllocatedUnfairLock(initialState: 0)
    let bChanges = OSAllocatedUnfairLock(initialState: 0)
    let requestID = UUID()
    let initial = withObservationTracking {
        controller.snapshot(in: "first")
    } onChange: {
        aChanges.withLock { $0 += 1 }
    }
    #expect(initial == nil)
    let missing = withObservationTracking {
        controller.presentation(id: requestID, in: "second")
    } onChange: {
        bChanges.withLock { $0 += 1 }
    }
    #expect(missing == nil)

    let first = TestHost(controller, id: "first")
    #expect(aChanges.withLock { $0 } == 1)
    #expect(bChanges.withLock { $0 } == 0)

    let a = try controller.show(in: first.id) { Text("A") }
    let handleChanges = OSAllocatedUnfairLock(initialState: 0)
    let addressChanges = OSAllocatedUnfairLock(initialState: 0)
    _ = withObservationTracking {
        a.state
    } onChange: {
        handleChanges.withLock { $0 += 1 }
    }
    _ = withObservationTracking {
        controller.snapshot(in: first.id)
    } onChange: {
        addressChanges.withLock { $0 += 1 }
    }

    let second = TestHost(controller, id: "second")
    #expect(bChanges.withLock { $0 } == 1)
    let b = try controller.show(id: requestID, in: second.id) { Text("B") }
    second.present(b)
    #expect(handleChanges.withLock { $0 } == 0)
    #expect(addressChanges.withLock { $0 } == 0)
    first.present(a)
    #expect(handleChanges.withLock { $0 } == 1)
    #expect(addressChanges.withLock { $0 } == 1)
}

@MainActor
private func trackSnapshot(of host: TestHost, changes: OSAllocatedUnfairLock<Int>)
    -> OverlaySnapshot?
{
    withObservationTracking {
        host.controller.snapshot(in: host.id)
    } onChange: {
        changes.withLock { $0 += 1 }
    }
}

@MainActor @Test(arguments: [ScenePhase.inactive, .background])
func emptyContainerObservesSceneActivationAndDeactivation(deactivation: ScenePhase) throws {
    let controller = OverlayController()
    let host = TestHost(controller, phase: .inactive)
    let changes = OSAllocatedUnfairLock(initialState: 0)

    let inactive = try #require(trackSnapshot(of: host, changes: changes))
    #expect(inactive.isMounted)
    #expect(!inactive.isActive)
    #expect(inactive.presented.isEmpty)
    #expect(inactive.queued.isEmpty)
    #expect(inactive.occupiedCount == 0)

    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    #expect(changes.withLock { $0 } == 1)

    let active = try #require(trackSnapshot(of: host, changes: changes))
    #expect(active.isMounted)
    #expect(active.isActive)

    controller.setScenePhase(deactivation, in: host.id, mount: host.mount)
    #expect(changes.withLock { $0 } == 2)
    #expect(trackSnapshot(of: host, changes: changes) == inactive)

    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    controller.setScenePhase(.background, in: host.id, mount: host.mount)
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    #expect(changes.withLock { $0 } == 2)
    #expect(controller.snapshot(in: host.id) == inactive)
}

@MainActor @Test(arguments: [ScenePhase.active, .inactive])
func snapshotObservesTemporaryDisconnectAndReconnect(reconnectPhase: ScenePhase) throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let changes = OSAllocatedUnfairLock(initialState: 0)

    let mounted = try #require(trackSnapshot(of: host, changes: changes))
    #expect(mounted.isMounted)
    #expect(mounted.isActive)

    controller.unregister(host.id, mount: host.mount)
    #expect(changes.withLock { $0 } == 1)

    let disconnected = try #require(trackSnapshot(of: host, changes: changes))
    #expect(!disconnected.isMounted)
    #expect(!disconnected.isActive)

    _ = TestHost(controller, id: host.id, phase: reconnectPhase)
    #expect(changes.withLock { $0 } == 2)
    let reconnected = try #require(controller.snapshot(in: host.id))
    #expect(reconnected.isMounted)
    #expect(reconnected.isActive == (reconnectPhase == .active))
}

@MainActor @Test func snapshotRetainsEntriesUntilDisconnectedContainerIsInvalidated() throws {
    let controller = OverlayController()
    let host = TestHost(
        controller, configuration: .init(layout: .stacking, queue: .oneByOneWaitFinish()))
    let presented = try controller.show(in: host.id) { Text("Presented") }
    host.present(presented)
    let queued = try controller.show(in: host.id) { Text("Queued") }
    let changes = OSAllocatedUnfairLock(initialState: 0)

    let mounted = try #require(trackSnapshot(of: host, changes: changes))
    #expect(mounted.presented == [.init(id: presented.id, state: .presented)])
    #expect(mounted.queued == [.init(id: queued.id, state: .queued)])
    #expect(mounted.occupiedCount == 1)

    controller.unregister(host.id, mount: host.mount)
    #expect(changes.withLock { $0 } == 1)
    let disconnected = try #require(trackSnapshot(of: host, changes: changes))
    #expect(disconnected.presented == mounted.presented)
    #expect(disconnected.queued == mounted.queued)
    #expect(disconnected.occupiedCount == mounted.occupiedCount)
    #expect(!disconnected.isMounted)
    #expect(!disconnected.isActive)

    controller.invalidate(in: host.id)
    #expect(changes.withLock { $0 } == 2)
    #expect(controller.snapshot(in: host.id) == nil)
}

@MainActor @Test func staleAndDuplicateMountsDoNotChangeSnapshotOrNotify() throws {
    let controller = OverlayController()
    let former = TestHost(controller)
    controller.unregister(former.id, mount: former.mount)
    let current = TestHost(controller, id: former.id)
    let duplicate = TestHost(controller, id: current.id)
    let changes = OSAllocatedUnfairLock(initialState: 0)
    let mounted = try #require(trackSnapshot(of: current, changes: changes))
    #expect(mounted.isMounted)
    #expect(mounted.isActive)

    for mount in [former.mount, duplicate.mount] {
        controller.setScenePhase(.inactive, in: current.id, mount: mount)
        #expect(controller.snapshot(in: current.id) == mounted)
        controller.unregister(current.id, mount: mount)
        #expect(controller.snapshot(in: current.id) == mounted)
    }
    #expect(changes.withLock { $0 } == 0)

    controller.setScenePhase(.inactive, in: current.id, mount: current.mount)
    #expect(changes.withLock { $0 } == 1)
}

@MainActor @Test func commandsDoNotTrackQueriesAndMissingIDsDoNotCreateLanes() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let a = try controller.show(in: host.id) { Text("A") }
    let changes = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
        controller.dismiss(id: a.id, in: host.id)
        controller.dismissTop(in: .all)
    } onChange: {
        changes.withLock { $0 += 1 }
    }
    _ = try controller.show(in: host.id) { Text("B") }
    #expect(changes.withLock { $0 } == 0)
    for index in 0..<2000 {
        #expect(controller.snapshot(in: OverlayContainerID("unregistered-\(index)")) == nil)
    }
    #expect(controller.lanes.count == 1)
}

@MainActor @Test func waitingCancellationDoesNotAffectOtherWaitersOrCache() async throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let a = try controller.show(in: host.id) { Text("A") }
    let (started, start) = AsyncStream<Void>.makeStream()
    let cancelled = Task { @MainActor in
        start.yield(())
        return try await a.waitUntilFinished()
    }
    let retained = Task { @MainActor in
        start.yield(())
        return try await a.waitUntilFinished()
    }
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    _ = await iterator.next()
    #expect(a.finishReceipt.waitingCount == 2)
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(a.finishReceipt.waitingCount == 1)
    #expect(a.state == .scheduled)
    host.present(a)
    a.dismiss()
    host.report(.removed, a)
    #expect(try await retained.value == .removed(.dismissed))
    #expect(a.finishReceipt.waitingCount == 0)
    let later = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await a.waitUntilFinished()
    }
    await #expect(throws: CancellationError.self) { try await later.value }
    #expect(try await a.waitUntilFinished() == .removed(.dismissed))
}

@MainActor private final class CapturedResource {
    var accesses = 0
}

@MainActor @Test func finishedRecordsAndReleasedObservationsReleaseCaptures() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    var resource: CapturedResource? = CapturedResource()
    weak var weakResource = resource
    let a = try controller.show(
        in: host.id, onEvent: { [resource] _ in resource?.accesses += 1 },
        content: { [resource] in Text("\(resource?.accesses ?? 0)") })
    resource = nil
    #expect(weakResource != nil)
    host.present(a)
    a.dismiss()
    host.report(.removed, a)
    #expect(weakResource == nil)
    weakResource = nil

    var calls = 0
    var token: OverlayObservation? = controller.observeEvents(in: host.id) { _ in calls += 1 }
    weak var weakToken = token
    #expect(token != nil)
    token = nil
    #expect(weakToken == nil)
    weakToken = nil
    let b = try controller.show(in: host.id) { Text("B") }
    host.present(b)
    #expect(calls == 0)
}

@MainActor @Test func duplicateHostCannotUnregisterOrReceiveSignalsForCurrentHost() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let duplicate = TestHost(controller)
    let a = try controller.show(in: host.id) { Text("A") }
    duplicate.present(a)
    #expect(a.state == .scheduled)
    controller.unregister(host.id, mount: duplicate.mount)
    host.present(a)
    #expect(a.state == .presented)
}

@MainActor @Test func disconnectDropsHostCallbacksAndRestoresRemainingReadingTime() async throws {
    let clock = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: clock, elapsed: ManualOverlayClock()))
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 3),
        presentationDefaults: .init(autoDismiss: .after(.seconds(3))))
    var oldEvents: [OverlayEvent.Phase] = []
    var newEvents: [OverlayEvent.Phase] = []
    let old = TestHost(controller, configuration: configuration) { oldEvents.append($0.phase) }
    let reading = try controller.show(in: old.id) { Text("Reading") }
    old.present(reading)
    clock.advance(.seconds(1))
    let outgoing = try controller.show(in: old.id) { Text("Outgoing") }
    old.present(outgoing)
    outgoing.dismiss()
    let disconnectedWhilePresenting = try controller.show(in: old.id) { Text("Unfinished") }
    old.report(.mounted, disconnectedWhilePresenting)
    let oldCount = oldEvents.count
    controller.unregister(old.id, mount: old.mount)
    #expect(try await outgoing.waitUntilFinished() == .removed(.dismissed))
    #expect(oldEvents.count == oldCount)
    #expect(throws: OverlayRequestError.containerUnavailable) {
        try controller.show(id: reading.id, in: old.id) { Text("Disconnected") }
    }
    #expect(throws: OverlayRequestError.containerUnavailable) {
        try reading.replace(id: reading.id) { Text("Disconnected") }
    }
    disconnectedWhilePresenting.dismiss()
    #expect(
        try await disconnectedWhilePresenting.waitUntilPresented() == .dismissedBeforePresentation)
    #expect(try await disconnectedWhilePresenting.waitUntilFinished() == .removed(.dismissed))
    clock.advance(.seconds(5))
    let new = TestHost(controller, configuration: configuration) { newEvents.append($0.phase) }
    controller.unregister(old.id, mount: old.mount)
    old.report(.restored, reading)
    clock.advance(.seconds(5))
    #expect(reading.state == .presented)
    new.report(.restored, reading)
    clock.advance(.milliseconds(1999))
    #expect(reading.state == .presented)
    clock.advance(.milliseconds(1))
    #expect(reading.state == .dismissing)
    new.report(.removed, reading)
    #expect(newEvents == [.removed(.dismissed)])
}

@MainActor @Test func reattachedPresentingEntryIgnoresOldCompletionAndDoesNotEmitMountedTwice() {
    let controller = OverlayController()
    var phases: [OverlayEvent.Phase] = []
    let old = TestHost(controller)
    do {
        let a = try controller.show(
            in: old.id, onEvent: { phases.append($0.phase) }, content: { Text("A") })
        old.report(.mounted, a)
        controller.unregister(old.id, mount: old.mount)
        let new = TestHost(controller)
        new.report(.mounted, a)
        old.report(.presented, a)
        #expect(a.state == .presenting)
        new.report(.presented, a)
        #expect(phases == [.mounted, .presented])
    } catch {
        Issue.record(error)
    }
}

@MainActor @Test func invalidatingSharedKeepsOldHostOnOldControllerAndCreatesEmptyShared() throws {
    let old = OverlayController.shared
    let host = TestHost(old, id: "shared-invalidation-test")
    let a = try old.show(in: host.id) { Text("A") }
    old.invalidate()
    #expect(OverlayController.shared !== old)
    #expect(OverlayController.shared.snapshot(in: host.id) == nil)
    #expect(a.state == .finished(.invalidatedBeforeMount))
    #expect(throws: OverlayRequestError.containerUnavailable) {
        try old.show(in: host.id) { Text("Old") }
    }
}

@MainActor @Test func reconnectCanReplacePreviouslyMountedOwnerBeforeItRemounts() async throws {
    let controller = OverlayController()
    let first = TestHost(controller)
    let a = try controller.show(in: first.id) { Text("A") }
    first.present(a)
    controller.setScenePhase(.inactive, in: first.id, mount: first.mount)
    let b = try controller.show(in: first.id) { Text("B") }
    controller.unregister(first.id, mount: first.mount)
    let second = TestHost(controller)
    #expect(a.state == .finished(.removed(.replaced)))
    #expect(try await a.waitUntilFinished() == .removed(.replaced))
    #expect(b.state == .scheduled)
    second.present(b)
    b.dismiss()
    second.report(.removed, b)
    #expect(controller.snapshot(in: first.id)?.occupiedCount == 0)
}

@MainActor @Test func reconnectCanReconcileDismissalBeforeOldOwnerRemounts() async throws {
    let controller = OverlayController()
    let first = TestHost(controller)
    let a = try controller.show(in: first.id) { Text("A") }
    first.present(a)
    let record = try #require(controller.lanes[first.id]?.records[a.token])
    record.reconcileBinding = { a.dismiss() }
    controller.unregister(first.id, mount: first.mount)
    _ = TestHost(controller)
    #expect(try await a.waitUntilFinished() == .removed(.dismissed))
    #expect(controller.snapshot(in: first.id)?.occupiedCount == 0)
}

@MainActor @Test func reconnectChecksBindingBeforeAdmittingElapsedDebounceCandidate() async throws {
    let elapsed = ManualOverlayClock()
    let controller = OverlayController(
        clocks: .init(active: ManualOverlayClock(), elapsed: elapsed))
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .oneByOne, debounce: .seconds(1))
    let first = TestHost(controller, configuration: configuration, phase: .inactive)
    let retained = try controller.show(in: first.id) { Text("Retained") }
    elapsed.advance(.seconds(1))
    #expect(retained.state == .queued)
    let candidate = try controller.show(in: first.id) { Text("Candidate") }
    let record = try #require(controller.lanes[first.id]?.records[candidate.token])
    record.reconcileBinding = { candidate.dismiss() }
    controller.unregister(first.id, mount: first.mount)
    elapsed.advance(.seconds(1))
    #expect(candidate.state == .debouncing)
    _ = TestHost(controller, configuration: configuration)
    #expect(try await candidate.waitUntilFinished() == .cancelledBeforeMount)
    #expect(retained.state == .scheduled)
}
