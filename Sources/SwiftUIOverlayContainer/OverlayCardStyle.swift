import Foundation
import SwiftUI

/// Applies the composited shadow and configured dismissal gesture to one card.
struct OverlayCardStyle: ViewModifier {
    @Environment(\.layoutDirection) private var direction

    let style: ResolvedPresentation
    let absorbsBackdropTaps: Bool
    let dismiss: @MainActor () -> Void

    func body(content: Content) -> some View {
        let simultaneous: Bool =
            if case .tap(let count) = style.gesture.kind, count > 1 { true } else { false }
        let recognizer = gesture
        shadowed(content)
            .background {
                if recognizer != nil {
                    // Make transparent card interior hittable for the card's own gesture
                    // without placing a child tap gesture ahead of recognizer.
                    Color.clear.contentShape(Rectangle())
                }
            }
            // Keep child buttons, inputs, and scroll views ahead of single-tap, long-press,
            // drag, and custom dismissal gestures. Multi-tap uses simultaneousGesture so
            // SwiftUI does not delay or swallow single taps on child buttons.
            .gesture(simultaneous ? nil : recognizer)
            .simultaneousGesture(simultaneous ? recognizer : nil)
            .background {
                if absorbsBackdropTaps {
                    // Absorb taps in transparent interior areas outside child controls.
                    Color.clear.contentShape(Rectangle()).onTapGesture {}
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private func shadowed(_ content: Content) -> some View {
        switch style.shadow.style {
        case .disabled:
            content
        case .radius(let radius):
            content.compositingGroup().shadow(radius: radius)
        case .custom(let color, let radius, let x, let y):
            content.compositingGroup().shadow(color: color, radius: radius, x: x, y: y)
        }
    }

    private var gesture: AnyGesture<Void>? {
        switch style.gesture.kind {
        case .disabled:
            return nil
        case .tap(let count):
            return AnyGesture(TapGesture(count: count).onEnded { dismiss() })
        case .longPress(let duration):
            let components = duration.components
            let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
            return AnyGesture(
                LongPressGesture(minimumDuration: seconds)
                    .onEnded { _ in dismiss() }
                    .map { _ in () })
        case .drag(let edge):
            return AnyGesture(
                DragGesture(minimumDistance: 14)
                    .onEnded { value in
                        if OverlayDrag.matches(
                            edge, direction: direction, translation: value.translation,
                            predicted: value.predictedEndTranslation)
                        {
                            dismiss()
                        }
                    }
                    .map { _ in () })
        case .custom(let gesture):
            return AnyGesture(gesture.onEnded { dismiss() })
        }
    }
}

/// Tests a drag against the logical edge and an axial distance or velocity threshold.
enum OverlayDrag {
    static func matches(
        _ edge: Edge, direction: LayoutDirection, translation: CGSize, predicted: CGSize
    ) -> Bool {
        let offset: CGFloat
        let prediction: CGFloat
        let lateral: CGFloat
        switch edge {
        case .top:
            offset = -translation.height
            prediction = -predicted.height
            lateral = translation.width
        case .bottom:
            offset = translation.height
            prediction = predicted.height
            lateral = translation.width
        case .leading, .trailing:
            let sign: CGFloat = (edge == .trailing) == (direction == .leftToRight) ? 1 : -1
            offset = translation.width * sign
            prediction = predicted.width * sign
            lateral = translation.height
        }
        return offset > abs(lateral) * 1.15 && (offset >= 44 || (offset >= 24 && prediction >= 72))
    }
}
