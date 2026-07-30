# Agent Island 刘海交互实现对照

审阅日期：2026-07-29

> 本文记录 0.3.3 当时的实现判断。真实多路 Slider 验证证明固定透明输入窗口不适合 Mixer，0.3.4 曾恢复精确动态单窗；0.4 最终把“永久忽略输入的装饰窗”和“不透明原生控件内容窗”彻底分离，见 [v0.4 双形态窗口与交互审阅](09-v0.4-dual-surface-review.md)。

参考仓库：[tristan666666/agent-island](https://github.com/tristan666666/agent-island)
参考提交：`e598b57076e2bfc5af2dd6ed590cfdf2620ef1e9`

## 审阅范围

- `Sources/Window/BorderlessFloatingWindow.swift`
- `Sources/Window/IslandHostingView.swift`
- `Sources/Window/IslandWindowController.swift`
- `Sources/Model/IslandModel.swift`
- `Sources/Views/IslandRootView.swift`
- `Sources/Views/IslandRootView+Interaction.swift`
- `Sources/Views/IslandShape.swift`
- `Sources/Theme/Animations.swift`

## 核心结论

Agent Island 的可靠性来自一套完整闭环，而不是某一个窗口属性：

1. 始终只有一个固定尺寸的真实无边框窗口。
2. 全局与本地 `mouseMoved` 监听根据当前可见刘海矩形切换 `window.ignoresMouseEvents`。
3. `NSHostingView.hitTest` 在窗口内部再次限制可交互区域。
4. `acceptsFirstMouse` 让非 Key Window 的第一下点击直接触发真实控件。
5. 刘海的 compact、peek、expanded 变化发生在固定窗口内部，不用 AppKit 窗口逐帧追赶 SwiftUI 动画。
6. 内容显示晚于外形展开，收起时先隐藏内容再缩形，避免动画中途出现空洞或黑板。

## Notch Mixer 的错误偏差

| 偏差 | 后果 | 0.3.3 调整 |
|---|---|---|
| 0.3.1 增加独立透明命中窗口 | 覆盖层会抢走按钮和滑杆事件 | 完全删除第二窗口 |
| 0.3.2 让真实窗口跟随每个状态改变尺寸 | AppKit 窗口节奏与内容/形变节奏耦合，关闭动画还要维护临时旧尺寸 | 恢复固定窗口，只在内部改变可见区域 |
| 只依赖 SwiftUI hover 或单一 hit-test | 无法同时保证首击、透明区域穿透和外部应用焦点 | 使用整窗 click-through、HostingView hit-test、first-mouse 三层闭环 |
| 没有把拖动控件纳入参考模型 | 直接照搬普通悬停面板可能在滑杆拖动中失去事件 | 只监听 `mouseMoved`，不在 `leftMouseDragged` 中关闭窗口事件 |

## 保留的 Mixer 特有行为

- 展开后不会仅因子视图 hover 抖动立即关闭。
- 用户真正聚焦其他应用时自动收起。
- SwiftUI 菜单临时失去 Key Window 时不误收起。
- 滑杆按下后即使指针短暂离开轨道，当前拖动仍由真实窗口完成。
- Core Audio 刷新延后到展开形变和内容出现稳定之后，避免主线程工作与展开动画竞争。

Agent Island 使用 MIT 许可证。本项目只借鉴其公开的窗口与事件路由架构，并保留上述音量控制场景所需的差异。
