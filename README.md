# Voice Contro1

<p align="center">
  <strong>macOS 15+ 原生分应用混音器与液态玻璃刘海插件岛（Apple Silicon &amp; Intel 通用）</strong>
</p>

<p align="center">
  <a href="https://github.com/Left2y/voice-contro1/actions/workflows/ci.yml">
    <img src="https://github.com/Left2y/voice-contro1/actions/workflows/ci.yml/badge.svg" alt="Deep CI Status" />
  </a>
  <img src="https://img.shields.io/badge/macOS-15.0%2B%20%7C%2026%20Liquid%20Glass-111827?style=flat-square&logo=apple" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/Arch-Universal%20(arm64%20%2B%20x86__64)-0F766E?style=flat-square" alt="Universal Binary" />
  <img src="https://img.shields.io/badge/Audio-Core%20Audio%20Process%20Tap-2563EB?style=flat-square" alt="Core Audio Process Tap" />
  <img src="https://img.shields.io/badge/Version-v0.7.5%20(Build%2045)-059669?style=flat-square" alt="v0.7.5 Build 45" />
</p>

![Voice Contro1 液态玻璃刘海混音主控台](./docs/images/hero-audio-mixer-notch.png)

**Voice Contro1** 是一款专为 macOS 设计的**零驱动分应用音频混音器**与**多插件灵动刘海控制中枢**。它直接基于系统底层 **Core Audio Process Tap** 为每个正在发声的应用建立独立混音通道，无需安装虚拟声卡或内核扩展，即可在 MacBook 刘海或菜单栏下实现分应用音量微调、一键静音、`S` 独奏隔离、实时像素滚动波形、Now Playing 媒体接管以及按输出设备独立记忆音量偏好。

---

## 核心亮点：为什么选择 Voice Contro1 做音频管理

| 能力维度 | 传统虚拟声卡方案 | Voice Contro1（Core Audio Process Tap） |
| :--- | :--- | :--- |
| **驱动与系统入侵** | 需安装虚拟音频驱动、接管并改写系统默认输出名 | **零驱动、零内核扩展**，不改动系统声卡列表，关闭即瞬时恢复原状 |
| **分应用音量与静音** | 多为整体系统音量或额外中转路由，易出现延迟或爆音 | 每个发声进程独立 Tap，支持**收藏置顶、独立滑杆、实时静音** |
| **一键 Solo 独奏** | 需逐一手动静音其余应用，恢复时易丢失原音量 | 点击任意行 **`S` 独奏按钮**即刻隔离监听，取消时精确还原原音量与静音状态 |
| **多设备场景记忆** | 换用耳机与外放常混用同一套音量比例 | 按输出设备 UID 分别记忆每个应用的音量与静音，底部菜单**首击无缝切换输出设备** |
| **AI 审批自动闪避** | 无感知能力，需人工切回播放器暂停或调小声音 | 通过内部 `PluginEventBus` 感知 **AI 编程插件「待确认」事件**，自动柔和压低背景音乐 |
| **故障自愈（Fail-Safe）** | 中间虚拟设备异常时可能导致整个系统无声 | 音频 Tap 与图状态异常时自动销毁故障节点并安全退回系统原生输出路径 |
| **滑杆与点击交互** | 自定义自绘滑杆常见拖出断触、透明窗抢焦点、首击不灵 | 采用**原生 SwiftUI `Slider` + 不可命中视觉层 + 双窗分离架构**，触控板连续拖动丝滑可靠 |

---

## 全形态与三态交互展示

### 1. 刘海三态全景：从物理融合到 120 Hz 液态玻璃展开

Voice Contro1 使用 `DualWindowFrameAnimator`（60–120 Hz `CADisplayLink`）将**透明可交互内容窗**与**永久点击穿透的 `NSGlassEffectView` 液态玻璃装饰窗**锁定在同一物理刘海中心轴上同步形变，做到真正苹果级手感的零撕裂过渡：

![Voice Contro1 刘海三态交互全景](./docs/images/notch-three-states.png)

1. **Compact 收起态（静默融合硬件）**：
   - 纯黑外观与物理刘海无缝衔接；无播放时保持零轮询（`0%` 额外 CPU 占用）。
   - 检测到音乐或视频播放时（内置 `2.5s` 媒体状态防抖，避免切歌闪烁），左侧实时亮起 15 Hz 像素均衡器，右侧显示当前曲目。
2. **Hover Peek 悬停预览态（120 Hz 同帧玻璃包裹）**：
   - 鼠标轻移至刘海即在下一运行循环同步触发，液态玻璃外壳以连续平滑下圆角直接从刘海底部包络展开（杜绝“先出现内容方块、后套边框”的脱节现象）。
   - 预览显示 `VOICE` 像素律动、当前发声应用图标队列、正在播放的曲目与当前输出设备；点击整个预览安全区任意位置立即进入全功能面板。
3. **Expanded 液态玻璃展开态（首击即控 + 圆角穿透）**：
   - 支持**其他应用正处于焦点时的单次首击展开**（`acceptsFirstMouse` + 原始 `mouseDown` 条件激活恢复）。
   - 内置 `Apple Fluid Motion` 四套无过冲曲线策略（`.expand` / `.peek` / `.collapse` / `.tabMorph`）。
   - 点击圆角外侧透明区域或切换至其他应用时立即自动收起，所有边缘与透明角 100% 透传给下方窗口。

---

### 2. Solo 独奏隔离 & 菜单栏独立面板（双宿主适配）

即使你的设备没有物理刘海（Mac Studio / Mac mini / iMac / 外接 Studio Display 等），Voice Contro1 依然提供完整的原生体验：

![Solo 独奏与菜单栏面板](./docs/images/audio-solo-and-menubar.png)

- **一键 Solo 独奏聚焦（左图）**：开启任意应用的 `S` 独奏模式后，顶部出现「独奏中」琥珀徽标并自动静音其余发声通道；再次点击即完整还原所有应用的原有音量百分比与静音状态。
- **状态栏动态像素图标与独立玻璃面板（右图）**：
  - 状态栏图标内置轻量像素频谱指示；当应用检测到当前处于无刘海屏幕或外接显示器场景时，自动隐藏刘海窗口（`orderOut`），并通过 **`⇧⌘M`** 全局快捷键或点击状态栏图标在图标正下方精准弹出液态玻璃混音面板。
  - **严格共享单一音频图与显式互斥**：刘海窗口与状态栏窗口共享应用级唯一 `AppModel`（音频线路从不因开合界面而重建），展开任一形态前会同步收起另一形态，彻底消除双窗焦点竞争。

---

## Plugin Island 2.0：以音频为中枢的桌面插件岛

围绕刘海顶部胶囊导航条，Voice Contro1 在同一个液态玻璃窗口体系内集成 5 个高内聚原生插件（共享统一刷新协调器与零后台空闲计时器约束）：

| 插件标签 | 核心功能摘要 | 与音频 / 桌面生态联动 |
| :--- | :--- | :--- |
| **应用音量** (`AudioMixer`) | 分应用 Process Tap 混音、Solo 独奏、30 Hz 共享像素波形、Now Playing 接管、多设备记忆 | 默认首页；接收 AI 待确认事件自动触发背景音临时闪避 |
| **AI 编程** (`AICoding`) | 直连探测 **Antigravity / Claude Code / Codex / Cursor** 本地配额与实时会话列表 | 检测到「待确认」会话即刻联动音频闪避与 AI 防休眠守护 |
| **系统监控** (`SystemMonitor`) | Apple Silicon P/E 核拆分、CPU/GPU 与 SoC 温度、内存压力分段条、去重网络与电源分流 | `Helper` 子进程自动折叠为宿主条目，支持安全退出用户级进程 |
| **快捷开关** (`QuickSwitches`) | 防休眠（支持 AI 自动守护）、全局麦克风静音、深色外观、桌面图标/隐藏文件、屏幕清洁、棘轮触感 | AI 活跃期间自动维持不休眠；支持绑定 1–3 个快捷指令 |
| **安全清理** (`SmartCleaner`) | 开发缓存瘦身（DerivedData / Simulator / Homebrew / npm / pnpm）与拖拽 `.app` 卸载残留 | 强制全量 Dry-Run 预览大小；全部移入系统废纸篓，可随时撤销 |

### AI 编程监控（配额 + 会话审批 + 音频闪避联动）

![AI 编程监控插件](./docs/images/plugin-ai-coding.png)

- 自动探测本机正在运行或已登录的 **Antigravity、Claude Code、Codex、Cursor** 等本地 CLI / IDE 扩展数据。
- 直观展示 5 小时滚动窗口余量、周限额重置倒计时、估算成本、Token 命中率以及按工具过滤的实时会话流；当工作区等待你审批确认时，`待确认` 状态徽标会通过 `PluginEventBus` 联动音频混音台临时调低背景音乐音量提醒关注。

### 系统监控（Apple Silicon 性能 × 电源功率分流）

![系统监控插件](./docs/images/plugin-system-monitor.png)

- 每 2 秒温和采样一次系统态（面板隐藏或悬停拖动时立即停表零消耗）：拆解 **P 核 / E 核负载**、**SoC 温度**、**活跃/联动/压缩/交换内存分段条**、**隧道网卡（VPN / utun）去重后的真实上下行速率**，并支持点击展开 `AlDente` 风格的充电器功率分配与外设电量详情。
- 右侧 Top 应用榜单默认自动合并 Chrome / Electron / Xcode 等同源 Helper 子进程并施加排序防抖，告别列表上下跳动。

### 快捷开关 × Dry-Run 安全清理

![快捷开关与安全清理插件](./docs/images/plugin-switches-cleaner.png)

- **快捷开关（左图）**：一站式切换 **防休眠（支持接入 AI 活跃自动保活）**、**全局输入麦克风静音**、**系统深色外观**、**隐藏桌面图标 / 隐藏文件**、**30 秒全屏清洁遮罩**与**触控板机械棘轮触感反馈**。
- **安全清理（右图）**：扫描 Xcode DerivedData、CoreSimulator、Homebrew、npm、pnpm 等大体积开发缓存，或直接拖入任意 `.app` 检索关联缓存与偏好残留；清理前**强制展示 Dry-Run 明细与总释放量**，所有删除操作一律安全**移入用户系统废纸篓**并记录最近操作历史（最多 100 条）可供追溯。

---

## 核心技术架构（双窗分离 + 共享时钟）

Voice Contro1 之所以能在 macOS 刘海与状态栏实现“原生 SwiftUI `Slider` 手感 + 透明圆角穿透 + 120 Hz 无撕裂动画”，依赖于严格的双窗职责分离与单一刷新时钟模型：

```mermaid
flowchart LR
    U["用户触控板 / 鼠标输入"] -->|"100% 透明背板内容窗 (Key Window)"| IW["MixerInteractiveWindow"]
    IW -->|"原生 SwiftUI Slider / Menu 唯一输入层"| AM["AppModel (单例音频图)"]
    AM -->|"Core Audio Process Tap"| CA["系统原生输出设备"]
    AI["AICoding / 插件事件"] -->|"PluginEventBus 审批事件"| AM
    AM -->|"批量读取音频电平"| RC["MixerVisualRefreshCoordinator (30Hz)"]
    RC -->|"仅驱动不可命中 Canvas"| WF["AudioReactiveWaveform (.allowsHitTesting false)"]
    MO["NotchIslandMotionCoordinator (120Hz VSync)"] -->|"同一 NSAnimationContext 对称锁定中心"| PAIR["同步更新内容窗与装饰窗 Frame"]
    PAIR --> CW["MixerChromeWindow (ignoresMouseEvents = true)"]
    CW -->|"macOS 26 NSGlassEffectView / macOS 15 Fallback"| LG["液态玻璃外壳与连续圆角轮廓"]
```

- **两层物理窗口各司其职**：
  1. 前景 `MixerInteractiveWindow` 严格落在不透明主体矩形安全区内部，承载原生 SwiftUI `Slider`、按钮与输出设备 `NSMenu`；内部所有滚动条形、像素波形和 Slider Thumb Halo 遮罩全部显式标记 `.allowsHitTesting(false)`。
  2. 背景 `MixerChromeWindow` 位于内容窗后方，永久设置 `ignoresMouseEvents = true`，只负责以 AppKit 原生轨迹重绘 `NSGlassEffectView` 液态玻璃外壳与连续圆角阴影。
- **拒绝独立动画竞赛**：任何窗口过渡、原生 Slider 拖动或输出设备菜单追踪期间，视觉协调器自动暂停高频电平刷新并冻结窗口展示周期高度，确保鼠标连续拖拽与首击菜单从不被视图重建打断。

---

## 下载与安装

### 直接下载安装包（v0.7.5 · Build 45）

前往 [**GitHub Releases (v0.7.5)**](https://github.com/Left2y/voice-contro1/releases/tag/v0.7.5) 下载通用二进制安装包（支持 Apple Silicon 与 Intel 处理器，要求 macOS 15.0 及以上，macOS 26 及以上自动启用原生 `NSGlassEffectView` 液态玻璃）：

| 安装包文件 | 格式 | 适用架构 | 文件大小 | SHA-256 校验值 |
| :--- | :--- | :--- | :--- | :--- |
| `Voice.Contro1-0.7.5-build45.dmg` | 磁盘镜像 | Universal (`arm64` + `x86_64`) | `8.1M` | `b68173a5baf3fb667dd9357cb79d2a128804413b96be3903b859e6460db33a6f` |
| `Voice.Contro1-0.7.5-build45.zip` | 应用压缩包 | Universal (`arm64` + `x86_64`) | `8.0M` | `2d85281b7bf2c1d34b62a68803ffd1a0365d3b889f02c519eb5b7c261ad56bab` |

下载后可在终端校验文件完整性：

```bash
shasum -a 256 Voice.Contro1-0.7.5-build45.dmg
# 期望输出：b68173a5baf3fb667dd9357cb79d2a128804413b96be3903b859e6460db33a6f
```

### 安装与首次启动授权指引

1. 双击打开 `.dmg` 镜像，将 **`Voice Contro1.app`** 拖入 `Applications`（或直接解压 `.zip` 移入「应用程序」目录）。
2. **首次打开未公证提示说明**：本开源个人发行版采用 Ad-hoc 本地签名，首次启动若遇系统「无法验证开发者」提示：
   - 方法 A：在「访达」中右键点击 `Voice Contro1.app` → 选择「打开」→ 点击弹窗中的「打开」。
   - 方法 B：打开系统设置 →「隐私与安全性」→ 向下滚动找到提示点击「仍要打开」。
3. **系统音频录制权限（必需）**：首次启动时 macOS 会弹出「系统音频录制（System Audio Recording）」授权，请点击允许。这是 Apple Core Audio **Process Tap** 在不安装任何虚拟声卡的前提下读取各应用音频流的系统原生权限；本应用**不会录音存储或通过网络发送任何音频数据**。
4. **外接屏 / 无刘海设备快捷键**：在无物理刘海的 Mac 或外接主屏下，可直接点击顶部菜单栏中的动态像素图标，或按下 **`⇧⌘M`** 快速呼出液态玻璃控制面板。

---

## 隐私、安全与可靠性说明

- **100% 本地运行，零远程遥测**：所有音频分流、AI 本地配额/日志读取与系统采样均完全在本机内存中完成，没有任何统计埋点或云端上传。
- **不改写系统声卡配置**：基于 Core Audio 官方 Process Tap API 工作，卸载或退出应用后无需清理任何内核驱动或音频设备残留。
- **清洁操作可逆原则**：安全清理仅扫描常见开发缓存及明确对应的容器残留，清理前展示 Dry-Run 字节统计，且**仅调用系统接口移入用户废纸篓（Trash）**，避免误删不可恢复。

---

## 本地构建与测试

开发环境要求：**macOS 15.0+ SDK（推荐 macOS 26 / Xcode 26 工具链以编译 `NSGlassEffectView` 分支）**、[`xcodegen`](https://github.com/yonaskolb/XcodeGen)（可通过 `brew install xcodegen` 安装）。

```bash
# 1. 根据 project.yml 重新生成 Xcode 工程
make project

# 2. 运行全部自动化测试套件（Swift Testing / XCTest）
make test

# 3. 仅编译 Debug / Release 应用
make build
make release

# 4. 打包校验通用二进制 DMG / Release 产物（输出至 ./build/）
make dmg
make release-assets

# 5. 编译 Release 并本地重签安装至用户目录
make install-local

# 6. 运行完整 7 阶段深度 CI（静态门禁 + Debug/ASan+UBSan/TSan + Analyze + Universal DMG + 冷启动观测）
make ci
```

> `0.7.5 (Build 45)` 发布前构建与自动化回归验证结果：
> - 静态崩溃模式与隐私门禁通过（0 处禁用模式、0 源码编译告警）；
> - 核心回归套件 5 组 **75 项运行（0 失败、0 源码告警）**，覆盖在线更新 `AppUpdateManagerTests`、刘海与液态玻璃 `NotchIslandPresentationTests`、滑杆与点击隔离 `SegmentedVolumeSliderTests`、状态栏与核心交互 `MenuBarPanelContentTests` / `PluginCoreTests`（注：锁屏状态运行跳过 3 项依赖桌面前景激活的 WindowServer 命中/缩放用例，实际触控板手感与桌面窗口交互待解锁实机复验）；
> - Universal Release 构建 (`arm64` + `x86_64`) 0 源码告警，严格 `codesign --verify --deep --strict`、非系统动态库审计、`hdiutil verify`、ZIP 解包验签、`SHA256SUMS.txt` 校验全通过，本地安装冷启动存活超 85 秒（0 新增崩溃报告，系统音量保持不变）。

---

## 目录结构

```text
.
├── .github/workflows/
│   ├── ci.yml                       # macOS 15 + macOS 26 双环境 GitHub Actions 深度 CI 工作流
│   └── release.yml                  # v* 标签触发通用 DMG / ZIP / SHA256SUMS.txt GitHub Release 发布流
├── Makefile                         # project / build / release / dmg / release-assets / install-local / ci
├── project.yml                      # XcodeGen 工程声明与构建配置（macOS 15.0+, Swift 6.0）
├── CHANGELOG.md                     # 累计版本更新日志
├── AGENTS.md                        # 双窗交互架构约束与发布门禁规范
├── THIRD_PARTY_NOTICES.md           # 第三方架构致谢与开源声明
├── scripts/
│   ├── ci-deep.sh                   # 7 阶段深度 CI（静态/隐私门禁 + Sanitizer + 严签 + 冷启动观测）
│   ├── package-dmg.sh               # Release Universal .dmg 打包、验签与 SHA-256 输出脚本
│   ├── package-release.sh           # 生成 Universal .dmg / .zip 与 build/SHA256SUMS.txt
│   └── sign-local.sh                # Ad-hoc 与 Designated Requirement 本地重签脚本
├── docs/
│   ├── images/                      # README 全态高分截图资源
│   └── *.md                         # 产品规格、技术探针、交互审计与插件架构文档
├── NotchMixer/
│   ├── App/                         # AppDelegate、AppModel 单例音频图、GitHub 在线更新与全局快捷键
│   ├── AudioCore/                   # Core Audio Process Tap 引擎、进程发现与设备拓扑监听
│   ├── MixerDomain/                 # 应用音轨实体、Solo 状态机与按设备偏好持久化模型
│   ├── Diagnostics/                 # 音频状态健康诊断与 Fail-Safe 自愈观察器
│   ├── PluginCore/                  # PluginProtocol、PluginHostStore、PluginEventBus 与 UI 套件
│   ├── Plugins/
│   │   ├── AudioMixer/              # 核心分应用混音插件与 2.5s Now Playing 媒体防抖引擎
│   │   ├── AICoding/                # 多模型本地配额、会话追踪与待确认事件广播
│   │   ├── SystemMonitor/           # Apple Silicon P/E 核、内存、网络去重与 AlDente 级电源遥测
│   │   ├── QuickSwitches/           # 防休眠（AI 守护）、麦克风静音、清洁罩与棘轮触感
│   │   └── SmartCleaner/            # Dry-Run 开发缓存与 .app 残留扫描（安全移入废纸篓）
│   ├── MixerUI/
│   │   ├── MixerSurfaceWindowKit.swift      # 双窗基类与 NSGlassEffectView 液态玻璃外壳绘制
│   │   ├── MixerVisualRefreshCoordinator.swift # 全局唯一 30 Hz 视觉时钟与动画/跟踪互斥暂停
│   │   ├── ControlCenter/           # 独立桌面控制中心窗口、液态玻璃调节工作室与软件更新工作区
│   │   ├── NotchIsland/             # 刘海 120 Hz CADisplayLink 动效、连续圆角与原生 Slider
│   │   ├── MenuBarFallback/         # 无刘海屏与外接屏幕独立菜单栏液态玻璃窗口控制器
│   │   └── Shell/                   # 插件导航胶囊条与统一设置视图
│   └── Resources/                   # Info.plist、Entitlements、Designated Requirements 与图标资产
└── NotchMixerTests/                 # 覆盖音频拓扑、双窗命中测试、动画策略与 5 大插件的测试集
```

---

## 设计文档与开源致谢

- 完整版本更新历史请参阅 [CHANGELOG.md](./CHANGELOG.md)。
- 交互约束、架构决策记录与插件演化文档均归档于 [docs/](./docs/)：
  - [双宿主架构与稳定交互审计](./docs/08-agent-island-interaction-review.md)
  - [刘海与菜单栏双宿主设计评审](./docs/09-v0.4-dual-surface-review.md)
  - [多合一插件岛架构调研与任务规格](./docs/13-all-in-one-plugin-task-spec.md)
- 开源致谢与规范参考请参阅 [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md)：
  - 感谢 **Agent Island**（MIT License）为状态图标呈现形式提供的视觉启发；
  - 感谢 **TokenTracker** 在非干扰窗口呈现上的架构实践思路，以及 macOS 原生开发者社区在灵动刘海交互与 Core Audio Process Tap 上的探索积累。
