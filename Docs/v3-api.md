# SwiftUIOverlayContainer 3.0 公开 API 与示例

§1–5 展示调用方式，§6 说明窗口关闭与清理，§7 列出句柄状态和等待结果，§8 给出公开 API 签名。3.0 支持 iOS / iPadOS 17 和 macOS 14 起。

## 1. 在窗口中声明容器

```swift
extension OverlayContainerID {
    static let toast: Self = "toast"
}

extension OverlayContainerConfiguration {
    static let toastLane = Self(
        layout: .stacking,
        queue: .oneByOne,
        alignment: .bottom,
        presentationDefaults: .init(transition: .opacity, autoDismiss: .after(.seconds(3)))
    )
}

WindowGroup {
    DocumentView()
        .overlayContainer(.toast, configuration: .toastLane)
        .overlayContainerScope()
}
```

每个窗口可以复用同一份配置和同一个 ID。作用域内的视图用 `@Environment(\.overlayController)` 取得本窗口的控制器，传给 reducer。已有控制器时用 `.overlayContainerScope(overlays)` 显式注入。单窗口应用可省略作用域，使用默认共享控制器。

独立画布写作 `OverlayContainer(.toast, configuration: .toastLane)`。两种容器入口也都支持直接传 `layout:`、`queue:`。容器 ID 与队列种类在创建时确定。同一控制器内重复注册相同 ID 时，保留先注册的宿主。

## 2. 用绑定表达普通展示

```swift
EditorView()
    .overlayPresentation(isPresented: $didCopy, in: .toast) {
        Text("已复制")
    }
    .overlayPresentation(item: $notice, in: .toast) { notice in
        NoticeCard(notice)
    }
```

- 布尔绑定表达是否展示；可选的 `Identifiable` 表达当前内容。容器首次就绪时复核绑定。同一业务 ID 更新内容，沿用展示身份、排位和阅读时间；不同 ID 撤回旧请求，再按容器规则提交新请求。
- 调用处按需增加 `presentation:` 和 `onEvent:`。例如错误提示用 `presentation: .init(autoDismiss: .disabled)` 覆盖默认三秒。视图自带的具名配置也通过这个参数显式采用。受理时逐项合并展示配置。
- 另一来源成功替换 A（含防抖候选被取代）时，核对 A 的展示 UUID，item 绑定还需核对业务 ID，匹配后立即写回 `false` 或 `nil`。B 由自己的来源管理。替换失败保留原绑定。
- 卡片内部用 `@Environment(\.dismissOverlay)` 撤销自己。可选的 `overlayContext` 提供容器 ID、展示 UUID、逻辑索引、布局、队列策略和全局坐标下的画布范围。例如用索引调整堆叠卡片的缩放，无需观察整个容器。

**单次绑定更新禁用动画**。布尔与 `item` 两种声明式入口都读取 SwiftUI 传到绑定来源的更新事务。下面用上例的布尔绑定无动画撤销一次。

```swift
withTransaction(\.disablesAnimations, true) {
    didCopy = false
}
```

只有修饰符的 `animated` 为 `true` 且更新事务允许动画时，才按条目和容器的配置播放常规转场。同一次 `item` 换项的旧条目退场与新条目入场共用这个开关。宿主尚未就绪时，待受理的意图保留当次事务的 `disablesAnimations`。宿主受理时，将该值与修饰符最新的 `animated` 一起用于确定入场动画，该决定随请求保留到防抖和补位之后。后续绑定操作使用各自的更新事务，同一身份的内容更新沿用原展示请求。 [SwiftUI Transaction](https://developer.apple.com/documentation/swiftui/transaction)

## 3. 由 reducer 操作一次展示

下面是分别响应“开始上传”“上传成功”“关闭结果”的调用片段。示例在主 actor 上使用窗口注入的控制器，reducer 可将两个句柄分别保存在状态中。

```swift
let a = try overlays.show(in: .toast, presentation: .init(autoDismiss: .disabled)) {
    UploadProgressToast()
}

let b = try a.replace(transition: .identity) {
    UploadSucceededToast()
}

b.dismiss()
let result = try await b.waitUntilFinished()
```

`show` 和 `replace` 均为 `@discardableResult`，只需提交请求时可以省略接收句柄。

上传百分比由 A 自己更新。上传成功时，B 接替 A 的展示位并获得新句柄。使用 `.identity` 直接交接。A 首次入场及 B 最终退场使用常规展示配置。当 A 已挂载时，实际移除收到 `.removed(.replaced)`；若 A 尚处于未挂载的 `.scheduled` 即被替换，A 以 `.replacedBeforeMount` 结束。B 随后主动收起时，若已挂载则收到 `.removed(.dismissed)`；若关闭指令早于 B 的首次挂载，B 则以 `.cancelledBeforeMount` 结束。两者按各自的句柄独立结算（见 §7）。

| 调用 | 调用方可以依赖的行为 |
|---|---|
| `try overlays.show(id:in:) { … }` | 受理成功即返回句柄，进入等待或防抖也算受理。容器未注册抛出 `containerUnavailable`。省略 ID 时生成 UUID。 |
| `handle.id`、`handle.state` | 句柄始终代表这一次展示。UUID 结束后可复用，旧句柄仍保留原结果。 |
| `try a.replace(id:transition:) { … }` | 新条目可指定 UUID。展示位原位交接；目标已失效或 ID 冲突时整次失败。专属淡化转场独立于容器常规转场。 |
| `try d.replace(includingQueued: true) { … }` | 显式允许接替等待或防抖候选；保留排位和剩余间隔，轮到时普通入场。默认值为 false。 |
| `try await handle.waitUntilPresented()`、`waitUntilFinished()` | 分别等待入场结果与最终结果，可晚于事件读取。取消等待任务只结束本次等待。 |

## 4. 配置布局、队列和样式

| 配置 | 行为 |
|---|---|
| `.stacking`、`.vertical`、`.horizontal` | 三种布局共用逻辑索引。默认 `.newestFirst`，可选 `.oldestFirst`；0 始终为顶部。卡片可在展示期间改变尺寸。 |
| `.oneByOne` | 普通 show 同时提交旧条目的常规退场与新条目的常规入场。显式 replace 按目标句柄原位交接。 |
| `.oneByOneWaitFinish(delay:)` | 从展示位实际释放时起算递补间隔。共享该位置的最后一个画面移除后，若间隔为零，队首立即入场。 |
| `.multiple(maxVisible:delay:)` | 可同时展示多条。每个展示位上的最后一个画面实际移除后才释放该位容量。有等待者时按间隔逐条递补；零间隔立即补满。默认不限容量，递补间隔 0.5 秒。调整上限保留已有条目，调整间隔从下次倒计时生效。 |
| 容器配置 | 画布对齐、间距、内容边距、裁剪、内容与遮罩各自的安全区；可选普通展示防抖，默认关闭。 |
| 展示配置 | 自动退场、常规转场与动画、卡片手势、卡片阴影支持容器默认值和逐项覆写。层叠布局另支持条目自定对齐与独立遮罩。横竖排整组共享遮罩，点击撤销时收起当前展示项。 |

## 5. 查询、撤销与观察

| 目的 | API 与行为 |
|---|---|
| 查找或撤销某 UUID | `overlays.presentation(id:in:)` 返回可选句柄；`overlays.dismiss(id:in:)` 按当前匹配项撤销。开始退场即退出 ID 查询，原句柄仍可等待实际移除。 |
| 收起逻辑顶部 | `overlays.dismissTop(in: .toast)`。支持单个、多个、`.all` 和 `.allExcept(…)`。例如 `overlays.dismissTop(in: [.toast, .banner])` 在受理时对每个目标容器各撤顶部一条，跳过空容器，等待项照常递补。 |
| 清理队列 | `dismissAll(in:)` 包含等待及防抖候选；`dismissAllPresented(in:)` 保留等待项。两者支持单个、多个、全部、排除指定容器，范围限当前控制器。 |
| 永久清理 | `overlays.invalidate(in: .toast)` 先注销仍挂载的宿主并无动画清屏、结算旧句柄、清理快照并完成匹配绑定回写，再向本批清理事件的接收者投递事件（动态 `observeEvents` 仍逐条取定）；同址重新注册时从空队列开始，地址级 `observeEvents` 订阅继续存活。`overlays.invalidate()` 先标控制器失效（此后含清理回调期内调用 `observeEvents` 均返回已取消令牌）、结算全部容器句柄、清理快照并回写匹配绑定，待该控制器所有已形成的事件投递完毕后，统一释放既有订阅。 |
| 同步快照 | `overlays.snapshot(in:)` 同步取得读取时刻的 `presented`、`queued`、`occupiedCount`、`isMounted` 和 `isActive`。`isMounted` 表示当前有挂载宿主。`isActive` 表示宿主判定为 `.active`，与容器队列采用同一判定。macOS 上，宿主会结合 AppKit 窗口焦点与 SwiftUI 的 `scenePhase` 判定。已取得的值保持固定。在 SwiftUI 视图中读取 `snapshot(in:)`、`presentation(id:in:)` 或 `handle.state` 支持 `Observation` 按容器或句柄粒度自动追踪。空容器也返回快照，并追踪宿主状态变化。暂时断开时返回保留状态，两个宿主状态字段均为 `false`。从未注册或已永久清理返回 `nil`。 |
| 观察回执 | 首版通过回调和容器订阅观察中间事件，单句柄独立事件流留待后续具体用例。条目和容器声明均可提供 `onEvent:`（声明式绑定处与容器声明处的 `onEvent:` 均在宿主/来源存续期间随视图更新刷新闭包引用；宿主暂时断开时先解绑宿主声明处 `onEvent:` 再结算随宿主移除的退场条目）。先条目、后容器，同一事件投递完成后处理重入触发的后续事件。控制器可通过 `observeEvents(in:perform:)` 添加独立订阅；令牌支持更新和取消，从下一条事件起生效。 |

正常展示依次收到 `.mounted`、`.presented`、`.removed(原因)`。即使禁用动画，`show` 也会先返回句柄，再发出该条目的挂载事件。同一事件先投递给各接收者，再投递回调内操作触发的后续事件。回调中查询快照时，得到的是读取当时的状态。等待时撤销、防抖候选被新请求取代、等待项被显式替换，各自有挂载前的最终回执。入场中撤销时，入场等待先返回提前结束结果，最终等待在实际移除后完成。等待结果见 §7。

窗口失活期间仍可向已注册容器提交请求，首次入场等窗口活跃。自动退场与递补只累计活跃时间，防抖按实际经过时间。宿主暂时卸载时，同一控制器与容器 ID 可恢复原队列和句柄。

## 6. 窗口关闭与清理

窗口暂时失活或宿主从视图树卸载时，队列可随同一控制器和容器 ID 恢复。应用确认窗口已永久关闭后，由窗口的所有者清理其状态。窗口独占控制器时，调用该控制器的 `invalidate()`。继续使用同一控制器并只想清空展示时，可调用 `dismissAll(in: .all)`。

多个窗口共用控制器时，`invalidate(in:)` 清理的是**调用时**该 ID 所对应的容器。仅当该地址由关闭的窗口独占，或应用能核实地址仍归关闭的窗口时，才按地址清理。宿主卸载后，其他窗口可能已经接管同一地址。用 `.overlayContainerScope()` 为各窗口创建独立控制器，可以让同名容器独立清理。

永久清理的事件与订阅行为见 §5。清理回调执行时，已结束条目可从原句柄读取终态，被清理的地址查询不到快照。

## 7. 句柄状态与等待结果（公开类型已确认）

在 `OverlayHandle` 下嵌套以下类型，均为 `Equatable, Sendable` 的值。句柄在主 actor 上同步读取状态，两个等待方法采用 `async throws`。

| 入口与类型 | 枚举成员 |
|---|---|
| `state: State` | `.debouncing`、`.queued`、`.scheduled`（已占位待挂载）、`.presenting`（已挂载，入场中）、`.presented`、`.dismissing`、`.finished(FinishResult)` |
| `waitUntilPresented() → PresentationResult` | `.presented`、`.cancelledBeforeMount`、`.supersededByDebounce`、`.replacedBeforeMount`、`.dismissedBeforePresentation`、`.replacedBeforePresentation`、`.invalidatedBeforePresentation` |
| `waitUntilFinished() → FinishResult` | `.removed(RemovalReason)`、`.cancelledBeforeMount`、`.supersededByDebounce`、`.replacedBeforeMount`、`.invalidatedBeforeMount` |
| `RemovalReason` | `.dismissed`、`.replaced`、`.invalidated` |

永久清理时，尚未完成且未提前结束的入场等待返回 `.invalidatedBeforePresentation`。挂载前清理的最终结果是 `.invalidatedBeforeMount`，已挂载条目以 `.removed(.invalidated)` 结束。已进入退场的条目沿用原原因；已兑现的入场结果保持有效。

例如 A 已挂载，入场完成前成功提交 A → B。提交时 A 进入 `.dismissing`，其入场等待兑现 `.replacedBeforePresentation`；A 实际移除时才进入 `.finished(.removed(.replaced))` 并兑现最终等待。A 的事件为 `.mounted`、`.removed(.replaced)`。B 按自身的挂载、入场及最终移除独立回报。无动画时两个时点可能发生在同一轮调用中。每个等待者都可读取已缓存的结果。取消当前等待任务会让本次等待抛出 `CancellationError`，其他等待者和展示继续按原规则执行。需要撤销展示时，显式调用原句柄的 `dismiss()`。

`.scheduled` 表示已占位、等待实际挂载。此时撤销会以 `.cancelledBeforeMount` 结束，成功替换会让旧条目以 `.replacedBeforeMount` 结束。已挂载的旧条目与替换项共享同一展示位。最后一个拥有者撤离后，还需等该位置上所有退场画面实际移除，才释放容量。各条目的最终等待分别结算。

## 8. 公开 API 签名

以下按调用点统一拼写。声明省略实现；可选事件处理器默认为 nil，内容构造器放在最后，以支持尾随闭包。绑定入口沿用 SwiftUI 的 `isPresented:` / `item:` 对应关系。[Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/) · [SwiftUI sheet](https://developer.apple.com/documentation/swiftui/view/sheet%28item%3Aondismiss%3Acontent%3A%29)

同一个 `@MainActor (OverlayEvent) -> Void` 可交给条目、容器或动态观察令牌。`event.id` 标识此次展示，`event.containerID` 标识其地址中的容器，`phase` 可直接匹配 §5 所述的事件。显示流程的提前结束由句柄的两个等待结果表达。调用方可以只处理关心的事件：

```swift
@MainActor func recordRemoval(_ event: OverlayEvent) {
    if case .removed(.replaced) = event.phase {
        recordReplacement(of: event.id, in: event.containerID)
    }
}
```

样式配置中的可选覆写以 nil 表示继承；关闭遮罩、手势、阴影或自动退场用各自的 `.disabled`。需要关闭单条普通转场时可用 `.identity`。层叠布局读取条目遮罩，横竖排使用容器的 `sharedBackdrop`。受理错误用类型化 throws 表达；等待方法保持 `async throws`，取消行为见 §7。

```swift
public import SwiftUI
public import Foundation
public import Observation

nonisolated public struct OverlayContainerID: Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(_ rawValue: String)
    public init(stringLiteral value: String)
}

nonisolated public struct OverlayEvent: Sendable, Equatable {
    public let id: UUID
    public let containerID: OverlayContainerID
    public let phase: Phase

    nonisolated public enum Phase: Sendable, Equatable {
        case mounted, presented
        case cancelledBeforeMount, supersededByDebounce, replacedBeforeMount, invalidatedBeforeMount
        case removed(OverlayHandle.RemovalReason)
    }
}

public typealias OverlayEventHandler = @MainActor (OverlayEvent) -> Void

@Observable @MainActor public final class OverlayHandle {
    nonisolated public enum State: Sendable, Equatable {
        case debouncing, queued, scheduled, presenting, presented, dismissing
        case finished(FinishResult)
    }
    nonisolated public enum PresentationResult: Sendable, Equatable {
        case presented, cancelledBeforeMount, supersededByDebounce, replacedBeforeMount
        case dismissedBeforePresentation, replacedBeforePresentation, invalidatedBeforePresentation
    }
    nonisolated public enum FinishResult: Sendable, Equatable {
        case cancelledBeforeMount, supersededByDebounce, replacedBeforeMount, invalidatedBeforeMount
        case removed(RemovalReason)
    }
    nonisolated public enum RemovalReason: Sendable, Equatable { case dismissed, replaced, invalidated }

    nonisolated public let id: UUID
    public var state: State { get }
    public func dismiss(animated: Bool = true)
    public func waitUntilPresented() async throws -> PresentationResult
    public func waitUntilFinished() async throws -> FinishResult

    @discardableResult
    public func replace<Content: View>(
        id: UUID = UUID(), includingQueued: Bool = false,
        transition: OverlayReplacementTransition = .crossfade,
        presentation: OverlayPresentationConfiguration = .init(),
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) throws(OverlayRequestError) -> OverlayHandle
}

nonisolated public enum OverlayReplacementTransition: Sendable, Equatable, Hashable {
    case crossfade, fadeIn, fadeOut, identity
}
nonisolated public enum OverlayRequestError: Error, Sendable, Equatable {
    case containerUnavailable, containerInactive, idInUse(UUID), presentationQueued, presentationUnavailable
}

nonisolated public enum OverlayLayout: Sendable, Equatable {
    case stacking
    case vertical(alignment: HorizontalAlignment = .center, spacing: CGFloat = 10)
    case horizontal(alignment: VerticalAlignment = .center, spacing: CGFloat = 10)
}
nonisolated public enum OverlayQueue: Sendable, Equatable, Hashable {
    case oneByOne
    case oneByOneWaitFinish(delay: Duration = .milliseconds(500))
    case multiple(maxVisible: UInt? = nil, delay: Duration = .milliseconds(500))
}
nonisolated public enum OverlayDisplayOrder: Sendable, Equatable, Hashable { case newestFirst, oldestFirst }
nonisolated public enum OverlayAutoDismiss: Sendable, Equatable, Hashable { case disabled, after(Duration) }
public struct OverlayGesture {
    public static var disabled: Self { get }
    public static var tap: Self { get }
    public static func tap(count: Int) -> Self
    public static var longPress: Self { get }
    public static func longPress(minimumDuration: Duration) -> Self
    public static func drag(_ edge: Edge) -> Self
    public static func custom<G: Gesture>(_ gesture: G) -> Self
}
nonisolated public enum OverlayAnimation: Sendable, Equatable { case disabled, animated(Animation) }
nonisolated public enum OverlayBackdropInteraction: Sendable, Equatable, Hashable { case passThrough, block, dismiss }
public struct OverlayBackdrop {
    public static var disabled: Self { get }
    public init<S: ShapeStyle>(_ style: S, interaction: OverlayBackdropInteraction? = nil,
                               transition: AnyTransition? = nil)
    public init<Background: View>(interaction: OverlayBackdropInteraction? = nil,
                                  transition: AnyTransition? = nil,
                                  @ViewBuilder content: @escaping @MainActor () -> Background)
}
nonisolated public struct OverlayShadow: Sendable, Equatable {
    public init(radius: CGFloat)
    public init(color: Color, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0)
    public static var disabled: Self { get }
}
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
    public init(transition: AnyTransition? = nil, autoDismiss: OverlayAutoDismiss? = nil,
                animation: OverlayAnimation? = nil, dismissGesture: OverlayGesture? = nil,
                alignment: Alignment? = nil, backdrop: OverlayBackdrop? = nil,
                backdropInteraction: OverlayBackdropInteraction? = nil,
                backdropTransition: AnyTransition? = nil, shadow: OverlayShadow? = nil)
}
nonisolated public struct OverlaySafeArea: Sendable, Equatable {
    public let regions: SafeAreaRegions
    public let edges: Edge.Set
    public init(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all)
}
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
    public init(layout: OverlayLayout, queue: OverlayQueue, alignment: Alignment? = nil,
                displayOrder: OverlayDisplayOrder = .newestFirst, debounce: Duration? = nil,
                presentationDefaults: OverlayPresentationConfiguration = .init(),
                sharedBackdrop: OverlayBackdrop? = nil, contentInsets: EdgeInsets = .init(),
                clipsToBounds: Bool = false, contentIgnoresSafeArea: OverlaySafeArea? = nil,
                backdropIgnoresSafeArea: OverlaySafeArea? = nil)
}

nonisolated public enum OverlayContainerSelection: Sendable, Equatable, Hashable, ExpressibleByArrayLiteral {
    case containers([OverlayContainerID]), all, allExcept([OverlayContainerID])
    public init(arrayLiteral elements: OverlayContainerID...)
}
nonisolated public struct OverlaySnapshot: Sendable, Equatable {
    nonisolated public struct Entry: Sendable, Equatable {
        public let id: UUID
        public let state: OverlayHandle.State
    }
    public let presented: [Entry]
    public let queued: [Entry]
    public let occupiedCount: Int
    public let isMounted: Bool
    public let isActive: Bool
}
@MainActor public final class OverlayObservation {
    public func updateHandler(_ handler: @escaping OverlayEventHandler)
    public func cancel()
}

@Observable @MainActor public final class OverlayController {
    public static var shared: OverlayController { get }
    public init()
    @discardableResult
    public func show<Content: View>(
        id: UUID = UUID(), in container: OverlayContainerID,
        presentation: OverlayPresentationConfiguration = .init(), animated: Bool = true,
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) throws(OverlayRequestError) -> OverlayHandle

    public func presentation(id: UUID, in container: OverlayContainerID) -> OverlayHandle?
    public func snapshot(in container: OverlayContainerID) -> OverlaySnapshot?
    public func dismiss(id: UUID, in container: OverlayContainerID, animated: Bool = true)
    public func dismissTop(in container: OverlayContainerID, animated: Bool = true)
    public func dismissTop(in selection: OverlayContainerSelection, animated: Bool = true)
    public func dismissAll(in container: OverlayContainerID, animated: Bool = true)
    public func dismissAll(in selection: OverlayContainerSelection, animated: Bool = true)
    public func dismissAllPresented(in container: OverlayContainerID, animated: Bool = true)
    public func dismissAllPresented(in selection: OverlayContainerSelection, animated: Bool = true)
    public func observeEvents(in container: OverlayContainerID,
                              perform handler: @escaping OverlayEventHandler) -> OverlayObservation
    public func invalidate(in container: OverlayContainerID)
    public func invalidate()
}

@MainActor public extension View {
    func overlayContainerScope() -> some View
    func overlayContainerScope(_ controller: OverlayController) -> some View
    func overlayContainer(_ id: OverlayContainerID, configuration: OverlayContainerConfiguration,
                          onEvent: OverlayEventHandler? = nil) -> some View
    func overlayContainer(_ id: OverlayContainerID, layout: OverlayLayout, queue: OverlayQueue,
                          alignment: Alignment? = nil,
                          presentationDefaults: OverlayPresentationConfiguration = .init(),
                          onEvent: OverlayEventHandler? = nil) -> some View
    func overlayPresentation<Content: View>(
        isPresented: Binding<Bool>, in container: OverlayContainerID,
        presentation: OverlayPresentationConfiguration = .init(), animated: Bool = true,
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) -> some View
    func overlayPresentation<Item: Identifiable, Content: View>(
        item: Binding<Item?>, in container: OverlayContainerID,
        presentation: OverlayPresentationConfiguration = .init(), animated: Bool = true,
        onEvent: OverlayEventHandler? = nil,
        @ViewBuilder content: @escaping @MainActor (Item) -> Content
    ) -> some View
}

@MainActor public struct OverlayContainer: View {
    public init(_ id: OverlayContainerID, configuration: OverlayContainerConfiguration,
                onEvent: OverlayEventHandler? = nil)
    public init(_ id: OverlayContainerID, layout: OverlayLayout, queue: OverlayQueue,
                alignment: Alignment? = nil,
                presentationDefaults: OverlayPresentationConfiguration = .init(),
                onEvent: OverlayEventHandler? = nil)
    public var body: some View { get }
}
nonisolated public struct OverlayContext: Sendable, Equatable {
    public let containerID: OverlayContainerID
    public let id: UUID
    public let index: Int
    public let layout: OverlayLayout
    public let queue: OverlayQueue
    public let containerFrame: CGRect
    public init(containerID: OverlayContainerID, id: UUID, index: Int,
                layout: OverlayLayout, queue: OverlayQueue, containerFrame: CGRect)
}
nonisolated public struct DismissOverlayAction: Sendable {
    @MainActor public func callAsFunction(animated: Bool = true)
}
nonisolated public extension EnvironmentValues {
    var overlayController: OverlayController { get }
    var overlayContext: OverlayContext? { get }
    var dismissOverlay: DismissOverlayAction { get }
}
```

## 9. 配置与 2.4.3 迁移示例

**共享与窗口。** 单窗口服务可以从主 actor 使用 `OverlayController.shared`，环境的默认值解析到同一实例。显式创建的控制器仅管理自己的地址；显式声明无参 `.overlayContainerScope()` 同样为该窗口创建独立的控制器。整实例 `invalidate()` 先将旧控制器标为永久失效、结算全部句柄、清理快照并完成匹配绑定回写，再按 §5 的顺序投递事件并释放订阅；若它是共享实例，同时替换共享存储，后续直接读取 `shared` 或默认环境值会取得新的空控制器。

省略作用域且无上层注入时，宿主与声明式绑定来源各自在 SwiftUI 视图身份首次建立时解析共享实例。视图身份存续期间沿用原控制器，包括同一标签页内两者共同卸载、再重新挂载的情形。若原实例在此期间失效，其地址无法受理新请求。宿主或绑定来源以新视图身份建立时，才会解析当前的 `shared`。应用通常用 `dismissAll(in: .all)` 清空待用控制器。窗口关闭的所有权约束见 [§6](#6-窗口关闭与清理)。

**构造与继承。** 配置是可复制、可修改的值。受理时先解析容器默认，再逐项应用条目覆写。对于层叠布局，遮罩的外观、交互与转场分别按层合并：在 `OverlayBackdrop` 构造器中省略 `interaction` 或 `transition`（即为 `nil`）时继续继承上层；同层的 `backdropInteraction` / `backdropTransition` 优先于同层 `backdrop` 内附带的对应字段；两层均省略时，交互与转场回落至 `.passThrough` 与 `.opacity`。因此条目既可仅传 `backdropInteraction` 保留容器底图，也可仅传 `backdrop: OverlayBackdrop(.red)` 更换底图同时继承容器的点击策略与转场。显式 `.disabled` 关闭整层遮罩；若容器与条目均未提供有效底图（或有效遮罩为 `.disabled`），单独传入 `backdropInteraction` / `backdropTransition` 不启用遮罩并在 Debug 下给出诊断，需要透明拦截时应显式传入 `OverlayBackdrop(.clear, interaction: .block)`。

对于层叠布局的对齐，解析顺序为 `item.presentation.alignment ?? container.presentationDefaults.alignment ?? container.alignment ?? .center`；若容器同时指定顶层 `alignment` 与 `presentationDefaults.alignment`，`presentationDefaults.alignment` 优先生效并在 Debug 下给出诊断。所有布局均按每张卡解析 `presentationDefaults.shadow` 与单条 `presentation.shadow`（保留 `.compositingGroup()` 合成阴影，可用 `.disabled` 关闭单条阴影）。横竖排由 `sharedBackdrop` 管理整组遮罩；容器仅在相应布局读取专属字段，对显式提供且不适用的字段给出 Debug 诊断。

```swift
var urgent = OverlayContainerConfiguration.toastLane
urgent.queue = .multiple(maxVisible: 2)
urgent.presentationDefaults.backdrop = OverlayBackdrop(.thinMaterial, interaction: .dismiss)

EditorView()
    .overlayContainer(.toast, configuration: urgent)

// 仅改交互，保留容器材质底图
try overlays.show(in: .toast, presentation: .init(backdropInteraction: .block)) {
    Text("正在保存")
}

// 仅改外观，继承容器的 .dismiss 与转场
try overlays.show(in: .toast, presentation: .init(backdrop: OverlayBackdrop(.red.opacity(0.2)))) {
    Text("操作告警")
}
```

| 省略的配置 | 有效默认值及迁移行为 |
|---|---|
| 内容组对齐 | stacking 居中、vertical 靠 bottom、horizontal 靠 leading。显式 `.center` 使内容组居中。宿主内定位独立于组内对齐。 |
| 普通动画与转场 | 动画 `.default`，转场 `.identity`。单条 `animation: .disabled` 覆盖容器动画，包括等待替换项将来的普通入场。操作参数 `animated` 为 `false` 时关闭本次操作动画。声明式绑定的单次禁动画事务见 [§2](#2-用绑定表达普通展示)。 |
| 替换 | 默认交叉淡化，单侧淡化沿用同一曲线。交接使用 `.easeInOut` 曲线，时长 200 毫秒。开启减弱动态效果或指定 `.identity` 时直接交接。 |
| 手势、自动退场、遮罩、阴影 | 默认关闭；启用遮罩后交互与转场未指定时默认穿透（`.passThrough`）与 `.opacity`，模态底图显式选 `.block`。用 `.tap(count: 2)`、`.longPress(minimumDuration: .seconds(1))` 或 `.custom(gesture)` 迁移原有配置。`drag(.leading)` 表示朝 leading 移动；保留物理左右语义时根据 `layoutDirection` 选边。 |
| 画布与其他便捷值 | 默认为零边距、尊重安全区、允许越界转场。`OverlayShadow(radius:)` 沿用 SwiftUI 半径阴影；`OverlaySafeArea()` 表达全部区域和边缘。旧顶部消息转场用 `.move(edge: .top).combined(with: .opacity)`。 |

局部画布的大小与锚点交给宿主；以下配置中的 `alignment` 仍可单独决定卡片在画布中的位置：

```swift
EditorView().overlay(alignment: .bottomTrailing) {
    OverlayContainer(.toast, configuration: .toastLane)
        .frame(width: 240, height: 120)
}
```

**线性布局与动态修改。** 逻辑序列按 `displayOrder` 排列，索引 0 位于靠近锚点的一端：`vertical` 在 `alignment.vertical == .bottom`（如 `.bottom`、`.bottomLeading`、`.bottomTrailing`）时将索引 0 置于最下端，其余对齐置于最上端；`horizontal` 在 `alignment.horizontal == .trailing`（如 `.trailing`、`.topTrailing`、`.bottomTrailing`）时将索引 0 置于 trailing 端，其余对齐置于 leading 端，并随布局书写方向（LTR / RTL）自动镜像。例如 A 先、B 后入场，`.newestFirst` 下：底部锚定自上而下为 A、B；顶部或居中锚定自上而下为 B、A；水平 leading 锚定在 LTR 下自左而右为 B、A，在 RTL 下自右而左为 B、A。

> **2.4.3 线性布局居中对齐迁移差异**：2.4.3 在竖排使用 `.center`、`.leading`、`.trailing`（所有 `alignment.vertical == .center`），以及横排使用 `.center`、`.top`、`.bottom`（所有 `alignment.horizontal == .center`）时不反转序列，A、B 依次入场显示为 A、B；3.0 统一逻辑顺序，默认 `.newestFirst` 下将索引 0 置于上端或 leading 端，显示为 B、A。若需保持 A、B 的视觉排布，可将 `displayOrder` 设为 `.oldestFirst`，但须注意 `dismissTop(in:)` 始终撤销索引 0，改为 `.oldestFirst` 后将先撤销最早的 A。

切换显示顺序或布局立即更新已有条目的几何与逻辑索引，保留身份及计时；已退出显示序列的卡片在退场画面冻结最后的索引。显式替换延续原逻辑位置。修改防抖时长从下一个普通请求生效，已受理候选保留原截止时间。

**输入与诊断。** `maxVisible` 为 `nil` 时不限量，`0` 暂停后续入场，扩容后照常递补。负 `Duration` 归零并记录诊断，零自动退场在 `presented` 后执行，负 `spacing` 保留重叠布局。`OverlayGesture.tap(count:)` 在 `count <= 0` 时钳制为 `1` 并记录 Debug 诊断。`dismissTop(in:)` 对 `OverlayContainerSelection` 中的重复容器 ID 按集合去重，单次调用对每个目标容器至多撤销顶部一条。空字符串是普通容器 ID，仍受同址唯一性规则约束。单地址永久清理先注销宿主并无动画清屏，再结算句柄、清理快照、回写匹配绑定，最后投递清理事件。整控制器清理先将旧实例标为失效。两种清理沿用相同的事件投递规则（注销前保存原条目回调与宿主声明处 `onEvent:` 供本批事件使用，动态 `observeEvents` 订阅仍按每条事件开始投递时逐条取定，回调中调用 `cancel()` 或 `updateHandler(_:)` 从下一条事件起生效）：绑定 setter 和清理回调中旧句柄已处于终态，`snapshot(in:)` 与旧展示的 `presentation(id:in:)` 均为 `nil`，对已失效控制器或已清理地址调用 `show` 抛出 `containerUnavailable`；单容器 `invalidate(in:)` 保留该地址上的 `observeEvents` 令牌，整控制器 `invalidate()` 在标失效后即拒绝新挂载与新订阅（含清理回调期内调用 `observeEvents` 均返回已取消令牌），并在当前事件及所有已形成的待投递事件（含外层清理事件）全部投递完毕后统一释放既有订阅。`show`／`replace` 依次检查控制器及宿主可用性、目标展示身份、等待替换许可、展示位替换时窗口是否活跃、UUID 冲突；对应错误见 §8。防抖候选在默认 `replace` 下抛 `presentationQueued`。失效或退场中的旧句柄无法操作后继展示；对已处于 `.dismissing` 的句柄重复调用 `dismiss(animated:)` 视为无操作，保留原退场事务与结束原因。直接按地址 `invalidate(in:)` 清理调用时的容器；不确定地址归属时由窗口使用独立控制器。

快照同时记录读取时的队列、已占用展示位数和宿主状态。`occupiedCount` 计入正在退场的占位。`isActive` 沿用队列递补的宿主活跃判定，macOS 上会结合 AppKit 窗口焦点与 SwiftUI 的 `scenePhase`。`OverlayController` 与 `OverlayHandle` 遵循 `@Observable`。在 SwiftUI 视图中读取 `snapshot(in:)` 或 `presentation(id:in:)` 按容器追踪变更，读取 `handle.state` 按句柄追踪变更。命令式写操作不注册观察依赖。需要比较两次展示身份时持有原句柄并用对象身份比较，公开 UUID 可在结束后复用。布尔绑定持续为 `true` 时使用来源的最新内容构建闭包更新当前展示，排队期间保存最新内容，沿用原展示身份。声明式 `overlayPresentation` 与容器声明处的 `onEvent:` 均在存续期间随视图更新刷新闭包引用。
