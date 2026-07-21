# Notch Mixer 技术 Spike 计划

- 文档状态：待执行
- 日期：2026-07-21
- 目标：在投入完整 UI 前，证明公开 API 路线能稳定完成分应用捕获、增益、重混和故障回退

## 1. 已核验的开发事实

本机当前环境：

- macOS 26.5.1，Apple Silicon（arm64）
- Xcode 26.6（Build 17F113）
- Swift 6.3.3
- 已安装完整 Xcode、Command Line Tools 和 macOS 26.5 SDK
- `xcodebuild`、签名运行和 macOS 单元测试可用

本机 SDK 与 Apple 文档共同确认：

- `AudioHardwareCreateProcessTap` 从 macOS 14.2 起可用。
- `CATapDescription` 支持指定音频进程、私有 tap 和 `CATapMutedWhenTapped`。
- tap 可加入私有 Aggregate Device，作为音频输入流读取。
- `kAudioHardwarePropertyProcessObjectList` 可枚举连接 HAL 的音频进程。
- 音频进程对象提供 PID、bundle ID、设备和输出 I/O 运行状态。
- 使用 tap 需要 `NSAudioCaptureUsageDescription`，首次读取会触发系统音频录制权限。
- `NSScreen.safeAreaInsets` 与 `auxiliaryTopLeftArea` / `auxiliaryTopRightArea` 可用于计算刘海两侧可用区域。

本机使用 macOS 26 SDK，但部署目标是 macOS 15，必须防止误用新 SDK 的 26-only 便利属性：`CATapDescription.bundleIDs` 和 `processRestoreEnabled` 仅在 macOS 26 可用。MVP 需要在 Swift 中封装 macOS 15 可用的 AudioObjectID/PID/bundle ID 监听与恢复逻辑，并用 deployment-target 构建和至少一台 macOS 15 测试机验证，而不能只在当前 macOS 26 机器上通过。

官方参考：

- [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)
- [NSAudioCaptureUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsaudiocaptureusagedescription)
- [NSScreen auxiliaryTopLeftArea](https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc)

## 2. 必须验证的核心假设

Apple 官方示例证明 tap 可以捕获和静音指定进程，但并不直接替我们证明“多个应用分别增益后，长期稳定地重新送到同一物理输出”。因此 Spike 的核心不是枚举 API，而是验证这条闭环：

```mermaid
flowchart LR
    P1["会议应用进程"] --> T1["Process Tap A"]
    P2["音乐应用进程"] --> T2["Process Tap B"]
    P3["浏览器进程"] --> T3["Process Tap C"]
    T1 --> AIN["Private Aggregate 输入"]
    T2 --> AIN
    T3 --> AIN
    AIN --> M["C++：逐路 Gain / Mute / Meter / Mix"]
    M --> AOUT["Aggregate 输出"]
    AOUT --> O["当前物理输出设备"]
    O --> H["扬声器 / AirPods / HDMI / USB"]
```

初始实现假设：每个可独立控制的**逻辑应用**至少需要一个独立 tap；同一应用的多个 helper 进程可以归入该 tap。`CATapDescription` 会先把同一描述内的进程混成一个流，因此把 Zoom、Music、Chrome 放进同一个 tap 后无法再分别增益。

首选拓扑是“多个应用 tap → 私有 Aggregate Device 输入 → 实时混音 → Aggregate 输出 → 物理输出设备”。私有 Aggregate 只属于 Notch Mixer 的内部图，**不得把它设置成系统默认输出设备**。Aggregate 输入 buffer 与 tap 的稳定映射缺少足够公开保证，Spike 需要用逐路单音源标定；如果映射或格式适配不可控，再比较“tap 输入 + 独立 HAL 输出链路”。

Apple 示例中的输入到输出直接复制只适用于流格式完全一致的最小情况。产品实现必须显式处理 44.1/48 kHz、Float32 交错/非交错、单/立体声和设备 stream configuration 变化；HDMI 多声道暂不列入首版承诺。

AudioCore 边界优先封装 macOS 15 已存在的 Core Audio C API，避免 UI 和业务层直接依赖当前 SDK 的新 Swift 便利接口；这不是为了保守而保守，而是为了让 availability 和 OSStatus 错误路径集中可测。

## 3. 安全策略

### 3.1 原声接管

首选 `CATapMutedWhenTapped`，而不是永久 `CATapMuted`：

- 引擎正在读取 tap 时，原始应用声音不直接送往硬件，由 Notch Mixer 输出处理后的声音。
- 引擎停止读取、IOProc 失败或应用退出时，系统应恢复原始应用声音。
- Spike 必须实测此回退行为；不能只依赖 API 名称推断。

### 3.2 实时线程约束

首版语言边界固定为：Swift/AppKit 负责 UI、状态机、设备/进程监听和持久化；Objective-C++ 负责 HAL tap、Aggregate 与 IOProc 生命周期；C++ 负责实时 DSP。不要把纯 Swift 作为 IOProc/混音层的默认方案。

音频回调只执行以下工作：

- 读取预分配缓冲区
- 读取无锁/原子音量参数
- 应用 gain、mute 和必要的淡入淡出
- 混音并写入输出
- 更新无锁统计计数器

禁止在回调中进行日志写盘、对象创建、设备枚举、偏好存储、主线程调用、Objective-C/Swift 回调或阻塞锁。音量更新使用原子快照或无锁双缓冲，并以 5–20 ms gain ramp 平滑变化，避免 click/pop。

### 3.3 重建顺序

```text
冻结新的控制操作
→ 5–20 ms 淡出处理后输出
→ 停止读取 tap，使原生声音可回退
→ 停止并销毁 IOProc / Aggregate / Tap
→ 重新解析默认输出设备和格式
→ 创建新链路并预热缓冲
→ 淡入处理后输出
→ 恢复控制操作
```

若任一步失败，停留在“原生声音已恢复、混音不可用”的降级状态，不循环抢占设备。

## 4. 建议模块边界

```mermaid
flowchart TB
    UI["Mixer UI / SwiftUI"] --> VM["MixerViewModel @MainActor"]
    WC["NotchWindowController / AppKit"] --> UI
    VM --> CO["MixerCoordinator"]
    CO --> PD["ProcessDiscovery"]
    CO --> TG["TapGraph / ObjC++"]
    CO --> PM["PermissionController"]
    CO --> RC["RecoveryCoordinator"]
    CO --> SS["SettingsStore"]
    PD --> CA["Core Audio HAL"]
    TG --> DSP["MixerDSP / C++"]
    TG --> CA
    RC --> CA
    DM["DeviceMonitor"] --> CO
    HM["HealthMonitor"] --> RC
```

| 模块 | 职责 | 不应承担 |
|---|---|---|
| `ProcessDiscovery` | 枚举音频进程、PID/bundle ID 映射、监听进程变化 | 创建窗口、存储用户偏好 |
| `TapGraph`（ObjC++） | 每应用 tap、私有 Aggregate、IOProc 生命周期与 buffer 映射 | 应用排序和 SwiftUI 状态 |
| `MixerDSP`（C++） | 预分配缓冲、gain ramp、mute、meter、混音与简单限幅 | 设备枚举、日志和持久化 |
| `DeviceMonitor` | 监听默认输出、设备列表、采样率和存活变化 | 在通知回调中直接重建引擎 |
| `RecoveryCoordinator` | 串行化 start/stop/rebuild、超时、退避和回退 | 实时 DSP |
| `PermissionController` | 权限状态、请求说明、被拒绝/撤销后的引导 | 假装权限已授权 |
| `SettingsStore` | 按 bundle ID 保存音量、静音和最近使用 | 存储 PID 或音频内容 |
| `NotchWindowController` | 屏幕几何、NSPanel、Spaces/全屏、多屏入口 | 音频状态机 |
| `MixerViewModel` | 排序后的展示模型、用户意图、可访问性文本 | 直接调用底层 Core Audio C API |

## 5. 最小数据模型

```swift
struct AppChannelID: Hashable {
    let bundleID: String
}

struct AppChannelState: Identifiable {
    let id: AppChannelID
    var processObjectIDs: Set<UInt32>
    var displayName: String
    var normalizedVolume: Float   // 0...1
    var isMuted: Bool
    var isRunningOutput: Bool
    var meterLevel: Float         // UI 只读快照
    var lastAudibleAt: Date?
    var health: ChannelHealth
}

enum EngineState {
    case inactive
    case permissionRequired
    case starting
    case running
    case rebuilding(reason: RebuildReason)
    case degraded(message: String)
    case failed(message: String)
}
```

PID 只用于当前进程生命周期；持久化身份使用 bundle ID。无 bundle ID 的辅助进程必须在 Spike 中记录，并决定聚合到宿主应用还是暂不支持。

“有输出 I/O”不等于“当前真的有声音”。`kAudioProcessPropertyIsRunningOutput` 只用于筛选候选进程；当前发声、最近发声和排序必须使用 tap 样本的 RMS/peak meter 与释放窗口判断。

## 6. 5–10 日 Spike 工作包

### Day 0：开发环境

- 安装完整 Xcode，确认 macOS App、签名和 Swift 测试可运行。
- 创建最小菜单栏/命令行调试壳，不做刘海动画。
- 固定测试机器、系统版本、设备和测试音源。
- 创建两个确定性测试进程与回环采集基线，冻结首版增益曲线和失败语义。

交付：可签名运行的空壳、环境记录、确定性音源、原生输出基线和测试矩阵。

### Day 1：权限与进程发现

- 加入 `NSAudioCaptureUsageDescription`。
- 枚举 `kAudioHardwarePropertyProcessObjectList`。
- 输出 PID、bundle ID、名称、设备、`IsRunningOutput`。
- 观察 Zoom/腾讯会议、Music/Spotify、Chrome/Safari 的进程模型。

交付：进程清单工具和各应用映射记录。

### Day 2：单应用闭环

- 为一个应用创建私有 Process Tap。
- 配置 `CATapMutedWhenTapped`。
- 建立输出链路，将处理后的声音送到当前物理设备。
- 实现 0%、25%、50%、100% gain 与 mute。

Go 条件：目标应用独立衰减，其他应用不受影响；停止引擎后原生声音恢复。

### Day 3：三应用并发混音

- 同时处理会议、音乐和浏览器。
- 测量串扰、削波、CPU、内存和控制延迟。
- 实现软限幅或保守混音余量，避免多个满幅流相加削波。

Go 条件：三路独立控制且连续 60 分钟无爆音、无漂移、无静音锁死。

### Day 4：设备与格式切换

- 内置扬声器 ↔ AirPods ↔ HDMI/USB。
- 44.1 kHz ↔ 48 kHz。
- 监听默认设备、设备存活、nominal sample rate 和 stream configuration。
- 实现串行化 teardown/rebuild 与失败回退。

Go 条件：支持矩阵中 ≥80% 的切换满足有线 ≤2 秒、蓝牙 ≤5 秒，其余必须安全回退且不劣于系统基线 3 秒以上。

### Day 5：生命周期与破坏性测试

- 应用退出/重启、多个辅助进程变化。
- 休眠/唤醒、锁屏/解锁、音频服务重启通知。
- 运行中撤销权限、停止 IOProc、强制终止进程。
- 连续 8 小时 soak test。

Go 条件：不存在需要重启系统才能恢复的无声状态。

恢复监听至少覆盖 `kAudioHardwarePropertyServiceRestarted`、默认输出变化、设备列表、`DeviceIsAlive`、nominal sample rate、stream configuration、进程列表、output-running 状态、IOProc heartbeat 与 processor overload。Core Audio 服务重置后，所有缓存对象和 property listener 都需要重新建立。

### Day 6–7：最小控制面

- 菜单栏调试面板显示 3–5 个应用。
- 接入实时滑杆、静音、状态和诊断导出。
- 验证应用重启后的音量记忆。

交付：没有刘海皮肤但可日用的内部原型。

### Day 8–10：刘海窗口可行性（前述 Go 后才执行）

- 计算内屏刘海几何和外接屏降级。
- 创建透明非激活 `NSPanel`，验证 Spaces、全屏和多显示器。
- 实现静止/展开/收起，不做复杂弹簧动画。
- 进行点击热区和菜单栏冲突测试。

交付：音频闭环 + 最小刘海 Mixer。

## 7. 测量方法

不要只依靠主观听感。先准备两个独立、可重复的测试音源进程：A 输出 997 Hz 音调与左右声道标记，B 输出 1499 Hz 音调与脉冲序列。通过 USB 声卡或硬件回环采集最终输出，对比接管前后的振幅、延迟、瞬态和频谱；再用真实会议与媒体应用做兼容测试。

| 指标 | 方法 | 记录 |
|---|---|---|
| 控制生效延迟 | 操作时间戳与输出振幅变化时间戳对齐 | P50/P95/最大值 |
| 额外音频延迟 | 同一测试信号的原生输出与接管输出做回环对比 | 毫秒、设备、采样率、缓冲大小 |
| 串扰 | 只播放单一应用，检查其他通道输出 | 峰值与 RMS |
| 削波 | 三路满幅测试信号叠加 | 削波样本数、峰值 |
| 稳定性 | 8 小时连续播放 + 周期调音/切换 | dropouts、xrun、重建次数 |
| 恢复时间 | 设备/权限/睡眠事件到声音恢复 | P50/P95/失败率 |
| 资源占用 | 1/3/5 路音频下采样 | CPU、内存、能耗影响 |

### 7.1 量化门槛

| 范围 | Go 门槛 |
|---|---|
| 音量正确性 | 输出符合已冻结的增益曲线，误差 ≤0.5 dB；调 A 时 B 的变化 ≤0.2 dB；静音残留低于 -80 dBFS |
| 重复声路 | 100% 增益不得出现原声与重放叠加、梳状滤波、回声或整体增益翻倍 |
| 声道与格式 | 左右声道不交换、不串声；44.1/48 kHz 自动重建，无速度或音高异常 |
| 延迟 | 相比设备原生路径，额外延迟 P95 ≤30 ms、单次 ≤50 ms；滑杆到声音变化 P95 ≤100 ms |
| 爆音与中断 | 滑杆、静音、应用启停和切设备各重复 100 次；常规调节无可闻爆音、无 NaN/满幅瞬态 |
| 热插拔 | 内置、AirPods、HDMI、USB 各切换 20 次；有线 ≤2 秒、蓝牙 ≤5 秒恢复，不改变用户最终选择的默认设备 |
| 权限/崩溃 | 拒绝、撤销、`SIGKILL` 或初始化中断后 ≤2 秒恢复原生声音，不遗留需手工修复的 Aggregate Device |
| 资源 | 空闲 CPU ≤0.5%；2 路平均 ≤3%；5 路平均 ≤5%；内存 ≤150 MB；8 小时增长 <10 MB |
| 实时余量 | 音频回调 P99 耗时小于缓冲周期的 40% |
| 长稳 | 8 小时零崩溃、零引擎导致的 underrun、零持续无声，结束后系统输出状态与开始前一致 |
| 隐私接受度 | 5–8 名目标用户中至少 70% 接受公开权限路线；否则该路线 No-Go |

真实兼容矩阵必须单列：Zoom、腾讯会议、Spotify、Music、Chrome、Safari，以及 Apple Music 受保护媒体。无法稳定处理的内容必须保持原声直通，不能出现“已经接管但没有声音”。AirPods 开启麦克风后可能由系统切换蓝牙模式；验收标准是 Notch Mixer 不得比未安装时更差，而不是承诺消除系统限制。

公开 Process Tap 路线的紫色系统音频录制指示器无法由应用隐藏。可以实验在没有任何活动输出时停止读取并释放不需要的 tap，以减少指示器持续时间；会议 + 音乐场景中仍应预期它持续显示，不能在产品文案中弱化。

## 8. Go / No-Go 门槛

### Go

- 至少三路应用可同时独立调节，且不互相改变音量。
- 停止读取、进程崩溃、权限撤销和设备丢失不会造成持续整机无声。
- 内置、蓝牙和至少一种 HDMI/USB 设备的核心切换路径可恢复。
- 8 小时运行无不可恢复中断；已知短暂中断有明确日志和自动恢复。
- 会议麦克风、回声消除、音画同步和连接稳定性不劣于未启用 Mixer 的基线。
- 紫色隐私指示器的真实形态已展示给目标用户，接受度未否定产品。

### No-Go / 改路线

- 多应用重混在常用设备上持续产生不可接受延迟或爆音。
- `CATapMutedWhenTapped` 在引擎故障时不能可靠恢复原生声音。
- 常见设备切换频繁导致需要重启应用或系统才能恢复。
- 音量操作偶发影响错误应用，或同一路声音出现重复播放。
- 会议麦克风、回声消除或连接稳定性明显劣化。
- 权限/隐私指示器被核心用户明确拒绝。

No-Go 不等于立即开发驱动。先停止 MVP，复盘是否缩小场景；只有用户价值已被证明，才评估 Audio Server Plug-in 或商业 SDK。

## 9. 本阶段不做

- 不做完整视觉动效和品牌设计。
- 不做 EQ、AU 插件、AirPlay 组、多设备输出。
- 不优化 App Store 上架。
- 不承诺 Chrome 标签页级控制。
- 不引入第三方音频驱动。

## 10. Spike 结束前必须清零的未知项

1. Aggregate Device 的输入 buffer 与多个 tap 是否能稳定、可验证地映射。
2. AirPods 从 A2DP 切到会议麦克风模式时的格式、延迟和重建行为。
3. Chrome、Electron 与会议软件的 helper 进程如何可靠归入一个逻辑应用。
4. 运行中撤销系统音频权限后的 OSStatus、回退时间和是否需要重启应用。
5. Apple Music 等受保护媒体无法捕获时，是否能无缝保持原生直通。
