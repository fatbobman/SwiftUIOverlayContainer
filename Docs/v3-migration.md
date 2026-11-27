# 从 SwiftUIOverlayContainer 2.4.3 迁移到 3.0

3.0 使用 Swift 6.2 工具链与 Swift 6 语言模式。部署目标为 iOS／iPadOS 17.0 或 macOS 14.0。tvOS 和 watchOS 项目可继续使用 2.4.3。旧接口以 [2.4.3 标签](https://github.com/fatbobman/SwiftUIOverlayContainer/tree/2.4.3) 为准，3.0 签名见 [API §8](v3-api.md#8-公开-api-签名)。

## 替换调用入口

| 2.4.3 | 3.0 |
| --- | --- |
| `ContainerManager.share`、`@Environment(\.overlayContainerManager)` | 主 actor 上使用 `OverlayController.shared`。视图子树使用 `@Environment(\.overlayController)`。在 `WindowGroup` 内加 `.overlayContainerScope()` 可让同名容器按窗口隔离。 |
| `.overlayContainer(_:containerConfiguration:)`、`ViewContainer(_:configuration:)` | 附着式 `.overlayContainer(_:configuration:)` 和独立 `OverlayContainer(_:configuration:)`。可直接传入 `layout:`、`queue:`，也可复用 `OverlayContainerConfiguration`。 |
| `ContainerConfigurationProtocol`、`ContainerViewConfigurationProtocol` | 使用可复制的值配置。容器设 `presentationDefaults`，单条用 `presentation:` 逐字段覆写。已有视图协议的通知样式可迁为具名配置值。 |
| `.containerView(in:configuration:isPresented:content:)` | `.overlayPresentation(isPresented:in:)`。预置为真的绑定在宿主就绪后会展示。数据驱动的内容使用 `.overlayPresentation(item:in:)`。 |
| `manager.show(view:in:using:)` 返回可选 UUID | `try controller.show(in:)` 同步报告受理，返回的 `OverlayHandle` 可读取 `id`。未注册地址抛出 `containerUnavailable`，可通过声明式绑定等待宿主。 |
| `dismiss(view:in:animated:)`、`dismissTopmostView(in:animated:)` | 用句柄的 `dismiss()`，或 `dismiss(id:in:)`、`dismissTop(in:)`。 |
| `dismissAllView(…onlyShowing:…)` | `dismissAll(in:)` 同时清理待展示条目，`dismissAllPresented(in:)` 保留等待条目。批量范围可用 `.all`、`.allExcept([…])` 或 `.containers([…])`。 |
| `@Environment(\.overlayContainer)` 读取容器，调用 `container.dismiss()` | 在卡片中用 `\.overlayContext` 获取可选上下文，用 `\.dismissOverlay` 退场。 |
| `appearAction`、`disappearAction` | 在条目或容器的 `onEvent:` 中匹配 `.mounted`、`.presented`、`.removed(reason)`。也可用 `waitUntilPresented()` 和 `waitUntilFinished()` 分别等待入场与终态。 |

容器地址支持字符串字面量。下面用同一个 SwiftUI 视图演示值配置、命令式受理与卡片自退场。由上层按需添加 `.overlayContainerScope()`。

```swift
import SwiftUI
import SwiftUIOverlayContainer

struct MigratedNotices: View {
    @Environment(\.overlayController) private var overlays
    @State private var feedback: String?
    private let address: OverlayContainerID = "notices"

    var body: some View {
        VStack {
            Button("Post notice") {
                do {
                    let handle = try overlays.show(in: address) { NoticeCard() }
                    feedback = "Accepted \(handle.id)"
                } catch {
                    feedback = "Could not post notice: \(error)"
                }
            }
            if let feedback { Text(feedback) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlayContainer(
            address, layout: .vertical(alignment: .leading),
            queue: .multiple(maxVisible: 2, delay: .milliseconds(500)),
            alignment: .top,
            presentationDefaults: .init(transition: .move(edge: .top).combined(with: .opacity))
        )
    }
}

private struct NoticeCard: View {
    @Environment(\.dismissOverlay) private var dismiss

    var body: some View {
        Button("Dismiss notice") { dismiss() }
            .padding()
            .background(.regularMaterial, in: Capsule())
    }
}
```

## 迁移局部画布

2.4.3 的附着式 `overlayContainer(_:containerConfiguration:alignment:size:)` 用 `alignment` 定位外层画布，并可用 `size` 指定画布大小。3.0 的附着式画布采用所附视图的尺寸，`alignment` 决定画布内内容组的位置。需要局部画布时，用 SwiftUI 的 `.overlay(alignment:)` 定位独立容器，再用 `.frame` 指定大小。

```swift
import SwiftUI
import SwiftUIOverlayContainer

struct LocalNoticeCanvas: View {
    var body: some View {
        Color.clear.overlay(alignment: .bottomTrailing) {
            OverlayContainer("notices", layout: .stacking, queue: .oneByOne, alignment: .top)
                .frame(width: 240, height: 120)
        }
    }
}
```

## 核对队列、样式和窗口行为

- **横竖排居中顺序**。2.4.3 在竖排对齐的竖直分量为 `.center`（`.center`、`.leading`、`.trailing`）及横排对齐的水平分量为 `.center`（`.center`、`.top`、`.bottom`）时，依次入场的 A、B 在视觉上为 A、B。3.0 默认 `.newestFirst`，相同布局显示为 B、A，从上端或 leading 端开始。要保留 A、B 的旧排布，可设 `displayOrder: .oldestFirst`。这样 `dismissTop(in:)` 也会按逻辑索引 0 先移除 A。RTL 横排以界面的 leading 方向为准。
- **计时与防抖**。自动退场从 `.presented` 计时。串行等待和容量有限的多条队列从画面实际移除开始计算补位间隔。时间配置使用 `Duration`，如 `.milliseconds(250)`。2.4.3 对整个容器命令流防抖，包含撤销。3.0 只对普通展示请求防抖，撤销直接处理。
- **遮罩继承**。层叠布局的遮罩外观、交互和转场逐字段继承。条目仅传 `backdropInteraction` 或 `backdropTransition` 时沿用容器底图。条目仅指定 `backdrop: OverlayBackdrop(.thinMaterial)` 时沿用容器的交互与转场。同一层的独立字段优先于 `OverlayBackdrop` 构造器内的对应值。用 `backdrop: .disabled` 关闭整层。横竖排用 `sharedBackdrop` 设置整组遮罩。
- **遮罩命中**。两层均省略交互配置时，`.passThrough` 允许点击穿过遮罩到下方控件。用 `.block` 拦截点击，或用 `.dismiss` 让点击触发退场。阴影仍逐卡解析，可在条目配置中用 `.disabled` 关闭。
- **手势与 RTL**。使用 `.tap(count:)`、`.longPress(minimumDuration:)`、`.drag(_:)` 或 `.custom(_:)`。`.drag(.leading)` 在 LTR 中向左，在 RTL 中向右。若要始终向物理左侧拖动，可按 `layoutDirection` 选择 `.leading` 或 `.trailing`，向物理右侧则对调两边。
- **动画默认值与单次转场**。容器和条目均未配置动画时，2.4.3 使用零时长动画，3.0 使用 `.animated(.default)`。可在容器的默认样式或单条样式中指定 `animation: .disabled` 来关闭常规转场动画。单次命令可传 `animated: false`，单次声明式赋值可用 `withTransaction(\.disablesAnimations, true)`。要让命令式新条目继承旧展示位并指定交接效果，使用 `handle.replace(transition:)`。例如进度 Toast 到结果的直接交接可选 `.identity`。
- **窗口归属**。2.4.3 用后注册的同名容器覆盖原宿主。3.0 中已注册的宿主保有地址，重复注册会被拒绝。暂时断开后，同一控制器与地址恢复保留的队列。应用确认窗口已永久关闭时，由该窗口的所有者按归属调用 `invalidate()` 或 `invalidate(in:)`。默认共享下，已有视图身份继续使用原来的共享控制器。可用窗口作用域避免同名地址争用。

| 2.4.3 便捷接口 | 3.0 写法 |
| --- | --- |
| `AnyTransition.popMessageFromTop` | `.move(edge: .top).combined(with: .opacity)` |
| `ContainerView` 配置协议组合 | 使用普通 SwiftUI `View` 配合 `OverlayPresentationConfiguration`。独立宿主用 `OverlayContainer`。 |
| `OverlayContainerBlurMaterial` | 直接用 SwiftUI `Material`，例如 `OverlayBackdrop(.regularMaterial)`。 |
| `.eraseToAnyGestureForDismiss()` | 将原生手势直接传给 `.custom(_:)`，例如 `.custom(TapGesture(count: 2))`。 |

## 迁移日志

2.4.3 的 `SwiftUIOverlayContainerLoggerProtocol`、`ContainerManager(logger:debugLevel:)` 和 `logger` 属性在 3.0 由系统统一日志承担配置诊断。在 Debug 构建中，可通过 Console 筛选子系统 `SwiftUIOverlayContainer`、类别 `Configuration`，也可在 Mac 执行下面的命令。

```sh
log stream --level debug --predicate 'subsystem == "SwiftUIOverlayContainer" AND category == "Configuration"'
```

若旧应用将日志转送到自有接收端，可在 `onEvent:` 或 `observeEvents(in:perform:)` 中记录业务事件，在 `catch` 中记录受理错误。保留动态观察返回的 `OverlayObservation` 令牌，随观察者释放或手动 `cancel()`。

[双平台 Demo](../Demo/README.md) · [API 与配置示例](v3-api.md)
