import SwiftUIOverlayContainer
import Testing

private actor SelectionReducer {
    func receive(_ selection: OverlayContainerSelection) -> OverlayContainerSelection {
        selection
    }
}

@MainActor @Test func selectionCrossesActorIsolation() async {
    let selection: OverlayContainerSelection = ["toast", "notice"]
    let result = await SelectionReducer().receive(selection)
    #expect(result == selection)
}
