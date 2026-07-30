# Notch Mixer v0.5–v0.7 后续开发路线图

日期：2026-07-30
状态：`v0.5.0 (26)` 第一轮实现，真实触控板门禁已由用户确认通过
前置版本：`0.4.0 (23)`

## 1. 结论先行

下一个版本不应继续堆功能。`v0.5` 正式定义为
**TokenTracker 交互基础吸收阶段**，唯一主题是：

> 把展开、收起、实时波形和原生控件输入统一到一套可测量、不会互相抢主线程的交互管线。

后续版本按以下顺序推进：

| 版本 | 主题 | 用户可感知结果 |
|---|---|---|
| v0.5 | 丝滑度与输入基础 | 展开立即响应、动画不掉帧、两路以上滑杆和设备菜单始终首击可用 |
| v0.6 | 高频调音效率 | 一键 Solo/静音、按应用自动记忆、可配置快捷键和设备规则 |
| v0.7 | 可靠 Beta | 权限引导、设备矩阵、睡眠唤醒、24 小时耐久、签名与更新闭环 |

`v0.4` 的真实触控板最终门禁已在 build 26 由用户确认通过；此前保持的
“不提交、不打标签、不推送”发布限制随本次封版解除。

### 1.1 下阶段目标卡

阶段目标不是复刻 TokenTracker 的外观，也不是直接复制它的窗口代码，而是让
Notch Mixer 达到同一类稳定感：

| 要学习的优点 | Notch Mixer 的目标表现 |
|---|---|
| 动画不改变点击依据 | mouse-down 后命中对象和输入窗口身份保持稳定 |
| 单一动画来源 | 展开/收起没有 AppKit 与 SwiftUI 两套几何动画打架 |
| 命中区域清楚 | 可见区域首击可用，透明区域永远交给下方应用 |
| Hover 有迟滞 | 擦过边缘不会抖动，菜单打开时不会误收起 |
| 锚点和布局冻结 | 展开、刷新、波形变化都不会造成横向位移或控件换位 |
| 只刷新用户看得见的内容 | 隐藏、静止、拖动和菜单 tracking 时不运行无用视觉帧 |
| 稳定资源缓存 | 图标、静态轨道和有限动画帧不在每帧重复构造 |
| 数据发布合并 | 进程、设备、健康和电平变化不会同时重建整块控制面 |
| Reduce Motion 完整 | 减少动态效果后仍有清楚状态反馈，所有输入行为不变 |

达到以上目标，并通过两路 Slider、设备菜单、透明区域和真实触控板门禁，
才允许进入 `v0.6` 功能开发。

## 2. TokenTracker 源码审阅结论

本次审阅固定到用户提供仓库
[`xiufengsun/TokenTracker`](https://github.com/xiufengsun/TokenTracker)
的提交
[`f9b23e10c22879f74c332a7899be202d5c7da3b9`](https://github.com/xiufengsun/TokenTracker/tree/f9b23e10c22879f74c332a7899be202d5c7da3b9)。
该仓库 README 中的下载与发布链接指向 `mm7894215/TokenTracker`；
本文只引用所审阅提交中的实际源码，不据此判断仓库归属。

TokenTracker 的“丝滑”不是来自某一个弹簧参数，而是来自以下几项组合：

| TokenTracker 做法 | 为什么有效 | Notch Mixer 的迁移方式 |
|---|---|---|
| 动态岛使用固定的大 Panel，展开时只改变内部黑色形状 | 动画中不重新计算窗口锚点，也不会出现窗口边缘接缝 | 迁移“动画期间冻结几何和数据”的原则；刘海输入窗仍保留当前安全的双窗口、同中轴 frame 动画 |
| `NSHostingController.sizingOptions = []`，窗口尺寸只归 controller 管 | 避免 SwiftUI intrinsic size 反向推动无边框窗口改变 | 两种 Mixer 表面都继续由 AppKit controller 独占窗口尺寸与定位 |
| 展开与收起只有一个动画状态源，并支持 Reduce Motion | 避免 AppKit 和 SwiftUI 各自动画一次 | Notch Mixer 只保留 content/chrome 两窗的同一组 AppKit 几何动画；SwiftUI 不再叠加 scale/offset 几何过渡 |
| 收起时立即缩小 AppKit 命中区域，视觉弹簧可以继续 | 不可见的旧区域不会继续挡住下方应用 | 保留 Notch Mixer 的不透明安全内容窗与永久忽略输入的装饰窗；不可使用透明大窗替代 |
| 离开后延迟 250 ms 收起，菜单跟踪期间持有展开状态 | 避免指针擦边反复开合，也避免菜单打开时面板消失 | 把 hover、菜单、焦点和收起统一进显式状态机，取消散落的延迟任务 |
| Popover 打开期间冻结 `statusItem.length` | 状态文字或动画变化不会把 Popover 锚点横向拖走 | 状态栏表面打开期间冻结状态图标锚点、面板 frame 和内容高度 |
| 菜单栏动画帧预渲染，只替换 `NSImage` | 每一帧不重建复杂 SwiftUI 视图 | 状态栏收起图标使用缓存底图/有限帧；实时音频只更新必要的透明度或帧索引 |
| 隐藏表面和静态帧暂停 `TimelineView` | 不为用户看不见的内容持续消耗主线程 | 两种 Mixer 表面显式报告可见性；未显示、无声、菜单跟踪、滑杆拖动和窗口过渡时暂停纯视觉刷新 |
| 数据刷新区分“面板可见”和“后台隐藏”，并合并并发发布 | 后台数据不会频繁重建可见树，旧响应不会覆盖新状态 | 进程发现、设备拓扑、音频健康和电平刷新分别发布；窗口过渡和输入跟踪期间批量合并 |

对应源码：

- [DynamicIslandController.swift](https://github.com/xiufengsun/TokenTracker/blob/f9b23e10c22879f74c332a7899be202d5c7da3b9/TokenTrackerBar/TokenTrackerBar/Services/DynamicIslandController.swift)
- [StatusBarController.swift](https://github.com/xiufengsun/TokenTracker/blob/f9b23e10c22879f74c332a7899be202d5c7da3b9/TokenTrackerBar/TokenTrackerBar/Services/StatusBarController.swift)
- [MenuBarAnimator.swift](https://github.com/xiufengsun/TokenTracker/blob/f9b23e10c22879f74c332a7899be202d5c7da3b9/TokenTrackerBar/TokenTrackerBar/Services/MenuBarAnimator.swift)
- [CompanionAnimationPolicy.swift](https://github.com/xiufengsun/TokenTracker/blob/f9b23e10c22879f74c332a7899be202d5c7da3b9/TokenTrackerBar/TokenTrackerBar/Models/CompanionAnimationPolicy.swift)
- [UsagePublicationPolicy.swift](https://github.com/xiufengsun/TokenTracker/blob/f9b23e10c22879f74c332a7899be202d5c7da3b9/TokenTrackerBar/TokenTrackerBar/Models/UsagePublicationPolicy.swift)

## 3. 不能照搬的部分

TokenTracker 的岛屿偏展示和轻按钮交互，Notch Mixer 必须承载多路原生
`Slider`、连续触控板拖动和真实 `NSMenu`。以下实现禁止照搬：

1. 单个固定透明大 Panel 承载全部内容。
2. `.nonactivatingPanel`、`canBecomeKey = false` 的完整交互模式。
3. 依赖动态 `hitTest` 过滤原生 Slider 和菜单上方的透明宿主。
4. 私有 CGS API 的后台光标控制。
5. 只复制 `.spring(response:dampingFraction:)` 数值来“优化动画”。
6. 宠物、成就、排行榜等与两秒调音任务无关的产品功能。

Notch Mixer 必须继续遵守现有输入架构：

- 前方是不透明、可成为 Key、完整落在外形内部的原生控件内容窗。
- 后方是永久 `ignoresMouseEvents = true` 的透明装饰窗。
- 系统 `Slider` 是滑杆区域唯一输入层，Canvas 永久不参与命中。
- content/chrome 两窗在同一 `NSAnimationContext` 中以同一物理刘海中心变化。

## 4. 启动实现时的丝滑度差距

开始 `v0.5` 时，代码已经修复了多路绑定、透明覆盖层和设备菜单焦点问题，
但一次展开仍可能同时发生三类工作：

1. content/chrome 两个 AppKit 窗口执行 0.24 秒 frame 动画。
2. SwiftUI 内容同时执行 0.22 秒 opacity + offset + scale 过渡。
3. 每个可见应用各自运行 60 Hz Timer、主线程 Task 和
   `@Published` 波形状态；真实电平目标历史为 30 Hz，但滚动进度仍按
   60 Hz 发布。

这不是当时已测得的唯一掉帧原因，但它是源码中最明显的主线程竞争风险。
当时还缺少：

- 统一的展开/收起阶段状态，窗口、内容和视觉刷新目前各自判断状态。
- 展开动画的帧耗时、首次响应和卡顿 signpost。
- “表面隐藏 / 正在过渡 / 正在拖动 / 菜单跟踪”的统一刷新策略。
- 可重复运行的 50–100 次展开收起性能基准。

### 4.1 `0.5.0 (24)` 第一轮落地

已完成：

- `MixerSurfaceTransitionCoordinator` 负责最新目标、过渡 revision 和旧完成回调拒绝。
- content/chrome 两窗保留唯一 AppKit 几何动画，SwiftUI scale/offset 过渡已删除。
- 同一主循环内的 peek → expanded 合并为一次最终 frame 变化。
- 所有可见逐路波形共用一个 30 Hz `.default` RunLoop 时钟和一次批量 meter 读取。
- compact/peek 波形并入同一时钟，采样上限为 15 Hz。
- 表面过渡、任一 Slider tracking、任一 `NSMenu` tracking 时暂停视觉 Timer、
  meter Task、逐路发布和 compact `TimelineView`。
- 隐藏状态栏表面与离开视图的 LazyVStack 行自动注销 monitor。
- 已增加过渡、原生交互和 meter batch 的 Points of Interest signpost。
- Reduce Motion、嵌套暂停、快速 hover+点击合并和共享时钟已有自动回归。

仍需完成：

- 在最终 Release 安装包上采集 0/1/2/5/10 路与连续 100 次展开/收起数据。
- 缓存方块轨道静态底纹和状态栏有限动画帧。
- 由用户使用真实触控板完成两路拖动、设备菜单首击、透明区域穿透和重开门禁。

## 5. v0.5：TokenTracker 交互基础吸收阶段

### 5.1 版本范围

#### A. 建立 `MixerSurfaceTransitionCoordinator`

使用显式阶段代替多个松散布尔值和延迟任务：

```text
compact → expanding → expanded → collapsing → compact
                     ↘ dismissing
```

协调器只负责：

- 捕获本轮目标尺寸、物理刘海中心和可见通道 ID 快照。
- 保证一次用户动作只启动一次过渡。
- 过渡期间合并进程、拓扑和纯视觉更新。
- 在完成回调中一次应用最新状态。
- 为 hover、菜单跟踪、焦点离开和 Escape 提供确定的状态转移。

它不承载音频引擎，不接管 Slider 事件，也不新建覆盖窗口。

#### B. 几何动画只保留一个来源

- 保留 v0.1 验证过的 0.24 秒 AppKit frame 动画。
- content/chrome 两窗继续同一中轴、同一动画上下文、同一 timing curve。
- 删除展开内容的 scale/offset 几何过渡。
- 如仍需层次感，只允许轻量 opacity，并确保不会替换正在工作的
  Slider 子树。
- `presentation.$mode` 与通道数量变化先映射为去重后的布局快照；
  相同目标 frame 不再重复执行定位、`orderFront` 或重建外壳。

#### C. 统一电平采样与显示时钟

把“每行一个 60 Hz Timer”收敛为一个表面级显示时钟：

- 音频电平读取目标为 30 Hz，所有可见线路一次批量取快照。
- 波形滚动目标为 30 Hz，不再为每一行单独创建 60 Hz 主线程 Task。
- compact 图标目标为 12–15 Hz；无可见能量后停在静态底纹。
- 只有当前可见的刘海或状态栏表面订阅显示时钟。
- 窗口过渡、原生 Slider tracking、`NSMenu` tracking 时暂停纯视觉帧；
  音频处理和增益控制不得暂停。
- 离屏 LazyVStack 行不得继续产生显示帧。
- 高频状态只进入不可命中的 Canvas 子树，不能让 Slider 父树订阅。

#### D. 缓存稳定视觉资源

- 展开前预热可见应用图标，复用现有 `AppIconCache`。
- 方块轨道的静态底纹、圆角遮罩和无声帧缓存为可复用绘制资源。
- 状态栏收起图标按 `idle / playing / recovering / error` 预生成有限帧；
  运行时只选择帧，不重复构造完整图像层次。
- 打开状态栏面板时冻结状态项锚点，关闭后再接纳尺寸变化。

#### E. 性能观测与自动基准

新增 `os_signpost`：

- `primaryMouseDown → transitionStart`
- `transitionStart → firstPresentedFrame`
- `expand / collapse` 完整区间
- 每次主线程模型批量发布
- 可见通道批量 meter snapshot
- Slider `onEditingChanged` 与首个增益提交
- 输出设备菜单开始/结束 tracking

新增开发基准：

- 0、1、2、5、10 路可见应用。
- 连续 100 次 compact ↔ expanded。
- 展开期间持续模拟 30 Hz 多路电平变化。
- 动画中插入进程发现和输出拓扑通知。
- 展开后依次操作两路 Slider，再打开设备菜单。

### 5.2 v0.5 验收标准

功能门禁：

1. 其他应用处于焦点时，第一次点击 compact/peek 主体立即开始展开。
2. 两路以上原生 Slider 可依次点击跳转和真实触控板连续拖动。
3. 拖动任一路后，输出设备菜单第一次点击即打开并可选择。
4. 展开和收起始终围绕物理刘海中心对称，没有 0.5 pt 横移。
5. 透明圆角和装饰边缘不命中任何 Mixer 窗口。
6. 菜单跟踪不会误收起；切换到其他应用后会正常收起。
7. 状态栏与刘海两种输入表面保持互斥，且共享同一个音频图。
8. Reduce Motion 下取消位移/缩放，输入行为完全一致。

性能门禁以基准机型的 Release 安装包测量：

- mouse-down 到过渡启动 P95 ≤ 16 ms。
- 主线程在过渡期间单次 Mixer 自有工作 P95 ≤ 8 ms。
- 100 次展开/收起没有超过 33 ms 的 Mixer 自有主线程停顿。
- 可见五路波形时不再出现五个独立 60 Hz UI Timer。
- 表面隐藏、无声静止或原生控件 tracking 时，纯视觉帧发布为 0。
- 同一场景连续三次 Instruments 记录结果波动不超过 10%。

最后仍须由用户在最终安装包上用真实触控板完成门禁。自动化坐标拖动、
Accessibility 和 Computer Use 不能替代这一步。

### 5.3 v0.5 非目标

- 不新增场景入口。
- 不新增复杂设置页。
- 不做自动 Ducking。
- 不做每应用独立输出路由。
- 不改动已经验证的 Process Tap / 共享音频图架构。
- 不为了模仿 TokenTracker 改回固定透明大窗口。

### 5.4 build 25 自动验证记录

2026-07-30 的候选包验证：

- 完整单元/窗口套件：161 通过、4 个环境型用例按设计跳过、0 失败。
- 高风险交互 AddressSanitizer：基础专项 58 通过；拖动态圆点修复后，
  Slider/Menu 相关专项再次 27 通过，均为 0 失败。
- 静态分析：通过，无诊断。
- 权限型硬件音频：单路增益/静音、60 秒耐久、双路独立控制共 3 通过、0 失败。
- Universal Release：`arm64 + x86_64` 构建成功。
- 最终安装包：`/Users/cyleft/Documents/macos音量控制bar/NotchMixer.app`，
  `0.5.0 (25)`；深度签名、稳定 `identifier "com.cyleft.NotchMixer"`
  Designated Requirement 均通过。
- 最终安装包已重启并保持单实例运行；未发现启动级 error/fault。
- build 23 的临时可恢复备份位于
  `/tmp/notchmixer-build23-backup.Jsg5lK/NotchMixer-build23.app`。
- build 24 的临时可恢复备份位于
  `/tmp/notchmixer-build24-backup.ROxigO/NotchMixer-build24.app`。

尚不能由自动化代替的结论：真实触控板首击、连续拖动、两路切换后设备菜单
首击、透明角穿透及再次展开仍待用户在上述最终安装包上完成。

### 5.5 build 26 Liquid Glass 抓手与 Voice Contro1 封装记录

2026-07-31 的候选包验证：

- 产品显示名与安装包统一为 `Voice Contro1`，内部 Swift 模块和
  `com.cyleft.NotchMixer` Bundle ID 保持不变；新的青绿像素音轨图标已编译
  为 16–1024 px 全套 AppIcon rendition。
- 所有应用滑杆共用同一视觉抓手：macOS 26 使用正式 `glassEffect`，
  macOS 15–25 使用原生材质回退；两者都只有轻微乳白 tint、高光边缘与柔和
  阴影，不再叠加实心白圆盘和黑色遮罩。
- 玻璃抓手明确永久退出 hit testing，交互层仍是每路各自的系统 `Slider`；
  专项回归验证抓手中心命中对应原生 Slider，双路 Binding 与底部设备菜单
  继续彼此独立。
- 完整单元/窗口套件：165 项执行、4 个环境型用例按设计跳过、0 失败。
- AddressSanitizer 完整套件：165 项执行、4 个环境型用例按设计跳过、
  0 失败、无内存诊断；静态分析通过。
- Universal Release：`arm64 + x86_64` 构建成功；`git diff --check` 通过。
- 最终安装包：`/Users/cyleft/Documents/macos音量控制bar/Voice Contro1.app`，
  `0.5.0 (26)`；深度签名和稳定 `identifier "com.cyleft.NotchMixer"`
  Designated Requirement 均通过。
- 可分发 ZIP：
  `/Users/cyleft/Documents/macos音量控制bar/Voice Contro1-0.5.0-build26.zip`，
  SHA-256 为 `30af23bfc1cabbc726099ecf46c822fe1740d8380a987541f50f63deb840b591`。
- 最终安装包已重启为单实例进程；Voice Contro1 自有日志 subsystem 未发现
  error/fault。原 `NotchMixer.app` 保留为可恢复旧包，build 25 的临时备份位于
  `/tmp/notchmixer-build25-backup.X4I5PU/NotchMixer-build25.app`。

玻璃外观、真实触控板连续拖动、两路切换后的设备菜单首击、透明区域穿透和
拖动态双圆点均已由用户在最终安装包上确认通过；build 26 可以提交、打标签
并推送为 `v0.5.0`。

## 6. v0.6：高频调音效率

`v0.6` 的目标是把“找到目标应用并完成动作”从两秒进一步压缩到一次点击
或一次快捷键，但不能扩大成通用音频工作站。

### 6.1 P0 功能

#### 一键 Solo 与恢复

- 每行增加 Solo 动作：仅保留当前应用，其余受控应用临时静音。
- 再次点击或执行“恢复”回到操作前的精确状态。
- 临时 Solo 不覆盖用户的长期音量记忆。
- 任何引擎异常优先恢复原声，不保留半套 Solo 状态。

#### 可配置全局快捷键

- 打开/收起 Mixer。
- 静音当前前台应用。
- 当前前台应用音量 ±5%。
- Solo 当前前台应用 / 恢复。
- 必须检测系统与应用快捷键冲突，并允许恢复默认值。

#### 应用自动规则

- 按稳定应用身份保存默认音量和静音偏好。
- 可选“应用开始发声时自动启用独立控制”。
- 继续按输出设备 UID 分开保存，不把 AirPods 的设置套到扬声器。
- 新规则首次生效时给出可撤销反馈，避免“为什么突然变小”的困惑。

### 6.2 P1 功能

- 设置窗口：开机启动、快捷键、展开方式、Reduce Motion 跟随、
  波形开关/强度、应用规则、忽略列表、诊断入口。
- 最近一次调节应用可在 compact/peek 中获得明确但低干扰的反馈。
- 输出设备切换失败时显示可恢复原因和上一个可用设备。
- 键盘和 VoiceOver 完整遍历：应用、静音、Slider、设备、恢复。

### 6.3 v0.6 验收标准

- 常用动作无需在面板内寻找超过一个层级。
- Solo/恢复 100 轮状态往返不丢失原音量与静音值。
- 快捷键操作到 UI 反馈 P95 ≤ 50 ms，控制生效 P95 ≤ 100 ms。
- 自动规则在应用重启、Helper PID 变化、输出设备变化后仍绑定同一应用。
- 所有规则都有明确关闭方式和一次操作撤销。
- 新功能不得改变 v0.5 的窗口、Slider 和菜单门禁。

## 7. v0.7：可靠 Beta

### 7.1 首次使用与权限

- 首次启动只解释“仅读取系统音频、本机处理、不保存不上载”。
- 明确区分未请求、已允许、拒绝、系统撤销和签名变化。
- 权限成功后自动继续原任务，不要求用户再次寻找入口。
- 稳定 Developer ID 签名、Notarization 和版本升级后权限继承验证。

### 7.2 设备与生命周期矩阵

- 内置扬声器、AirPods、HDMI 显示器、USB 声卡。
- 设备插拔、默认输出切换、采样率变化。
- 睡眠/唤醒、锁屏/解锁、合盖外接屏、Spaces 与全屏。
- `coreaudiod` 重启和输出设备短暂消失。
- 有线恢复 ≤ 2 秒、蓝牙恢复 ≤ 5 秒；失败时 100% 回退原声。

### 7.3 诊断与发布

- 本地健康页：权限、当前设备、受控应用、最后一次恢复、错误码。
- 一键导出脱敏诊断，不包含音频、应用内容或用户文件。
- 崩溃后启动时明确说明是否已恢复原声。
- 8 小时、24 小时 soak；CPU、内存、回调心跳和无声恢复留档。
- Gitea 作为权威源码与版本标签源，发布包记录版本、build、签名和 SHA-256。
- 评估 Sparkle 或等价更新方案；更新机制未通过签名与回滚测试前不默认开启。

### 7.4 v0.7 Beta 退出条件

- 支持矩阵中的设备切换成功率 ≥ 95%。
- 24 小时 soak 无持续静音、爆音、不可恢复中断或无限重建。
- P95 控制生效延迟 ≤ 100 ms。
- 所有已知无声故障自动恢复或一次操作恢复。
- 新安装、覆盖升级、权限拒绝后恢复、卸载路径均有文档和实机证据。

## 8. v0.8 以后只做单项实验

以下候选一次只能选择一个做一周原型，不并行进入正式版：

1. 会议应用发声时自动压低音乐，结束后平滑恢复。
2. 每应用最大音量保护，防止广告或视频突然过响。
3. 当前前台应用的轻量音量 HUD。

选择依据不是视觉新鲜感，而是内测用户一周内的真实使用频率、撤销率和
误触率。浏览器标签页级控制、EQ、Audio Unit、录音、转录和多设备同时
输出继续保持在产品边界之外。

## 9. 推荐实施顺序

按单人净开发日估算，硬件等待和真人验收不计入：

| 阶段 | 内容 | 估算 |
|---|---|---:|
| Gate 0 | 完成 v0.4 最终真实触控板门禁并封存基线 | 0.5–1 天 |
| Sprint 1 | signpost、性能基准、TransitionCoordinator | 2–3 天 |
| Sprint 2 | 单一表面显示时钟、批量 meter snapshot、可见性暂停 | 2–4 天 |
| Sprint 3 | 单一几何动画、内容 staging、缓存与 Reduce Motion | 2–3 天 |
| Sprint 4 | 自动回归、Instruments、两种表面和真实触控板验收 | 2–3 天 |
| v0.6 | Solo、快捷键、自动规则、设置窗口 | 6–10 天 |
| v0.7 | 权限、设备矩阵、诊断、签名、更新与耐久 | 8–15 天 |

每个 Sprint 必须保留一个可安装、可回退的 `.app`。任何 Slider、设备菜单
或透明区域门禁回归时，立即回到最近通过的安装包，不在损坏的输入架构上
继续叠加功能。

## 10. 首个开发任务包

`v0.5.0` 的第一批 issue 建议固定为：

1. `PERF-01`：为展开、收起、首击、Slider 和菜单 tracking 增加 signpost。
2. `PERF-02`：建立 0/1/2/5/10 路、100 次展开收起基准。
3. `UI-TRANS-01`：引入纯策略 `MixerSurfaceTransitionPolicy` 及状态机测试。
4. `UI-TRANS-02`：移除 SwiftUI scale/offset 几何过渡，保留单一 AppKit frame 动画。
5. `METER-01`：批量读取可见线路 meter snapshot。
6. `METER-02`：两个表面共享单一可见性驱动显示时钟。
7. `METER-03`：过渡、Slider、菜单、隐藏和无声状态暂停视觉发布。
8. `CACHE-01`：缓存轨道静态底纹和状态栏有限动画帧。
9. `TST-TRANS-01`：扩展、收起、焦点、菜单与透明区域窗口回归。
10. `TST-PERF-01`：将性能基线输出为可比较的 JSON/日志工件。

`PERF-01` 和 `PERF-02` 先做。没有基线就不调动画参数，否则只能凭肉眼在
不同构建之间反复猜测。
