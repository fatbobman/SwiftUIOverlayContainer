import Foundation
import Observation
import SwiftUI

/// Projects one presentation into the stable layers used by SwiftUI animation.
@Observable final class OverlayRenderCard: Identifiable {
    nonisolated let id: UUID
    let style: ResolvedPresentation
    let handle: OverlayHandle
    var content: @MainActor () -> AnyView
    var alignment: Alignment
    var depth = 0.0
    var index = 0
    var shellVisible = false
    var contentVisible = false
    var renderIdentity = UUID()
    var renderIdentityWhenPurged = 0
    var backdropPaintID: UUID
    var interactive = true
    @ObservationIgnored var contentRevision: UUID
    @ObservationIgnored var layerReady = false
    @ObservationIgnored var activated = false
    @ObservationIgnored var entranceCompleted = false
    @ObservationIgnored var exitStarted = false

    init(_ record: OverlayRecord) {
        id = record.handle.token
        backdropPaintID = record.handle.token
        handle = record.handle
        style = record.style
        content = record.content
        contentRevision = record.contentRevision
        alignment = record.style.alignment
        if case .ordinary = record.entrance { shellVisible = true }
    }

    func clear() {
        renderIdentity = UUID()
        renderIdentityWhenPurged &+= 1
        shellVisible = false
        contentVisible = false
        activated = false
        entranceCompleted = false
    }
}

/// Groups an incoming card and its outgoing predecessors under one SwiftUI identity.
@Observable final class OverlayRenderSlot: Identifiable {
    nonisolated let id: UUID
    var cards: [OverlayRenderCard] = []
    var owner: UUID?
    var index = 0
    var backdropHandoff: OverlayBackdropHandoff?
    var depth = 0.0

    init(id: UUID) { self.id = id }
}

/// Reconciles a registered lane with the view tree and returns animation receipts.
@Observable final class OverlayRenderCanvas {
    private(set) var slots: [OverlayRenderSlot] = []
    private(set) var configuration: OverlayContainerConfiguration?
    private(set) var sharedBackdrop: ResolvedBackdrop?
    @ObservationIgnored let fallbackController = OverlaySharedStorage.current
    @ObservationIgnored private var cards: [UUID: OverlayRenderCard] = [:]
    @ObservationIgnored private var configurationRevision: UUID?
    @ObservationIgnored private(set) var controller: OverlayController?
    @ObservationIgnored private(set) var id: OverlayContainerID?
    @ObservationIgnored private var mount: OverlayMount?
    @ObservationIgnored private let registrationID = UUID()
    @ObservationIgnored private var lastDeclaration: UUID?
    @ObservationIgnored private var pendingDeclaration: (@MainActor () -> Void)?
    @ObservationIgnored private var declarationScheduled = false
    @ObservationIgnored var reduceMotion = false

    func attach(
        to controller: OverlayController, id: OverlayContainerID,
        configuration: OverlayContainerConfiguration, phase: ScenePhase, reduceMotion: Bool,
        onEvent: OverlayEventHandler?
    ) {
        guard mount == nil else { return }
        let mount = OverlayMount(registrationID: registrationID)
        self.controller = controller
        self.id = id
        self.mount = mount
        self.reduceMotion = reduceMotion
        let host = OverlayHost(
            mount: mount, scenePhase: phase, onEvent: onEvent,
            changed: { [weak self] in self?.synchronize() },
            clear: { [weak self] in self?.clear($0) },
            removeImmediately: { [weak self] token, motion, style in
                guard let self, motion.removalAnimation(style, reduced: self.reduceMotion) == nil
                else {
                    return false
                }
                self.clear([token], retainingOtherBackdrops: true)
                return true
            })
        _ = controller.register(id, configuration: configuration, host: host)
    }

    func detach() {
        guard let id, let mount else { return }
        controller?.unregister(id, mount: mount)
        clear(Set(cards.keys))
        self.mount = nil
        lastDeclaration = nil
        pendingDeclaration = nil
        self.controller = nil
        self.id = nil
        configuration = nil
        sharedBackdrop = nil
        configurationRevision = nil
    }

    func stage(
        _ declaration: UUID, id: OverlayContainerID, configuration: OverlayContainerConfiguration,
        onEvent: OverlayEventHandler?
    ) {
        guard lastDeclaration != declaration, let mountedID = self.id, let mount else { return }
        lastDeclaration = declaration
        if mountedID != id { OverlayLogger.debug("A mounted container keeps its first ID") }
        controller?.updateHostHandler(onEvent, in: mountedID, mount: mount)
        pendingDeclaration = { [weak self] in
            self?.controller?.updateConfiguration(configuration, in: mountedID, mount: mount)
        }
        guard !declarationScheduled else { return }
        declarationScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.declarationScheduled = false
            let latest = self.pendingDeclaration
            self.pendingDeclaration = nil
            latest?()
        }
    }

    func setPhase(_ phase: ScenePhase) {
        guard let id, let mount else { return }
        controller?.setScenePhase(phase, in: id, mount: mount)
    }

    private var lane: OverlayLane? {
        guard let id, let mount, let lane = controller?.lanes[id], lane.host?.mount == mount else {
            return nil
        }
        return lane
    }

    private func synchronize() {
        guard let lane else { return }
        withoutOverlayAnimation {
            if configurationRevision != lane.configurationRevision {
                configuration = lane.configuration
                sharedBackdrop = ResolvedBackdrop(lane.configuration.sharedBackdrop)
                configurationRevision = lane.configurationRevision
            }
            let slotMap = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0) })
            let indexMap = Dictionary(
                uniqueKeysWithValues: lane.visible.enumerated().compactMap { index, record in
                    record.slotID.map { ($0, index) }
                })
            let projected = lane.slots.map { slot in
                project(slot, existing: slotMap[slot.id], index: indexMap[slot.id], in: lane)
            }
            if slots.map(\.id) != projected.map(\.id) { slots = projected }
            cards = Dictionary(uniqueKeysWithValues: projected.flatMap(\.cards).map { ($0.id, $0) })
        }
        for slot in slots {
            for card in slot.cards where card.layerReady { activate(card, in: lane) }
        }
        for slot in slots where slot.owner == nil {
            fadeBackdropAfterOwnerLeaves(slot, in: lane)
        }
        driveDepartures(in: lane)
    }

    private func project(
        _ slot: OverlaySlot, existing: OverlayRenderSlot?, index: Int?, in lane: OverlayLane
    ) -> OverlayRenderSlot {
        let renderSlot = existing ?? OverlayRenderSlot(id: slot.id)
        let tokens = slot.departing + (slot.owner.map { [$0] } ?? [])
        let projected = tokens.enumerated().compactMap { position, token -> OverlayRenderCard? in
            guard let record = lane.records[token] else { return nil }
            let card = cards[token] ?? OverlayRenderCard(record)
            let alignment = record.style.alignmentOverride ?? lane.configuration.canvasAlignment
            if card.alignment != alignment { card.alignment = alignment }
            if let displayIndex = token == slot.owner ? index : record.frozenIndex,
                card.index != displayIndex
            {
                card.index = displayIndex
            }
            let interactive = token == slot.owner
            if card.interactive != interactive { card.interactive = interactive }
            let depth: Double
            if case .replacement(.fadeOut) = record.exit {
                depth = Double(tokens.count + position)
            } else {
                depth = Double(position)
            }
            if card.depth != depth { card.depth = depth }
            if record.contentRevision != card.contentRevision {
                card.contentRevision = record.contentRevision
                card.content = record.content
            }
            if !lane.isActive, record.handle.currentState == .scheduled, card.activated {
                card.clear()
                if case .ordinary = record.entrance { card.shellVisible = true }
            }
            return card
        }
        if renderSlot.cards.map(\.id) != projected.map(\.id) { renderSlot.cards = projected }
        if renderSlot.owner != slot.owner {
            let previousOwner = renderSlot.owner
            renderSlot.owner = slot.owner
            stageBackdropHandoff(for: renderSlot, from: previousOwner, slot: slot, in: lane)
        }
        releaseSettledBackdropHandoff(in: renderSlot)
        let departingIndex = slot.departing.last.flatMap { lane.records[$0]?.frozenIndex }
        let placement = index ?? departingIndex ?? lane.slots.count
        if renderSlot.index != placement { renderSlot.index = placement }
        let depth = -Double(placement)
        if renderSlot.depth != depth { renderSlot.depth = depth }
        return renderSlot
    }

    private func stageBackdropHandoff(
        for rendered: OverlayRenderSlot, from previousOwner: UUID?, slot: OverlaySlot,
        in lane: OverlayLane
    ) {
        // A departing owner can still be halfway through its backdrop fade.
        guard let owner = slot.owner else { return }
        guard lane.configuration.layout == .stacking,
            let incoming = lane.records[owner], let card = rendered.cards.last
        else {
            rendered.backdropHandoff = nil
            return
        }
        switch incoming.entrance {
        case .ordinary:
            // A normal one-by-one admission uses its usual backdrop transition
            // while the prior replacement's visible layers finish fading out.
            rendered.backdropHandoff?.admitOrdinary(card)
        case .replacement:
            if let handoff = rendered.backdropHandoff {
                // Keep the current render values available for the next interpolation.
                handoff.replace(to: card, from: previousOwner)
                handoff.pruneRetiredPaints(retaining: Set(rendered.cards.map(\.id)))
            } else {
                // An older card may still be drawing its ordinary exit across an unmasked owner.
                let from = OverlayBackdropPaint.ordinary(rendered.cards.filter { $0 !== card })
                if !from.isEmpty || card.style.backdrop != nil {
                    rendered.backdropHandoff = OverlayBackdropHandoff(
                        from: from, to: card, previousOwner: previousOwner)
                }
            }
        }
    }

    private func startBackdropHandoff(for card: OverlayRenderCard, animation: Animation?) {
        guard let slot = slots.first(where: { $0.owner == card.id }),
            let handoff = slot.backdropHandoff, handoff.destination == card.id, !handoff.started
        else { return }
        handoff.started = true
        // A normal admission can leave the previous opacity animation running.
        if handoff.hasReachedTarget, animation != nil || handoff.preservesOrdinaryTransition {
            withoutOverlayAnimation { releaseSettledBackdropHandoff(in: slot) }
            return
        }
        guard let animation else {
            handoff.animationRevision = nil
            withoutOverlayAnimation {
                handoff.revealDestination()
                releaseSettledBackdropHandoff(in: slot)
            }
            return
        }
        let revision = UUID()
        handoff.animationRevision = revision
        withAnimation(animation, completionCriteria: .removed) {
            handoff.revealDestination()
        } completion: { [weak self, weak slot, weak handoff] in
            guard let self, let slot, let handoff, slot.backdropHandoff === handoff,
                handoff.animationRevision == revision
            else { return }
            handoff.animationRevision = nil
            withoutOverlayAnimation { self.releaseSettledBackdropHandoff(in: slot) }
        }
    }

    private func releaseSettledBackdropHandoff(in slot: OverlayRenderSlot) {
        guard let handoff = slot.backdropHandoff else { return }
        handoff.pruneRetiredPaints(retaining: Set(slot.cards.map(\.id)))
        guard slot.owner != nil,
            handoff.started, handoff.animationRevision == nil,
            handoff.hasReachedTarget, !handoff.suppressesPredecessor(in: slot.cards)
        else { return }
        slot.backdropHandoff = nil
    }

    private func fadeBackdropAfterOwnerLeaves(_ slot: OverlayRenderSlot, in lane: OverlayLane) {
        guard let handoff = slot.backdropHandoff, !handoff.leaving,
            !handoff.preservesOrdinaryTransition,
            lane.records[handoff.destination] == nil
        else { return }
        handoff.leaving = true
        withoutOverlayAnimation { handoff.holdOrdinaryPaint() }
        let departure = slot.cards.last.flatMap { lane.records[$0.id] }
        if let departure,
            let animation = departure.exit?.removalAnimation(departure.style, reduced: reduceMotion)
        {
            withAnimation(animation) { handoff.markAllHidden() }
        } else {
            withoutOverlayAnimation { handoff.markAllHidden() }
        }
    }

    func layerReady(_ card: OverlayRenderCard) {
        guard cards[card.id] === card else { return }
        card.layerReady = true
        if let lane {
            activate(card, in: lane)
            driveDepartures(in: lane)
        }
    }

    private func activate(_ card: OverlayRenderCard, in lane: OverlayLane) {
        guard lane.isActive, cards[card.id] === card, !card.activated,
            let record = lane.records[card.id], record.removalReason == nil,
            controller?.canMount(record, in: lane) == true
        else { return }
        if card.contentRevision != record.contentRevision {
            card.contentRevision = record.contentRevision
            card.content = record.content
        }
        card.activated = true
        let rev = card.renderIdentity
        let motion = record.entrance
        let isNew = record.handle.currentState == .scheduled
        let animation = isNew ? motion.insertionAnimation(card.style, reduced: reduceMotion) : nil
        let backdropAnimation: Animation?
        switch motion {
        case .ordinary:
            backdropAnimation = animation
        case .replacement(.identity):
            backdropAnimation = nil
        case .replacement:
            backdropAnimation = reduceMotion ? nil : .easeInOut(duration: 0.2)
        }
        startBackdropHandoff(for: card, animation: backdropAnimation)
        let insert = {
            card.shellVisible = true
            card.contentVisible = true
        }
        if let animation {
            withoutOverlayAnimation {
                switch motion {
                case .ordinary: card.shellVisible = true
                case .replacement: card.contentVisible = true
                }
            }
            withAnimation(animation, completionCriteria: .removed) {
                switch motion {
                case .ordinary: card.contentVisible = true
                case .replacement: card.shellVisible = true
                }
            } completion: { [weak self, weak card] in
                guard let self, let card, self.cards[card.id] === card, card.renderIdentity == rev
                else {
                    return
                }
                card.entranceCompleted = true
                self.reportPresentedIfReady(card)
            }
        } else {
            withoutOverlayAnimation(insert)
            card.entranceCompleted = true
        }
    }

    func didAppear(_ card: OverlayRenderCard, revision: UUID) {
        guard cards[card.id] === card, card.renderIdentity == revision,
            card.activated, let lane, lane.isActive,
            let record = lane.records[card.id], record.removalReason == nil
        else { return }
        if record.handle.currentState == .presented {
            signal(.restored, card)
        } else {
            signal(.mounted, card)
            reportPresentedIfReady(card)
        }
    }

    private func reportPresentedIfReady(_ card: OverlayRenderCard) {
        guard card.entranceCompleted, let mount, let record = lane?.records[card.id],
            record.mountedIn == mount
        else { return }
        signal(.presented, card)
    }

    private func driveDepartures(in lane: OverlayLane) {
        for slot in lane.slots {
            if let owner = slot.owner, cards[owner]?.activated != true { continue }
            let renderSlot = slots.first { $0.id == slot.id }
            for token in slot.departing {
                guard let card = cards[token], let motion = lane.records[token]?.exit,
                    !card.exitStarted
                else { continue }
                card.exitStarted = true
                remove(card, motion: motion, handoff: renderSlot?.backdropHandoff)
            }
        }
    }

    private func remove(
        _ card: OverlayRenderCard, motion: OverlayMotion, handoff: OverlayBackdropHandoff?
    ) {
        let revision = card.renderIdentity
        let remove = {
            switch motion {
            case .ordinary:
                handoff?.removeOrdinaryContent(of: card)
                card.contentVisible = false
            case .replacement: card.shellVisible = false
            }
        }
        if let animation = motion.removalAnimation(card.style, reduced: reduceMotion) {
            withAnimation(animation, completionCriteria: .removed) {
                remove()
            } completion: { [weak self, weak card] in
                guard let self, let card, self.cards[card.id] === card,
                    card.renderIdentity == revision
                else { return }
                self.signal(.removed, card)
            }
        } else {
            withoutOverlayAnimation {
                remove()
                card.clear()
            }
            signal(.removed, card)
        }
    }

    private func clear(_ tokens: Set<UUID>, retainingOtherBackdrops: Bool = false) {
        withoutOverlayAnimation {
            for token in tokens { cards.removeValue(forKey: token)?.clear() }
            for slot in slots {
                if slot.cards.contains(where: { tokens.contains($0.id) }) {
                    if retainingOtherBackdrops {
                        // An immediate dismissal ends this card's paint and leaves older exits running.
                        for card in slot.cards where tokens.contains(card.id) {
                            slot.backdropHandoff?.removeOrdinaryContent(of: card)
                        }
                    } else {
                        // A forced clear can outlive its animation callback while the scene is inactive.
                        slot.backdropHandoff = nil
                    }
                    slot.cards.removeAll { tokens.contains($0.id) }
                }
            }
            slots.removeAll { $0.cards.isEmpty }
        }
    }

    private func signal(_ phase: OverlayHostSignal.Phase, _ card: OverlayRenderCard) {
        guard let id, let mount else { return }
        controller?.receive(.init(mount: mount, presentationToken: card.id, phase: phase), in: id)
    }
}

func withoutOverlayAnimation(_ updates: () -> Void) {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction, updates)
}

extension OverlayMotion {
    func insertionAnimation(_ style: ResolvedPresentation, reduced: Bool) -> Animation? {
        guard !reduced else { return nil }
        switch self {
        case .ordinary(let animated):
            if animated, case .animated(let animation) = style.animation { return animation }
            return nil
        case .replacement(.crossfade), .replacement(.fadeIn):
            return .easeInOut(duration: 0.2)
        case .replacement(.fadeOut), .replacement(.identity):
            return nil
        }
    }

    func removalAnimation(_ style: ResolvedPresentation, reduced: Bool) -> Animation? {
        if !reduced, case .replacement(.fadeOut) = self { return .easeInOut(duration: 0.2) }
        if case .replacement(.fadeIn) = self { return nil }
        return insertionAnimation(style, reduced: reduced)
    }
}
