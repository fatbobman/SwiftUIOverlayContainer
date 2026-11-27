import SwiftUI
import SwiftUIOverlayContainer

/// Replaces a progress toast in place and displays the current handle's receipts.
struct ToastDemo: View {
    @Environment(\.overlayController) private var controller
    @State private var handle: OverlayHandle?
    @State private var showsResult = false
    @State private var status = "Ready"
    private let address: OverlayContainerID = "toast"

    var body: some View {
        let registered = controller.snapshot(in: address) != nil
        let active = handle?.state == .presented || handle?.state == .presenting
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("Begin upload", action: begin)
                    .disabled(!registered || handle != nil)
                    .accessibilityIdentifier("begin-upload")
                Button("Show result", action: replace)
                    .disabled(!active || showsResult)
                    .accessibilityIdentifier("show-result")
            }
            .buttonStyle(.bordered)

            Text(status)
                .accessibilityIdentifier("toast-status")
            DemoCanvas(height: 112)
                .overlayContainer(
                    address, layout: .stacking, queue: .oneByOne, alignment: .bottom,
                    presentationDefaults: .init(
                        transition: .opacity, animation: .animated(.easeInOut(duration: 0.35))))
        }
        .task(id: handle?.id) { await observeReceipts() }
        .onDisappear { controller.invalidate(in: address) }
    }

    private func begin() {
        do {
            handle = try controller.show(in: address) {
                DemoCard(title: "Uploading", symbol: "arrow.up.circle")
            }
            showsResult = false
            status = "Accepted"
        } catch {
            status = "Could not show toast: \(error)"
        }
    }

    private func replace() {
        guard let handle else { return }
        do {
            self.handle = try handle.replace(transition: .identity) {
                DemoCard(title: "Upload complete", symbol: "checkmark.circle")
            }
            showsResult = true
            status = "Replacing"
        } catch {
            status = "Could not replace toast: \(error)"
        }
    }

    private func observeReceipts() async {
        guard let current = handle else { return }
        do {
            let presented = try await current.waitUntilPresented()
            guard !Task.isCancelled, handle === current else { return }
            if presented == .presented { status = "Presented" }
            let finish = try await current.waitUntilFinished()
            guard !Task.isCancelled, handle === current else { return }
            if case .removed(let reason) = finish {
                status = "Finished: \(reason)"
            } else {
                status = "Finished: \(finish)"
            }
            handle = nil
        } catch is CancellationError {
            // Selecting a different card cancels this view's wait for the previous receipt.
        } catch {
            status = "Could not read receipts: \(error)"
        }
    }
}
