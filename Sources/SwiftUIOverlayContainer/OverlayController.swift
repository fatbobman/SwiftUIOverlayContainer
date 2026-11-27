public import Foundation
public import Observation
public import SwiftUI

/// Owns container addresses and coordinates presentation admission, rendering, and receipts.
@Observable @MainActor public final class OverlayController {
    @ObservationIgnored var lanes: [OverlayContainerID: OverlayLane] = [:]
    @ObservationIgnored private var pending: [Delivery] = []
    @ObservationIgnored private var delivering = false
    @ObservationIgnored private var eventDeferrals = 0
    @ObservationIgnored private var bindingsToReset: [@MainActor () -> Void] = []
    @ObservationIgnored private var changedHandles: [UUID: OverlayHandle] = [:]
    @ObservationIgnored private var changedAddresses: Set<OverlayContainerID> = []
    @ObservationIgnored private var subscriptions: [OverlayContainerID: [WeakOverlayObservation]] =
        [:]
    @ObservationIgnored private(set) var invalidated = false
    @ObservationIgnored private let addressRegistrar = ObservationRegistrar()

    private struct Delivery {
        let event: OverlayEvent
        let callbacks: @MainActor () -> (OverlayEventHandler?, OverlayEventHandler?)
    }

    public static var shared: OverlayController { OverlaySharedStorage.current }

    // Capturing the ID in the key path creates an independent registrar slot.
    // An unobserved address has no controller-side lookup entry to retain.
    private subscript(trackedAddress id: OverlayContainerID) -> Bool {
        lanes[id]?.host != nil
    }

    private func accessAddress(_ id: OverlayContainerID) {
        addressRegistrar.access(self, keyPath: \OverlayController.[trackedAddress: id])
    }

    func hasHost(in id: OverlayContainerID) -> Bool {
        accessAddress(id)
        return self[trackedAddress: id]
    }

    func observeStateChange(of handle: OverlayHandle) {
        changedHandles[handle.token] = handle
    }

    @ObservationIgnored let clocks: OverlayClockPair

    public convenience init() { self.init(clocks: .system) }

    nonisolated init(clocks: OverlayClockPair) {
        self.clocks = clocks
    }

    @discardableResult
    public func show<Content: View>(
        id: UUID = UUID(), in container: OverlayContainerID,
        presentation: OverlayPresentationConfiguration = .init(), animated: Bool = true,
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) throws(OverlayRequestError) -> OverlayHandle {
        try submitPresentation(
            id: id, in: container, configuration: presentation, animated: animated,
            onEvent: onEvent, content: { AnyView(content()) })
    }

    @discardableResult
    func submitPresentation(
        id: UUID = UUID(), in container: OverlayContainerID,
        configuration: OverlayPresentationConfiguration, animated: Bool,
        onEvent: OverlayEventHandler?, content: @escaping @MainActor () -> AnyView,
        prepare: (OverlayRecord) -> Void = { _ in }
    ) throws(OverlayRequestError) -> OverlayHandle {
        guard !invalidated, let lane = lanes[container], lane.host != nil else {
            throw .containerUnavailable
        }
        guard lane.identifiers[id] == nil else { throw .idInUse(id) }
        admitDueCandidate(in: lane)

        let record = makeRecord(
            id: id, in: lane, style: configuration, animated: animated,
            onEvent: onEvent, content: content)
        prepare(record)
        submit(record, in: lane)
        publish(lane)
        return record.handle
    }

    func makeRecord(
        id: UUID,
        in lane: OverlayLane,
        style: OverlayPresentationConfiguration,
        animated: Bool,
        onEvent: OverlayEventHandler?,
        content: @escaping @MainActor () -> AnyView
    ) -> OverlayRecord {
        let handle = OverlayHandle(id: id, containerID: lane.id, controller: self)
        let record = OverlayRecord(
            handle: handle, content: content,
            style: ResolvedPresentation(container: lane.configuration, item: style),
            animated: animated, onEvent: onEvent
        )
        lane.records[handle.token] = record
        lane.identifiers[id] = handle.token
        return record
    }

    public func presentation(id: UUID, in container: OverlayContainerID) -> OverlayHandle? {
        accessAddress(container)
        return matchingHandle(id: id, in: container)
    }

    func matchingHandle(id: UUID, in container: OverlayContainerID) -> OverlayHandle? {
        guard let lane = lanes[container] else { return nil }
        return currentRecord(id: id, in: lane)?.handle
    }

    private func currentRecord(id: UUID, in lane: OverlayLane) -> OverlayRecord? {
        guard !lane.tearingDown, let token = lane.identifiers[id], let record = lane.records[token],
            record.removalReason == nil
        else { return nil }
        return record
    }

    public func snapshot(in container: OverlayContainerID) -> OverlaySnapshot? {
        accessAddress(container)
        guard let lane = lanes[container], !lane.tearingDown else { return nil }
        return snapshot(lane)
    }

    private func snapshot(_ lane: OverlayLane) -> OverlaySnapshot {
        func entry(_ record: OverlayRecord) -> OverlaySnapshot.Entry {
            .init(id: record.handle.id, state: record.handle.currentState)
        }
        return OverlaySnapshot(
            presented: lane.visible.map(entry),
            queued: lane.pendingAdmissions.compactMap { lane.records[$0].map(entry) },
            occupiedCount: lane.slots.count,
            isMounted: lane.host != nil,
            isActive: lane.isActive
        )
    }

    func publish(_ lane: OverlayLane) {
        schedulePublication(of: lane)
        drainEvents()
    }

    func schedulePublication(of lane: OverlayLane) {
        guard lanes[lane.id] === lane, !lane.tearingDown else { return }
        let state = OverlayLane.AddressState(mount: lane.host?.mount, snapshot: snapshot(lane))
        if lane.publishedAddress != state {
            lane.publishedAddress = state
            changedAddresses.insert(lane.id)
        }
        notifyHost(lane)
    }

    @discardableResult
    func register(
        _ id: OverlayContainerID,
        configuration: OverlayContainerConfiguration,
        host: OverlayHost
    ) -> Bool {
        guard !invalidated, lanes[id]?.tearingDown != true else { return false }
        guard lanes[id]?.host == nil else {
            OverlayLogger.debug("Container \(id.rawValue) already has a registered host")
            return false
        }
        let lane: OverlayLane
        if let existing = lanes[id] {
            lane = existing
            // Keep admission unavailable while old sources re-check their bindings.
            eventDeferrals += 1
            for record in Array(lane.records.values) { record.reconcileBinding?() }
            eventDeferrals -= 1
            guard lanes[id] === lane, !invalidated, lane.host == nil else {
                drainEvents()
                return false
            }
            applyConfiguration(configuration, to: lane)
            admitDueCandidate(in: lane, reconnecting: true)
            lane.host = host
            refill(lane)
        } else {
            lane = OverlayLane(id: id, configuration: configuration, host: host)
            lanes[id] = lane
        }
        publish(lane)
        return lane.host?.mount == host.mount
    }

    func unregister(_ id: OverlayContainerID, mount: OverlayMount) {
        guard let lane = lanes[id], lane.host?.mount == mount else { return }
        pauseActiveClocks(in: lane)
        lane.host = nil
        lane.pendingHostUpdate = nil
        clearDepartures(in: lane)
        for record in lane.records.values { record.mountedIn = nil }
        publish(lane)
    }

    func updateHostHandler(
        _ handler: OverlayEventHandler?, in id: OverlayContainerID, mount: OverlayMount
    ) {
        guard lanes[id]?.host?.mount == mount else { return }
        lanes[id]?.host?.onEvent = handler
    }

    func setScenePhase(_ phase: ScenePhase, in id: OverlayContainerID, mount: OverlayMount) {
        guard let lane = lanes[id], lane.host?.mount == mount, lane.host?.scenePhase != phase else {
            return
        }
        if phase == .active {
            // Expired work joins the inactive queue before its latest admission is selected.
            admitDueCandidate(in: lane)
        } else {
            pauseActiveClocks(in: lane)
        }
        lane.host?.scenePhase = phase
        if phase == .background { clearDepartures(in: lane) }
        if phase != .active { admitDueCandidate(in: lane) }
        if phase == .active {
            for record in lane.records.values { resumeReading(record, in: lane) }
        }
        refill(lane)
        publish(lane)
    }

    func updateConfiguration(
        _ configuration: OverlayContainerConfiguration, in id: OverlayContainerID,
        mount: OverlayMount
    ) {
        guard let lane = lanes[id], lane.host?.mount == mount else { return }
        guard applyConfiguration(configuration, to: lane) else { return }
        refill(lane)
        publish(lane)
    }

    @discardableResult
    private func applyConfiguration(
        _ configuration: OverlayContainerConfiguration, to lane: OverlayLane
    ) -> Bool {
        let previous = lane.configuration
        let hadCapacity = lane.hasCapacity
        let updated = configuration.normalized(
            preservingPolicyOf: previous.queue, diagnostics: &lane.configurationDiagnostics)
        lane.configuration = updated
        if !hadCapacity && lane.hasCapacity { startRefillDelay(in: lane) }
        guard !updated.hasSameCanvas(as: previous) else { return false }
        lane.configurationRevision = UUID()
        return true
    }

    func canMount(_ record: OverlayRecord, in lane: OverlayLane) -> Bool {
        guard record.handle.currentState == .scheduled else { return true }
        guard !withdrawIfNeeded(record, in: lane) else {
            lane.host?.clear([record.handle.token])
            refill(lane)
            publish(lane)
            return false
        }
        return true
    }

    func receive(_ signal: OverlayHostSignal, in id: OverlayContainerID) {
        guard let lane = lanes[id], lane.host?.mount == signal.mount,
            let record = lane.records[signal.presentationToken]
        else { return }

        let handle = record.handle
        switch signal.phase {
        case .mounted:
            guard lane.isActive, record.mountedIn == nil else { return }
            switch handle.currentState {
            case .scheduled:
                guard canMount(record, in: lane) else { return }
                record.mountedIn = signal.mount
                handle.updateState(.presenting)
                enqueue(.mounted, for: record, in: lane)
            case .presenting:
                record.mountedIn = signal.mount
            default:
                return
            }
        case .presented:
            guard record.mountedIn == signal.mount, handle.currentState == .presenting else {
                return
            }
            handle.updateState(.presented)
            handle.presentationReceipt.resolve(.presented)
            enqueue(.presented, for: record, in: lane)
            startReading(record, in: lane)
        case .removed:
            guard record.mountedIn == signal.mount, let reason = record.removalReason else {
                return
            }
            finish(record, in: lane, result: .removed(reason), phase: .removed(reason))
            refill(lane)
        case .restored:
            guard lane.isActive, record.mountedIn == nil, handle.currentState == .presented else {
                return
            }
            record.mountedIn = signal.mount
            resumeReading(record, in: lane)
        }
        publish(lane)
    }

    func dismiss(_ handle: OverlayHandle, animated: Bool) {
        guard let lane = lanes[handle.containerID], !lane.tearingDown,
            let record = lane.records[handle.token], record.removalReason == nil
        else { return }
        retire(record, in: lane, motion: .ordinary(animated: animated), reason: .dismissed)
        refill(lane)
        publish(lane)
    }

    // Defer rendering until after the command and its synchronous callbacks return.
    // Even a host that reports mounting immediately must see the committed request.
    func notifyHost(_ lane: OverlayLane) {
        guard let mount = lane.host?.mount, lane.pendingHostUpdate != mount else { return }
        lane.pendingHostUpdate = mount
        Task { @MainActor [weak lane] in
            guard let lane, lane.pendingHostUpdate == mount else { return }
            lane.pendingHostUpdate = nil
            guard let host = lane.host, host.mount == mount else { return }
            host.changed()
        }
    }

    func finish(
        _ record: OverlayRecord, in lane: OverlayLane, result: OverlayHandle.FinishResult,
        phase: OverlayEvent.Phase
    ) {
        let handle = record.handle
        guard !lane.tearingDown, lane.records[handle.token] === record else { return }
        let hadCapacity = lane.hasCapacity
        lane.removeFromSlot(record)
        lane.waiting.removeAll { $0 == handle.token }
        if !hadCapacity && lane.hasCapacity { startRefillDelay(in: lane) }
        if lane.debounceCandidate == handle.token {
            lane.debounceCandidate = nil
            lane.debounceCountdown?.cancel()
            lane.debounceCountdown = nil
        }
        record.reading?.cancel()
        record.reading = nil
        lane.records.removeValue(forKey: handle.token)
        lane.identifiers.removeValue(forKey: handle.id)
        handle.updateState(.finished(result))
        handle.finishReceipt.resolve(result)
        resetBinding(for: record)
        enqueue(phase, for: record, in: lane)
    }

    func resetBinding(for record: OverlayRecord) {
        if let reset = record.resetBinding { bindingsToReset.append(reset) }
        record.resetBinding = nil
        record.reconcileBinding = nil
        record.refreshAdmission = nil
    }

    func enqueue(_ phase: OverlayEvent.Phase, for record: OverlayRecord, in lane: OverlayLane) {
        let event = OverlayEvent(id: record.handle.id, containerID: lane.id, phase: phase)
        let mount = lane.host?.mount
        pending.append(
            Delivery(event: event) {
                (record.currentOnEvent, lane.host?.mount == mount ? lane.host?.onEvent : nil)
            })
    }

    public func observeEvents(
        in container: OverlayContainerID, perform handler: @escaping OverlayEventHandler
    ) -> OverlayObservation {
        guard !invalidated else { return OverlayObservation(nil) }
        let token = OverlayObservation(handler)
        subscriptions[container, default: []].removeAll { $0.value?.handler == nil }
        subscriptions[container, default: []].append(WeakOverlayObservation(value: token))
        return token
    }

    private func handlers(for id: OverlayContainerID) -> [OverlayEventHandler] {
        guard var observers = subscriptions[id] else { return [] }
        observers.removeAll { $0.value?.handler == nil }
        subscriptions[id] = observers.isEmpty ? nil : observers
        return observers.compactMap { $0.value?.handler }
    }

    public func invalidate(in container: OverlayContainerID) {
        guard let lane = lanes[container], !lane.tearingDown else { return }
        tearDown([lane])
    }

    public func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        OverlaySharedStorage.replaceIfCurrent(self)
        tearDown(
            lanes.values.filter { !$0.tearingDown }.sorted { $0.id.rawValue < $1.id.rawValue })
    }

    private struct Teardown {
        let lane: OverlayLane
        let host: OverlayHost?
        let entries: [(OverlayRecord, OverlayEventHandler?)]
    }

    private func tearDown(_ lanes: [OverlayLane]) {
        eventDeferrals += 1
        defer {
            eventDeferrals -= 1
            drainEvents()
        }
        let batches = lanes.map { lane in
            let departures = lane.slots.flatMap(\.departing).compactMap { lane.records[$0] }
            let waiting = lane.pendingAdmissions.compactMap { lane.records[$0] }
            let records = lane.visible + departures + waiting
            let batch = Teardown(
                lane: lane, host: lane.host, entries: records.map { ($0, $0.currentOnEvent) })
            lane.tearingDown = true
            lane.host = nil
            lane.pendingHostUpdate = nil
            lane.refillCountdown?.cancel()
            lane.refillCountdown = nil
            return batch
        }
        for batch in batches {
            batch.host?.clear(Set(batch.entries.map { $0.0.handle.token }))
        }
        for batch in batches {
            for (record, item) in batch.entries {
                let handle = record.handle
                handle.presentationReceipt.resolve(.invalidatedBeforePresentation)
                let result: OverlayHandle.FinishResult
                let phase: OverlayEvent.Phase
                switch handle.currentState {
                case .debouncing, .queued, .scheduled:
                    result = .invalidatedBeforeMount
                    phase = .invalidatedBeforeMount
                case .presenting, .presented, .dismissing:
                    let reason = record.removalReason ?? .invalidated
                    result = .removed(reason)
                    phase = .removed(reason)
                case .finished:
                    continue
                }
                let event = OverlayEvent(id: handle.id, containerID: batch.lane.id, phase: phase)
                let host = batch.host?.onEvent
                pending.append(Delivery(event: event) { (item, host) })
                record.reading?.cancel()
                record.reading = nil
                handle.updateState(.finished(result))
                handle.finishReceipt.resolve(result)
                resetBinding(for: record)
            }
            batch.lane.debounceCountdown?.cancel()
            batch.lane.debounceCountdown = nil
        }
        // Keep the address reserved until every setter has returned. Public
        // queries already treat a lane in teardown as unavailable.
        flushBindings()
        for batch in batches {
            self.lanes.removeValue(forKey: batch.lane.id)
            changedAddresses.insert(batch.lane.id)
        }
    }

    private func flushBindings() {
        let resets = bindingsToReset
        bindingsToReset.removeAll(keepingCapacity: true)
        for reset in resets { reset() }
    }

    private func flushChanges() {
        eventDeferrals += 1
        defer { eventDeferrals -= 1 }
        while !bindingsToReset.isEmpty || !changedHandles.isEmpty || !changedAddresses.isEmpty {
            flushBindings()
            let handles = changedHandles.values
            changedHandles.removeAll(keepingCapacity: true)
            for handle in handles { handle.publishStateChange() }
            let addresses = changedAddresses
            changedAddresses.removeAll(keepingCapacity: true)
            for id in addresses {
                addressRegistrar.withMutation(
                    of: self, keyPath: \OverlayController.[trackedAddress: id]
                ) {}
            }
        }
    }

    func deferEventDelivery(_ mutations: () -> Void) {
        eventDeferrals += 1
        defer { eventDeferrals -= 1 }
        mutations()
    }

    func drainEvents() {
        guard eventDeferrals == 0 else { return }
        flushChanges()
        guard !delivering else { return }

        delivering = true
        var index = 0
        while index < pending.count {
            let delivery = pending[index]
            index += 1
            let (item, host) = delivery.callbacks()
            let observers = handlers(for: delivery.event.containerID)
            item?(delivery.event)
            host?(delivery.event)
            for observer in observers { observer(delivery.event) }
        }
        pending.removeAll(keepingCapacity: true)
        delivering = false
        if invalidated {
            for observer in subscriptions.values.flatMap({ $0 }) { observer.value?.cancel() }
            subscriptions.removeAll()
        }
    }
}
