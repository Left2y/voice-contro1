# Voice Contro1 工程约束

## 最高优先级：刘海面板输入不能回归

“点击穿透”在本项目里包含两个必须同时成立、不能互相替代的条件：

1. 可见刘海和展开面板必须接收第一次点击，按钮、菜单、音量条点击跳转及触控板连续拖动都必须可用。
2. 可见面板外不能存在会接收输入的透明大窗口；圆角透明区域和纯装饰边缘必须直接交给下方应用。

任何一项失败都属于阻断发布的问题，不能以“基本可用”或单元测试通过作为交付结论。

## 多路滑杆不能串线或在操作中换位

- 每个应用滑杆必须以应用 ID 持有稳定身份；第二、第三路滑杆不能复用第一路的 Binding 或结束回调。
- 输入必须由 v0.1 已验证的 SwiftUI 原生 `Slider` 独立持有；方块波形只能使用纯 SwiftUI `Canvas` 绘制并设置 `.allowsHitTesting(false)`。原生 Slider 必须保持非零透明度并作为唯一输入层，拖动期间使用本地 override 值抵抗音频/波形发布刷新；允许在其上方放置仅遮住系统拖动态 halo 的纯 SwiftUI thumb Canvas，但该层必须明确 `.allowsHitTesting(false)`、不得读取高频电平状态，也不得扩大 Slider 的命中区域。滑杆行内禁止使用任何自定义 `NSViewRepresentable`，因为即使内部 `NSView.hitTest` 返回 `nil`，外层宿主仍可能成为后续行或底部设备菜单的透明命中层。
- 音量、静音和 `lastUsedAt` 更新不得改变多路发声应用的行顺序；收藏、当前发声状态相同的应用按名称和 ID 稳定排序。
- 滑杆回归必须至少覆盖“同一个系统 Slider 被 SwiftUI 复用后写入最新 Binding”“纵向两路 Slider 的原生 frame 不重叠、各自中心命中对应 Slider 并分别写入各自 Binding”“操作两路 Slider 后底部真实输出设备菜单仍命中自身”以及“两路同时发声时最近控制时间不同但行顺序不变”。

## 不得破坏的交互架构

- 刘海与状态栏都使用同一职责分离：一个可成为 Key、完全不透明的原生控件内容窗，加一个位于其后、只绘制外形且永久 `ignoresMouseEvents = true` 的透明 AppKit 装饰窗。装饰窗绝不能承载 Slider、Menu、Button 或任何点击手势。
- 两个形态的内容窗 `ignoresMouseEvents` 始终为 `false`；不得依赖全局鼠标监听、悬停状态或逐像素透明度切换整窗 click-through。
- `NotchIslandHostingView` 必须直接填满不透明内容窗，内容窗的矩形 frame 必须完整落在刘海外形内部；SwiftUI 根视图使用矩形 `contentShape`，不能再套一层刘海形状削掉底部菜单或边缘控件的输入。
- 保持 `acceptsFirstMouse`，确保其他应用聚焦时第一次点击即可操作。
- 在 `NSWindow.sendEvent` 的 `leftMouseDown` 阶段直接触发 compact/peek → expanded，不能等视图替换后的 mouse-up。
- compact 与 peek 的整个安全内容主体都是展开热区，不能把点击范围缩到图标、文字或状态点；外侧纯装饰肩线不接收输入。
- mode 对应内容必须立即切换，不能在 peek/expanded 前人为延迟 180–300ms。
- AppKit 窗口 frame 动画沿用 v0.1 的 0.24s 时序；compact、peek、expanded 始终共用实测物理刘海中心，左右边界只能对称变化。
- 刘海面板可以在每次展开前按可见应用数量选择高度，但从 `expand()` 到 `collapse()` 的完整展示周期必须冻结 content/chrome 两窗尺寸；进程刷新和应用数量变化只能更新滚动内容，不能移动正在操作的 Slider 或设备菜单。重复调用 `expand()` 也不得在展示中重新捕获尺寸。
- 两个 AppKit 窗口的 frame 是唯一的几何动画源，必须在同一个 `NSAnimationContext` 中沿同一中轴同步变化；黑色外壳逐帧按装饰窗当前 bounds 重绘，不得放回 SwiftUI 几何动画，也不得使用基于旧 bounds 的独立 `CAShapeLayer.path` 动画，否则会造成视觉横移。
- 传给 `NSWindow` 的最终 frame 必须主动对齐 AppKit 整点网格，并通过宽度奇偶保持物理刘海的整数或半点中心；不能让 AppKit 分别取整 origin 和 width 后产生 0.5pt 横移。
- 滑杆事件必须完全交给 SwiftUI 系统 `Slider`；禁止把视觉层改回 `NSViewRepresentable`，禁止接管 `mouseDown`，也禁止用 `NSWindow.nextEvent(... until: .distantFuture)` 自建阻塞循环，否则滑杆绘制层可能截获所有滑杆和设备菜单。
- 活动音频通道的电平、健康和音量刷新不得重建正在追踪的输出设备菜单；设备入口必须在至少一条滑杆已接管后仍可首击打开并选择。
- 所有可见逐路波形和 compact 波形必须注册到应用级 `MixerVisualRefreshCoordinator`，共用一个主 RunLoop `.default` 模式的 30 Hz 显示时钟；逐路电平一次批量读取，compact 电平最多 15 Hz。隐藏表面必须注销，窗口过渡、任一 Slider 原生 tracking 或任一 `NSMenu` tracking 期间必须整体暂停纯视觉发布；禁止恢复“每行一个 Timer/Task”或在 `.eventTracking` 模式刷新。
- 波形 monitor 的高频 `@Published` 订阅只能存在于不可命中的 Canvas 子视图，承载系统 Slider 的父视图不得读取该状态；compact `TimelineView` 在共享协调器暂停或无可见能量时也必须停止。否则即使计时器不进入 `.eventTracking`，普通 RunLoop 周期仍会持续更新原生 Slider 子树或与窗口动画竞争。
- Slider 开始原生 tracking 后，进程发现和输出拓扑刷新必须延后到最后一条活动 Slider 结束；不得在 down/drag/up 中间替换、重排或重建通道行。展开动画结束后也禁止另起固定延迟的自动 `refresh()` 与用户第一次操作竞争。
- compact/peek 的首个主点击可以在切换形态前激活内容窗。expanded 状态不得在每次按下时重复 `NSApp.activate` 或 `makeKey`，但若可见内容窗确实已非 Key 或应用已失活，必须在 `NSWindow.sendEvent` 转发同一个原始 `mouseDown` 前有条件地恢复焦点，确保该次按下仍交给 Slider/Menu，而不是只完成窗口激活。
- 展开状态下聚焦其他应用必须自动收起；菜单或弹出控件暂时失去 Key Window 不能误收起。
- 原生菜单结束后，如果父表面仍可见且应用活跃，必须显式把 Key 状态归还父内容窗；如果用户已切到其他应用，则走正常收起/关闭路径，不能留下一个可见但非 Key 的失活面板。
- `AppModel`、共享音频图和设置存储必须保持应用级唯一；刘海与状态栏只允许作为两个视图宿主，打开/关闭任一界面不得重建音频线路。
- 刘海与状态栏两个输入形态必须显式互斥：任一形态准备展开时，必须先同步隐藏/收起另一形态，不能只依赖 resign-key 延时或打开保护期让两个可成为 Key 的输入窗自行竞争焦点。
- 无物理刘海时刘海窗口必须保持 `orderOut`，不得在 frame/可见性检查后再次无条件 `orderFront`；快捷键和重复启动唤起必须改走状态栏面板。
- 状态栏面板必须以真实状态图标为锚定位并限制在当前屏幕可见区域；使用可成为 Key Window 的原生内容 `NSWindow` 和 `acceptsFirstMouse`，圆角、描边与阴影由位于其后的透明 AppKit 装饰窗绘制且该窗始终 `ignoresMouseEvents = true`；不得用 `MenuBarExtra`、私有 KVC 或合成鼠标事件代替。
- 状态栏面板可以在每次打开前按可见应用数量选择高度，但从 `show()` 到 `hide()` 的完整展示周期必须冻结 content/chrome 两窗尺寸；进程刷新、音量变化、健康状态和菜单跟踪都不得移动正在操作的 Slider 或设备菜单。
- 刘海与状态栏外壳必须在 AppKit backing store 中先清空再绘制真实形状；装饰窗必须始终位于内容窗后方并完全忽略输入。窗口级回归必须使用 `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)` 证明不透明中心命中内容窗、透明角和装饰边缘不命中任何 Mixer 窗口。
- 刘海与状态栏的原生控件内容窗都必须完整落在装饰外壳内部。不得让任何承载 Slider/Menu 的矩形窗口或 layer 接触视觉透明角，也不得恢复“透明形状窗口同时承载原生控件”的旧结构。
- 状态栏面板的第一次状态图标 mouse-down、输出设备 `NSMenu` 跟踪和菜单结束保护期都不能触发父面板误关闭；正常失焦、切换应用和 Escape 必须关闭。
- 状态栏内容必须复用同一 `SegmentedVolumeSlider` 原生输入架构；面板隐藏时可以停止界面电平轮询，但不能停止音频线路。

核心实现：

- `NotchMixer/MixerUI/NotchIsland/NotchIslandWindowController.swift`
- `NotchMixer/MixerUI/NotchIsland/NotchIslandHostingView.swift`
- `NotchMixer/MixerUI/NotchIsland/NotchIslandPresentation.swift`
- `NotchMixer/MixerUI/NotchIsland/NotchIslandView.swift`
- `NotchMixer/MixerUI/MixerVisualRefreshCoordinator.swift`
- `NotchMixer/MixerUI/NotchIsland/NotchIslandMotionCoordinator.swift`
- `NotchMixer/MixerUI/MenuBarFallback/MenuBarPanelController.swift`
- `NotchMixer/MixerUI/MenuBarFallback/MenuBarContentView.swift`

架构参考与差异记录见 `docs/08-agent-island-interaction-review.md` 与 `docs/09-v0.4-dual-surface-review.md`；已完成和仍缺失的发布证据见 `docs/10-v0.4-completion-audit.md`。

## 修改交互代码后的强制验证

在宣称修复完成或发布新版本前，必须测试最终安装并正在运行的 `.app`，不能只测试 Xcode 构建目录里的产物。

自动化门禁：

- 运行完整测试套件。
- 运行 `NotchIslandPresentationTests`、`NotchIslandWindowPlacementTests` 和滑杆坐标/绑定测试。
- 运行 `MenuBarPanelContentTests`、`MenuBarPanelPlacementTests`、`MenuBarPanelDismissalPolicyTests` 和无刘海路由测试。
- 真实刘海与状态栏 controller 都必须在关闭/收起后重新展开，验证两路原生 Slider 和输出设备 Menu 仍分别命中自身。
- 执行 `git diff --check`、Release 构建、签名验证；高风险改动还要运行 AddressSanitizer 和静态分析。

真实界面门禁：

1. 先聚焦另一个应用，再第一次点击收起态刘海，确认一次展开。
2. 点击静音并恢复，确认按钮没有被透明层截获。
3. 点击音量轨道直接跳转数值。
4. 使用触控板连续拖动滑块，包含拖出轨道后继续移动。
5. 依次操作第一、第二条应用滑杆，再打开输出设备菜单；确认两条数值分别变化、菜单第一次点击即打开、设备项可选择，随后两条滑杆仍可操作。
6. 点击面板外与透明圆角，确认下方应用收到点击。
7. 聚焦另一个应用，确认展开面板自动收起。
8. 收起后再次执行首击展开，排除只在首次启动时可用。
9. 点击状态栏图标，确认第一次点击即在图标下方展开；依次操作两路滑杆并首次点击打开输出设备菜单，选择设备后两路滑杆仍可操作。
10. 在无物理刘海屏幕上确认没有透明或黑色刘海窗口，`⇧⌘M` 打开状态栏面板。

如果自动化工具无法真实模拟触控板连续拖动，必须明确标注该项尚需真人验证，不能写成“实机拖动已通过”。

不要使用 Computer Use、Accessibility 合成点击或坐标拖动执行最终交互门禁。这些操作不产生与触控板一致的 `mouseDown` / `mouseUp` / `leftMouseDragged` 事件序列。最终首击、穿透和连续拖动必须在重启最终安装包后由用户使用真实触控板验证。

## 版本交付

- 每次交付记录实际安装包的版本号和 build 号。
- 提交前保持用户原有音量、静音状态不被测试改变。
- 交互门禁全部通过后才能提交、打版本标签并推送 Gitea。
