# 版本记录

本项目按累计版本发布：后一个版本完整包含前一个版本的修复与能力。当前正式发布版本为 **0.7.5 (Build 45)**。

## 0.7.5 (Build 45)

依据 Liquid Glass 设计规范全面重构原生液态玻璃组件层与设计令牌，并修复 macOS 26+ 下刘海岛底部圆角外缘 `NSGlassEffectView` 阴影溢出的矩形暗框问题：

### 视觉体验升级与 Bug 修复
- **原生 Liquid Glass 设计令牌与四态降级体系（`PluginUIKit` / `MixerSurfaceWindowKit`）**：
  - 统一升级控件材质为 macOS 26+ 原生 `.glassEffect(.clear.tint(...).interactive(...))` 与 `MixerGlassGroup`（`GlassEffectContainer`），并保留 macOS 26 增强对比度、macOS 15 `.ultraThinMaterial` 与经典/降透明四态退化路径；
  - 将全界面发丝分割线收细至 `0.5pt`，卡片背板改为单层哑光深色嵌底 + `0.5pt` 描边，补充 `.mixerGlassTextShadow()` 与 `.monospacedDigit()`，并在“增强对比度”开启外隐藏原生液态玻璃壳体上的假白边；
  - 引入 27 阶 Hermite 平滑羽化函数 `MixerLiquidGlassFeather`，在完整常规模糊（`regularWeight >= 0.999`）时将底层主玻璃 `alphaValue` 归零避免双重玻璃叠灰，并为控制中心窗口补充零计时器 GPU `AmbientAuroraOverlayNSView` 极光氛围层与真实分壳体实时预览窗。
- **彻底消除刘海岛底部圆角外的矩形微弱阴影框（`ChromeOverlayNSView` / `ControlCenterMainView`）**：
  - 修复 macOS 26+ `NSGlassEffectView` 默认未裁剪边缘导致 `CASDFLayer` 环境阴影向两侧 `7pt` 边距与底部圆角透明区外溢、在装饰窗边界被硬截成矩形浅框的问题；通过 `applyGlassClip(_:radius:)` 强制同步 `clipsToBounds`、`layer.masksToBounds` 与连续圆角 `.cornerCurve = .continuous`（同步覆盖控制中心预览玻璃壳 `.clipShape`）。
- **新增回归测试**：
  - 在 `NotchIslandPresentationTests` 与 `PluginCoreTests` 中补充壳体假白边策略、27 阶羽化单调性、`NSGlassEffectView` 连续圆角裁剪属性、控制中心极光层可见性及 `MixerGlassGroup` 按钮命中回归测试。

### 构建校验与发布产物
- **本地门禁与回归验证**：
  - Stage 1 静态崩溃模式与隐私门禁通过（`git diff --check` 干净，0 禁用模式，0 本地路径泄露）；
  - 核心回归测试 **5 组 75 项运行（0 失败、0 源码告警）**；在远程锁屏会话（`CGSSessionScreenIsLocked = 1`）下跳过 3 项依赖桌面前景激活的 WindowServer 命中/缩放用例，实机解锁全量回归及触控板手感待解锁后复验；
  - Universal Release（`arm64` + `x86_64`）0 源码告警，严格签名、系统动态库依赖审计、`hdiutil verify`、ZIP 解包验签、`SHA256SUMS.txt` 校验全部通过；本地安装冷启动存活超 85 秒，0 新增崩溃报告，系统音量保持不变。
  - `Voice.Contro1-0.7.5-build45.dmg`（`8.1M` / `8,535,427` bytes）：SHA-256 `b68173a5baf3fb667dd9357cb79d2a128804413b96be3903b859e6460db33a6f`
  - `Voice.Contro1-0.7.5-build45.zip`（`8.0M` / `8,363,054` bytes）：SHA-256 `2d85281b7bf2c1d34b62a68803ffd1a0365d3b889f02c519eb5b7c261ad56bab`

## 0.7.4 (Build 44)

新增基于 GitHub Releases 的安全在线更新系统、独立桌面「控制中心」GUI 窗口、Apple 原生液态玻璃外观调节工作室，以及 Now Playing / 音频通道稳定性与界面细节全面升级：

### 新功能与核心改进
- **GitHub Releases 在线更新系统（`AppUpdateManager`）**：
  - 零三方依赖直连 `Left2y/voice-contro1` GitHub Releases API（支持 24 小时启动自动检查、Pre-release 通道开关、跳过版本与 API 限流处理）；
  - 严格安全链：HTTPS GitHub 官方域名及重定向逐跳校验、流式 `CryptoKit.SHA256` 校验（读取 Asset 原生摘要或 `SHA256SUMS.txt`）、`.zip`/`ditto` 与 `.dmg`/`hdiutil` 解包归一化、`CFBundleIdentifier` 与非降级版本核验以及 `/usr/bin/codesign --verify --deep --strict` 验签；
  - 支持可写安装路径下的后台原子原地替换与自动重启（含 `trap '' HUP` 与失败回滚），以及 `/Volumes/` 等不可写运行目录下的 `~/Downloads` 访达定位回退；
  - 新增通用 Release 打包脚本（`scripts/package-release.sh`、`make release-assets`）与标签触发发布工作流（`.github/workflows/release.yml`）。
- **独立桌面控制中心窗口（`ControlCenterWindowController` / `ControlCenterMainView`）**：
  - 提供独立 860×600 桌面管理界面，集成「分应用混音 / AI 编码 / 系统监控 / 快捷开关 / 清洁助手」5 大插件视图、「外观与液态玻璃」调节工作室、「插件与刘海槽位」与「软件更新」工作区；
  - 状态栏右键菜单与刘海面板头部设置页直接联动控制中心，窗口关闭/最小化时严格暂停隐藏态 30 Hz 刷新。
- **Apple 原生液态玻璃外观调节工作室与刘海视效升级**：
  - 支持原生 `NSGlassEffectView` 材质选项（`Clear` / `Regular` / `Classic`）、浅色/深色/自动外观、5 档系统 Tint 色彩与连续模糊度 / 通透度 / 深色遮罩滑杆与一键重置；
  - 完善刘海物理黑区遮罩融合与透明边缘渐变过渡，在保持双窗输入架构、零点击穿透回归的同时提升通透质感。
- **QQ 音乐等第三方播放器 Now Playing 增强与音频引擎加固**：
  - 增强 `SystemAccessibilityMediaPlayerBridge` 对播放器底部控制栏及 Dock 命中区域的曲目提取能力；
  - 加固 `HALAudioTopologyMonitor`、`NMAudioChannelEngine`、`MixerDSP` 及各插件存储的边界检查与并发恢复逻辑。

### 深度 CI 流水线与验证产物
- **本地 7 阶段深度 CI（`scripts/ci-deep.sh`）全通过**：
  - Stage 1 静态崩溃模式与隐私门禁通过（0 处禁用模式、0 本地路径泄露）；
  - Stage 2 全量 Debug 测试 **326 项执行（4 项按环境条件跳过、0 失败、0 源码告警）**；
  - Stage 3 **AddressSanitizer + UndefinedBehaviorSanitizer**：**326 项执行（4 项跳过、0 失败、0 源码告警）**；
  - Stage 4 **ThreadSanitizer**：**111 项执行（含 `AppUpdateManagerTests`、`DeepStabilityStressTests`、`PluginCoreTests`，0 失败、0 源码告警）**；
  - Stage 5 Release `xcodebuild analyze` 静态分析 **0 源码告警**；
  - Stage 6 **通用二进制（`arm64` + `x86_64`）**：`Voice Contro1 0.7.4 (Build 44)` 严格签名、系统动态库依赖审计与 DMG 校验通过；Stage 7 本地 15 秒冷启动无新增崩溃报告且系统音量保持不变。
  - `Voice.Contro1-0.7.4-build44.dmg`（`8.0M`）：SHA-256 `cee043c78c0df94615378a063e1716a5c165b0909640e7e167c634f74b789709`
  - `Voice.Contro1-0.7.4-build44.zip`（`7.9M`）：SHA-256 `f67062f2a06dc1ba702a16df9e6336cb33c14068e76d19587beaa3ad5b431d4e`

## 0.7.3 (Build 43)

通过多维度 Sanitizer、静态分析与跨版本 CI 压测深度加固，彻底根治窗口约束重入回路与跨机器极端数据隐患：

### Bug 修复与深度加固
- **彻底斩断 `NSHostingView.windowDidLayout` → `updateAnimatedWindowSize` → `Update Constraints in Window` 重入异常回路（`NSGenericException`）**：
  - 在 TSan 高负载并发与 120 Hz 五标签连续切换压测下捕获并定位 `MixerInteractiveWindow` 被 AppKit Auto Layout 反向拉伸导致约束循环的原发链路；
  - 引入共享基类 `MixerManagedFrameWindow`（`NotchIslandWindow` / `MenuBarPanel` / `MixerChromeWindow` 统一继承），通过 `locksFrameToManagedUpdates` + `applyManagedFrame(_:display:)` 锁定窗口唯一几何控制权，直接拦截外部/系统约束引擎对 `setFrame`、`setContentSize`、`setFrameOrigin`、`setFrameTopLeftPoint` 与 `constrainFrameRect` 的越权改写；
  - 在 `MixerSurfaceHostingView` 及清洁遮罩 `NSHostingView` 上同时断开 `sizingOptions = []`、`safeAreaRegions = []`、`sceneBridgingOptions = []` 与 `intrinsicContentSize = noIntrinsicMetric`，避免视图树安全区与内在尺寸联动触发窗口约束重写。
- **跨机器极端数据与工具链防御性加固**：
  - 为 `AICoding`（倒计时格式化、直连速率窗口、`IncrementalJSONLCache` 与配额解析）、`SystemMonitor`（`ifaddrs` 接口名空指针、时间基准除零与整数溢出、`PowerFlowDetailView` 强制解包）、`AudioMixer`（`NowPlayingMonitor` 强制解包）与 `NotchIslandWindowPlacement`（`NaN`/`Inf`/极端尺寸钳位）全面清除强制解包与浮点转整数陷阱；
  - 将全部 3 处 macOS 26 `NSGlassEffectView` / `.glassEffect` 调用封装进 `#if compiler(>=6.2)` 条件编译，兼容 Xcode 16（macOS 15 Runner）与 Xcode 26+ 工具链并存构建；
  - 消除 `PluginCoreTests.testTabSwitchDuringExpandAnimationAppliesFinalWideFrameAfterTransitionCompletes` 在高负载 TSan 下的固定 `0.03s` 时序抖动。

### 深度 CI 流水线与验证产物
- **本地 7 阶段深度 CI（`make ci` / `scripts/ci-deep.sh`）+ GitHub Actions 双系统矩阵（`.github/workflows/ci.yml`，`macos-15` + `macos-26`）**：
  - Stage 1 静态崩溃模式与隐私门禁通过（0 处 `uniqueKeysWithValues`、`displayIfNeeded`、`CATransaction.flush`、未隔离 `NSHostingView`、控制器裸 `setFrame` 或本地路径泄露）；
  - Stage 2 全量 Debug 测试 **285 项执行（4 项按环境条件跳过、0 失败、0 源码告警）**；
  - Stage 3 **AddressSanitizer + UndefinedBehaviorSanitizer**：全量 **285 项执行（4 项按环境条件跳过、0 失败、0 源码告警）**；
  - Stage 4 **ThreadSanitizer**：92 项并发与压测（含 `DeepStabilityStressTests` 5 项全通过且连续 3 轮复验 0 失败、0 数据竞争、0 布局异常）；
  - Stage 5 Release `xcodebuild analyze` 静态分析通过且 **0 源码告警**；
  - Stage 6 **通用二进制（`arm64` + `x86_64`）**：`Voice Contro1 0.7.3 (Build 43)` 严格签名、系统动态库依赖审计与 DMG 校验通过；Stage 7 本地 15 秒冷启动无新增崩溃报告且系统音量保持不变。
  - `Voice.Contro1-0.7.3-build43.dmg`（`7.0M`）：SHA-256 `2a57f5cf256aff8c4930bcb945114c8bde303a0abc97b39332e9068d20a15718`
  - `Voice.Contro1-0.7.3-build43.zip`（`6.9M`）：SHA-256 `0860b3eb67c415987bf8a0c8bb735c69965f182503c981625366332edaa58637`

## 0.7.2 (Build 42)

彻底修复 120 Hz 动画期间触发的 AppKit 布局重入异常崩溃（`NSGenericException`）：

### Bug 修复与稳定性提升
- **彻底解决刘海与状态栏动画过程中的 `NSGenericException`（Layout Window pass 死循环）**：
  - 在 `MixerSurfaceHostingView`（`NotchIslandHostingView` / `MenuBarPanelHostingView` 基类）初始化中显式设置 `sizingOptions = []`，阻止 `NSHostingView.updateAnimatedWindowSize` 与 `DualWindowFrameAnimator` 在同一帧互相争抢窗口尺寸约束；
  - 将 `MixerSurfaceHostingView.layout()` 中的 `HostedScrollViewScrollerSuppressor.suppressLegacyScrollers(in:)` 迁移至去重异步 `DispatchQueue.main.async`，避免布局阶段调用 `scrollView.tile()` 触发额外一轮重排；
  - 移除 `NotchIslandWindowController` 与 `MenuBarPanelController` 在 `CADisplayLink` 逐帧 `commitPairedFrames` 中调用的同步 `displayIfNeeded()`、`CATransaction.flush()` 与逐帧 `chromeWindow.order(.below, ...)`，仅更新 `setFrame(..., display: false)` 并由 VSync 合批提交（窗口 Z 序仅在动画起止与静态对齐时设置）；
  - 为 `MixerChromeSilhouetteNSView` 新增 `isSyncingBounds` / `lastSyncedBounds` 重入守卫与变更对比，仅在 frame / 圆角 / 透明度确实变化时更新视图属性。
- **回归测试与静态分析**：新增宿主 `sizingOptions == []` 验证与 `compact → peek → expanded → compact` 完整动画闭环回归测试；`make test` 共执行 `280` 项测试（`4` 项按运行环境条件跳过、`0` 失败、`0` 源码告警），Release `xcodebuild analyze` 通过且 `0` 告警。
- **通用二进制（`arm64` + `x86_64`）**：`Voice Contro1 0.7.2 (Build 42)` 严格签名与通用架构验证通过。
  - `Voice.Contro1-0.7.2-build42.dmg`（`7.0M`）：SHA-256 `ae07cce05eedff424af7e1a752b35741f024772e9a2a1280f1ff387d349e6768`
  - `Voice.Contro1-0.7.2-build42.zip`（`6.9M`）：SHA-256 `4c3f919ddc3a69b693af1a24847fed7ee14e06623eb294268e76a3bd49c855f7`

## 0.7.1 (Build 41)

稳定性修复与全量防御性加固版本：

### Bug 修复与崩溃根治
- **修复跨机存在 Cursor Subagent 重复日志时的启动约 10 秒必现闪退（`SIGTRAP` / `EXC_BREAKPOINT`）**：
  - 解决 Cursor 在主对话与 `subagents/<id>.jsonl` 生成同文件名副本时，`LocalAgentSessionParser.scanCursorSessions` 因 `Dictionary(uniqueKeysWithValues:)` 撞到重复 session ID 触发 `fatalError` 的问题；
  - 新增统一 `preferredSession(_:_:)` 合并策略（优先保留有 Token 用量、时间更新、元数据更完整的会话记录），并在 `scanCursorSessions`、`scanGenericAgentLogs`、`scanClaudeProjects`、`scanCodexSessions`、`scanGeminiCLISessions` 与 `scanSync` 汇总层全面去重，杜绝重复统计与 SwiftUI `ForEach` ID 冲突。
- **消除代码库内全部 `Dictionary(uniqueKeysWithValues:)` 崩溃风险**：
  - 将 `TokenPricingCatalog`、`PluginRegistry`、`MachHardwareSamplers`、`AggregatedProcessSampler`、`SmartCleanerStore` 与 `AppModel` 共 10 处字典构造全部升级为带显式冲突消解的 `Dictionary(_:uniquingKeysWith:)`，即使模型覆写大小写折叠、插件排序缓存重复或系统接口临时返回重复键也能安全降级不闪退。

### 验证与交付产物
- **自动化验证**：补充 Cursor subagent 重复副本与 `TokenPricingCatalog` 规范化重键回归测试后，`make test` 共执行 `278` 项测试（`4` 项按运行环境条件跳过、`0` 失败、`0` 源码告警）。
- **通用二进制（`arm64` + `x86_64`）**：`Voice Contro1 0.7.1 (Build 41)` 严格签名与通用架构验证通过。
  - `Voice.Contro1-0.7.1-build41.dmg`（`7.0M`）：SHA-256 `1ab70ba59cf9755539c9140e5d596e4c98c74d2a3a4021e154f1e6d44263fad7`
  - `Voice.Contro1-0.7.1-build41.zip`（`6.9M`）：SHA-256 `e73f1023c02b1600450977b270072808f15f32244f48108b897cdcbb7b8be58f`

## 0.7.0 (Build 40)

在延续双窗职责分离与原生 `Slider` 稳定输入架构的前提下，完成 **macOS 液态玻璃（Liquid Glass）视觉重构**、**120 Hz 双窗流体动效体系** 与 **Plugin Island 2.0 多插件架构**：

### 音频管理核心（亮点）
- **零驱动分应用混音**：基于 macOS Core Audio Process Tap 独立控制每个发声应用的音量与静音，无须安装虚拟声卡。
- **一键 Solo 独奏与 AI 自动闪避**：支持单应用 `S` 独奏隔离并记忆取消前所有应用音量与静音态；联动 AI 编程插件审批事件（`PluginEventBus`）自动临时压低背景音频。
- **实时波形与播放状态接管**：接入共享 `MixerVisualRefreshCoordinator`（30 Hz `.default` 调度，compact 状态上限 15 Hz，闲置与隐藏零计时器），驱动高对比度像素滚动波形与 `2.5s` 媒体防抖 Now Playing 条。
- **多设备记忆与 Fail-Safe 自愈**：按音频输出设备 UID 分别持久化应用混音偏好，首击即可通过输出设备菜单切换默认设备；音频引擎异常时自动退回系统原生输出路径。

### 液态玻璃视觉与 120 Hz 流体动效
- **macOS 26 `NSGlassEffectView`（`.clear` 熏黑液态玻璃）**：刘海收起态保持纯黑与物理硬件无缝融合，悬停预览（Peek）与展开态切换为圆润深色液态玻璃面板，macOS 15 自动平滑回退至 `NSVisualEffectView`。
- **`DualWindowFrameAnimator`（60–120 Hz `CADisplayLink`）**：内容窗与装饰窗在同一显示帧内按实测物理刘海中心对称缩放；悬停不再先弹出内容矩形再包刘海，而是以连续下圆角玻璃外壳同帧优雅展开。
- **Apple Fluid Motion 四曲线策略**：区分 `.expand` / `.peek` / `.collapse` / `.tabMorph`（统一 `0.24s` 基准与无过冲顺滑曲线），点击下一轮调度彻底规避首击与转场抖动。

### Plugin Island 2.0（5 大内置插件 + 全形态支持）
- **应用音量（AudioMixer）**：默认首页，支持收藏置顶、Solo 独奏、单路波形、实时曲目控制与状态栏动态像素图标面板（无刘海屏 / 外接屏及 `⇧⌘M` 自动路由）。
- **AI 编程（AICoding）**：直连探测 Antigravity / Claude Code / Codex / Cursor 本地配额、Token 消耗估算与实时会话列表，`待确认` 状态触发音频闪避与防休眠保护。
- **系统监控（SystemMonitor）**：Apple Silicon P/E 核拆分、CPU/GPU 与 SoC 温度、压缩/交换内存条、去重网络吞吐、`AlDente` 级电源分流与 Helper 子进程折叠排序。
- **快捷开关（QuickSwitches）**：防休眠（支持 AI 自动守护）、全局麦克风静音、深色外观、桌面图标/隐藏文件切换、30s 屏幕清洁遮罩、触控板棘轮触感与自定义快捷指令。
- **安全清理（SmartCleaner）**：开发缓存（DerivedData / CoreSimulator / Homebrew / npm / pnpm）与拖拽 `.app` 卸载残留扫描；全面强制 Dry-Run 预览并移入系统废纸篓。

### 验证与交付产物
- **自动化验证**：`make test` 共执行 `276` 项测试（`4` 项按运行环境条件跳过、`0` 失败、`0` 源码告警）。
- **通用二进制（`arm64` + `x86_64`）**：`Voice Contro1 0.7.0 (Build 40)` Ad-hoc + Designated Requirement 严格验签通过。
  - `Voice.Contro1-0.7.0-build40.dmg`（`7.8M`）：SHA-256 `8ebf0d0a7b879da73742575cd8e0a30961d463906b967abd47b0114629507258`
  - `Voice.Contro1-0.7.0-build40.zip`（`6.9M`）：SHA-256 `79f6eff81d4ee6b7e5ba52da808a03ea1c73103fc5b7ac36d5499a5a9a18b717`

## 0.5.0

以 TokenTracker 的稳定交互原则为参考，完成第一轮动画与视觉刷新管线收敛；没有照搬其不适合多路原生 Slider 的固定透明 Panel。

- 产品正式更名为 **Voice Contro1**，启用新的青绿像素音轨图标；保留 `com.cyleft.NotchMixer` Bundle ID 与指定要求，以延续已授予的系统音频录制权限。
- 新增单一表面过渡协调器；快速连续的 hover、点击、展开与收起只保留最新目标，旧动画完成回调不能覆盖新状态。
- 刘海 content/chrome 两窗继续使用 v0.1 已验证的同中轴 0.24 秒 AppKit frame 动画，并删除 SwiftUI 内容层叠加的 scale/offset 几何过渡。
- 同一主循环内发生 peek → expanded 时合并为一次最终几何过渡，避免点击展开前先经过一帧中间尺寸。
- 新增 Reduce Motion 策略；系统开启“减少动态效果”或窗口首次展示时直接落到目标 frame，输入架构保持不变。
- 所有可见应用波形从“每路独立 Timer + Task”合并为一个应用级 30 Hz `.default` RunLoop 时钟和一次批量电平快照，五路应用不再创建五套 UI 时钟。
- compact/peek 波形同样接入共享时钟，电平采样限制为 15 Hz；隐藏、无能量、窗口过渡、任一 Slider tracking 和任一原生菜单 tracking 时停止纯视觉时间线与发布。
- 多路 Slider tracking 使用引用计数式全局暂停；最后一条 Slider 结束后才恢复视觉帧，并继续合并执行被延后的进程/拓扑刷新。
- 原生菜单 begin/end 通知去重并保持配对，避免重复通知造成视觉刷新永久停住或过早恢复。
- 新增 primary mouse-down、表面过渡、Slider/Menu tracking 和批量 meter snapshot 的 Points of Interest signpost，便于在 Instruments 中直接测量首次响应与主线程竞争。
- 新增共享时钟、嵌套暂停、compact 时间线、快速 peek+点击合并、过渡旧回调拒绝和 Reduce Motion 回归。
- 修复真实触控板拖动时系统 Slider 的按压 halo 与自绘圆点叠成双层错位圆点的问题；原生 Slider 继续独占输入并降至不可察觉的非零透明度，所有应用滑杆统一使用完全不命中的视觉抓手。
- build 26 将视觉抓手改为 macOS 26 正式 Liquid Glass，并加入轻微乳白 tint、细高光边缘与柔和阴影；macOS 15–25 使用一致的原生材质回退，不再用实心白圆盘和黑色遮罩覆盖系统玻璃。
- build 26 最终安装包的真实触控板连续拖动、两路切换后的设备菜单首击、透明区域穿透与拖动态圆点门禁已由用户确认通过。
## 0.4.0

新增适配所有 Mac 的状态栏完整控制面，并继续保留带刘海机型的原生刘海形态。

- 使用公开的 `NSStatusItem + NSWindow` 替换不可编程的 `MenuBarExtra` 窗口；点击状态栏图标即在图标下方展开固定高度、圆角带阴影的完整混音面板。
- 修复刘海面板再次出现的整组滑杆和输出设备菜单失去输入：透明外壳改为永久忽略鼠标的纯装饰窗，所有 `Slider`、`Menu` 与按钮由前方独立、不透明、可成为 Key 的内容窗持有，不再依赖透明 backing store 决定原生控件事件路由。
- 刘海 SwiftUI 根内容改为完整矩形命中区，移除安全内容窗内部重复套用的刘海形状，避免底部设备菜单或边缘控件被二次裁掉输入。
- 刘海外壳窗与内容窗在同一动画上下文中沿同一中轴变化；最终 frame 按 AppKit 整点窗口网格和中心奇偶主动对齐，修复系统分别取整 origin/width 造成的 0.5pt 展开位移。
- 新增真实刘海与状态栏 controller 重开回归：收起或关闭后再次展开，两路原生滑杆和输出设备菜单仍分别命中自身；透明圆角与装饰边缘不命中任何 Mixer 窗口。
- 刘海与状态栏面板共用同一个应用级 `AppModel`、音频图和设置存储；切换界面不会重建音频线路或丢失每路状态。
- 状态栏面板复用 v0.3.4 已验证的纯 SwiftUI 波形与系统原生 `Slider`，没有滑杆行级 `NSViewRepresentable` 或透明事件覆盖层。
- 修复展开态所有滑杆只能点击、无法连续拖动且随后设备菜单首击失效：系统 Slider 改为位于波形 Canvas 上方的唯一输入层并在拖动期间保留本地值；展开态不再于每个 `mouseDown` 转发前重复激活 LSUIElement 应用，保证触控板 down/drag/up 与原生 `NSMenu` 跟踪不被拆断。
- 修复纯视觉电平刷新在 AppKit `.eventTracking` 模式中持续重绘导致真实触控板拖动被 SwiftUI 更新打断：每路波形计时器只在默认 RunLoop 模式运行，并在该路 Slider 原生 tracking 期间暂停。
- 刘海与状态栏两个可成为 Key 的输入窗改为双向显式互斥；任一入口展开前同步隐藏另一入口，消除状态栏 300ms 打开保护期内两个窗口抢焦点的竞争。
- 修复刘海页脚输出设备入口在黑色背景上继承浅色 AppKit 外观错误而不可见的问题；设备类型图标、名称与展开提示全部由同一个原生 `NSPopUpButton` 绘制和接收输入，不再使用视觉尺寸大于真实按钮的覆盖层。
- 输出设备入口固定为 190×28 pt 的真实 AppKit 跟踪区域；两路滑杆先后更新后仍会验证该区域命中菜单并可发送设备选择动作，修复“标签看得见但实际按钮只有 16 pt、拖过滑杆后菜单点不开”的回归。
- 新增状态栏首次点击保护、`acceptsFirstMouse`、菜单跟踪保护、失焦关闭和 Escape 关闭；输出设备菜单跟踪期间不会被父面板提前收起。
- 状态栏面板按菜单图标中心定位，并在多屏、左右边缘和较小可用区域中自动夹紧；屏幕参数变化时重新定位。
- 状态栏面板在打开前按可见应用数选择紧凑高度，四路及以上进入固定最大高度滚动；展示期间尺寸完全冻结，音频刷新不会把窗口从正在拖动的触控板下移走。内容窗与装饰外壳统一使用同一个 sRGB 背景色，去除双窗接缝。
- 刘海展开周期同样冻结内容窗与装饰窗尺寸；应用发现数量在操作中变化时只更新滚动内容，不再移动正在追踪的滑杆或设备菜单，下一次重新展开才采用新高度。
- 状态栏应用卡片的描边层明确永久退出命中测试，避免后续视觉调整重新在原生 Slider 上方形成装饰命中层。
- 无物理刘海时彻底不再误显示刘海窗口；全局快捷键与重复启动唤起会自动路由到状态栏面板。
- 新增真实窗口控制器回归，强制模拟无刘海显示器并验证普通启动与快捷唤起均无法再次 `orderFront` 刘海窗口。
- 修复锁屏后 `window.ignoresMouseEvents` 残留导致解锁后刘海不可点击的问题，真实刘海窗口在可见时始终接收输入。
- 新增状态栏控制器 show/hide/toggle 生命周期回归，验证每次重新打开都恢复真实可见面板且 `ignoresMouseEvents` 保持关闭。
- 刘海外壳改为顶层 AppKit backing-store 透明绘制，SwiftUI 宿主按实时圆角动态内缩并裁剪；状态栏形态将原生控件内容窗与始终忽略输入的圆角阴影装饰窗分离，避免任何 hosting layer 把透明角重新扩成矩形命中区。
- 新增 WindowServer 真实 mouse-down 规则回归：两种形态的不透明中心必须命中内容窗，透明圆角不得命中任何 Notch Mixer 窗口。
- 新增真实双应用状态栏视图回归：两路系统滑杆 frame 不重叠、中心分别命中自身，底部真实输出设备菜单不与任一滑杆相交并命中自身。
- 记录 Agent Island、FineTune 与 Stats 的实现差异；多滑杆面板不采用固定透明大窗口、私有 KVC 或合成点击。
- 修复可见面板暂时失去 Key 后首个真实点击只激活窗口、不进入 Slider/Menu：刘海与状态栏内容窗都在 `sendEvent` 转发同一 `leftMouseDown` 前按需恢复应用和 Key 状态，已处于 Key 的连续点击不重复激活。
- 原生输出设备菜单结束后显式归还父内容窗 Key 状态；真正切换到其他应用则延迟复核后正常收起，消除“操作一条滑杆或菜单后整面板仍可见但全部失活”。
- 将 60 Hz 每路波形订阅下沉到不可命中的 Canvas 子视图，系统 Slider 不再随每个电平帧更新；拖动开始后还会延后进程发现与输出拓扑刷新，最后一条 Slider 结束才合并执行。
- 新增高频波形发布压力回归：连续刷新两路波形后，两个原生 Slider 必须保持原对象和独立 Binding，底部输出设备菜单仍只能命中自身，防止以后调整视觉层时再次出现“第一路之后其余控件全部失效”。
- 删除展开后 900ms 固定自动刷新，避免首次触控板操作正好被同步 Core Audio 发现和 SwiftUI 通道行刷新打断；手动刷新和实时进程监听仍保留。
- 停止每秒发布无人使用的旧 `control.peak` 字段，逐路波形继续直接读取各自音频 worker 的真实 Peak/RMS。

## 0.3.4

恢复 v0.1 已验证的直接窗口交互与展开时序，修复首击不展开和展开横向跳动。

- 删除固定透明大窗口及整窗 click-through 状态；真实窗口始终匹配可见面板且接收输入。
- 使用系统报告的左右刘海辅助区域之间的实际中心作为水平锚点，避免屏幕中点取整造成偏移。
- 恢复 v0.1 的 0.24 秒 AppKit frame 动画，左右边界围绕物理刘海中心对称变化。
- 删除与窗口缩放叠加的外壳路径弹簧动画；黑色外壳下沉为窗口直属 AppKit 背景层并逐帧填满真实 bounds，展开和收起都沿中轴左右等距变化。
- 在窗口收到第一下 `mouseDown` 时立即展开，并取消 peek/expanded 的 180–300ms 内容延迟。
- 新增物理刘海中心、窗口 frame 和首击展开策略回归测试。
- 精简刘海与菜单栏面板底部，移除“场景”和“复制诊断”入口；被忽略应用仍可从独立入口恢复。
- 结合 Core Audio 的连接类型、输出端类型与设备身份识别笔记本、屏幕、耳机、音响、AirPlay 和虚拟设备，并显示对应的系统图标。
- 根据真实触控板录屏恢复 v0.1 已验证的 SwiftUI 系统 `Slider` 作为每一路唯一输入层；彻底删除滑杆区域的 `NSViewRepresentable`，方块波形改为不可命中的纯 SwiftUI `Canvas`，避免其宿主层遮住全部滑杆和底部设备选择器。
- 修复 SwiftUI 复用系统滑杆后写入旧 Binding 的串线风险；新增纵向两路原生 frame、逐路中心命中、分别写入 Binding，以及操作两路后真实输出设备菜单仍命中自身的组合回归测试，多路发声应用也不会因控制时间变化在操作中换位。
- 输出设备菜单不再被活动通道刷新重建；手动选择后立即刷新路由并排队重建共享音频图。

## 0.3.3

按照 Agent Island 的完整事件路由闭环重构刘海交互，不再混用动态窗口和覆盖窗口。

- 只保留一个固定尺寸的真实 `NSWindow`，刘海形变不再触发 AppKit 窗口逐状态缩放。
- 使用全局与本地鼠标移动监听切换整窗 click-through，透明画布不会遮挡其他应用。
- `NotchIslandHostingView.hitTest` 继续限制到真实刘海路径，`acceptsFirstMouse` 保证首击进入真实 SwiftUI 控件。
- 鼠标进入时启用并聚焦真实窗口；切换到其他应用后自动收起，同时保持滑杆拖动过程的事件捕获。
- 新增固定窗口定位、指针路由、first-mouse 和单窗口结构回归测试。

## 0.3.2

修复 0.3.1 点击命中方案造成的整块面板无法交互回归。

- 删除独立的透明点击覆盖层，避免它截获真实 SwiftUI 按钮和滑杆事件。
- 可见内容本身成为唯一的 non-activating `NSPanel`，其他应用聚焦时首个点击直接进入真实控件。
- 窗口始终匹配当前可见刘海尺寸；收起动画短暂保留旧尺寸，动画结束后再精确缩回。
- 新增真实面板首击策略回归测试，并实机验证展开、静音、滑杆、收起与再次首击展开。

## 0.3.1

聚焦 0.3 首轮内测暴露的交互与数据边界问题。

- 收起与悬停态使用和可见刘海同尺寸的 non-activating 命中面板，其他应用聚焦时首个点击也不再依赖鼠标轮询。
- 展开态窗口收缩到真实面板尺寸，移除面板下方透明画布，彻底消除点击穿透和透明区域遮挡。
- 收起动画完成前保留旧面板命中范围，避免动画途中突然失去交互。
- 修复显式 `false` 收藏值打断排序、恢复忽略应用后立即消失、删除场景后名称重复。
- 从磁盘或场景读取的异常音量统一限制在 `0...1`，避免损坏数据进入音频增益。

## 0.3.0

聚焦高频使用效率，继续保持“只做分应用音量隔离”的产品边界。

- 收藏并置顶常用应用。
- 忽略不需要控制的应用，并可从“场景 → 忽略的应用”恢复显示。
- 当前发声、最近 10 分钟使用和收藏状态共同决定列表顺序。
- 为不同物理输出设备分别记忆每个应用的音量和静音状态。
- 在刘海面板或菜单栏面板中选择系统输出设备；内部聚合设备不会出现在列表中。
- 保存、应用和删除当前混音场景。
- 使用 `⇧⌘M` 从任意应用展开 Mixer；实现不请求辅助功能或输入监控权限。
- 旧版 `mixer.channel.settings.v1` 数据原位迁移，收藏、设备配置等新增字段使用安全默认值。

## 0.2.0

聚焦真实双应用/多应用隔离、检测准确性与长时间运行稳定性。

- 多应用共用一个聚合设备与一个 IOProc，每路拥有独立 Gain/Mute 和独立电平计量。
- 音频图增删改采用淡回原声、停止、重配、读回校验、启动、恢复目标增益的事务流程。
- 新通道启动或旧通道移除失败时尝试回滚；回滚失败优先销毁 Tap、恢复系统原声。
- 监听每个 Core Audio 进程的 `IsRunningOutput`，应用开始或停止播放时自动刷新。
- 看门狗同时检查回调心跳、有效 PCM 帧和空缓冲，避免“回调还在但实际无声”的假健康。
- 修复 Meter 抽样混叠、窗口余数丢失与并发快照撕裂；混音总线增加轻量安全限幅。
- 每条应用线路使用自己的输入 Peak/RMS 历史驱动方块波形，音量滑杆不会反向改变波形强度。
- 方块从左向右滚动，按能量自下而上以同色不同透明度呈现；静音与无声状态保持稳定底纹。
- 音量更新采用 16 ms latest-wins 合并，设置写盘采用 350 ms 防抖并在拖动结束时立即落盘。
- 输出设备、采样率、流配置、设备列表和 Core Audio 服务重启均触发串行恢复。

## 0.1.1

聚焦 0.1 首个内测版的阻断问题。

- 修复刘海宿主坐标系倒置导致展开面板整体无法点击、滑杆无法拖动的问题。
- 点击轨道可直接跳转，触控板按压拖动可连续调节；手势离开可见区域时仍保持本次拖动。
- 透明区域和真实圆角外点击穿透，不再遮挡下方应用。
- 展开不由悬停强行抢焦点；调节后切到其他应用自动收起。
- 菜单、设备选择器等内部弹层临时失去 Key Window 时不误收起。
- 应用退出只停止 Tap，不清空已保存的音量偏好；“全部恢复原声”仍是明确的用户操作。
- 本地 Release 使用固定 Bundle ID 与稳定 Designated Requirement，避免每次更新因临时 CDHash 改变而重复请求系统音频录制权限。
- 圆弧轮廓使用连续底角与切线连续的顶部内收肩线；窗口阴影关闭。
- 刘海轮廓交给 Core Animation 插值，固定透明画布避免逐帧重排；支持“减少动态效果”。
