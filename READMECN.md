# SwiftUI Overlay Container 3.0

[![Swift 6.2+](https://img.shields.io/badge/Swift-6.2%2B-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-iOS%2017%2B%20%7C%20iPadOS%2017%2B%20%7C%20macOS%2014%2B-blue.svg)](https://developer.apple.com)
[![SPM](https://img.shields.io/badge/SPM-compatible-brightgreen.svg)](https://swift.org/package-manager)
[![Zero Dependencies](https://img.shields.io/badge/Dependencies-Zero-success.svg)](Package.swift)
[![License](https://img.shields.io/badge/License-MIT-lightgrey.svg)](LICENSE)

[English](README.md)

**面向 SwiftUI 的确定性浮层编排与生命周期运行时——而非预设样式的 Toast 或弹窗组件库。**

视觉外观完全由你用原生 SwiftUI 自由编写；`SwiftUIOverlayContainer` 接管的是普通 `.overlay` 走向生产环境后真正会失控的那一层：并发队列、容量上限、递补节奏、防抖、原位原子替换、槽位级遮罩合成、退场手势、基于真实动画完成的生命周期回执、多窗口隔离与场景重连恢复。

基于 Swift 6（`@MainActor` + `@Observable`）原生构建，支持 iOS / iPadOS 17+ 与 macOS 14+，**零外部依赖**。

---

## 为什么原生 `.overlay` 或 `.sheet` 不够用？

在 SwiftUI 里弹一条简单 Toast 只需要五行 `.overlay`，但真正让应用架构陷入泥潭的是第一条之后的所有问题：

- **多来源并发与原位原子替换**：网络报错、复制提示、上传进度来自应用各处，必须处理排队（`.oneByOne`、`.oneByOneWaitFinish`、`.multiple`）、限流、递补间隔、防抖，以及“上传中 → 上传成功”的**原位原子交接（Atomic In-Place Replacement）**，避免先收起再弹出的中间空白闪烁。
- **精确的动画回执，告别 `Task.sleep` 赌时序**：SwiftUI 的 `.onDisappear` 常滞后视觉移除近一秒，用硬编码时长猜动画结束会导致容量错乱或提前退场。每次展示都返回独立的 `OverlayHandle`，精确区分 `mounted`、`presented`（入场动画完成）与 `removed(reason)`（退场动画实际结束），支持 `waitUntilPresented()` / `waitUntilFinished()`；内置自动退场仅累计窗口活跃时间。
- **声明式绑定与命令式架构共用同一调度队列**：SwiftUI 视图层使用 `isPresented:` / `item:` 绑定（原生响应 `withTransaction(\.disablesAnimations, true)`），Reducer、Service 或外部调度器通过 `OverlayController` 与 `OverlayHandle` 驱动**同一个容器**，双向绑定回写严格一致、零状态漂移。
- **真正的多窗口隔离与独立悬浮面板支持**：在 `WindowGroup` 内容外包裹 `.overlayContainerScope()`，各窗口即可复用相同的逻辑地址（如 `.toast`）且队列互不干扰；也可以将同一 `OverlayController` 显式注入主窗口与独立悬浮 HUD 窗口（支持 macOS 非激活 `NSPanel`）。宿主暂断重连后队列与句柄完整保留。
- **无视觉绑定的布局、遮罩与手势机制**：支持 `.stacking`、`.vertical`、`.horizontal` 三种布局动态切换、卡片展示期自适应尺寸、LTR/RTL 镜像、单卡合成阴影、同槽位单层遮罩无缝交接以及子控件优先的退场手势，同时把卡片 UI 控制权 100% 留给业务方。

---

## 适用场景与不适用场景

**不必引入本库**：如果你只需要标准的模态 Sheet、系统 Alert/Popover，或仅在单个页面偶尔展示一条简单静态提示，原生 SwiftUI 的 `.sheet`、`.popover`、`.alert` 或 `.overlay` 更轻量。

**本库正是为以下场景而生**：

- 由多个页面、模块或后台服务共同写入的全局 Toast / Notice / Banner 通道
- 需要限流、排队递补、防抖或动态排序的非模态卡片组
- 需要无闪烁原位交接的状态提示（例如“上传进度 → 成功/失败结果”）
- 拥有独立状态机或外部调度器（如消息优先级队列、VoiceOver 朗读完结控制），需要精确 `presented` / `removed` 完成信号的展示层
- 需要严格多窗口隔离的 iPadOS / macOS 应用，或带独立悬浮覆盖画布（HUD / `NSPanel`）的桌面端应用

---

## 30 秒核心心智模型

1. **控制器与作用域（`OverlayController` / `.overlayContainerScope`）** — 决定归属与隔离边界：多窗口应用在窗口根部声明 `.overlayContainerScope()` 自动一窗一实例；跨窗口 HUD 通过显式注入共享同一实例；单窗口应用可直接省略作用域使用 `OverlayController.shared`。
2. **容器（`.overlayContainer` / `OverlayContainer`）** — 附着在视图上或作为独立画布存在的具名展示通道（`OverlayContainerID`），负责布局、队列策略、对齐、显示顺序、防抖、安全区与默认展示配置。
3. **展示与句柄（`.overlayPresentation` / `try controller.show` / `OverlayHandle`）** — 每次受理的请求都拥有独立的 `OverlayHandle`，提供主隔离同步 `state`、原位 `replace`、`dismiss`、事件回调及异步 `waitUntilPresented()` / `waitUntilFinished()`。

---

## 核心用法一览

### 1. 声明窗口作用域容器并以声明式绑定驱动

```swift
import SwiftUI
import SwiftUIOverlayContainer

extension OverlayContainerID {
    static let toast: Self = "toast"
}

extension OverlayContainerConfiguration {
    static let toastLane = Self(
        layout: .stacking,
        queue: .oneByOne,
        alignment: .bottom,
        presentationDefaults: .init(
            transition: .opacity,
            autoDismiss: .after(.seconds(3))
        )
    )
}

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            EditorView()
                .overlayContainer(.toast, configuration: .toastLane)
                .overlayContainerScope()
        }
    }
}

struct EditorView: View {
    @State private var notice: Notice?

    var body: some View {
        DocumentCanvas(notice: $notice)
            .overlayPresentation(item: $notice, in: .toast) { notice in
                NoticeCard(notice)
            }
    }
}
```

### 2. 从 Reducer 或服务层以句柄原位编排同一通道

```swift
@MainActor
func uploadDocument(using overlays: OverlayController) async throws {
    try Task.checkCancellation()
    let progress = try overlays.show(
        in: .toast,
        presentation: .init(autoDismiss: .disabled)
    ) {
        UploadProgressCard()
    }
    defer { progress.dismiss() }

    try await performUpload()
    try Task.checkCancellation()

    // 在同一展示位将进度卡原子交接为结果卡，避免先收起再弹出的闪烁。
    let done = try progress.replace(transition: .identity) {
        UploadSucceededCard()
    }

    _ = try await done.waitUntilFinished()
}
```

上传失败、任务取消或 `replace` 抛错时，`defer` 会清理原进度卡。替换成功后，结果卡有自己的句柄，按容器配置自动退场。

> 若只想关闭单次声明式绑定更新的转场，将赋值包裹在 `withTransaction(\.disablesAnimations, true) { … }` 中。在 `@MainActor` 上读取 `overlays.snapshot(in: .toast)`，可同步取得当前展示序列、等待队列、已占用展示位数和宿主状态（`isMounted`、`isActive`）。`Observation` 按容器追踪变更。

---

## 环境要求与安装

**3.0 是一次破坏性升级。** 从 2.x 升级前，请先查阅[迁移指南](Docs/v3-migration.md)。

- **系统要求**：iOS / iPadOS 17.0+、macOS 14.0+
- **工具链**：Swift 6.2+（Swift 6 语言模式）
- **外部依赖**：无

在 Xcode 中添加 Swift 包 `https://github.com/fatbobman/SwiftUIOverlayContainer.git`，选择 **Up to Next Major Version**，将最低版本设为 `3.0.0`，并为目标添加 `SwiftUIOverlayContainer` 产品。正式标签发布前，可将 `3.0` 分支的本地检出作为 Swift 包引入。

仍需支持更早系统、tvOS 或 watchOS 的项目可继续使用 [2.4.3](https://github.com/fatbobman/SwiftUIOverlayContainer/tree/2.4.3)。

---

## 深入文档与 Demo

确认架构契合你的场景后，可按需查阅完整规格与可运行示例：

- **API 与示例**：[Docs/v3-api.md](Docs/v3-api.md) — 公开接口、配置继承、生命周期回执与窗口清理。
- **从 2.4.3 迁移**：[Docs/v3-migration.md](Docs/v3-migration.md) — 从 `ContainerManager` 与协议配置迁往 `OverlayController`、值类型配置、系统 `Logger` 及线性排列变化说明。
- **多平台 Demo（iPhone / iPad / Mac）**：[Demo/README.md](Demo/README.md) — 安装 [Tuist](https://tuist.dev/) 后执行 `tuist generate --path Demo`，运行 `OverlayDemo` scheme。
- **历史 2.4.3 版本**：[2.4.3 源码与文档](https://github.com/fatbobman/SwiftUIOverlayContainer/tree/2.4.3)

---

## 订阅与支持

- **《肘子的 Swift 周报》**：每周一分享 Apple 生态、Swift、SwiftUI 与数据持久化精选文章与思考，欢迎订阅 [weekly.fatbobman.com](https://weekly.fatbobman.com)，或访问个人博客 [肘子的 Swift 记事本](https://fatbobman.com/zh/)。
- **反馈交流**：欢迎通过 GitHub Issues 提交问题或建议，也可以在 X / Twitter 关注 **[@fatbobman](https://x.com/fatbobman)**。
- **支持作者**：如果这个库为你的项目节省了时间，欢迎请我喝杯咖啡：

[![Buy Me A Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-ffdd00?style=for-the-badge&logo=buy-me-a-coffee&logoColor=black)](https://www.buymeacoffee.com/fatbobman)

## 许可

本项目基于 [MIT 许可](LICENSE) 发布。
