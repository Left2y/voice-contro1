# Voice Contro1 下一代产品调研：All-in-One 刘海系统控制中心（做与不做决策报告）

- 文档状态：产品战略与功能边界评审
- 日期：2026-11-21
- 基线版本：`Voice Contro1 v0.5.0 (build 26)`
- 核心命题：从已验证的「分应用音量混音器」出发，向「系统设置、性能监控、软件清理、AI Coding 监控」演进时，如何吸收开源/闭源灵动岛项目的精华，同时避开功能臃肿、高耗电、高危权限与输入回归陷阱。

---

## 0. 一页纸高管结论（供快速拍板）

### 0.1 核心战略判断：不做「玩具百宝箱」，做「macOS 开发者与效率用户的系统驾驶舱（System Cockpit）」

通过对 **20+ 款开源与商业闭源项目**（含你提供的 `fly-island`、`BrimDeck` 及附图溯源的 `ftop`）的深度拆解，当前桌面端“灵动岛”赛道呈现明显的两极分化：

1. **大杂烩路线（如 NotchNook、ComfyNotch、fly-island 全开模式）**：把音乐、歌词、文件架、日历、便签、摄像头镜子、IM 聊天消息、AI 对话框全塞进顶部。短期演示很炫，长期日用却因 **耗电高（Activity Monitor 频繁唤醒大核）、权限索取过多（辅助功能+录屏+全盘访问）、交互焦点打架** 被大量硬核用户卸载。
2. **极简/单点路线（如 Alcove、MediaMate、CodexBar、ftop、Stats）**：体验克制丝滑、闲置零开销，但用户不得不在状态栏同时挂 5 个软件（音量 + AI 额度 + 性能监控 + 防休眠开关 + 清理），把刘海右侧菜单栏挤爆（甚至被刘海本身吞掉图标）。

**我们的破局点非常清晰**：
- **唯一拥有硬核护城河的入口**：市面上几乎所有刘海软件的“音频”页都只是系统切歌 + 总音量条，**只有 Voice Contro1 已经跑通了零驱动、事务级回退、多路独立调音的 Core Audio Process Tap 引擎与双窗零穿透输入架构**。
- **高协同人群画像重合**：你提出的五大方向（分应用调音 + AI Coding 监控 + 性能监控 + 快捷系统开关 + 精准清理）天然服务于同一群核心用户——**重度 Mac 创作者与 AI 时代的开发者**（一边挂着会议和音乐，一边跑多个 Claude Code / Codex / Cursor 会话，同时关心内存压力、整机功耗、防休眠和 Xcode/包管理器缓存膨胀）。
- **架构铁律延续**：采用 **「单宿主多 Tab 模块化（Opt-in Tabs）+ 按需采样（不可见即 0% CPU）+ 渐进式权限（不开模块绝不弹窗要权限）」**。同时保留我们已经做好的「物理刘海 + 状态栏面板」双形态同构，让 Mac mini / Studio 和外接显示器用户获得完全一致的 All-in-One 体验。

### 0.2 五大领域红绿灯总表（一眼看懂做什么、砍什么）

| 模块领域 | ✅ 强烈建议做（高协同 · 高频 · 低风险） | ⚠️ 克制改造后再做（需严控边界） | ❌ 坚决不做（伪需求 · 高耗电 · 权限泥潭） |
|---|---|---|---|
| **1. 音频与媒体**<br>*(现有王牌底座)* | 分应用独立音量/静音/Solo、输出设备切换、Now Playing 播放控制卡片、紧凑音量/亮度 HUD 替换 | AirPods / 蓝牙耳机连接态与分耳电量联动展示 | 桌面常驻滚动卡拉 OK 歌词、10 段复杂 EQ / AU 插件宿主、浏览器标签页注入破解 |
| **2. AI Coding 监控**<br>*(最强增长引擎)* | 收起态 Agent 状态点/同心额度环、Claude/Codex/Cursor/Antigravity 5h与周配额+重置倒计时、本地 Token 账单、Hook 驱动的等待确认提醒与一键跳回终端/IDE | 岛内直接点击 `Allow / Deny` 审批工具调用（仅对用户主动安装 Hook 的 CLI 开启） | 在刘海里做 AI 聊天输入框/Prompt 编辑器、安装本地 HTTPS 证书抓包读取额度、手机/手表/ESP32 伴侣端 |
| **3. 性能数据监控**<br>*(致敬 ftop/BrimDeck)* | Apple Silicon P/E 核柱状图、内存压力（绿/黄/红）+ Swap、实时网速+当日流量、整机充放电瓦数与电池健康、**折叠 Helper 进程的 Top 应用榜** + 一键退出进程、外设电量 | 芯片核心温度与分项 CPU/GPU 瓦数（基于 `IOReport`/SMC 用户态读取，需做系统升级容错降级） | 全天候后台历史折线数据库、安装 root 特权守护进程或 `setuid` 提权工具 |
| **4. 系统设置管理**<br>*(致敬 One Switch)* | 防休眠（Caffeine，支持「AI Agent 运行时自动防休眠」联动！）、全局麦克风静音、隐藏桌面图标、显示隐藏文件、深浅色切换、屏幕清洁锁屏 | 挂载并一键触发用户自定义的 **macOS 快捷指令（Shortcuts）** | 重做系统控制中心已有的 Wi-Fi 选网/多屏排列、内置自定义脚本编辑器、背单词/电台等杂项 |
| **5. 软件清理维护**<br>*(最需克制的深水区)* | 废纸篓体积监控与超标一键清空、磁盘可用空间告警 | **拖拽 `.app` 上岛精准预览并移入废纸篓卸载关联残留**（Pearcleaner 模式）、**开发者白名单缓存定点瘦身**（Xcode DerivedData / Homebrew / pnpm / uv / Cargo） | ❌ **一键清理内存（RAM Purge 智商税）**、全盘“一键深度垃圾扫描”、杀毒/实时后台监控、触碰 SIP 或系统级 LaunchDaemons |
| **6. 其他灵动岛常见项** | 跨桌面拖拽 **文件中转槽（File Shelf，仅存文件引用）** | 轻量最近剪贴板（必须自动过滤密码管理器 `ConcealedType`） | 微信/QQ/邮件消息上岛、划词翻译、待办笔记日历、前置摄像头照镜子、接管 `Cmd+Tab` |

---

## 1. 两个指定参考项目与附图深度拆解

### 1.1 你上传的截图溯源：BrimDeck × ftop 的跨平台闭环
你上传的截图是 **[MoFeng2223/BrimDeck](https://github.com/MoFeng2223/BrimDeck)**（Windows 11 原生 C#/WPF 灵动岛，Apache-2.0）展开后的第 3 个标签页「系统监控」（可从进程列表中的 Windows 内核进程 `Memory Compression` 与小程序进程 `WeChatAppEx` 确认）。

但最有意思的血统关系是：**BrimDeck 的系统监控页直接改编自 macOS 原生开源项目 [`Nongfsq/ftop`](https://github.com/Nongfsq/ftop)（MIT 许可证，专为 Apple Silicon 设计）！**

#### BrimDeck 的产品结构精华（为什么它显得克制又顺手）
1. **顶部五栏清晰分区**：左上角固定 5 个图标切换页（`AI 用量` / `音乐` / `系统监控` / `剪贴板与文件中转` / `设备电量`），不需要的页面可在设置中关闭或重排；右上角单齿轮进设置。
2. **开箱即用的零配置 AI 配额页**：
   - 自动扫描本机已登录的 **Claude Code、Codex、Cursor、Antigravity、Kimi Code、OpenCode、DeepSeek** 等 20+ 工具的本地会话/配置，不强制用户手填 API Key；
   - 收起态支持**单环或最多三层同心配额环**（例如外环 5 小时窗口、内环周限额），达到 70%（预警）或 90%（告警）时在收起态短暂弹出 5 秒提醒；
   - 底部汇总今日与近 7 日 Token 用量，并优先拉取模型官方渠道单价做费用参考；**读不到数据时如实显示“未连接”，绝不编造假数字**。
3. **严格的按需采样与故障熔断**：
   - 未勾选展示的读数、或面板收起时不需要的读数**完全不发起系统查询**；
   - 若某传感器读取引发卡顿，下次启动自动熔断跳过该项并允许用户手动重开——这和我们 Voice Contro1「失败优先回退原声、不循环抢占设备」的工程哲学高度一致。

#### `Nongfsq/ftop` 的 macOS 原生设计精髓
1. **将 Helper 进程折叠进宿主应用**：macOS 上 Chrome、Safari、Cursor、微信会派生大量 Renderer / GPU / Plugin 子进程，传统监控器（包括系统活动监视器默认视图）列出一堆看不懂的 Helper。`ftop` 将子进程折叠进宿主 App 并以**整机总算力 100%** 为分母（而非单核 100% 导致出现 `640%`），普通用户一眼能看懂是谁吃掉了机器资源——**而这套进程父子归因与图标缓存逻辑，我们在 [HALAudioProcessDiscovery.swift](../NotchMixer/AudioCore/ProcessDiscovery/HALAudioProcessDiscovery.swift) 和 [AppIconView.swift](../NotchMixer/MixerUI/MenuBarFallback/AppIconView.swift) 里已经现成实现了 80%！**
2. **排序防抖与视觉呼吸感**：两个进程占用率相差 1% 交替变化时**不频繁互换位置**（迟滞阻尼），彻底避免用户准备点击某个进程时行突然跳走。
3. **不可见即静默**：窗口隐藏或被完全遮挡时停止除状态栏读数外的一切后台采样。

### 1.2 `island.flyliu.org`（[`flyl1u/fly-island`](https://github.com/flyl1u/fly-island)）拆解
- **技术栈与定位**：基于 **Tauri 2 + React 19 + Rust** 的 Windows 灵动岛（GPL-3.0）。提供网页版交互式 Demo（即 `island.flyliu.org`）。
- **核心功能包**：① 微信/QQ/IMAP 邮件消息弹窗上岛；② Claude Code / Codex 多会话实时状态灯 + 岛内直接审批工具权限 + 额度环；③ 音乐与同步歌词；④ 待办/每日笔记/日历计时；⑤ 剪贴板历史；⑥ 文件中转站；⑦ 快捷翻译。
- **值得我们学习的工程细节（AI Agent 监控部分）**：
  - 明确指出**不能靠检测 `claude` / `codex` 进程存活或 CPU 占用判断 Agent 状态**（因为 CLI 闲置等待用户输入时进程依然存活）。
  - 采用 **Lifecycle Hooks + 本地 Transcript JSONL 双轨机制**：通过一键写入 `~/.claude/settings.json` 与 `~/.codex/config.toml` 的轻量异步 Hook 更新标记文件，区分 `running`（蓝灯）、`waiting`（等待审批或提问）、`compacting`（正在压缩上下文）、`completed`（绿灯）和超过 10 分钟无心跳的 `stale/failed`（黄灯）；会话标题则直接只读解析最近 2 小时的 `~/.claude/projects/*/*.jsonl` 与 `~/.codex/sessions/`。
- **绝对不能照搬的坑**：
  - **Web 技术栈（Tauri/Electron）不适合做 macOS 刘海原生输入面板**：WebView2/WKWebView 的内存底噪、透明圆角点击穿透、多屏 DPI 与系统级 `Slider` / `NSMenu` 首击响应在 macOS 上远不如我们现有的纯原生 AppKit + SwiftUI 双窗架构。
  - **IM 消息（微信/QQ/邮件）与翻译、待办严重稀释产品定位**：在 macOS 上读取微信/QQ 消息内容要么依赖脆弱的通知中心监听，要么触碰辅助功能隐私红线，维护成本极高且与“系统控制面板”心智割裂。

---

## 2. 全景竞品矩阵（开源 vs 闭源商业）

我们将目前主流的 **16 款代表性项目** 按赛道横向拉通对比：

### 2.1 综合刘海与灵动岛阵营

| 产品 / 仓库 | 平台 & 性质 | 核心功能组合 | 核心优势（值得学） | 核心短板 / 社区高频槽点（必须避） |
|---|---|---|---|---|
| **NotchNook**<br>*(lo.cafe)* | macOS · 闭源商业 ($25) | 媒体播放、文件暂存架 (Tray)、日历/快捷指令小组件、前置摄像头镜子、HUD | 商业化最成熟，定义了 `Nook（看板）+ Tray（文件架）` 双主轴布局 | Reddit/HN 高频吐槽**耗电大、悬停动画拉高 WindowServer/CPU**、价格偏贵、无硬核开发者/混音能力 |
| **Alcove**<br>*(Henrik Ruscon)* | macOS · 闭源商业 ($16.99) | Now Playing、系统音量/亮度/充电 HUD、锁定屏幕/通知 Live Activity | **果味动效与克制感天花板**，与物理刘海融合最自然，几乎无学习成本 | 功能极简，不提供分应用调音、文件架、硬件监控或 AI 状态 |
| **DynamicLake Pro** / **Droppy** (`getdroppy.app`) | macOS · 闭源商业（Droppy 早期开源） | 文件架 + 跟随光标的 Floating Basket、媒体/HUD、剪贴板、模块化扩展 (Droplets) | **模块化插件开关（Droplets）**思路清晰，拖拽交互打磨深入 | 功能全开后界面层级变深，同样缺乏底层分应用混音与 AI 开发监控 |
| **MediaMate** | macOS · 闭源商业 ($6.99) | 专职替换系统音量、亮度、键盘背光 HUD + AirPods 连接动效 | 极轻量，精准解决 macOS 原生中央灰色大方块遮挡视线痛点 | 单点美化工具，无展开控制面板 |
| **Boring.Notch** (`TheBoredTeam/boring.notch`) | macOS · 开源 (GPL-3.0, 11k+⭐) | 音乐律动、日历、文件架 (含 AirDrop)、电池/HUD | 社区热度最高的开源刘海，验证了“音乐 + 文件架”的大众需求 | 单透明大窗口承载手势，不适合多路连续拖动控件；GPL 传染性协议不可抄代码 |
| **Atoll** (`Ebullioscopic/Atoll`) | macOS · 开源 (GPL-3.0) | 媒体、Live Activities、CPU/GPU/RAM 概览、剪贴板、取色器 | 较早尝试把基础系统监控卡片塞进 macOS 刘海 | 模块间缺乏深度联动，GPL-3.0 协议限制商业闭源演化 |
| **ComfyNotch** (`AryanRogye/ComfyNotch`) | macOS · 开源 | 音乐、便签、摄像头预览、剪贴板、文件盘、**内置 AI 聊天窗** | 尝试了 Metal 动画与多小组件 | **典型反面教材**：在刘海小弹窗里塞笔记编辑器和 AI 聊天框，焦点易丢失、打字极别扭 |
| **Peninsula** (`Celve/Peninsula`) | macOS · 开源 | 替代 `Cmd+Tab` 窗口切换器、应用通知聚合、文件托盘 | 探索了刘海内的多窗口搜索切换 | 被迫索取 **Accessibility + 录屏权限**，与系统快捷键习惯强冲突 |
| **BrimDeck** (`MoFeng2223/BrimDeck`) | Windows · 开源 (Apache-2.0) | **AI 编程配额与账单**、音乐歌词、**ftop 风格系统监控**、剪贴板/文件中转、外设电量 | **目前功能组合最契合开发者画像的标杆**；收起态同心配额环与按需采样极佳 | 仅支持 Windows；音乐页只有播放控制没有分应用混音；无系统快捷开关与清理 |
| **fly-island** (`flyl1u/fly-island`) | Windows · 开源 (GPL-3.0) | 微信/QQ/邮件提醒、**AI Agent 状态与岛内审批**、音乐歌词、待办、剪贴板、文件架、翻译 | AI Agent 生命周期 Hook 与在线交互预览页做得非常直观 | 功能边界过度发散（IM/邮件/待办/翻译），Tauri 跨端层在 macOS 刘海场景不占优 |

### 2.2 垂直赛道单品标杆（AI 监控 / 硬件监控 / 系统开关 / 清理）

| 垂直领域 | 代表项目 | 核心机制与借鉴价值 |
|---|---|---|
| **AI Coding 会话与配额** | **CodeIsland** (`wxtsky/CodeIsland`, MIT)<br>**CodexBar** (`steipete/CodexBar`, MIT)<br>**TokenTracker** (`xiufengsun/TokenTracker`) | • **CodeIsland** 验证了 macOS 刘海监听 30+ AI CLI（Claude Code / Codex / Cursor / Gemini CLI / OpenCode）的一键跳回对应终端 Tab 与岛内审批闭环；<br>• **CodexBar** 验证了零密码输入、直接复用本机 OAuth / Keychain / CLI 日志聚合 5h 窗口与周限额倒计时的极高留存率。 |
| **Apple Silicon 性能监控** | **ftop** (`Nongfsq/ftop`, MIT)<br>**Stats** (`exelban/stats`, MIT)<br>**iStat Menus** (闭源商业) | • **ftop** 提供最佳视觉密度：P/E 核心分组柱、内存压力条、整机瓦数、Helper 折叠进宿主 App；<br>• **Stats** 验证了 Swift 下公开 Mach/IOKit API 与可选 AppleSMC / `IOReport` 传感器的分层架构。 |
| **系统快捷开关** | **One Switch** (闭源商业)<br>**OnlySwitch** (`jacklandrin/OnlySwitch`) | • 证明最高频的 6 个开关占了 90% 点击量：**防休眠、锁键盘擦屏幕、隐藏桌面图标、显示隐藏文件、麦克风静音、清空废纸篓/连耳机**。 |
| **Mac 软件清理与卸载** | **Pearcleaner** (`alienator88/Pearcleaner`)<br>**Mole** (`tw93/Mole`, MIT)<br>**CleanMyMac Menu** (闭源商业) | • **CleanMyMac Menu** 证明菜单栏/浮窗里只适合放「废纸篓一键清空 + 存储告警 + 强退卡死应用」，重度扫描放独立窗口；<br>• **Pearcleaner / Mole** 证明开发者最认可是「按 Bundle ID 透明列出残留移入废纸篓」和「定点清理 Xcode / 包管理器缓存」，最反感黑盒后台扫描。 |

---

## 3. 五大目标模块的深度可行性与「做 vs 不做」裁决

结合 macOS 15/26 系统安全机制（TCC / SIP）与我们 [AGENTS.md](../AGENTS.md) 中的输入与主线程性能约束，逐项给出工程级裁决：

### 模块一：音频与媒体中心（Audio & Media）—— 巩固护城河
我们已经完成了最难的 Core Audio Process Tap 共享音频图与 Liquid Glass 原生滑杆。向 All-in-One 演进时：
- **必做（Do）**：
  1. **完成 v0.6 高频调音闭环**：单应用一键 **Solo（独奏）与恢复**、当前前台应用一键静音快捷键、按输出设备记忆规则。
  2. **融合 Now Playing 紧凑卡片**：在音频页顶部（或收起态左侧可选槽位）展示当前正在播放的媒体封面、曲目与 `上一首 / 播放暂停 / 下一首`，让用户不用再装第二个音乐刘海软件。
  3. **可选接管系统总音量 / 屏幕亮度微型 HUD**：调节键盘音量键/亮度键时，刘海向两侧轻微舒展显示刻度条（MediaMate / Alcove 体验），彻底告别系统正中央遮挡代码的灰色方块。
- **不做（Don't）**：
  - **不做常驻滚动桌面歌词**：高频文字重绘会破坏 `MixerVisualRefreshCoordinator`「静止无能量即 0 帧发布」的省电原则。
  - **不做音效器 / EQ / 虚拟声卡驱动**：保持零内核驱动、100% 崩溃可回退原声的安全底线。

### 模块二：AI Coding 数据与会话监控（AI Hub）—— 第二王牌支柱
这是把 `BrimDeck`（重配额账单）与 `CodeIsland / fly-island`（重实时会话流）结合后最具差异化的模块：
- **必做（Do）**：
  1. **收起态「一瞥即知」双指示**：
     - **微型同心配额环**（可选开启）：外环 Claude 5h 窗口、内环 Codex/Cursor 额度，超 80% 变琥珀色；
     - **Agent 状态呼吸点**：有后台 Agent 卡在 `PermissionRequest` 或 `AskUserQuestion` 等待人工介入时，刘海边缘亮起低干扰琥珀色提示（已聚焦在该终端窗口时智能静默，不重复打扰）。
  2. **多工具配额与重置倒计时面板（零配置优先）**：
     - 首批优先适配：**Claude Code / Claude Desktop、OpenAI Codex、Cursor、Antigravity、OpenRouter / DeepSeek API 余额**；
     - 核心指标：**当前窗口剩余百分比 + 精确重置倒计时（如 `2h 18m 后重置`）+ 今日/近 7 日 Token 与估算成本**。
  3. **活跃 Agent 会话列表与一键跳转**：
     - 解析本机 `~/.claude/projects/`、`~/.codex/sessions/` 等本地记录与轻量 Hook 状态，展示正在运行的项目名、分支名、当前状态（思考中 / 等待审批 / 已完成）；
     - 点击卡片一键激活对应的 **Terminal / iTerm2 / Ghostty / Warp / Cursor / VS Code / T3 Code** 窗口。
  4. **跨模块杀手级联动**：
     - 🔊 **音频联动**：当后台长耗时 AI Agent 完成任务或请求权限时，可选短暂温和压低音乐音量（Ducking 1.5 秒）播放清脆提示音；
     - ☕ **电源联动**：开启「有活跃 AI Agent 正在执行任务时自动阻止 Mac 休眠」，任务全部结束后自动释放电源锁！
- **谨慎推进（Phase 2 Opt-in）**：
  - **岛内直接点 `Allow / Deny` 审批**：仅作为可选开关提供一键安装/卸载 CLI Hook（写明修改了 `~/.claude/settings.json` 等哪几行，支持一键干净回滚，且正确处理 Codex Hook Hash 信任机制）。
- **不做（Don't）**：
  - **不在刘海内做 AI 对话框、代码 Diff 阅读器或 Prompt 模板库**——刘海是“仪表盘 + 遥控器”，不是 IDE。

### 模块三：系统性能与硬件监控（System Telemetry）—— 吸收 `ftop` 极简高密度美学
直接对照你提供的截图布局，在 macOS Apple Silicon 上完全可以用**纯原生、低开销**的方式实现，且体验比 Windows 更稳：
- **必做（Do）**：
  1. **核心指标左栏（公开 API，零额外权限，MAS 友好）**：
     - **CPU**：总占用率圆环 + **Apple Silicon P-Core（性能核）/ E-Core（能效核）分组动态柱状图**（通过 Mach `host_processor_info` 计算采样间隔差值，成本极低）；
     - **内存**：**Memory Pressure（内存压力：正常绿 / 警告黄 / 紧迫红）** + 已用/总内存 + Compressed（压缩内存）+ Swap（交换分区）分段条（macOS 上看内存压力远比只看剩余 GB 科学）；
     - **网络 & 电源**：实时上下行速率 + 当日累计流量（`getifaddrs`）；基于 `IOKit` `AppleSmartBattery` 公开属性直接读取 **整机实时充放电瓦数（W）、1 分钟均值曲线、电池健康度与循环次数**（笔记本无需任何私有权限即可精准拿到整机功率！）。
  2. **折叠 Helper 的 Top 应用右栏（CPU / 内存切换）**：
     - 直接复用并扩展 Voice Contro1 现有的 `AudioProcessApplicationResolver` 父进程归因能力，将 `Google Chrome Helper`、`WeChatAppEx`、`node` 子进程折叠进宿主应用（展开行可看子进程明细），支持悬停点击 **优雅退出（Quit）/ 强制退出（Force Quit，仅限当前用户进程）**；
     - 引入 `ftop` 同款排名防抖（迟滞阈值），防止进程上下跳动导致点错。
  3. **蓝牙与外设电量条**：
     - 读取 Magic Keyboard / Trackpad / Mouse、AirPods（左耳 / 右耳 / 充电盒）及标准 BLE HID 外设电量，低电量高亮。
- **谨慎可选（P2 进阶开关）**：
  - **SoC 温度、GPU 精确频率加权占用率、CPU/GPU/ANE 分项瓦数**：在 Apple Silicon 上需调用非公开的 `IOReport` 与 `AppleSMC` / HID 服务（无需 root 驱动，但无官方稳定性承诺）。建议封装为独立 `AppleSiliconSensorProvider`，读取不到时优雅隐藏绝不显示 `0°C` 或崩溃。
- **不做（Don't）**：
  - **不装 `setuid root` helper 或后台特权 Daemon**；
  - **面板收起时绝不跑多核与进程树轮询**（若用户在收起态开启了微型 CPU/网速徽标，仅以 2–3 秒低频读取总计数器，进程表与核心柱完全休眠）。

### 模块四：系统设置快捷管理（System Quick Toggles）—— 精选高频 8 键，不堆砌
避免做成密密麻麻 40 个开关的 OnlySwitch 列表，建议设计为 **可自定义排序的 2×4 胶囊磁贴区**：
- **必做精选 8 项（全部零高危权限或系统原生 API）**：
  1. **防休眠（Keep Awake）**：30 分钟 / 1 小时 / 无限 / **跟随活跃 AI Agent 自动开启**（`IOPMAssertion`）；
  2. **全局麦克风硬件输入静音**：Core Audio 默认输入设备静音切换 + 醒目橙色状态提示；
  3. **桌面图标显隐切换**：演讲、录屏、共享屏幕前一秒救急；
  4. **Finder 显示隐藏文件切换**（`AppleShowAllFiles`）；
  5. **外观模式切换**：深色 / 浅色 / 自动；
  6. **屏幕清洁模式**：弹出全黑遮罩倒计时 30 秒方便擦屏幕；
  7. **低电量模式 / 高性能模式状态指示与跳转**；
  8. **一键运行自定义 macOS 快捷指令（Shortcuts）**：把长尾个性化需求（连 VPN、开工作区、切分辨率）交给系统原生 `shortcuts run`，应用本身保持零膨胀！
- **不做（Don't）**：
  - 不重复造系统自带 Wi-Fi 列表、显示器镜像排列、Stage Manager 复杂面板；不内置自定义 Shell 脚本编辑器（避免安全风险）。

### 模块五：软件清理与存储健康（Storage & Clean）—— 做「透明外科手术刀」，绝不做「流氓管家」
这是最考验产品克制力的模块。Mac 开发者对 CleanMyMac 类软件最大的反感来自「常驻后台监控 + 恐吓式营销 + 盲目删缓存搞崩环境 + 强索完全磁盘访问权限」。我们必须换一种完全透明、面向专业用户的做法：
- **建议做的三件精品小事（P2 阶段）**：
  1. **废纸篓与内置磁盘水位胶囊**：显示内置 SSD 可用空间与当前废纸篓体积（例如 `废纸篓 4.8 GB`），超过设定阈值可一键确认清空。
  2. **拖拽 `.app` 上岛卸载残留（Drop-to-Uninstall）**：
     - 用户把不需要的应用拖进刘海卸载区 → 自动按 Bundle ID 扫描用户目录下的 `Application Support`、`Caches`、`Preferences`、`Containers`、`Saved Application State`、`LaunchAgents`；
     - **每一项路径、大小清清楚楚列出，默认只勾选安全项，确认后统一移入系统废纸篓（支持 Finder 原位还原，绝不直接 `unlink` 物理删除！）**。
  3. **开发者缓存定点瘦身（Dev Cache Slimmer）**：
     - 不做全盘盲扫！只针对固定、可安全重建的开发者大户展示体积与一键清理：
       - `Xcode DerivedData` & 旧版模拟器缓存
       - `Homebrew` 下载缓存
       - `npm / pnpm / Yarn` 缓存池
       - `pip / uv` 与 `Cargo` 缓存
     - 对每天写代码、磁盘经常爆满的 512G/1T Mac 用户来说，这一个卡片比任何“垃圾清理球”都实用十倍！
- **坚决不做（Don't）**：
  - ❌ **绝不做「一键释放内存 / 内存加速球」**（macOS 虚拟内存与压缩机制下手动 `purge` 只会让系统瞬间变卡并增加 SSD 写入磨损）；
  - ❌ **绝不做全盘“智能垃圾一键清理”**（极易误删本地 SQLite、Electron 登录态、音频插件预设）；
  - ❌ **绝不在未打开清理页时请求 Full Disk Access（完全磁盘访问权限）**；即使在清理页，优先用 `NSOpenPanel` 用户授权目录或仅扫描无需 FDA 的可见路径，把高敏权限降到最低。

---

## 4. 守住 Voice Contro1 交互命脉的架构融合方案

把五个模块放进同一个刘海/状态栏面板时，**绝不能违反 [AGENTS.md](../AGENTS.md) 已验证的工程铁律**。架构上必须遵守以下 5 条设计准则：

```mermaid
flowchart TB
    subgraph Shell["统一双表面宿主（零穿透 · 单一几何源）"]
        NI["NotchIslandWindowController<br/>不透明内容窗 + 永久忽略输入装饰窗"]
        MB["MenuBarPanelController<br/>状态栏锚定内容窗 + 圆角阴影装饰窗"]
        TAB["顶部轻量 Tab 栏（可开关/重排） + 右侧设置入口"]
    end

    subgraph Core["应用级唯一协调层（按需唤醒 · 交互期全局静默）"]
        GATE["MixerInteractionRefreshGate & VisualRefreshCoordinator<br/>Slider/Menu 追踪或窗口过渡时暂停一切后台 UI 发布"]
        AUDIO["AudioCore（已有）<br/>Process Tap 共享音频图 + MediaRemote"]
        AI["AICodingMonitor（新增）<br/>本地会话/配额读取 + 可选 CLI Hooks"]
        PERF["SystemTelemetry（新增）<br/>Mach/IOKit 按需采样 + 宿主进程折叠"]
        TOGGLE["QuickSwitchEngine（新增）<br/>防休眠 / 麦克风 / 桌面开关 / Shortcuts"]
        CLEAN["StorageSlimmer（新增 · 惰性加载）<br/>废纸篓水位 / 拖拽卸载预览 / 开发缓存瘦身"]
    end

    NI --> TAB
    MB --> TAB
    TAB --> GATE
    GATE --> AUDIO
    GATE --> AI
    GATE --> PERF
    GATE --> TOGGLE
    GATE --> CLEAN
```

1. **Tab 级尺寸预设与展示期冻结**：
   - 不同 Tab 允许有各自的合理预设尺寸（例如「音频与快捷开关」保持紧凑的 `468pt` 宽；「性能监控」或「AI 配额看板」双栏布局可扩展至 `580–640pt` 宽）；
   - 尺寸变化**只允许发生在用户显式点击切换 Tab 或展开/收起的那一次 `NSAnimationContext` (0.24s) 中**；停留在任一 Tab 操作期间，窗口 frame 严格冻结，进程刷新或配额更新绝不改变窗口尺寸。
2. **原生控件隔离红线不变**：
   - 只有「音频页」承载多路连续 `SegmentedVolumeSlider`；其他 Tab 的图表（核心柱、配额环、网速曲线）一律使用纯 SwiftUI `Canvas` + `.allowsHitTesting(false)` 绘制，绝不在滑杆或菜单附近引入自定义 `NSViewRepresentable` 覆盖层。
3. **可见性驱动的零闲置开销（Zero-Idle Policy）**：
   - 收起态如果只开默认的「音频波形 + AI 状态点」，`SystemTelemetry`（CPU 核心柱、进程树枚举）和 `StorageSlimmer` 采样器**完全处于 `stopped` 状态（0 定时器、0 内存常驻表）**；只有切到「性能监控」Tab 的 `onAppear` 才启动 1Hz–2Hz 采样，`onDisappear` 立即挂起。
4. **渐进式权限矩阵（零启动打扰）**：
   - 首次启动：**0 弹窗**（仅枚举进程与基础状态）；
   - 首次拖动某应用音量：请求 **系统音频捕获权限**；
   - 开启 AI 额度/性能监控/防休眠开关：**0 额外系统 TCC 弹窗**；
   - 使用拖拽卸载或深层开发缓存清理：按需通过标准文件授权（`NSOpenPanel`）或引导授权，绝不一上来索要辅助功能、录屏和全盘访问。
5. **开源许可证合规防火墙**：
   - `fly-island`、`Boring.Notch`、`Atoll`、`OnlySwitch` 均为 **GPL-3.0**，我们**只做产品形态与交互取舍层面的黑盒调研，严禁复制其任何源码**；
   - `BrimDeck`（Apache-2.0）、`ftop`（MIT）、`Stats`（MIT）、`CodeIsland`（MIT）、`CodexBar`（MIT）、`Mole`（MIT）许可证友好，参考算法或设计时按规范保留第三方声明于 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。

---

## 5. 三种产品演进套餐与分阶段路线图（供你三选一拍板）

为了防止一次性摊子铺太大拖慢节奏，我将功能组合收敛为 **三个递进套餐**，你可以直接拍板选一个作为目标形态：

| 维度 | 套餐 A：专业音频 + 快捷控制版<br>*(最稳健 · 2–3 周可交付)* | ⭐ 套餐 B：AI 开发者驾驶舱版（强烈推荐）<br>*(差异化最强 · 4–6 周分步交付)* | 套餐 C：全能模块化旗舰版<br>*(对标商业 All-in-One · 8–10 周)* |
|---|---|---|---|
| **核心定位** | 把声音、媒体与高频系统开关做到极致 | **分应用混音 + AI Coding 监控 + ftop 级性能 + 高频开关** | 在套餐 B 基础上补齐文件架、精准卸载与开发者缓存瘦身 |
| **包含 Tab 页** | 1. 混音与媒体<br>2. 快捷开关（防休眠/麦静音/桌面） | 1. **混音与媒体**（含 Solo + Now Playing）<br>2. **AI Coding**（配额环 + 会话状态/一键跳转）<br>3. **性能监控**（ftop 风格核心/内存压力/折叠进程榜/功耗）<br>4. **快捷控制**（防休眠联动 + 8 大高频开关） | 套餐 B 全部 4 页 +<br>5. **中转与清理**（File Shelf 文件暂存槽 + 废纸篓 + 拖拽卸载残留 + 开发缓存清理） |
| **收起态刘海** | 音频像素波形 + 发声路数 | 左侧像素波形/封面 · 右侧 **AI 同心额度环 / 等待确认呼吸点** / 可选网速或瓦数 | 同套餐 B，支持暂存文件角标与外设低电提醒 |
| **为什么选它** | 改动最小，零范围蔓延风险 | **精准击穿当下 Mac 开发者最大空白市场**（目前没有任何一款原生 macOS 软件把 Process Tap 混音、Claude/Codex 监控与 ftop 级性能合在一座丝滑的岛里！） | 功能最完整，适合未来做独立品牌商业化（如 $12–$19 买断制 Pro 版），但需严格做好模块懒加载 |

### 推荐分阶段落地顺序（以推荐的「套餐 B → 按需扩展套餐 C」为例）

1. **Stage 1：底座多页面容器与音频+快捷开关融合（约 1.5–2 周）**
   - 在不破坏现有双窗输入门禁的前提下，为刘海展开态与状态栏面板引入统一的顶部图标 Tab 容器（支持开关与排序）；
   - 完成音频页 Solo/恢复 + Now Playing 媒体控制；上线「快捷开关」磁贴（防休眠、麦克风静音、隐藏桌面图标、深浅色、Shortcuts 触发）。
2. **Stage 2：AI Coding 配额与实时会话监控上岛（约 2 周）**
   - 接入 Claude Code、Codex、Cursor、Antigravity 本地状态与配额重置倒计时；
   - 实现收起态同心额度环、Agent 等待人工确认高亮提醒、一键跳回对应终端/IDE 窗口，以及「Agent 运行时自动防休眠」联动。
3. **Stage 3：`ftop` 风格 Apple Silicon 性能与外设电量页（约 1.5–2 周）**
   - 实现按需启停的 CPU P/E 核动态柱、内存压力与 Swap 条、网速与当日流量、整机充放电瓦数；
   - 复用进程归因引擎实现「折叠 Helper 进程的 Top CPU/内存应用榜 + 一键退出进程」与 AirPods/键鼠电量。
4. **Stage 4（可选扩展至套餐 C）：开发者缓存瘦身、拖拽卸载与文件中转槽（约 2 周）**
   - 实现拖拽 `.app` 透明预览残留移入废纸篓、废纸篓水位清空、Xcode/Homebrew/npm/uv 白名单缓存一键瘦身与跨桌面 File Shelf。

---

## 6. 待你拍板的 4 个关键决策问题

看完报告后，你只需要告诉我这 4 个选择，我们就可以直接立项出技术设计与 UI 原型：

1. **目标套餐选择**：你倾向于直接瞄准 **套餐 B（AI 开发者驾驶舱：音频 + AI 监控 + 性能监控 + 快捷开关）**，还是连同 **套餐 C 的「拖拽卸载 + 开发者缓存瘦身 + 文件暂存槽」** 一起纳入整体蓝图分步做？
2. **首批 AI 工具优先级**：AI 监控页第一批优先打通哪几个？（默认建议：**Claude Code + Codex + Cursor + Antigravity** 四大件，外加可选 API Key 余额如 OpenRouter / DeepSeek）。是否需要「岛内直接点 Allow/Deny 审批工具调用」，还是先做更轻量的「状态监控 + 额度倒计时 + 一键跳回终端」？
3. **软件清理的边界确认**：是否认同 **“砍掉一键清内存和全盘盲扫，只做『废纸篓清空 + 拖拽 App 关联残留卸载 + Xcode/Homebrew/npm 等开发者缓存定点瘦身』”** 这一克制方案？
4. **品牌与分发路线**：后续 All-in-One 化后，是计划保持 **开源免费 / 本地直发（可使用 AppleSMC/`IOReport` 读取芯片温度和分项功耗）**，还是考虑未来上架 Mac App Store？
