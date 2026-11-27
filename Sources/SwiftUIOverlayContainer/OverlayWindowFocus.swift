#if os(macOS)
    import AppKit
    import SwiftUI

    /// Reads the AppKit focus of the window that actually owns the canvas.
    struct OverlayWindowFocus: NSViewRepresentable {
        struct Status: Equatable {
            let isKey: Bool
            let isActiveKey: Bool
        }

        let changed: @MainActor (Status?) -> Void

        func makeNSView(context: Context) -> FocusView {
            FocusView(changed: changed)
        }

        func updateNSView(_ view: FocusView, context: Context) {
            view.changed = changed
        }

        final class FocusView: NSView {
            var changed: @MainActor (Status?) -> Void

            init(changed: @escaping @MainActor (Status?) -> Void) {
                self.changed = changed
                super.init(frame: .zero)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError("Use init(changed:)") }

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                let center = NotificationCenter.default
                center.removeObserver(self)
                let window = self.window
                if let window {
                    center.addObserver(
                        self, selector: #selector(reportFocus),
                        name: NSWindow.didBecomeKeyNotification,
                        object: window)
                    center.addObserver(
                        self, selector: #selector(reportFocus),
                        name: NSWindow.didResignKeyNotification,
                        object: window)
                    center.addObserver(
                        self, selector: #selector(reportFocus),
                        name: NSApplication.didBecomeActiveNotification,
                        object: NSApplication.shared)
                    center.addObserver(
                        self, selector: #selector(reportFocus),
                        name: NSApplication.didResignActiveNotification,
                        object: NSApplication.shared)
                }
                Task { @MainActor [weak self, weak window] in
                    guard let self, self.window === window else { return }
                    self.reportFocus()
                }
            }

            @objc private func reportFocus() {
                // A non-key panel still relies on its owning SwiftUI scene for activity.
                guard let window, window.canBecomeKey else {
                    changed(nil)
                    return
                }
                changed(
                    .init(
                        isKey: window.isKeyWindow,
                        isActiveKey: window.isKeyWindow && window.isVisible
                            && NSApplication.shared.isActive))
            }
        }
    }
#endif
