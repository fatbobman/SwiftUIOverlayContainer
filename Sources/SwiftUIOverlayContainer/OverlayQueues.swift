public import Foundation
import SwiftUI

extension OverlayController {
    func admit(_ record: OverlayRecord, in lane: OverlayLane) {
        if lane.configuration.queue == .oneByOne {
            if lane.isActive {
                if let slot = lane.slots.first {
                    let old = slot.owner.flatMap { lane.records[$0] }
                    transfer(slot.id, from: old, to: record, in: lane, motion: record.entrance)
                } else {
                    schedule(record, in: lane)
                }
            } else {
                let previous = lane.waiting.first.flatMap { lane.records[$0] }
                enqueueForAdmission(record, in: lane)
                if let previous {
                    endBeforeMount(previous, in: lane, replaced: true)
                }
            }
            return
        }
        if lane.isActive && lane.hasCapacity && lane.waiting.isEmpty {
            schedule(record, in: lane)
        } else {
            enqueueForAdmission(record, in: lane)
            refill(lane)
        }
    }

    private func enqueueForAdmission(_ record: OverlayRecord, in lane: OverlayLane) {
        record.handle.updateState(.queued)
        lane.waiting.append(record.handle.token)
    }

    func schedule(_ record: OverlayRecord, in lane: OverlayLane) {
        record.handle.updateState(.scheduled)
        lane.appendSlot(for: record)
    }

    func refill(_ lane: OverlayLane) {
        if lane.configuration.queue == .oneByOne {
            guard lane.isActive else { return }
            if let record = nextWaiting(in: lane) {
                lane.waiting.removeFirst()
                admit(record, in: lane)
            }
            return
        }
        refillWithDelay(lane)
    }

    func withdrawIfNeeded(_ record: OverlayRecord, in lane: OverlayLane) -> Bool {
        guard record.refreshAdmission?() == false else { return false }
        endBeforeMount(record, in: lane, replaced: false)
        return true
    }

    func nextWaiting(in lane: OverlayLane) -> OverlayRecord? {
        while let token = lane.waiting.first, let record = lane.records[token] {
            if !withdrawIfNeeded(record, in: lane) { return record }
        }
        return nil
    }

    func replace(
        _ handle: OverlayHandle, id: UUID, includingQueued: Bool,
        transition: OverlayReplacementTransition,
        presentation: OverlayPresentationConfiguration, onEvent: OverlayEventHandler?,
        content: @escaping @MainActor () -> AnyView
    ) throws(OverlayRequestError) -> OverlayHandle {
        guard !invalidated, let lane = lanes[handle.containerID], lane.host != nil else {
            throw .containerUnavailable
        }
        guard let old = lane.records[handle.token], old.removalReason == nil else {
            throw .presentationUnavailable
        }
        let waitingIndex = lane.waiting.firstIndex(of: handle.token)
        let isDebouncing = lane.debounceCandidate == handle.token
        if waitingIndex != nil || isDebouncing {
            guard includingQueued else { throw .presentationQueued }
        } else {
            guard lane.isActive else { throw .containerInactive }
        }
        guard lane.identifiers[id] == nil else { throw .idInUse(id) }

        let record = makeRecord(
            id: id, in: lane, style: presentation, animated: true, onEvent: onEvent,
            content: content)
        if isDebouncing {
            record.handle.updateState(.debouncing)
            lane.debounceCandidate = record.handle.token
            endBeforeMount(old, in: lane, replaced: true)
        } else if let waitingIndex {
            record.handle.updateState(.queued)
            lane.waiting[waitingIndex] = record.handle.token
            endBeforeMount(old, in: lane, replaced: true)
        } else if let slotID = old.slotID {
            let motion: OverlayMotion =
                old.handle.currentState == .scheduled
                ? record.entrance : .replacement(transition)
            transfer(slotID, from: old, to: record, in: lane, motion: motion)
        }
        publish(lane)
        return record.handle
    }

    private func transfer(
        _ slotID: UUID, from old: OverlayRecord?, to record: OverlayRecord, in lane: OverlayLane,
        motion: OverlayMotion
    ) {
        guard let index = lane.slots.firstIndex(where: { $0.id == slotID }) else { return }
        record.handle.updateState(.scheduled)
        record.entrance = motion
        record.slotID = slotID
        // The incoming record owns the slot before the old record can be settled.
        lane.slots[index].owner = record.handle.token
        if let old { retire(old, in: lane, motion: motion, reason: .replaced) }
    }

    func retire(
        _ record: OverlayRecord, in lane: OverlayLane, motion: OverlayMotion,
        reason: OverlayHandle.RemovalReason, frozenIndex: Int? = nil
    ) {
        let handle = record.handle
        switch handle.currentState {
        case .debouncing, .queued, .scheduled:
            endBeforeMount(record, in: lane, replaced: reason == .replaced)
        case .presenting, .presented:
            handle.presentationReceipt.resolve(
                reason == .replaced ? .replacedBeforePresentation : .dismissedBeforePresentation)
            handle.updateState(.dismissing)
            record.reading?.cancel()
            record.reading = nil
            record.frozenIndex =
                frozenIndex ?? lane.visible.firstIndex { $0.slotID == record.slotID }
            record.removalReason = reason
            record.exit = motion
            resetBinding(for: record)
            if let index = lane.slots.firstIndex(where: { $0.id == record.slotID }) {
                if lane.slots[index].owner == handle.token { lane.slots[index].owner = nil }
                lane.slots[index].departing.append(handle.token)
            }
            let hostCleared =
                lane.isActive && reason == .dismissed && record.mountedIn != nil
                && lane.host?.removeImmediately(handle.token, motion, record.style) == true
            if lane.isActive, record.mountedIn == nil || hostCleared {
                finish(record, in: lane, result: .removed(reason), phase: .removed(reason))
            }
        case .dismissing, .finished:
            return
        }
        if !lane.isActive, let slotID = record.slotID {
            clearDepartures(in: lane, slotID: slotID)
        }
    }

    func clearDepartures(in lane: OverlayLane, slotID: UUID? = nil) {
        let tokens = lane.slots
            .filter { slotID == nil || $0.id == slotID }
            .flatMap(\.departing)
        guard !tokens.isEmpty else { return }
        lane.host?.clear(Set(tokens))
        for token in tokens {
            guard let record = lane.records[token], let reason = record.removalReason else {
                continue
            }
            finish(record, in: lane, result: .removed(reason), phase: .removed(reason))
        }
    }

    func endBeforeMount(_ record: OverlayRecord, in lane: OverlayLane, replaced: Bool) {
        record.handle.presentationReceipt.resolve(
            replaced ? .replacedBeforeMount : .cancelledBeforeMount)
        finish(
            record, in: lane,
            result: replaced ? .replacedBeforeMount : .cancelledBeforeMount,
            phase: replaced ? .replacedBeforeMount : .cancelledBeforeMount
        )
    }

    public func dismiss(id: UUID, in container: OverlayContainerID, animated: Bool = true) {
        if let handle = matchingHandle(id: id, in: container) {
            dismiss(handle, animated: animated)
        }
    }

    public func dismissTop(in container: OverlayContainerID, animated: Bool = true) {
        dismissTop(in: .containers([container]), animated: animated)
    }

    public func dismissTop(in selection: OverlayContainerSelection, animated: Bool = true) {
        dismiss(selection, animated: animated) { Array($0.visible.prefix(1)) }
    }

    public func dismissAll(in container: OverlayContainerID, animated: Bool = true) {
        dismissAll(in: .containers([container]), animated: animated)
    }

    public func dismissAll(in selection: OverlayContainerSelection, animated: Bool = true) {
        dismiss(selection, animated: animated) { lane in
            lane.pendingAdmissions.compactMap { lane.records[$0] } + lane.visible
        }
    }

    public func dismissAllPresented(in container: OverlayContainerID, animated: Bool = true) {
        dismissAllPresented(in: .containers([container]), animated: animated)
    }

    public func dismissAllPresented(in selection: OverlayContainerSelection, animated: Bool = true)
    {
        dismiss(selection, animated: animated) { $0.visible }
    }

    private func dismiss(
        _ selection: OverlayContainerSelection, animated: Bool,
        targets: (OverlayLane) -> [OverlayRecord]
    ) {
        let candidates: [OverlayContainerID]
        switch selection {
        case .containers(let ids):
            candidates = ids
        case .all:
            candidates = lanes.keys.sorted { $0.rawValue < $1.rawValue }
        case .allExcept(let ids):
            let excluded = Set(ids)
            candidates = lanes.keys.filter { !excluded.contains($0) }.sorted {
                $0.rawValue < $1.rawValue
            }
        }

        var seen: Set<OverlayContainerID> = []
        let batch = candidates.compactMap { id -> (OverlayLane, [OverlayRecord])? in
            guard seen.insert(id).inserted, let lane = lanes[id], !lane.tearingDown else {
                return nil
            }
            return (lane, targets(lane))
        }
        deferEventDelivery {
            for (lane, records) in batch where !records.isEmpty {
                let indices = Dictionary(
                    uniqueKeysWithValues: lane.visible.enumerated().map {
                        ($0.element.handle.token, $0.offset)
                    })
                for record in records {
                    retire(
                        record, in: lane, motion: .ordinary(animated: animated), reason: .dismissed,
                        frozenIndex: indices[record.handle.token])
                }
                refill(lane)
                schedulePublication(of: lane)
            }
        }
        drainEvents()
    }
}
