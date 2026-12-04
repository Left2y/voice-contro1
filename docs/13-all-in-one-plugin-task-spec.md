# Voice Contro1 2.0 工程任务书：插件化 All-in-One 刘海系统驾驶舱

- 文档编号：`DOC-13`
- 文档状态：立项任务书（待评审执行）
- 日期：2026-11-21
- 基线版本：`Voice Contro1 v0.5.0 (build 26)`
- 核心目标：在不牺牲任何原生交互可靠性与闲置能效的前提下，将 Voice Contro1 升级为**微内核 + 可插拔模块（Plugin-First）**的 macOS 顶部刘海 / 状态栏双形态系统驾驶舱，覆盖 **分应用混音与媒体、AI Coding Token/会话监控、Apple Silicon 性能监控、系统快捷开关、Mole 风格安全清理** 五大能力域。

---

## 1. 技术路线裁决：纯原生 Swift 6 微内核 vs `egoist/mygo`

针对「以原生出发还是采用近期热门的 `egoist/mygo` 框架，保持性能与使用极限流畅」的选型问题，经源码级评估给出如下明确工程结论：

### 1.1 方案对比

| 评估维度 | `egoist/mygo`（Go `purego` + Metal 自绘 / WKWebView） | **本项目选定方案：纯原生 Swift 6 + AppKit/SwiftUI + C++20 微内核** |
|---|---|---|
| **核心优势** | `CGO_ENABLED=0` 跨平台单二进制、体积小；Native UI 用 Metal 直接绘制，窗口静止时自动停掉 DisplayLink（闲置 CPU ~0.002%） | **与 macOS WindowServer、Core Audio、Liquid Glass 零抽象层直连**；完全复用现有 165 项测试与 ASan 验证过的音频图与双窗底座 |
| **刘海输入与穿透可靠性** | 自绘 GPU 控件或 WebView 脱离了 AppKit 原生 `NSSlider` / `NSPopUpButton` 事件跟踪链，在无边框刘海异形窗中极易重现首击吞没、触控板拖出轨道断连、菜单失焦误收起 | 严格保留 [AGENTS.md](../AGENTS.md) 已验证的**前方不透明 Key 内容窗 + 后方永久 `ignoresMouseEvents` 装饰窗 + 原生 `Slider` 唯一输入层** |
| **实时音频混音兼容** | Go 垃圾回收（GC STW）绝对不能进入 Core Audio 实时 `IOProc` 回调，仍需外挂 C++/ObjC 音频层 | 现有 [MixerDSP.cpp](../NotchMixer/AudioCore/MixerDSP/MixerDSP.cpp) 与 [NMAudioChannelEngine.mm](../NotchMixer/AudioCore/TapGraph/NMAudioChannelEngine.mm) 已实现零分配、无锁实时回调 |
| **macOS 26 视觉质感** | 需自行模拟玻璃着色器 | 直接调用系统级 `.glassEffect` Liquid Glass 与连续曲率圆角 |

### 1.2 最终架构拍板
1. **宿主与内置插件 100% 坚持纯原生 Swift 6 + AppKit/SwiftUI + C++20**，绝不引入 Electron / Tauri / WebView 常驻进程，确保面板秒开、触控板零延迟。
2. **深度吸收 `egoist/mygo` 的两大流畅度设计哲学**：
   - **静止即休眠（Zero-Tick When Idle）**：升级现有 [MixerVisualRefreshCoordinator.swift](../NotchMixer/MixerUI/MixerVisualRefreshCoordinator.swift) 为全局帧与采样调度器——面板收起或画面无数据变化时，Display Timer 立即归零，实现媲美 `mygo` 的 `< 0.05%` 闲置 CPU 占用。
   - **双层插件协议（Native + External Sidecar）**：核心五大模块采用**进程内 Swift 原生插件协议**（编译期零序列化开销）；同时预留**进程外 JSON / HTTP 本地桥接插件接口**，可零耦合对接用 Go 编写的工具（如 `yetone/magpie` 本地网关 `127.0.0.1:3425`）或 Shell 工具（如用户已安装的 `mo` CLI）。

---

## 2. 插件化微内核架构设计（Plugin-First Architecture）

为满足「随时新增、启停、排序或彻底删除某个功能模块而不牵一发动全身」的目标，系统拆分为 **不可变宿主微内核（Host Kernel）** 与 **独立自包含插件包（Plugins）**。

### 2.1 目标目录结构

```text
NotchMixer/
├── App/                        # 单实例生命周期、快捷键路由、全局共享容器
├── AudioCore/                  # 底层 Core Audio Process Tap、DSP、设备拓扑（保持纯粹）
├── PluginCore/                 # 【新增】插件微内核
│   ├── IslandPlugin.swift      # 插件协议、槽位描述、权限声明、生命周期枚举
│   ├── PluginRegistry.swift    # 插件注册表、启用/禁用状态、排序持久化、热拔插卸载
│   ├── PluginEventBus.swift    # 跨插件弱耦合事件总线（如 Agent 运行态 -> 自动防休眠）
│   └── PluginScheduler.swift   # 可见性与交互感知的统一采样调度器 + 超时熔断器
├── MixerUI/                    # 双表面宿主壳（NotchIsland + MenuBarFallback）
│   ├── Shell/                  # 【新增】统一顶栏 Tab 切换器、紧凑槽位混排器、统一设置窗
│   ├── NotchIsland/            # 双窗几何控制器、同中轴多档尺寸平滑过渡
│   └── MenuBarFallback/        # 状态栏双窗控制器（与刘海共用同一套插件视图）
└── Plugins/                    # 【新增】所有业务功能均以独立插件目录存在，互不直接引用
    ├── AudioMixer/             # P0：分应用音量混音 + Solo + Now Playing 媒体卡片
    ├── AICoding/               # P0：Magpie/本地双模 Token 账单、配额同心环与会话跳转
    ├── SystemMonitor/          # P0：ftop 风格 P/E 核、内存压力、折叠进程榜、外设电量
    ├── QuickSwitches/          # P0：防休眠联动、麦克风静音、桌面整洁、Shortcuts 磁贴
    └── SmartCleaner/           # P1：Mole 风格白名单缓存瘦身、拖拽卸载残留至废纸篓
```

> **增删模块规则**：未来要删掉任何一个模块，只需在 `PluginRegistry.builtInPlugins` 数组中注释一行注册代码（或用户在设置中关闭该插件开关），编译与运行时零残留，其他模块不受任何影响。

### 2.2 核心插件契约（`IslandPlugin` Protocol）

每个插件必须实现统一协议，只通过标准槽位向宿主暴露能力：

```swift
@MainActor
protocol IslandPlugin: AnyObject, Identifiable {
    /// 稳定唯一标识，如 "plugin.audio-mixer"、"plugin.ai-coding"
    var id: String { get }
    var metadata: PluginMetadata { get } // 名称、SF Symbol 图标、版本、所需权限说明、默认启用状态

    /// 展开面板规格：声明该 Tab 所需的预设内容宽度与高度策略（支持按条目分档并在单次展示内冻结）
    var panelLayoutSpec: PluginPanelLayoutSpec? { get }

    /// 生命周期钩子：disabled 状态下严禁持有任何 Timer、FileDescriptor、Mach Port 或后台 Task
    func onEnable(context: PluginContext)
    func onDisable()
    func onSurfaceVisibilityChanged(isVisible: Bool, isSelectedTab: Bool)
    func onInteractionSuspensionChanged(isSuspended: Bool)

    /// 四大可选 UI 挂载槽位
    func makeCompactLeadingView() -> AnyView?   // 收起态刘海左侧微件（如像素波形、专辑小封面）
    func makeCompactTrailingView() -> AnyView?  // 收起态刘海右侧微件（如 AI 同心配额环、等待呼吸点、微型网速）
    func makePanelTabView() -> AnyView?         // 展开态主页面内容
    func makeSettingsView() -> AnyView?         // 插件专属设置子页
}
```

### 2.3 插件化性能与交互四大硬约束
1. **关闭即零驻留（True Zero-Cost Disable）**：插件在设置中被用户关闭时，宿主调用 `onDisable()`，立即注销其所有采样任务、文件监听与缓存对象，不允许“仅隐藏 UI 但后台照常轮询”。
2. **后台 Tab 休眠，前台 Tab 按需唤醒**：即使插件处于启用状态，只要展开面板未停留在它的 Tab 上，其重度视图采样（如 1Hz 进程表扫描、目录体积计算）必须暂停；仅保留极轻量的收起态槽位摘要（若用户勾选了该插件的收起态微件）。
3. **交互期全局静默礼让**：沿用并升级 `MixerInteractionRefreshGate`——只要用户在音频页拖动任一原生 `Slider`、打开任一 `NSMenu`，或窗口正处于 0.24s 开合/切页几何过渡动画中，**全部插件的后台数据发布统一挂起**，保证主线程 100% 服务于触控板手势与窗口动画。
4. **单插件故障隔离与超时熔断**：借鉴 `BrimDeck` 与 `tw93/Mole` 的超时预算设计，每个插件的异步探测任务均设硬超时（快速状态 2s、配额请求 5s、磁盘扫描 15s）；超时或异常只在该插件卡片内显示可重试降级态，绝不阻塞主线程或连累音频引擎。

---

## 3. 五大内置插件功能与技术规格详述

### 3.1 `AudioMixerPlugin` —— 分应用混音与媒体中心（核心护城河）
在完整保留 v0.5.0 现有分应用音量、静音、收藏置顶、忽略恢复、按输出设备记忆与逐路像素波形的基础上，补齐高频效率闭环：
- **单应用一键 Solo（独奏）与恢复**：点击某应用 Solo 按钮临时静音其余受控通道，再次点击或收起恢复原精确比例，不污染长期持久化音量。
- **Now Playing 紧凑媒体栏**：在音频列表上方集成当前系统播放媒体卡片（应用角标、封面缩略图、曲名、上一曲 / 播放暂停 / 下一曲），无活跃媒体时自动折叠不占高度。
- **跨插件能力暴露**：向 `PluginEventBus` 暴露轻量短暂压低背景音（1.5s Ducking）能力，供 AI 插件在长任务完成时按需调用（默认关闭，用户可选开启）。

### 3.2 `AICodingPlugin` —— Token 精算与多 Agent 会话监控（参考 `yetone/magpie` + `TokenTracker`）
深度吸收 **`yetone/magpie`** 的多维 Token 核算模型与 **`TokenTracker` / `CodeIsland`** 的刘海轻量交互：

1. **双引擎无感数据源（Magpie 优先 + 原生直读兜底）**
   - **模式 A：Magpie 本地网关无缝联动**：自动探测本机是否运行 `yetone/magpie`（默认 `127.0.0.1:3425` 或 `~/.config/magpie`）。若存在，直接读取其标准 `/v1/magpie/quotas` 与 `/v1/magpie/usage` 数据流，零配置获得 Magpie 管理的全部 Provider 余额、多账号故障转移组与全平台 Agent 统计。
   - **模式 B：原生零依赖本地解析器**：未安装 Magpie 时，只读扫描本机已安装的 **Claude Code、OpenAI Codex、Cursor、Antigravity** 本地会话文件（`~/.claude/projects/*/*.jsonl`、`~/.codex/sessions/` 等）与本地已有登录态配额窗口，外加用户可选填入的 API Key 余额查询（OpenRouter / DeepSeek / Kimi）。
2. **对齐 `magpie` 的专业级 Token 与成本核算**
   - **五维 Token 拆分**：明确区分 `Input`、`Output`、**`Cache Read（缓存命中读取）`**、**`Cache Write（缓存创建）`** 与 **`Reasoning（推理思考 Token）`**，显著标出 **Cache Hit Rate（缓存命中率 %）**。
   - **单会话上下文水位（Context Fill %）**：实时展示活跃会话当前上下文窗口占满比例（如 `142k / 200k · 71%`）及是否在执行上下文压缩（`Compacting`）。
   - **防失真过滤**：严格识别并剔除跨工具历史迁移产生的 `<synthetic>` 标记记录，防止历史重放被重复计入今日 Token 与估算账单；支持按内置模型价目表（USD / CNY）及用户自定义单价估算当日 / 7 日消耗。
3. **收起态微件与活跃会话一键跳转**
   - **收起态同心配额环 + 等待确认呼吸灯**：支持 1–3 层微型同心圆环展示核心工具 5h 窗口 / 周配额进度；当任意后台 Agent 处于“等待用户审批命令或回答问题”时，点亮琥珀色呼吸圆点（若用户当前已聚焦在该终端窗口则智能静默）。
   - **会话列表一键唤起**：按最近活跃列出各 Agent 会话标题、分支名、耗时与本轮费用，单击卡片直接定位激活对应的 **Terminal / iTerm2 / Ghostty / Warp / Cursor / VS Code / T3 Code** 窗口。

### 3.3 `SystemMonitorPlugin` —— Apple Silicon 性能与外设遥测（参考 `Nongfsq/ftop` + `Mole status`）
复刻你在截图中看中的双栏高密度工业美学，针对 Apple Silicon 做极致低开销实现：

1. **左栏：核心硬件实时仪表（纯 SwiftUI `Canvas` 绘制，零命中层级干扰）**
   - **CPU & GPU**：总占用圆环 + **Apple Silicon P-Core / E-Core 按簇分组动态缓动柱状图**（Mach `host_processor_info` 差值计算）+ GPU 占用率。
   - **内存压力分段条**：展示 `Used / Total GB`、**系统级 Memory Pressure（绿 / 黄 / 红）**、Compressed（压缩内存）与 Swap 用量。
   - **去重实时网速与流量**：借鉴 `tw93/Mole` 的路由接口判别逻辑——当默认路由走 TUN/VPN 隧道时自动去重物理承载网卡计数，避免流量翻倍误报；展示实时上下行速率与当日累计流量。
   - **整机功耗与电池健康**：通过 `IOKit` `AppleSmartBattery` 公开接口无特权读取 **实时整机瓦数（W）**、1 分钟功率曲线、充放电状态与循环健康度。
   - **可选进阶传感器**：封装独立的非特权 `IOReport` / AppleSMC 读取器获取芯片温度与分项瓦数，硬件或系统不支持时显示为不可用，绝不伪造 `0°C`。
2. **右栏：折叠 Helper 的逻辑应用进程榜 + 外设电量**
   - **宿主进程折叠**：抽取并升级 [HALAudioProcessDiscovery.swift](../NotchMixer/AudioCore/ProcessDiscovery/HALAudioProcessDiscovery.swift) 中的父进程链归因器为公共服务 `HostApplicationResolver`，将浏览器/Electron/IDE 的数十个子进程折叠进单一宿主应用行，支持 `CPU / 内存` 排序切换、**排名迟滞防抖**、只读僵尸进程计数提示（参考 `Mole`），以及右键 **Quit / Force Quit**（仅限当前用户进程）。
   - **无线外设电量条**：展示 AirPods（左 / 右 / 盒）、Magic Keyboard / Trackpad / Mouse 及 BLE 外设电量环，低电预警变色。

### 3.4 `QuickSwitchPlugin` —— 高频系统控制磁贴（参考 `One Switch`）
提供精简、零废话的 `2×4` 可排序胶囊开关网格（可独立作为 Tab，也可折叠嵌于快捷页）：
1. **防休眠（Keep Awake）**：支持 `30m / 1h / 无限` 手动档位 + **「当有活跃 AI Agent 正在执行任务时自动防休眠」** 联动模式（基于 `IOPMAssertion`，进程退出自动释放锁）。
2. **全局麦克风静音**：一键切断/恢复系统默认输入设备音量，收起态同步显示橙色禁麦保护点。
3. **隐藏桌面图标**：一键显隐桌面杂乱文件，录屏/投屏利器。
4. **Finder 显示隐藏文件**：一键切换隐藏点文件可见性。
5. **系统深色 / 浅色外观切换**。
6. **屏幕与键盘清洁模式**：弹出 30 秒全黑防误触遮罩，方便擦拭屏幕与键盘。
7. **低电量模式状态指示与系统电池页直达**。
8. **macOS 快捷指令（Shortcuts）槽位**：允许绑定 1–3 个用户自建 Shortcut 一键执行，承接一切个性化长尾自动化需求。

### 3.5 `SmartCleanerPlugin` —— 安全垃圾清理与卸载（Clean-Room 参考 `tw93/Mole`）
> **开源合规说明**：`tw93/Mole` 采用 GPL-3.0 协议。本插件 **100% 使用 Swift 6 从零独立编写（Clean-Room Implementation）**，绝不拷贝 Mole 源码；同时支持可选识别用户本机已安装的 `mo` CLI（如一键在终端拉起深度交互分析）。

全面吸收 `Mole` 的工程安全哲学，彻底摒弃传统“流氓清理管家”套路：
1. **红线禁令**：**坚决不做「一键释放内存（RAM Purge）」**、不做无预览的全盘盲扫、不请求 root 常驻守护进程、不在未进入该插件时触碰敏感目录。
2. **四大安全清理能力**：
   - **磁盘水位与废纸篓胶囊**：实时展示内置卷剩余空间与 `~/.Trash` 体积（遵循 Mole 边界，不擅自清空外置挂载卷 `/Volumes/*/.Trashes`），支持一键确认清空。
   - **开发者缓存与构建产物瘦身（对标 `mo clean` 开发项 + `mo purge`）**：
     - 定点扫描已知安全的开发缓存白名单：`Xcode DerivedData`、旧版 iOS Simulator 缓存、`Homebrew` 下载缓存、`npm / pnpm / Yarn` 缓存、`pip / uv` 缓存、`Cargo / Gradle` 构建缓存及超期应用日志；
     - **进程忙碌锁跳过（Busy-Process Guard）**：清理前自动检查 `xcodebuild`、`pnpm`、`cargo`、`brew` 等关联进程是否正在运行，运行中则自动标记为 `跳过（正在使用）`，绝不破坏正在进行的编译！
   - **拖拽 `.app` 精准关联卸载（对标 `mo uninstall` 分级策略）**：
     - 支持将应用拖入面板或从已安装列表选择，按 Bundle ID 定位关联文件并严格分为两档：
       - **安全缓存与状态残留（默认勾选）**：`~/Library/Caches`、`Saved Application State`、日志与孤立容器；
       - **个人数据与偏好配置（默认不勾选，参考 Mole `Personal data kept`）**：`Application Support`、`Preferences` plist，用户可按需手动展开勾选；
     - **共享保护与废纸篓路由**：若检测到同名系列其他副本仍在用共享目录则跳过；所有确认移除的 `.app` 与关联目录 **一律通过 `FileManager.trashItem` 移入系统废纸篓**（支持原位还原，绝不静默物理直删）；若发现 `~/.claude` / `~/.codex` / Shell 配置中有残留引用，仅提示文件路径与行号，绝不擅自改写用户配置文件。
   - **超时预算、白名单熔断与操作审计日志**：
     - 每个目录扫描均带 `5s–15s` 超时取消预算，防止网络盘/iCloud 挂起卡死界面；
     - 支持用户自定义保护路径白名单；白名单配置文件若读取异常则直接中止清理（Fail-Safe Stop）；
     - 每次清理与卸载记录写入本机可查看的轻量 JSON 操作历史，有据可查。

---

## 4. 窗口几何与丝滑度保障规范（防回归刚性设计）

引入多插件 Tab 后，窗口尺寸和帧率管理按以下规则执行：
1. **两档标准宽度 + 按页高度冻结**：
   - 紧凑单栏类插件（`AudioMixer`、`QuickSwitches`）：保持现有验证过的 `468pt` 内容宽度；
   - 双栏仪表盘类插件（`AICoding`、`SystemMonitor`、`SmartCleaner`）：使用 `600pt` 双栏内容宽度；
   - 用户点击顶栏切换 Tab 时，通过现有的 `MixerSurfaceTransitionCoordinator` 驱动 `contentWindow` 与 `chromeWindow` 在同一 `0.24s` `NSAnimationContext` 中沿**实测物理刘海中心对称过渡**（整点网格与奇偶宽度对齐规则完全不变）；
   - **一旦进入某 Tab 稳定态，直至下一次切页或收起前，窗口尺寸严格冻结**，内部列表增减全部走内部 `ScrollView` 更新。
2. **紧凑态（Collapsed Notch）槽位防拥挤策略**：
   - 物理刘海左右两侧空间有限，规定左右各最多展示 **1 个主微件**（例如：左 = 音频像素波形，右 = AI 同心配额环 + 异常状态点），在设置中由用户自由指定由哪个已启用插件占据左/右槽位，拒绝把菜单栏挤成跑马灯。
3. **性能量化 SLA（Release 安装包实测门禁）**：
   - 面板收起且无音频/Agent 动画时，进程闲置 CPU **`≤ 0.1%`**，纯视觉帧发布 **`0 fps`**；
   - 5 个插件全部启用时，后台常驻物理内存（Footprint）控制在 **`≤ 85 MB`**；
   - 点击刘海 / 状态栏到过渡启动延迟 **`P95 ≤ 16 ms`**，Tab 切换单次主线程工作 **`P95 ≤ 6 ms`**，连续 100 次开合与切页无 `> 33 ms` 主线程卡顿。

---

## 5. 分阶段研发路线图与任务拆解（WBS）

整个工程拆分为 **5 个可独立交付、每阶段均可打包实机回退的里程碑**（总净开发周期约 **3.5–4.5 周**）：

| 阶段 | 任务 ID | 任务名称 | 核心交付内容与依赖 | 完成定义（DoD） |
|---|---|---|---|---|
| **Phase 0**<br>插件微内核与多页壳<br>*(3–4 天)* | `PLG-01` | 定义 `IslandPlugin` 与 `PluginRegistry` | 建立协议、槽位模型、启停持久化、生命周期状态机與 `PluginEventBus` | 单元测试证明禁用插件后 0 活跃监听器与 0 定时任务 |
| | `PLG-02` | 公共宿主归因服务抽取 | 将现有音频进程父链归因提炼为通用 `HostApplicationResolver` + 共享 `AppIconCache` | 原音频进程归因测试 100% 通过，可供性能监控复用 |
| | `PLG-03` | 双表面顶栏 Tab 容器与同中轴变宽动画 | 为刘海与状态栏接入统一图标 Tab 栏、多档尺寸预设、切页过渡暂停与设置入口 | `468pt ↔ 600pt` 切换保持物理刘海中心 `0.0pt` 偏移，圆角穿透测试通过 |
| | `PLG-04` | 原音频模块无损插件化迁移 | 将现有混音列表包装为首个 `AudioMixerPlugin` 注册入核 | 现有全部 165 项单元/窗口/ASan 回归与双路 `Slider` + 设备菜单门禁零退化 |
| **Phase 1**<br>音频增强与系统开关<br>*(3–4 天)* | `AUD-06` | 单路 Solo 独奏与 Now Playing 卡片 | 实现临时 Solo 状态往返恢复 + 顶部紧凑当前播放控制条 | Solo 100 轮往返不污染持久化音量；无媒体播放时自动折叠 |
| | `SWI-01` | `QuickSwitchPlugin` 8 大系统开关 | 实现防休眠（`IOPMAssertion`）、全局麦克风静音、隐藏桌面图标、隐藏文件、深浅色、擦屏锁、Shortcuts 调用 | 每个开关状态实时双向同步，异常退出不残留系统副作用 |
| **Phase 2**<br>AI Token 与会话监控<br>*(4–5 天)* | `AIC-01` | Magpie 网关适配与本地 JSONL 解析器 | 实现 `127.0.0.1:3425` 自动探测对接 + Claude Code / Codex / Cursor / Antigravity 本地只读解析 | 准确拆分 Input/Output/Cache Read/Cache Write/Reasoning 与命中率，过滤 `<synthetic>` |
| | `AIC-02` | 配额窗口计算与费用估算引擎 | 5h/周滑动窗口剩余比例、重置倒计时、内置模型单价表与自定义单价计算 | 读不到数据时诚实展示“未连接”，绝不编造数值 |
| | `AIC-03` | 收起态同心配额环、会话页与跨插件联动 | 绘制 1–3 层同心环与等待呼吸点；单击会话跳回对应终端/IDE；接通「活跃会话自动防休眠」事件 | 切到其他 Tab 时停止重度列表刷新；终端跳转准确激活目标窗口 |
| **Phase 3**<br>ftop 级性能监控<br>*(4–5 天)* | `MON-01` | Mach / IOKit 零权限硬件采集器 | P/E 核分组使用率、Memory Pressure + Swap、Tunnel 去重网速与当日流量、`AppleSmartBattery` 整机瓦数 | 面板隐藏时采样完全停止；所有 Canvas 图表 `.allowsHitTesting(false)` |
| | `MON-02` | 折叠 Helper 进程的 Top 应用榜与外设电量 | 按宿主 App 聚合 CPU/内存占用、迟滞防抖排序、僵尸进程只读标记、Quit/Force Quit、AirPods/键鼠电量 | 两个接近进程不反复跳位；右键退出仅作用于当前用户进程 |
| | `MON-03` | 可选 Apple Silicon 传感器扩展 | 隔离封装 `IOReport` / SMC 温度与分项瓦数读取及超时熔断 | 不支持机型自动优雅隐藏，无崩溃、无特权 helper 依赖 |
| **Phase 4**<br>Mole 风格安全清理<br>*(4–5 天)* | `CLN-01` | 超时受控的 Dry-Run 扫描与忙碌锁引擎 | 实现带超时预算的目录体积扫描、进程忙碌检测（Xcode/pnpm/cargo 等）与白名单校验熔断 | 慢速目录超时自动跳过不卡 UI；白名单异常立即终止清理 |
| | `CLN-02` | 开发者缓存瘦身与废纸篓胶囊 | 内置 Xcode DerivedData / Homebrew / npm / pnpm / uv / Cargo 白名单清理卡片与 `~/.Trash` 清空 | 先预览明细与释放空间，确认后执行并写入本机操作审计日志 |
| | `CLN-03` | 拖拽 `.app` 分级预览卸载（Trash 路由） | 拖入或选择应用后区分「缓存残留（默认勾）」与「个人数据（默认留）」，确认后统一移入系统废纸篓 | 100% 走系统废纸篓可原位恢复；共享数据与外部配置文件不被误删 |

---

## 6. 交付与验收硬门禁（每个阶段通用）

1. **自动化门禁全绿**：Swift 6 严格并发零警告构建、全量单元测试、窗口命中与圆角穿透测试、AddressSanitizer 内存检测、Xcode 静态分析、Universal Release (`arm64 + x86_64`) 与稳定 Designated Requirement 签名验证全部通过。
2. **输入不回归铁律**：在启用全部 5 个插件、来回切换全部 Tab 后，回到音频页必须再次通过 [AGENTS.md](../AGENTS.md) 全部 10 项真实界面门禁（其他应用聚焦时首击展开、两路滑杆真实触控板连续拖动不串线、输出设备菜单首击可开可选、透明圆角点击穿透、无刘海屏自动走状态栏面板）。
3. **模块可拆卸验证**：单独在设置中关闭任一插件（或在编译期移除任一插件注册），应用功能完整、无悬挂引用、对应后台采样与内存占用彻底归零。
