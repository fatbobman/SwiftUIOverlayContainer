import SwiftUI
import Testing

@testable import SwiftUIOverlayContainer

enum ObserverChange: CaseIterable, Sendable {
    case cancel, update, retain
}

@MainActor @Test(arguments: ObserverChange.allCases)
func addressTeardownPublishesFrozenCallbacksAfterBindingAndSupportsReentrantControllerTeardown(
    _ change: ObserverChange
) async throws {
    let controller = OverlayController()
    let config = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(maxVisible: 2), displayOrder: .oldestFirst)
    var latest: [String] = []
    let host = TestHost(controller, configuration: config) { _ in latest.append("host") }
    let token = controller.observeEvents(in: host.id) { _ in latest.append("original") }
    let b = try controller.show(in: host.id) { Text("B") }
    let other = TestHost(controller, id: "other")
    let extra = try controller.show(in: other.id) { Text("Other") }
    let bRecord = try #require(controller.lanes[host.id]?.records[b.token])
    bRecord.onEvent = { _ in
        #expect(controller.snapshot(in: host.id) == nil)
        #expect(b.state == .finished(.invalidatedBeforeMount))
        latest.append("B")
        switch change {
        case .cancel: token.cancel()
        case .update: token.updateHandler { _ in latest.append("updated") }
        case .retain: break
        }
        controller.invalidate()
        let rejected = controller.observeEvents(in: host.id) { _ in latest.append("rejected") }
        rejected.updateHandler { _ in latest.append("also rejected") }
        #expect(rejected.handler == nil)
    }
    let c = try controller.show(
        in: host.id, onEvent: { _ in latest.append("C") }, content: { Text("C") })
    let cRecord = try #require(controller.lanes[host.id]?.records[c.token])
    cRecord.resetBinding = {
        #expect(b.state == .finished(.invalidatedBeforeMount))
        #expect(c.state == .finished(.invalidatedBeforeMount))
        #expect(controller.snapshot(in: host.id) == nil)
        #expect(controller.presentation(id: c.id, in: host.id) == nil)
        let reentrantHost = OverlayHost(
            mount: OverlayMount(registrationID: UUID()), scenePhase: .active, onEvent: nil,
            changed: {}, clear: { _ in })
        #expect(!controller.register(host.id, configuration: config, host: reentrantHost))
        #expect(controller.snapshot(in: host.id) == nil)
        #expect(throws: OverlayRequestError.containerUnavailable) {
            try controller.show(id: c.id, in: host.id) { Text("Reentry") }
        }
        latest.append("binding")
    }
    // Clearing the host can mutate its live references. Teardown must use the
    // callbacks that existed when the command accepted the batch.
    controller.lanes[host.id]?.host?.clear = { _ in
        #expect(b.state == .scheduled)
        cRecord.onEvent = { _ in latest.append("changed during clear") }
        latest.append("clear")
    }
    controller.invalidate(in: host.id)
    let expectedTail: [String]
    switch change {
    case .cancel: expectedTail = []
    case .update: expectedTail = ["updated"]
    case .retain: expectedTail = ["original"]
    }
    #expect(latest == ["clear", "binding", "B", "host", "original", "C", "host"] + expectedTail)
    #expect(try await b.waitUntilPresented() == .invalidatedBeforePresentation)
    #expect(extra.state == .finished(.invalidatedBeforeMount))
    #expect(token.handler == nil)
}

@MainActor @Test func addressObserverSurvivesReregistrationAndOldHostCannotDetachNewHost() throws {
    let controller = OverlayController()
    let first = TestHost(controller)
    var phases: [OverlayEvent.Phase] = []
    let token = controller.observeEvents(in: first.id) { phases.append($0.phase) }
    _ = try controller.show(in: first.id) { Text("Old") }
    controller.invalidate(in: first.id)
    let second = TestHost(controller)
    controller.unregister(first.id, mount: first.mount)
    let b = try controller.show(in: second.id) { Text("New") }
    second.present(b)
    #expect(phases == [.invalidatedBeforeMount, .mounted, .presented])
    withExtendedLifetime(token) {}
}

@MainActor @Test func synchronousClearCannotReplaceInvalidationWithOrdinaryDismissal() async throws
{
    let controller = OverlayController()
    var latest: [OverlayEvent.Phase] = []
    let host = TestHost(controller) { latest.append($0.phase) }
    let a = try controller.show(in: host.id) { Text("A") }
    host.present(a)
    let b = try controller.show(in: host.id) { Text("B") }
    host.present(b)
    controller.lanes[host.id]?.host?.clear = { _ in
        b.dismiss()
        controller.dismissAll(in: host.id)
    }
    controller.invalidate(in: host.id)
    #expect(try await a.waitUntilFinished() == .removed(.replaced))
    #expect(try await b.waitUntilFinished() == .removed(.invalidated))
    #expect(latest.suffix(2) == [.removed(.invalidated), .removed(.replaced)])
}

@MainActor @Test func batchCommitsEveryRetirementBeforeCallbacksCanInvalidate() async throws {
    let controller = OverlayController()
    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .multiple(), displayOrder: .oldestFirst)
    let host = TestHost(controller, configuration: configuration)
    let a = try controller.show(
        in: host.id,
        onEvent: { event in
            if event.phase == .removed(.dismissed) { controller.invalidate() }
        },
        content: { Text("A") })
    let b = try controller.show(in: host.id) { Text("B") }
    host.present(a)
    host.present(b)
    controller.setScenePhase(.inactive, in: host.id, mount: host.mount)
    controller.lanes[host.id]?.host?.clear = { tokens in
        if tokens.contains(a.token) { host.report(.removed, a) }
    }
    controller.dismissAllPresented(in: host.id)
    #expect(try await a.waitUntilFinished() == .removed(.dismissed))
    #expect(try await b.waitUntilFinished() == .removed(.dismissed))
}

@MainActor @Test func ordinaryCompletionReadsTheLatestDeclarativeHandler() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let source = OverlayEventReference()
    var phases: [String] = []
    source.handler = { _ in phases.append("old") }
    let handle = try controller.submitPresentation(
        in: host.id, configuration: .init(), animated: true, onEvent: nil,
        content: { AnyView(Text("Notice")) }, prepare: { $0.eventReference = source })
    host.present(handle)
    handle.dismiss()
    source.handler = { event in
        if event.phase == .removed(.dismissed) { phases.append("new") }
    }
    host.report(.removed, handle)
    #expect(phases == ["old", "old", "new"])
}

@MainActor @Test func teardownFreezesADeclarativeHandlerBeforeItsBindingSetter() throws {
    let controller = OverlayController()
    let host = TestHost(controller)
    let source = OverlayEventReference()
    var calls = [String]()
    source.handler = { _ in calls.append("original") }
    try controller.submitPresentation(
        in: host.id, configuration: .init(), animated: true, onEvent: nil,
        content: { AnyView(Text("Notice")) },
        prepare: { record in
            record.eventReference = source
            record.resetBinding = { source.handler = { _ in calls.append("updated") } }
        })
    controller.invalidate(in: host.id)
    #expect(calls == ["original"])
}

@MainActor @Test func invalidatingEmptyControllerImmediatelyCancelsObservers() {
    let controller = OverlayController()
    let host = TestHost(controller)
    let registered = controller.observeEvents(in: host.id) { _ in Issue.record("Unexpected event") }
    let unregistered = controller.observeEvents(in: "missing") { _ in
        Issue.record("Unexpected event")
    }
    #expect(registered.handler != nil && unregistered.handler != nil)
    controller.invalidate()
    #expect(registered.handler == nil && unregistered.handler == nil)
}

@MainActor @Test func controllerTeardownHidesEveryAddressDuringBindingWriteback() throws {
    let controller = OverlayController()
    let first = TestHost(controller)
    let second = TestHost(controller, id: "second")
    let a = try controller.show(in: first.id) { Text("A") }
    let b = try controller.show(in: second.id) { Text("B") }
    let record = try #require(controller.lanes[first.id]?.records[a.token])
    first.present(a)
    record.resetBinding = {
        #expect(a.state == .finished(.removed(.invalidated)))
        #expect(b.state == .finished(.invalidatedBeforeMount))
        for (host, handle) in [(first, a), (second, b)] {
            #expect(controller.snapshot(in: host.id) == nil)
            #expect(controller.presentation(id: handle.id, in: host.id) == nil)
        }
    }
    controller.invalidate()
}
