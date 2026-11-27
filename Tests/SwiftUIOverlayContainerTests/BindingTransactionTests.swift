import Foundation
import SwiftUI
import Testing

@testable import SwiftUIOverlayContainer

/// Drives the production binding source against a controllable host and clock.
@MainActor
private final class BindingDriver {
    let source = OverlayBindingSource()
    let controller: OverlayController
    let id: OverlayContainerID = "binding"
    var key: Int?
    var content = "Card"
    var onReset: (() -> Void)?

    init(_ controller: OverlayController) {
        self.controller = controller
        source.isMounted = true
    }

    func intent(animated: Bool = true) -> OverlayBindingIntent {
        source.intent(
            for: key.map(AnyHashable.init), in: id, controller: controller, animated: animated)
    }

    func update(_ intent: OverlayBindingIntent) {
        stage(intent)
        source.flushPendingUpdate()
    }

    func stage(_ intent: OverlayBindingIntent) {
        source.stage(
            controller: controller, intent: intent, configuration: .init(), onEvent: nil,
            read: { [weak self] in self?.request() },
            reset: { [weak self] in self?.reset($0) })
    }

    @discardableResult
    func appear(animated: Bool = true) -> Bool {
        let needsReader = source.appear(
            controller: controller, container: id, configuration: .init(), animated: animated,
            onEvent: nil, read: { [weak self] in self?.request() },
            reset: { [weak self] in self?.reset($0) })
        source.flushPendingUpdate()
        return needsReader
    }

    private func request() -> OverlayBindingRequest? {
        guard let key else { return nil }
        let label = content
        return OverlayBindingRequest(key: AnyHashable(key)) { AnyView(Text(label)) }
    }

    private func reset(_ expected: AnyHashable) {
        guard key.map(AnyHashable.init) == expected else { return }
        key = nil
        onReset?()
    }

    func records() -> [OverlayRecord] {
        guard let lane = controller.lanes[id] else { return [] }
        return Array(lane.records.values)
    }
}

@MainActor @Test func remountReopensRetiredBindingWithoutANativeUpdate() throws {
    let controller = OverlayController()
    let binding = BindingDriver(controller)
    let host = TestHost(controller, id: binding.id)
    binding.key = 1
    #expect(!binding.appear())
    let first = try #require(binding.records().first)
    guard case .ordinary(animated: true) = first.entrance else {
        Issue.record("An initially set binding must use the modifier's animation setting")
        return
    }
    host.present(first.handle)

    binding.source.disappear()
    binding.onReset = { [weak binding] in binding?.key = 1 }
    first.handle.dismiss(animated: false)
    host.report(.removed, first.handle)
    #expect(binding.records().isEmpty)

    #expect(!binding.appear())
    let second = try #require(binding.records().first)
    #expect(second.handle.id != first.handle.id)
    guard case .ordinary(animated: true) = second.entrance else {
        Issue.record("The mount-only request must use the modifier's animation setting")
        return
    }
}

@MainActor @Test func remountRequestsAReaderForAnUnsampledHiddenRender() throws {
    let controller = OverlayController()
    let binding = BindingDriver(controller)
    _ = TestHost(controller, id: binding.id)
    binding.appear()
    binding.source.disappear()
    binding.key = 1
    let hiddenIntent = binding.intent()
    binding.update(hiddenIntent)

    #expect(binding.appear())
    #expect(binding.records().isEmpty)
    #expect(hiddenIntent.sample(disablesAnimations: true))
    #expect(!hiddenIntent.sample(disablesAnimations: false))
    binding.source.flushPendingUpdate()

    let record = try #require(binding.records().first)
    guard case .ordinary(animated: false) = record.entrance else {
        Issue.record("The reader's first sample must settle the retained request")
        return
    }
}

@MainActor @Test func unadmittedBindingUsesLatestModifierAnimationSetting() throws {
    let controller = OverlayController()
    let binding = BindingDriver(controller)
    binding.key = 1
    let original = binding.intent()
    binding.update(original)

    _ = TestHost(controller, id: binding.id)
    let refreshed = binding.intent(animated: false)
    #expect(refreshed === original)
    binding.update(refreshed)
    let record = try #require(binding.records().first)
    guard case .ordinary(animated: false) = record.entrance else {
        Issue.record("Late admission must use the current modifier setting")
        return
    }
}

@MainActor @Test func ordinaryBoundSuccessorUsesDisabledMotionOnBothSides() throws {
    let controller = OverlayController()
    let firstSource = BindingDriver(controller)
    let secondSource = BindingDriver(controller)
    let host = TestHost(controller, id: firstSource.id)
    firstSource.key = 1
    firstSource.appear()
    let first = try #require(firstSource.records().first)
    host.present(first.handle)

    secondSource.appear()
    secondSource.key = 2
    let next = secondSource.intent()
    next.sample(disablesAnimations: true)
    secondSource.update(next)
    let second = try #require(secondSource.records().first { $0 !== first })

    guard case .ordinary(animated: false)? = first.exit,
        case .ordinary(animated: false) = second.entrance
    else {
        Issue.record("One-by-one show must apply the successor's motion to both sides")
        return
    }
    #expect(firstSource.key == nil)
    #expect(secondSource.key == 2)
}

@MainActor @Test func oldWritebackLeavesADifferentSampledKeyReadyToApply() throws {
    let controller = OverlayController()
    let binding = BindingDriver(controller)
    let host = TestHost(controller, id: binding.id)
    binding.key = 1
    binding.appear()
    let first = try #require(binding.records().first)
    host.present(first.handle)

    binding.key = 2
    let next = binding.intent()
    next.sample(disablesAnimations: true)
    binding.stage(next)
    first.handle.dismiss(animated: false)
    host.report(.removed, first.handle)
    #expect(!next.isRetired)
    binding.source.flushPendingUpdate()

    let second = try #require(binding.records().first)
    #expect(second.handle.id != first.handle.id)
    guard case .ordinary(animated: false) = second.entrance else {
        Issue.record("Old writeback must preserve the new key's captured decision")
        return
    }
}

@MainActor @Test func bindingMotionSurvivesLateHostDebounceInactivityAndRefill() throws {
    let active = ManualOverlayClock()
    let elapsed = ManualOverlayClock()
    let controller = OverlayController(clocks: .init(active: active, elapsed: elapsed))
    let binding = BindingDriver(controller)
    _ = binding.intent()
    binding.key = 1
    let intent = binding.intent()
    intent.sample(disablesAnimations: true)
    binding.update(intent)
    #expect(binding.records().isEmpty)

    let configuration = OverlayContainerConfiguration(
        layout: .stacking, queue: .oneByOneWaitFinish(delay: .seconds(2)), debounce: .seconds(1))
    let first = TestHost(controller, id: binding.id, configuration: configuration)
    let blocker = try controller.show(in: binding.id) { Text("Blocker") }
    elapsed.advance(.seconds(1))
    first.present(blocker)

    binding.content = "Refreshed before late admission"
    #expect(binding.intent() === intent)
    binding.update(binding.intent())
    let record = try #require(binding.records().first { $0.handle !== blocker })
    #expect(record.handle.state == .debouncing)
    controller.setScenePhase(.inactive, in: binding.id, mount: first.mount)
    elapsed.advance(.seconds(1))
    #expect(record.handle.state == .queued)
    controller.unregister(binding.id, mount: first.mount)

    let second = TestHost(controller, id: binding.id, configuration: configuration)
    second.report(.restored, blocker)
    #expect(record.handle.state == .queued)
    blocker.dismiss(animated: false)
    second.report(.removed, blocker)
    active.advance(.milliseconds(1999))
    #expect(record.handle.state == .queued)
    active.advance(.milliseconds(1))
    #expect(record.handle.state == .scheduled)
    guard case .ordinary(animated: false) = record.entrance else {
        Issue.record("Queued admission lost its captured animation choice")
        return
    }
    second.present(record.handle)
    #expect(record.handle.state == .presented)

    binding.key = nil
    let withdrawal = binding.intent()
    withdrawal.sample(disablesAnimations: false)
    binding.update(withdrawal)
    guard case .ordinary(animated: true)? = record.exit else {
        Issue.record("Ordinary withdrawal inherited the entrance animation choice")
        return
    }
    second.report(.removed, record.handle)
    #expect(record.handle.state == .finished(.removed(.dismissed)))
}

@MainActor @Test func boundItemReplacementUsesOneMotionChoiceAndIgnoresStaleIntent() throws {
    let controller = OverlayController()
    let binding = BindingDriver(controller)
    let configuration = OverlayContainerConfiguration(layout: .stacking, queue: .multiple())
    let host = TestHost(controller, id: binding.id, configuration: configuration)
    binding.key = 1
    binding.update(binding.intent())
    let first = try #require(binding.records().first)
    host.present(first.handle)

    binding.key = 2
    let stale = binding.intent()
    binding.key = 3
    let replacement = binding.intent()
    replacement.sample(disablesAnimations: true)
    binding.update(stale)
    #expect(first.handle.state == .presented)
    binding.update(replacement)
    let third = try #require(binding.records().first { $0 !== first })
    guard case .ordinary(animated: false)? = first.exit,
        case .ordinary(animated: false) = third.entrance
    else {
        Issue.record("One bound item change must share its animation choice")
        return
    }
    host.report(.removed, first.handle)
    host.present(third.handle)
    #expect(binding.key == 3)
    #expect(third.handle.state == .presented)
}

@MainActor @Test func sameKeyReopenedDuringWritebackGetsANewAnimationDecision() throws {
    let controller = OverlayController()
    let binding = BindingDriver(controller)
    let host = TestHost(controller, id: binding.id)
    _ = binding.intent()
    binding.key = 1
    let original = binding.intent()
    original.sample(disablesAnimations: true)
    binding.update(original)
    let first = try #require(binding.records().first)
    host.present(first.handle)

    binding.onReset = { [weak binding] in binding?.key = 1 }
    first.handle.dismiss(animated: false)
    host.report(.removed, first.handle)
    let reopened = binding.intent()
    #expect(reopened !== original)
    #expect(reopened.awaitsTransaction)
    reopened.sample(disablesAnimations: false)
    binding.update(reopened)

    let second = try #require(binding.records().first)
    #expect(second.handle.id != first.handle.id)
    guard case .ordinary(animated: true) = second.entrance else {
        Issue.record("Same-key resubmission inherited the previous request's disabled animation")
        return
    }
}
