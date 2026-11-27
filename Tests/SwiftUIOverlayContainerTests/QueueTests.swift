import Foundation
import SwiftUI
import Testing

@testable import SwiftUIOverlayContainer

@MainActor @Test func replacementSharesCapacityUntilLastCardIsRemoved() async throws {
    let controller = OverlayController()
    let host = TestHost(
        controller,
        configuration: .init(layout: .stacking, queue: .multiple(maxVisible: 1, delay: .zero)))
    let a = try controller.show(in: host.id) { Text("A") }
    host.present(a)
    let waiting = try controller.show(in: host.id) { Text("Waiting") }
    let b = try a.replace { Text("B") }
    let c = try b.replace { Text("C") }
    #expect(try await b.waitUntilFinished() == .replacedBeforeMount)
    #expect(controller.snapshot(in: host.id)?.presented.map(\.id) == [c.id])
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 1)
    host.present(c)
    c.dismiss(animated: false)
    host.report(.removed, c)
    #expect(try await c.waitUntilFinished() == .removed(.dismissed))
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 1)
    #expect(waiting.state == .queued)
    host.report(.removed, a)
    #expect(try await a.waitUntilFinished() == .removed(.replaced))
    #expect(waiting.state == .scheduled)
}

@MainActor @Test func newestRequestWaitsForActiveSceneBeforeTakingScheduledSlot() async throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let a = try controller.show(in: host.id) { Text("A") }
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    host.report(.mounted, a)
    #expect(a.state == .scheduled)
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    #expect(a.state == .scheduled)
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    let b = try controller.show(in: host.id) { Text("B") }
    let c = try controller.show(in: host.id) { Text("C") }
    #expect(a.state == .scheduled)
    #expect(try await b.waitUntilFinished() == .replacedBeforeMount)
    #expect(controller.snapshot(in: host.id)?.queued.map(\.id) == [c.id])
    controller.dismissAllPresented(in: "absent")
    controller.setScenePhase(.active, in: host.id, mount: host.mount)
    #expect(try await a.waitUntilFinished() == .replacedBeforeMount)
    #expect(c.state == .scheduled)
    host.present(c)
    #expect(c.state == .presented)
}

@MainActor @Test func replacementChecksTargetAndQueueBeforeSceneAndUUID() async throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let a = try controller.show(in: host.id) { Text("A") }
    host.present(a)
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    let queued = try controller.show(in: host.id) { Text("Queued") }
    #expect(throws: OverlayRequestError.presentationQueued) {
        try queued.replace(id: a.id) { Text("Queued with conflict") }
    }
    #expect(throws: OverlayRequestError.containerInactive) {
        try a.replace(id: queued.id) { Text("Inactive with conflict") }
    }
    #expect(throws: OverlayRequestError.idInUse(a.id)) {
        try queued.replace(id: a.id, includingQueued: true) { Text("Allowed with conflict") }
    }
    let replacement = try queued.replace(includingQueued: true) { Text("Waiting replacement") }
    #expect(try await queued.waitUntilFinished() == .replacedBeforeMount)
    #expect(replacement.state == .queued)
    #expect(throws: OverlayRequestError.presentationUnavailable) {
        try queued.replace(id: a.id) { Text("Stale") }
    }
}

@MainActor @Test func serialQueueKeepsFIFOAndAllowsUUIDReuseOnlyAfterRemoval() async throws {
    let controller = OverlayController()
    let host = TestHost(
        controller,
        configuration: .init(layout: .stacking, queue: .oneByOneWaitFinish(delay: .zero)))
    let a = try controller.show(in: host.id) { Text("A") }
    host.present(a)
    let b = try controller.show(in: host.id) { Text("B") }
    let c = try controller.show(in: host.id) { Text("C") }
    a.dismiss()
    a.dismiss(animated: false)
    #expect(a.state == .dismissing)
    #expect(controller.presentation(id: a.id, in: host.id) == nil)
    #expect(throws: OverlayRequestError.idInUse(a.id)) {
        try controller.show(id: a.id, in: host.id) { Text("Too soon") }
    }
    host.report(.removed, a)
    #expect(b.state == .scheduled)
    let reuse = try controller.show(id: a.id, in: host.id) { Text("New A") }
    a.dismiss()
    #expect(controller.presentation(id: a.id, in: host.id) === reuse)
    #expect(controller.snapshot(in: host.id)?.queued.map(\.id) == [c.id, reuse.id])
    #expect(try await a.waitUntilFinished() == .removed(.dismissed))
}

@MainActor @Test func batchSelectionDeduplicatesAndRetainsWaitersWhenRequested() async throws {
    let controller = OverlayController()
    let first: OverlayContainerID = "first"
    let second: OverlayContainerID = "second"
    let config = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 2, delay: .zero), displayOrder: .oldestFirst
    )
    let host = TestHost(controller, id: first, configuration: config)
    _ = TestHost(controller, id: second, configuration: config)
    let a = try controller.show(in: first) { Text("A") }
    let b = try controller.show(in: first) { Text("B") }
    let c = try controller.show(in: first) { Text("C") }
    let other = try controller.show(in: second) { Text("Other") }
    host.present(a)
    host.present(b)
    controller.dismissTop(in: [first, first])
    #expect(a.state == .dismissing)
    #expect(b.state == .presented)
    controller.dismissAllPresented(in: .allExcept([second]))
    #expect(b.state == .dismissing)
    #expect(c.state == .queued)
    #expect(other.state == .scheduled)
    controller.dismissAll(in: .all)
    #expect(try await c.waitUntilFinished() == .cancelledBeforeMount)
    #expect(try await other.waitUntilFinished() == .cancelledBeforeMount)
}

@MainActor @Test func withdrawnBindingIsCancelledBeforeRefillWithoutLosingTheNextWaiter()
    async throws
{
    let controller = OverlayController()
    let host = TestHost(
        controller,
        configuration: .init(layout: .stacking, queue: .multiple(maxVisible: 1, delay: .zero)))
    let a = try controller.show(in: host.id) { Text("A") }
    host.present(a)
    var activeBinding = true
    let b = try controller.submitPresentation(
        in: host.id, configuration: .init(), animated: false, onEvent: nil,
        content: { AnyView(Text("B")) },
        prepare: { $0.refreshAdmission = { activeBinding } })
    let c = try controller.show(in: host.id) { Text("C") }
    #expect(b.state == .queued)
    activeBinding = false
    a.dismiss()
    host.report(.removed, a)
    #expect(try await b.waitUntilFinished() == .cancelledBeforeMount)
    #expect(c.state == .scheduled)
}

@MainActor @Test func withdrawnDebouncedBindingCannotDisplaceDisplayedItem() async throws {
    let elapsed = ManualOverlayClock()
    let controller = OverlayController(
        clocks: .init(active: ManualOverlayClock(), elapsed: elapsed))
    let host = TestHost(
        controller, configuration: .init(layout: .stacking, queue: .oneByOne, debounce: .seconds(1))
    )
    let a = try controller.show(in: host.id) { Text("A") }
    elapsed.advance(.seconds(1))
    host.present(a)
    var activeBinding = true
    let b = try controller.submitPresentation(
        in: host.id, configuration: .init(), animated: false, onEvent: nil,
        content: { AnyView(Text("B")) },
        prepare: { $0.refreshAdmission = { activeBinding } })
    activeBinding = false
    elapsed.advance(.seconds(1))
    #expect(a.state == .presented)
    #expect(try await b.waitUntilFinished() == .cancelledBeforeMount)
}

@MainActor @Test func replacingVisibleEntryDoesNotMoveItsSlotOrRefillItsNeighbor() throws {
    let controller = OverlayController()
    let host = TestHost(
        controller,
        configuration: .init(layout: .stacking, queue: .multiple(maxVisible: 2, delay: .zero)))
    let a = try controller.show(in: host.id) { Text("A") }
    let b = try controller.show(in: host.id) { Text("B") }
    let waiting = try controller.show(in: host.id) { Text("Waiting") }
    host.present(a)
    host.present(b)
    let c = try a.replace { Text("C") }
    #expect(controller.snapshot(in: host.id)?.presented.map(\.id) == [b.id, c.id])
    #expect(controller.snapshot(in: host.id)?.occupiedCount == 2)
    host.report(.removed, a)
    #expect(waiting.state == .queued)
    #expect(controller.snapshot(in: host.id)?.presented.map(\.id) == [b.id, c.id])
}

@MainActor @Test func aDepartingPresentationRetainsItsIndexWhenLiveSlotsReorder() throws {
    let controller = OverlayController()
    let configuration = OverlayContainerConfiguration(
        layout: .vertical(), queue: .multiple(maxVisible: 3, delay: .zero))
    let host = TestHost(controller, configuration: configuration)
    let a = try controller.show(in: host.id) { Text("A") }
    let b = try controller.show(in: host.id) { Text("B") }
    let c = try controller.show(in: host.id) { Text("C") }
    host.present(a)
    host.present(b)
    host.present(c)

    b.dismiss()
    let lane = try #require(controller.lanes[host.id])
    #expect(b.state == .dismissing)
    #expect(lane.records[b.token]?.frozenIndex == 1)
    #expect(lane.visible.map(\.handle.id) == [c.id, a.id])

    var updated = configuration
    updated.displayOrder = .oldestFirst
    updated.layout = .horizontal()
    controller.updateConfiguration(updated, in: host.id, mount: host.mount)
    #expect(lane.visible.map(\.handle.id) == [a.id, c.id])
    #expect(lane.records[b.token]?.frozenIndex == 1)
    host.report(.removed, b)
    #expect(lane.records[b.token] == nil)
}
