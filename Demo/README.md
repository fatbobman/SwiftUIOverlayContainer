# SwiftUI Overlay Container Demo

The Tuist project uses the local package at the repository root. The same `OverlayDemo` scheme supports iPhone, iPad, and Mac.

```sh
tuist generate --path Demo
```

| Scenario | What to try |
| --- | --- |
| Bindings | Use **Skip transitions for binding changes** to apply a disabled-animation SwiftUI transaction. Choose **Pass through**, **Block**, or **Dismiss**, then tap **Next notice** to show a card with that backdrop behavior. Tap **Canvas taps** to see whether the backdrop passes the tap on, intercepts it, or dismisses the notice. Double-tap a notice or use its labeled dismiss button. |
| Queue | **Queue three** with capacity for two cards. **Dismiss first** allows the waiting card to take its place after the refill delay. Use **Expand Card** to change a visible card’s height, then switch layouts while it remains expanded. In horizontal layout, **Right to left** mirrors the order. |
| Toast | **Begin upload**, then **Show result** to replace the progress toast in place. The status reads the current handle's presentation and finish receipts. |
| New window | On iPad and Mac, use the new-window button to run the same scenario in two windows. The windows reuse the container addresses and keep separate controllers. |

Leaving a scenario discards its demo presentations. In a real app, keep a container address registered when it should continue showing overlays through navigation, or preserve its scope and identity for reattachment.

## Local smoke tests

```sh
tuist generate --path Demo --no-open
xcodebuild -workspace Demo/OverlayDemo.xcworkspace -scheme OverlayDemo \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
xcodebuild -workspace Demo/OverlayDemo.xcworkspace -scheme OverlayDemo \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=- test
```

The tests check binding writeback with **Skip transitions for binding changes** enabled, backdrop hit testing, double-tap dismissal, preservation of expanded content across layout changes, RTL card order, queue refill, and toast receipts. The binding test also checks element labels and detection with XCTest’s accessibility audit.

CI generates the workspace with Tuist 4.218.5 and builds the macOS and iPhone simulator apps.

[Migration guide](../Docs/v3-migration.md) · [API examples](../Docs/v3-api.md)
