# Notch Mixer Spike 执行日志

## 2026-07-22：高可用审阅与体验优化

### 修复与改进

- 增加 Info.plist 与运行时双层单实例保护；重复实例在退出前不会启动监听或恢复已保存的音频 Tap。
- 刘海浮窗命中测试改用实际外形路径，透明圆角完整穿透到下方应用。
- 无物理刘海时隐藏顶部浮岛，仅保留菜单栏入口；锁屏、解锁、屏幕变化时统一维护窗口与鼠标监听生命周期。
- 初始鼠标命中轮询最多运行 3 秒，避免无鼠标移动时常驻 10 Hz 定时器。
- 启动超时与通道重建期间持续显示“全部原声”，保证故障恢复出口不会消失。
- 优化滑杆轨道、百分比、电平表、底部文字对比度与关键按钮命中尺寸；复制诊断新增可重复触发的成功反馈。
- 菜单栏状态改为扬声器/滑杆语义，移除容易误解为麦克风录制的图标，并增加 VoiceOver 状态描述。
- 真实应用集成测试改为直接验证 App Host 中的生产 `AppModel`，覆盖监听、看门狗和保存设置的实际配置。

### 验证

| 验证项 | 结果 |
|---|---|
| 常规测试 | 25 项：21 通过，4 项权限型集成测试按设计跳过，0 失败 |
| AddressSanitizer | 通过，无内存错误 |
| Xcode Static Analyzer | 通过 |
| Release 通用二进制 | 通过，`arm64 + x86_64` |
| Safari Web Audio + QQ 音乐生产配置复验 | 最终权限复验后补充 |

完整发现、可访问性检查和审阅材料见 [代码与体验审阅](06-code-and-ux-audit.md)。

## 2026-07-22：0.1.0 Alpha 首个可用版本

### 完成的音频链路

- 为每个逻辑应用创建私有 `CATapDescription` + 私有 Aggregate Device + IOProc。
- 使用 `CATapMutedWhenTapped` 暂时屏蔽目标应用原输出，在实时回调中应用 0–100% Gain/Mute，再输出到当前物理设备。
- DSP 回调不分配内存、不锁、不日志、不执行 Objective-C 消息；增益变化使用 12 ms ramp。
- 聚合设备开启 Tap Auto Start，创建后等待输入/输出流就绪，IOProc 使用每通道独立的串行实时队列。
- 通道启动从 MainActor 移到独立 actor；5 秒内未完成则 UI 回退原声，禁止并发重试，迟到返回后按反向顺序销毁资源。
- 监听默认输出、Core Audio 服务重启、设备存活、采样率和流配置；拓扑变化使用 300 ms 防抖重建。
- 每秒检查回调心跳；连续 3 次停滞后重建，重复失败两次则停止接管并恢复原声。
- 菜单栏控制面已提供应用滑杆、静音、健康状态、重试、单路/全部恢复原声和诊断复制。
- 新增 Agent Island 风格的顶部透明浮窗，使用真实刘海高度/宽度检测，提供收起、悬停预览和点击展开三态。
- 浮窗透明区域保持点击穿透，不因悬停抢占当前应用焦点；支持多屏重定位、锁屏隐藏、解锁恢复和 Escape 收起。
- 完整刘海面板复用同一个 `AppModel`，实机验证 QQ 音乐滑杆 100% → 90% → 100%、静音/取消静音和全部恢复原声。

### 验收结果

| 验收项 | 结果 |
|---|---|
| Swift 6 严格并发 Debug 构建 | 通过 |
| 常规测试 | 22 项：18 通过，4 项权限型集成测试按设计跳过，0 失败 |
| 单进程 Tap，25% + 静音 + 原声恢复 | 通过 |
| 双进程 Tap，25% / 50% + 单路静音隔离 | 通过 |
| 60 秒 soak，20% / 80% 循环切换 | 通过，回调 > 1,000，非法样本 0 |
| Safari Web Audio 25% + QQ 音乐 50% | 通过 |
| Safari 静音时 QQ 音乐保持 50% | 通过 |
| 双应用恢复原声后仍在播放 | 通过 |
| Release 通用二进制（arm64 + x86_64） | 通过 |
| Xcode Static Analyzer | 通过 |

实机环境：macOS 26.5.1 (25F80)，Xcode 26.6 (17F113)，Apple Silicon MacBook Pro，48 kHz，MacBook Pro 内置扬声器。

### 本次发现并修复的故障

1. 原同步 `AudioDeviceStart` 有一次阻塞约 182 秒，最终返回 `MACH_RCV_TIMED_OUT`；已通过后台 actor + 5 秒 UI 超时 + 迟到清理消除界面假死。
2. 聚合设备初版会进入 `device hasn't been initialized`；修正 Tap UID、Auto Start、Drift Compensation、流就绪检查和实时队列后，真实双应用与 60 秒 soak 均通过。
3. 恢复路径存在一次重复 `activate`；已移除，重建过程改为先序列销毁旧通道，再启动新通道。

### 未完成的 Go 门槛

- AirPods、HDMI、USB 声卡、黑洞/多输出设备矩阵。
- 默认输出本身暴露输入通道时，Alpha 为防止麦克风反馈主动保持原声；待完成 Tap 输入缓冲的显式映射后再开放。
- 默认输出和采样率热切换、睡眠/唤醒、Core Audio 服务重启实机验收。
- 三个真实应用并发和 8 小时 soak。
- 首次权限引导和分发/自动更新。

## 2026-07-22：Milestone 0 / Day 1 起步

### 已完成

- 安装并初始化 Xcode 26.6，开发者目录指向完整 Xcode。
- 使用 XcodeGen 建立 macOS 15+ 原生应用和单元测试 Target。
- 建立 `App`、`AudioCore`、`MixerDomain`、`MixerUI`、`Diagnostics` 的物理目录边界。
- 建立 `NSAudioCaptureUsageDescription`，但当前阶段尚未创建 tap，因此不会主动请求音频捕获权限。
- 通过 `kAudioHardwarePropertyProcessObjectList` 枚举 HAL 音频进程。
- 监听系统进程对象列表变化，并在变化后重新生成逻辑应用快照。
- 读取进程对象的 PID、bundle ID 与 `kAudioProcessPropertyIsRunningOutput`。
- 使用 bundle ID 聚合 helper 进程；无 bundle ID 的进程按 PID 保持独立。
- 建立菜单栏调试壳，展示应用图标、进程聚合数和输出 I/O 状态。
- 建立聚合、无 bundle ID 边界和活动优先排序测试。

### 验证结果

```text
Xcode: 26.6 (17F113)
Swift: 6.3.3
Deployment target: macOS 15.0
Build: passed
Unit tests: 3 passed
```

### 当前边界

- `IsRunningOutput` 只表示进程存在活动输出 I/O，不等于样本当前可闻。
- 当前 UI 不显示音量滑杆，避免制造“已经能调音”的错误预期。
- 尚未创建 Process Tap、Aggregate Device、IOProc 或 DSP。
- 尚未验证权限提示、紫色隐私指示器和 `CATapMutedWhenTapped` 回退。

### 下一步

执行 AUD-02/AUD-03：只选一个确定性测试音源，创建私有 Process Tap，验证读取、原声接管与停止读取后的安全回退。通过前不增加刘海动效。
