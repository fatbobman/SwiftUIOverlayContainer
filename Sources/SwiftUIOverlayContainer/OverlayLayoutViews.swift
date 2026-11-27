import Foundation
import SwiftUI

/// Carries stable identity and logical order from the slot into SwiftUI layout.
nonisolated struct OverlaySlotPlacement: Sendable {
    let id: UUID
    let owner: UUID?
    let index: Int
}

nonisolated struct OverlaySlotPlacementKey: LayoutValueKey {
    static let defaultValue: OverlaySlotPlacement? = nil
}

nonisolated struct OverlayCardPlacementKey: LayoutValueKey {
    static let defaultValue: UUID? = nil
}

/// Marks a backdrop so its slot can use the backdrop's independent safe-area bounds.
nonisolated struct OverlayBackdropPlacementKey: LayoutValueKey {
    static let defaultValue = false
}

/// Places live slots and retains the last geometry of departing slots across reflow.
struct OverlayGroupLayout: Layout {
    let layout: OverlayLayout
    let alignment: Alignment
    let stackingCards: CGRect
    let stackingBackdrop: CGRect

    func makeCache(subviews: Subviews) -> [UUID: CGRect] { [:] }

    func updateCache(_ cache: inout [UUID: CGRect], subviews: Subviews) {
        let ids = Set(subviews.compactMap { $0[OverlaySlotPlacementKey.self]?.id })
        cache = cache.filter { ids.contains($0.key) }
    }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout [UUID: CGRect]
    ) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout [UUID: CGRect]
    ) {
        switch layout {
        case .stacking:
            placeStack(in: bounds, subviews: subviews, cache: &cache)
        case .vertical(let horizontal, let spacing):
            let reversed = alignment.vertical == .bottom
            let active = orderedSlots(subviews, reversed: reversed)
            let sizes = measure(active, along: .vertical, in: bounds.size, spacing: spacing)
            let before = sizes.map { $0[horizontal] }.max() ?? 0
            let after = sizes.map { $0.width - $0[horizontal] }.max() ?? 0
            let positions = origins(sizes.map(\.height), spacing: spacing)
            let x = groupOrigin(
                bounds.width, extent: before + after, alignment: alignment.horizontal)
            let y = groupOrigin(
                bounds.height, extent: positions.extent, alignment: alignment.vertical)
            for ((subview, size), origin) in zip(zip(active, sizes), positions.offsets) {
                let frame = CGRect(
                    x: x + before - size[horizontal], y: y + origin,
                    width: size.width, height: size.height)
                place(subview, frame: frame, in: bounds, cache: &cache)
            }
            placeExiting(in: bounds, subviews: subviews, cache: &cache)
        case .horizontal(let vertical, let spacing):
            let reversed = alignment.horizontal == .trailing
            let active = orderedSlots(subviews, reversed: reversed)
            let sizes = measure(active, along: .horizontal, in: bounds.size, spacing: spacing)
            let before = sizes.map { $0[vertical] }.max() ?? 0
            let after = sizes.map { $0.height - $0[vertical] }.max() ?? 0
            let positions = origins(sizes.map(\.width), spacing: spacing)
            let x = groupOrigin(
                bounds.width, extent: positions.extent, alignment: alignment.horizontal)
            let y = groupOrigin(
                bounds.height, extent: before + after, alignment: alignment.vertical)
            for ((subview, size), origin) in zip(zip(active, sizes), positions.offsets) {
                let frame = CGRect(
                    x: x + origin, y: y + before - size[vertical],
                    width: size.width, height: size.height)
                place(subview, frame: frame, in: bounds, cache: &cache)
            }
            placeExiting(in: bounds, subviews: subviews, cache: &cache)
        }
    }

    private func placeStack(
        in bounds: CGRect, subviews: Subviews, cache: inout [UUID: CGRect]
    ) {
        // Keep the linear slot cache untouched so a stacking exit switching to linear
        // measures its card size instead of reusing the full-canvas stacking bounds.
        for subview in subviews {
            let frame = subview[OverlayBackdropPlacementKey.self] ? stackingBackdrop : stackingCards
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func orderedSlots(_ subviews: Subviews, reversed: Bool) -> [LayoutSubview] {
        subviews.filter { $0[OverlaySlotPlacementKey.self]?.owner != nil }.sorted { lhs, rhs in
            let left = lhs[OverlaySlotPlacementKey.self]?.index ?? 0
            let right = rhs[OverlaySlotPlacementKey.self]?.index ?? 0
            return reversed ? left > right : left < right
        }
    }

    private func measure(
        _ subviews: [LayoutSubview], along axis: Axis, in bounds: CGSize, spacing: CGFloat
    ) -> [ViewDimensions] {
        guard !subviews.isEmpty else { return [] }
        let extent = axis == .horizontal ? bounds.width : bounds.height
        func proposal(_ length: CGFloat) -> ProposedViewSize {
            switch axis {
            case .horizontal: ProposedViewSize(width: length, height: bounds.height)
            case .vertical: ProposedViewSize(width: bounds.width, height: length)
            }
        }
        func length(of size: CGSize) -> CGFloat {
            axis == .horizontal ? size.width : size.height
        }

        let minimum = subviews.map { length(of: $0.sizeThatFits(proposal(0))) }
        let maximum = subviews.map { length(of: $0.sizeThatFits(proposal(extent))) }
        let allocationOrder = subviews.indices.sorted { left, right in
            if subviews[left].priority != subviews[right].priority {
                return subviews[left].priority > subviews[right].priority
            }
            return maximum[left] - minimum[left] < maximum[right] - minimum[right]
        }
        let priorityGroups = Dictionary(grouping: allocationOrder, by: { subviews[$0].priority })
        var remaining = extent - spacing * CGFloat(subviews.count - 1)
        var reserved = minimum.reduce(0, +)
        var sizes: [ViewDimensions?] = Array(repeating: nil, count: subviews.count)

        // Offer each priority group the remaining extent after protecting lower priorities'
        // minimum sizes. Within a group, inflexible slots choose their size first.
        for priority in priorityGroups.keys.sorted(by: >) {
            guard let group = priorityGroups[priority] else { continue }
            reserved -= group.reduce(0) { $0 + minimum[$1] }
            for (offset, index) in group.enumerated() {
                let available = min(
                    extent, max(0, remaining - reserved) / CGFloat(group.count - offset))
                let dimensions = subviews[index].dimensions(in: proposal(available))
                sizes[index] = dimensions
                remaining -= axis == .horizontal ? dimensions.width : dimensions.height
            }
        }
        return sizes.compactMap { $0 }
    }

    private func placeExiting(
        in bounds: CGRect, subviews: Subviews, cache: inout [UUID: CGRect]
    ) {
        for subview in subviews {
            guard let slot = subview[OverlaySlotPlacementKey.self], slot.owner == nil else {
                continue
            }
            // The exit stays at its last frame while the live sequence closes the gap.
            let frame: CGRect
            if let cached = cache[slot.id] {
                frame = cached
            } else {
                let size = subview.sizeThatFits(.unspecified)
                frame = CGRect(
                    x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                    width: size.width, height: size.height)
            }
            place(subview, frame: frame, in: bounds, cache: &cache)
        }
    }

    private func place(
        _ subview: LayoutSubview, frame: CGRect, in bounds: CGRect, cache: inout [UUID: CGRect]
    ) {
        if let id = subview[OverlaySlotPlacementKey.self]?.id { cache[id] = frame }
        subview.place(
            at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
            anchor: .topLeading, proposal: ProposedViewSize(frame.size))
    }

    private func origins(_ lengths: [CGFloat], spacing: CGFloat) -> (
        extent: CGFloat, offsets: [CGFloat]
    ) {
        var origin: CGFloat = 0
        var offsets: [CGFloat] = []
        var lower: CGFloat = 0
        var upper: CGFloat = 0
        for length in lengths {
            offsets.append(origin)
            lower = min(lower, origin)
            upper = max(upper, origin + length)
            origin += length + spacing
        }
        return (upper - lower, offsets.map { $0 - lower })
    }

    private func groupOrigin(
        _ available: CGFloat, extent: CGFloat, alignment: HorizontalAlignment
    ) -> CGFloat {
        if alignment == .leading { return 0 }
        if alignment == .trailing { return available - extent }
        return (available - extent) / 2
    }

    private func groupOrigin(
        _ available: CGFloat, extent: CGFloat, alignment: VerticalAlignment
    ) -> CGFloat {
        if alignment == .top { return 0 }
        if alignment == .bottom { return available - extent }
        return (available - extent) / 2
    }
}

/// Measures the current owner while keeping departing cards in the same slot.
struct OverlaySlotLayout: Layout {
    let owner: UUID?
    let fillsCanvas: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if fillsCanvas { return proposal.replacingUnspecifiedDimensions() }
        if let owner,
            let current = subviews.first(where: { $0[OverlayCardPlacementKey.self] == owner })
        {
            let size = current.sizeThatFits(proposal)
            if size != .zero { return size }
        }
        return subviews.map { $0.sizeThatFits(proposal) }.reduce(CGSize.zero) {
            CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height))
        }
    }

    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard let child = ownerDimensions(in: bounds.size, subviews: subviews) else { return nil }
        return child[explicit: guide].map { $0 + (bounds.width - child.width) / 2 }
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard let child = ownerDimensions(in: bounds.size, subviews: subviews) else { return nil }
        return child[explicit: guide].map { $0 + (bounds.height - child.height) / 2 }
    }

    private func ownerDimensions(in size: CGSize, subviews: Subviews) -> ViewDimensions? {
        guard !fillsCanvas, let owner,
            let current = subviews.first(where: { $0[OverlayCardPlacementKey.self] == owner })
        else { return nil }
        return current.dimensions(in: ProposedViewSize(size))
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        for subview in subviews {
            subview.place(
                at: CGPoint(x: bounds.midX, y: bounds.midY),
                anchor: .center, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// Keeps a disappearing child from starting a second layout animation when its slot collapses.
struct OverlayCardLayout: Layout {
    let fillsCanvas: Bool
    let alignment: Alignment

    func makeCache(subviews: Subviews) -> CGSize { .zero }
    func updateCache(_ cache: inout CGSize, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize) -> CGSize
    {
        if fillsCanvas { return proposal.replacingUnspecifiedDimensions() }
        if let subview = subviews.first { cache = subview.sizeThatFits(proposal) }
        return cache
    }

    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout CGSize
    ) -> CGFloat? {
        guard !fillsCanvas, let view = subviews.first else { return nil }
        let child = view.dimensions(in: ProposedViewSize(bounds.size))
        return child[explicit: guide].map { $0 + (bounds.width - child.width) / 2 }
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout CGSize
    ) -> CGFloat? {
        guard !fillsCanvas, let view = subviews.first else { return nil }
        let child = view.dimensions(in: ProposedViewSize(bounds.size))
        return child[explicit: guide].map { $0 + (bounds.height - child.height) / 2 }
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize
    ) {
        guard let subview = subviews.first else { return }
        let proposed = ProposedViewSize(bounds.size)
        guard fillsCanvas else {
            subview.place(
                at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: proposed)
            return
        }
        let dimensions = subview.dimensions(in: proposed)
        let x =
            alignment.horizontal == .leading
            ? bounds.minX
            : alignment.horizontal == .trailing ? bounds.maxX : bounds.midX
        let y =
            alignment.vertical == .top
            ? bounds.minY
            : alignment.vertical == .bottom ? bounds.maxY : bounds.midY
        subview.place(
            at: CGPoint(
                x: x - dimensions[alignment.horizontal], y: y - dimensions[alignment.vertical]),
            anchor: .topLeading, proposal: proposed)
    }
}

/// Applies the canvas boundary without replacing the card subtree when clipping changes.
nonisolated struct OverlayCanvasClip: Shape {
    let isClipped: Bool

    func path(in rect: CGRect) -> Path {
        // An infinite mask can offset compositing layers on older SwiftUI renderers.
        let overflow: CGFloat = 65_536
        return Path(isClipped ? rect : rect.insetBy(dx: -overflow, dy: -overflow))
    }
}
