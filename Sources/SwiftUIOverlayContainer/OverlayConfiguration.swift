import Foundation
public import SwiftUI

/// Describes a gesture that dismisses a single presentation.
public struct OverlayGesture {
    enum Kind {
        case disabled
        case tap(Int)
        case longPress(Duration)
        case drag(Edge)
        case custom(AnyGesture<Void>)
    }

    let kind: Kind

    public static var disabled: Self { Self(kind: .disabled) }
    public static var tap: Self { .tap(count: 1) }
    public static func tap(count: Int) -> Self {
        if count <= 0 { OverlayLogger.debug("tap count was clamped to 1") }
        return Self(kind: .tap(max(1, count)))
    }
    public static var longPress: Self { .longPress(minimumDuration: .seconds(0.5)) }
    public static func longPress(minimumDuration: Duration) -> Self {
        Self(kind: .longPress(OverlayLogger.clamp(minimumDuration, field: "long press")))
    }
    public static func drag(_ edge: Edge) -> Self { Self(kind: .drag(edge)) }
    public static func custom<G: Gesture>(_ gesture: G) -> Self {
        Self(kind: .custom(AnyGesture(gesture.map { _ in () })))
    }
}

/// Defines the appearance, transition, and hit behavior of a canvas backdrop.
public struct OverlayBackdrop {
    let content: (@MainActor () -> AnyView)?
    let identity: AnyHashable
    let interaction: OverlayBackdropInteraction?
    let transition: AnyTransition?

    private init() {
        content = nil
        identity = UUID()
        interaction = nil
        transition = nil
    }

    public static var disabled: Self { Self() }

    public init<S: ShapeStyle>(
        _ style: S,
        interaction: OverlayBackdropInteraction? = nil,
        transition: AnyTransition? = nil
    ) {
        self.content = { AnyView(Rectangle().fill(style)) }
        if let hashableStyle = style as? any Hashable {
            self.identity = AnyHashable(hashableStyle)
        } else if let material = style as? Material,
            let preset = OverlayMaterialPreset.identify(material)
        {
            self.identity = AnyHashable(preset)
        } else {
            self.identity = AnyHashable(UUID())
        }
        self.interaction = interaction
        self.transition = transition
    }

    public init<Background: View>(
        interaction: OverlayBackdropInteraction? = nil,
        transition: AnyTransition? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Background
    ) {
        self.content = { AnyView(content()) }
        self.identity = UUID()
        self.interaction = interaction
        self.transition = transition
    }
}

/// Recognizes the public built-in materials so a replacement can reuse one backdrop effect.
private enum OverlayMaterialPreset: CaseIterable {
    case ultraThin, thin, regular, thick, ultraThick, bar

    private var material: Material {
        switch self {
        case .ultraThin: .ultraThin
        case .thin: .thin
        case .regular: .regular
        case .thick: .thick
        case .ultraThick: .ultraThick
        case .bar: .bar
        }
    }

    private static let presetsByDescription = Dictionary(
        grouping: allCases, by: { String(reflecting: $0.material) })

    static func identify(_ material: Material) -> Self? {
        // Material has no public equality. Compare against this runtime's descriptions of
        // the public presets and fall back to a crossfade when a description is ambiguous.
        let candidates = presetsByDescription[String(reflecting: material)]
        return candidates?.count == 1 ? candidates?.first : nil
    }
}

/// Overrides the container defaults for one accepted presentation.
public struct OverlayPresentationConfiguration {
    public var transition: AnyTransition?
    public var autoDismiss: OverlayAutoDismiss?
    public var animation: OverlayAnimation?
    public var dismissGesture: OverlayGesture?
    public var alignment: Alignment?
    public var backdrop: OverlayBackdrop?
    public var backdropInteraction: OverlayBackdropInteraction?
    public var backdropTransition: AnyTransition?
    public var shadow: OverlayShadow?

    public init(
        transition: AnyTransition? = nil,
        autoDismiss: OverlayAutoDismiss? = nil,
        animation: OverlayAnimation? = nil,
        dismissGesture: OverlayGesture? = nil,
        alignment: Alignment? = nil,
        backdrop: OverlayBackdrop? = nil,
        backdropInteraction: OverlayBackdropInteraction? = nil,
        backdropTransition: AnyTransition? = nil,
        shadow: OverlayShadow? = nil
    ) {
        self.transition = transition
        self.autoDismiss = autoDismiss
        self.animation = animation
        self.dismissGesture = dismissGesture
        self.alignment = alignment
        self.backdrop = backdrop
        self.backdropInteraction = backdropInteraction
        self.backdropTransition = backdropTransition
        self.shadow = shadow
    }
}

/// Configures the layout, admission policy, and defaults of a named container.
public struct OverlayContainerConfiguration {
    public var layout: OverlayLayout
    public var queue: OverlayQueue
    public var alignment: Alignment?
    public var displayOrder: OverlayDisplayOrder
    public var debounce: Duration?
    public var presentationDefaults: OverlayPresentationConfiguration
    public var sharedBackdrop: OverlayBackdrop?
    public var contentInsets: EdgeInsets
    public var clipsToBounds: Bool
    public var contentIgnoresSafeArea: OverlaySafeArea?
    public var backdropIgnoresSafeArea: OverlaySafeArea?

    public init(
        layout: OverlayLayout,
        queue: OverlayQueue,
        alignment: Alignment? = nil,
        displayOrder: OverlayDisplayOrder = .newestFirst,
        debounce: Duration? = nil,
        presentationDefaults: OverlayPresentationConfiguration = .init(),
        sharedBackdrop: OverlayBackdrop? = nil,
        contentInsets: EdgeInsets = .init(),
        clipsToBounds: Bool = false,
        contentIgnoresSafeArea: OverlaySafeArea? = nil,
        backdropIgnoresSafeArea: OverlaySafeArea? = nil
    ) {
        self.layout = layout
        self.queue = queue
        self.alignment = alignment
        self.displayOrder = displayOrder
        self.debounce = debounce
        self.presentationDefaults = presentationDefaults
        self.sharedBackdrop = sharedBackdrop
        self.contentInsets = contentInsets
        self.clipsToBounds = clipsToBounds
        self.contentIgnoresSafeArea = contentIgnoresSafeArea
        self.backdropIgnoresSafeArea = backdropIgnoresSafeArea
    }

    var canvasAlignment: Alignment {
        if let alignment { return alignment }
        switch layout {
        case .stacking: return .center
        case .vertical: return .bottom
        case .horizontal: return .leading
        }
    }
}
