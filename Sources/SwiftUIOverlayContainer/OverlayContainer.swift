import Foundation
public import SwiftUI

/// Registers a named SwiftUI canvas that renders the controller’s accepted presentations.
@MainActor public struct OverlayContainer: View {
    private let id: OverlayContainerID
    private let configuration: OverlayContainerConfiguration
    private let onEvent: OverlayEventHandler?

    public init(
        _ id: OverlayContainerID, configuration: OverlayContainerConfiguration,
        onEvent: OverlayEventHandler? = nil
    ) {
        self.id = id
        self.configuration = configuration
        self.onEvent = onEvent
    }

    public init(
        _ id: OverlayContainerID, layout: OverlayLayout, queue: OverlayQueue,
        alignment: Alignment? = nil,
        presentationDefaults: OverlayPresentationConfiguration = .init(),
        onEvent: OverlayEventHandler? = nil
    ) {
        self.init(
            id,
            configuration: .init(
                layout: layout, queue: queue, alignment: alignment,
                presentationDefaults: presentationDefaults),
            onEvent: onEvent)
    }

    public var body: some View {
        Color.clear.modifier(
            OverlayCanvasHost(
                id: id, configuration: configuration, onEvent: onEvent, attached: false)
        )
    }
}

/// Binds canvas registration to the view that owns its SwiftUI lifetime.
private struct OverlayCanvasHost: ViewModifier {
    @Environment(\.injectedOverlayController) private var injectedController
    @Environment(\.scenePhase) private var swiftUIPhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var canvas: OverlayRenderCanvas?
    @State private var mounted = false
    #if os(macOS)
        @State private var windowFocus: OverlayWindowFocus.Status?
    #endif

    let id: OverlayContainerID
    let configuration: OverlayContainerConfiguration
    let onEvent: OverlayEventHandler?
    let attached: Bool
    private let declaration = UUID()

    func body(content: Content) -> some View {
        let _ = canvas?.stage(
            declaration, id: id, configuration: configuration, onEvent: onEvent)
        hostedContent(content)
            .onAppear {
                mounted = true
                attach()
            }
            .onDisappear {
                mounted = false
                canvas?.detach()
            }
            .onChange(of: injectedController.map(ObjectIdentifier.init)) { _, _ in
                guard mounted else { return }
                canvas?.detach()
                attach()
            }
            .onChange(of: phase) { _, newPhase in canvas?.setPhase(newPhase) }
            .onChange(of: reduceMotion) { _, reduced in canvas?.reduceMotion = reduced }
    }

    @ViewBuilder
    private func hostedContent(_ content: Content) -> some View {
        if attached {
            content.overlay { surface }
        } else {
            surface
        }
    }

    private var surface: OverlayCanvasSurface {
        #if os(macOS)
            OverlayCanvasSurface(canvas: canvas) { windowFocus = $0 }
        #else
            OverlayCanvasSurface(canvas: canvas)
        #endif
    }

    private func attach() {
        let canvas = self.canvas ?? OverlayRenderCanvas()
        self.canvas = canvas
        canvas.attach(
            to: injectedController ?? canvas.fallbackController,
            id: id, configuration: configuration, phase: phase,
            reduceMotion: reduceMotion, onEvent: onEvent)
    }

    private var phase: ScenePhase {
        #if os(macOS)
            // Sonoma can report a newly opened key WindowGroup window as background.
            if windowFocus?.isActiveKey == true { return .active }
            if swiftUIPhase == .active && windowFocus?.isKey == false { return .inactive }
        #endif
        return swiftUIPhase
    }
}

/// Measures the canvas where its cards are rendered, independently of the owner's lifetime.
private struct OverlayCanvasSurface: View {
    let canvas: OverlayRenderCanvas?
    #if os(macOS)
        let focusChanged: @MainActor (OverlayWindowFocus.Status?) -> Void
    #endif

    var body: some View {
        GeometryReader { geometry in
            if let canvas {
                OverlayCanvasContent(canvas: canvas, frame: geometry.frame(in: .global))
            }
        }
        #if os(macOS)
            .background { OverlayWindowFocus(changed: focusChanged) }
        #endif
    }
}

@MainActor extension View {
    public func overlayContainer(
        _ id: OverlayContainerID, configuration: OverlayContainerConfiguration,
        onEvent: OverlayEventHandler? = nil
    ) -> some View {
        // Retained tabs can hide the owning content without notifying its overlay layer.
        modifier(
            OverlayCanvasHost(
                id: id, configuration: configuration, onEvent: onEvent, attached: true)
        )
    }

    public func overlayContainer(
        _ id: OverlayContainerID, layout: OverlayLayout, queue: OverlayQueue,
        alignment: Alignment? = nil,
        presentationDefaults: OverlayPresentationConfiguration = .init(),
        onEvent: OverlayEventHandler? = nil
    ) -> some View {
        overlayContainer(
            id,
            configuration: .init(
                layout: layout, queue: queue, alignment: alignment,
                presentationDefaults: presentationDefaults),
            onEvent: onEvent)
    }
}

/// Supplies the resolved bounds of each layer without changing the cards' view identity.
private struct OverlayRegionBoundsKey: PreferenceKey {
    enum Region: Hashable {
        case cards, backdrop
    }

    static var defaultValue: [Region: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [Region: Anchor<CGRect>], nextValue: () -> [Region: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { _, next in next }
    }
}

/// Builds the canvas from stable slot views so cards can keep their identity.
struct OverlayCanvasContent: View {
    let canvas: OverlayRenderCanvas
    let frame: CGRect

    var body: some View {
        if let config = canvas.configuration {
            Color.clear
                .background {
                    ZStack {
                        region(.cards, ignoring: config.contentIgnoresSafeArea)
                        region(.backdrop, ignoring: config.backdropIgnoresSafeArea)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .overlayPreferenceValue(OverlayRegionBoundsKey.self) { bounds in
                    GeometryReader { geometry in
                        let full = CGRect(origin: .zero, size: geometry.size)
                        layers(
                            config, cards: bounds[.cards].map { geometry[$0] } ?? full,
                            backdrop: bounds[.backdrop].map { geometry[$0] } ?? full)
                    }
                }
        }
    }

    @ViewBuilder
    private func region(
        _ region: OverlayRegionBoundsKey.Region, ignoring safeArea: OverlaySafeArea?
    ) -> some View {
        if let safeArea {
            GeometryReader { _ in
                Color.clear.anchorPreference(key: OverlayRegionBoundsKey.self, value: .bounds) {
                    [region: $0]
                }
            }
            .ignoresSafeArea(safeArea.regions, edges: safeArea.edges)
        }
    }

    private func layers(
        _ config: OverlayContainerConfiguration, cards: CGRect, backdrop: CGRect
    ) -> some View {
        let stacking = config.layout == .stacking
        let dismissesFromBackdrop =
            stacking
            ? canvas.slots.contains { slot in
                slot.cards.contains {
                    $0.id == slot.owner && $0.style.backdrop?.interaction == .dismiss
                }
            }
            : canvas.sharedBackdrop?.interaction == .dismiss
        return ZStack(alignment: .topLeading) {
            if !stacking, let shared = canvas.sharedBackdrop {
                OverlaySharedBackdrop(
                    canvas: canvas, style: shared, clipsToBounds: config.clipsToBounds
                )
                .frame(width: backdrop.width, height: backdrop.height)
                .position(x: backdrop.midX, y: backdrop.midY)
            }
            OverlayGroupLayout(
                layout: config.layout, alignment: config.canvasAlignment,
                stackingCards: cards, stackingBackdrop: backdrop
            ) {
                ForEach(canvas.slots) { slot in
                    if stacking {
                        OverlaySlotBackdrop(slot: slot, clipsToBounds: config.clipsToBounds)
                            .layoutValue(key: OverlayBackdropPlacementKey.self, value: true)
                            .zIndex(slot.depth)
                    }
                    OverlaySlotLayout(owner: slot.owner, fillsCanvas: stacking) {
                        ForEach(slot.cards) { card in
                            OverlayCardLayer(
                                canvas: canvas, card: card, frame: frame, fillsCanvas: stacking,
                                absorbsBackdropTaps: dismissesFromBackdrop
                            )
                            .layoutValue(key: OverlayCardPlacementKey.self, value: card.id)
                            .zIndex(card.depth)
                        }
                    }
                    .padding(stacking ? config.contentInsets : .init())
                    .clipShape(OverlayCanvasClip(isClipped: stacking && config.clipsToBounds))
                    .layoutValue(
                        key: OverlaySlotPlacementKey.self,
                        value: OverlaySlotPlacement(
                            id: slot.id, owner: slot.owner, index: slot.index)
                    )
                    .zIndex(slot.depth)
                }
            }
            .padding(stacking ? .init() : config.contentInsets)
            .clipShape(OverlayCanvasClip(isClipped: !stacking && config.clipsToBounds))
            .frame(width: stacking ? nil : cards.width, height: stacking ? nil : cards.height)
            .offset(x: stacking ? 0 : cards.minX, y: stacking ? 0 : cards.minY)
        }
    }
}

/// Keeps ordinary card motion independent from the slot's replacement fade.
private struct OverlayCardLayer: View {
    let canvas: OverlayRenderCanvas
    let card: OverlayRenderCard
    let frame: CGRect
    let fillsCanvas: Bool
    let absorbsBackdropTaps: Bool

    var body: some View {
        OverlayCardLayout(fillsCanvas: fillsCanvas, alignment: .center) {
            if card.shellVisible {
                OverlayCardLayout(fillsCanvas: fillsCanvas, alignment: card.alignment) {
                    if card.contentVisible {
                        card.content()
                            .modifier(
                                OverlayCardStyle(
                                    style: card.style,
                                    absorbsBackdropTaps: absorbsBackdropTaps,
                                    dismiss: { card.handle.dismiss() })
                            )
                            .environment(\.injectedOverlayController, canvas.controller)
                            .environment(\.presentationContext, context)
                            .environment(
                                \.presentationDismiss,
                                DismissOverlayAction { [handle = card.handle] animated in
                                    handle.dismiss(animated: animated)
                                }
                            )
                            .transition(card.style.transition)
                            .onAppear {
                                let revision = card.renderIdentity
                                Task { @MainActor in canvas.didAppear(card, revision: revision) }
                            }
                    }
                }
                .transition(.opacity)
            }
        }
        .id(card.renderIdentity)
        .allowsHitTesting(card.interactive)
        .onAppear {
            Task { @MainActor in canvas.layerReady(card) }
        }
    }

    private var context: OverlayContext? {
        guard let id = canvas.id, let configuration = canvas.configuration else { return nil }
        return .init(
            containerID: id, id: card.handle.id, index: card.index, layout: configuration.layout,
            queue: configuration.queue, containerFrame: frame)
    }
}
