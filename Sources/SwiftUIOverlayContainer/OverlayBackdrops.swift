import Foundation
import Observation
import SwiftUI

/// Carries a paint through its ordinary transition and subsequent replacement opacity.
struct OverlayBackdropPaint: Identifiable {
    let id: UUID
    var presentation: UUID
    var style: ResolvedBackdrop
    var shellVisible: Bool
    var contentVisible: Bool
    let renderGeneration: Int
    let blendMode: BlendMode
    var opacity = 1.0

    init?(card: OverlayRenderCard, preparingReplacement: Bool = false) {
        guard let style = card.style.backdrop else { return nil }
        self.id = card.backdropPaintID
        self.presentation = card.id
        self.style = style
        shellVisible = preparingReplacement || card.shellVisible
        contentVisible = preparingReplacement || card.contentVisible
        renderGeneration = card.renderIdentityWhenPurged
        // Add the explicit destination to the fading sources. Ordinary paints cover those below.
        blendMode = preparingReplacement ? .plusLighter : .normal
    }

    static func ordinary(_ cards: [OverlayRenderCard]) -> [Self] {
        var layers: [Self] = []
        for card in cards {
            guard let paint = Self(card: card) else { continue }
            if let index = layers.firstIndex(where: { $0.id == paint.id }) {
                if paint.shellVisible && paint.contentVisible { layers[index] = paint }
            } else {
                layers.append(paint)
            }
        }
        return layers
    }
}

/// Keeps the slot's paints alive until the newest replacement has finished fading.
@Observable final class OverlayBackdropHandoff {
    private var paints: [OverlayBackdropPaint]
    private var ordinaryIncoming: OverlayRenderCard?
    // SwiftUI keeps the presentation values of the opacity modifiers when the targets change.
    var visible: Set<UUID>
    @ObservationIgnored private(set) var destination: UUID
    @ObservationIgnored private var target: UUID?
    @ObservationIgnored private var hiddenSince: [UUID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private(set) var preservesOrdinaryTransition = false
    @ObservationIgnored var started = false
    @ObservationIgnored var leaving = false
    @ObservationIgnored var animationRevision: UUID?

    init(from paints: [OverlayBackdropPaint], to card: OverlayRenderCard, previousOwner: UUID?) {
        self.paints = paints
        self.visible = Set(paints.map(\.id))
        self.destination = card.id
        replace(to: card, from: previousOwner)
    }

    func admitOrdinary(_ card: OverlayRenderCard) {
        holdOrdinaryPaint()
        // A normal show owns its paint even when it looks like a departing paint.
        ordinaryIncoming = card
        target = nil
        preservesOrdinaryTransition = true
        resetDestination(to: card)
    }

    func replace(to card: OverlayRenderCard, from previousOwner: UUID?) {
        holdOrdinaryPaint()
        if let style = card.style.backdrop,
            let existing = paints.firstIndex(where: {
                $0.presentation == previousOwner && $0.style.identity == style.identity
            })
        {
            // A same-appearance explicit replacement continues the immediate owner's paint.
            card.backdropPaintID = paints[existing].id
            paints[existing].presentation = card.id
            paints[existing].style = style
            target = paints[existing].id
        } else {
            let paint = OverlayBackdropPaint(card: card, preparingReplacement: true)
            if let paint { paints.append(paint) }
            target = paint?.id
        }
        preservesOrdinaryTransition = false
        resetDestination(to: card)
    }

    private func resetDestination(to card: OverlayRenderCard) {
        destination = card.id
        started = false
        leaving = false
    }

    func holdOrdinaryPaint() {
        guard let card = ordinaryIncoming else { return }
        ordinaryIncoming = nil
        guard card.activated || card.contentVisible else { return }
        if let paint = OverlayBackdropPaint(card: card) {
            paints.append(paint)
            visible.insert(paint.id)
            hiddenSince.removeValue(forKey: paint.id)
        }
    }

    var hasReachedTarget: Bool {
        if preservesOrdinaryTransition { return true }
        let targetPaints: Set<UUID> = target.map { [$0] } ?? []
        return visible == targetPaints
            && !paints.contains { $0.id == target && (!$0.shellVisible || !$0.contentVisible) }
    }

    func revealDestination() {
        guard !preservesOrdinaryTransition else { return }
        if let index = paints.firstIndex(where: { $0.id == target }) {
            paints[index].shellVisible = true
            paints[index].contentVisible = true
        }
        visible = target.map { [$0] } ?? []
        recordHiddenTimestamps()
    }

    func markAllHidden() {
        visible = []
        recordHiddenTimestamps()
    }

    /// Removes retired paints that are no longer visible or owned by any live card.
    func pruneRetiredPaints(retaining cardIDs: Set<UUID>, now: ContinuousClock.Instant = .now) {
        recordHiddenTimestamps(now: now)
        paints.removeAll { paint in
            guard paint.id != target, !visible.contains(paint.id),
                !cardIDs.contains(paint.presentation)
            else { return false }
            if animationRevision == nil || !paint.shellVisible || !paint.contentVisible {
                return true
            }
            if let hiddenAt = hiddenSince[paint.id] {
                return hiddenAt.duration(to: now) >= .milliseconds(300)
            }
            return false
        }
        let retained = Set(paints.map(\.id))
        hiddenSince = hiddenSince.filter { retained.contains($0.key) }
    }

    private func recordHiddenTimestamps(now: ContinuousClock.Instant = .now) {
        for paint in paints {
            if visible.contains(paint.id) {
                hiddenSince.removeValue(forKey: paint.id)
            } else if hiddenSince[paint.id] == nil {
                hiddenSince[paint.id] = now
            }
        }
    }

    func removeOrdinaryContent(of card: OverlayRenderCard) {
        guard let index = paints.firstIndex(where: { $0.presentation == card.id }) else { return }
        // Change the held layer in the same transaction that supplies the card's host receipt.
        paints[index].contentVisible = false
    }

    func suppressesPredecessor(in cards: [OverlayRenderCard]) -> Bool {
        // Even a reused paint must keep its new transition while an old owner is exiting.
        cards.contains { card in
            card.id != destination && paints.contains { $0.id == card.backdropPaintID }
        }
    }

    var layers: [OverlayBackdropPaint] {
        var layers = paints.map { paint in
            var paint = paint
            paint.opacity = visible.contains(paint.id) ? 1 : 0
            return paint
        }
        if let ordinaryIncoming, let paint = OverlayBackdropPaint(card: ordinaryIncoming) {
            layers.append(paint)
        }
        return layers
    }

}

/// Composites the slot paint and routes input to the current slot owner.
struct OverlaySlotBackdrop: View {
    let slot: OverlayRenderSlot
    let clipsToBounds: Bool

    var body: some View {
        let owner = slot.cards.first { $0.id == slot.owner }
        ZStack {
            // Keep each paint's transition node stable across ownership changes.
            // Blend explicit replacement opacity inside one slot, below any ordinary successor.
            ZStack {
                ForEach(slot.backdropHandoff?.layers ?? OverlayBackdropPaint.ordinary(slot.cards)) {
                    layer in
                    Color.clear
                        .overlay {
                            if layer.shellVisible {
                                Color.clear
                                    .overlay {
                                        if layer.contentVisible {
                                            layer.style.content().transition(layer.style.transition)
                                        }
                                    }
                                    .transition(.opacity)
                            }
                        }
                        .id(layer.renderGeneration)
                        .opacity(layer.opacity)
                        .blendMode(layer.blendMode)
                }
            }
            .compositingGroup()
            .allowsHitTesting(false)

            if let owner, let style = owner.style.backdrop {
                OverlayBackdropHitArea(interaction: style.interaction) {
                    owner.handle.dismiss()
                }
            }
        }
        .clipShape(OverlayCanvasClip(isClipped: clipsToBounds))
    }

}

/// Draws and hit-tests the single backdrop of a linear group.
struct OverlaySharedBackdrop: View {
    let canvas: OverlayRenderCanvas
    let style: ResolvedBackdrop
    let clipsToBounds: Bool

    var body: some View {
        ZStack {
            if canvas.slots.contains(where: { slot in
                slot.cards.contains { $0.shellVisible && $0.contentVisible }
            }) {
                style.content()
                    .transition(style.transition)
                    .allowsHitTesting(false)
            }

            if canvas.slots.contains(where: { $0.owner != nil }) {
                OverlayBackdropHitArea(interaction: style.interaction) {
                    guard let controller = canvas.controller, let id = canvas.id else { return }
                    controller.dismissAllPresented(in: id)
                }
            }
        }
        .clipShape(OverlayCanvasClip(isClipped: clipsToBounds))
    }
}

/// Controls backdrop input independently of the visible paint.
private struct OverlayBackdropHitArea: View {
    let interaction: OverlayBackdropInteraction
    let dismiss: @MainActor () -> Void

    var body: some View {
        switch interaction {
        case .passThrough:
            Color.clear.allowsHitTesting(false)
        case .block:
            Color.clear.contentShape(Rectangle()).onTapGesture {}
                .accessibilityHidden(true)
        case .dismiss:
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
        }
    }
}
