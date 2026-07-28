# Notch Mixer 开发路线图

## 当前进度（2026-07-28）

- Milestone 0：完成。
- 0.1.1：完成点击命中、拖动/点击滑杆、焦点收起、稳定签名与偏好保留修复。
- 0.2.0：完成共享事务音频图、逐进程播放监听、逐路真实电平、有效 PCM 看门狗和安全回滚。
- 0.3.0：完成收藏/忽略/最近使用、分设备配置、场景、输出选择和全局快捷键。
- 实机基线：macOS 26.5.1，MacBook Pro 内置扬声器，Safari + QQ 音乐双应用验收通过，60 秒 soak 通过。
- 刘海 UI 基线：顶部浮窗收起/预览/展开、透明区域点击穿透、首次点击展开、滑杆、静音、原声恢复和 Escape 收起通过。
- Milestone 1 剩余 Go 门槛：三应用、AirPods/HDMI/USB 及设备切换、睡眠唤醒、8 小时 soak。

## 总体原则

开发顺序由风险决定，不由界面可见度决定：

```text
音频闭环 → 故障回退 → 设备兼容 → 最小控制面 → 刘海交互 → 视觉打磨
```

在音频 Spike 通过之前，不投入完整刘海动画、品牌和设置页。

## Milestone 0：项目就绪（0.5–1 天）

目标：具备可重复构建和测试的原生 macOS 项目。

交付物：

- 完整 Xcode 环境与开发者签名
- macOS 15+ Swift/SwiftUI App 工程
- `AudioCore`、`MixerUI`、`AppShell` 的基础目录/target 边界
- 单元测试、日志与 Debug 配置
- 固定的测试应用、音源和设备矩阵

退出条件：干净机器或新 clone 能按 README 构建并运行调试壳。

## Milestone 1：Audio Spike（5–10 个工作日）

目标：证明产品的技术核心成立。

范围：

- 权限与进程发现
- 单应用 tap → gain → 输出闭环
- 三应用独立混音
- 默认输出设备与采样率切换
- 崩溃、权限撤销、睡眠唤醒后的安全回退
- 菜单栏调试控制面

退出条件：满足 [技术 Spike Go 门槛](02-technical-spike.md#8-go--no-go-门槛)。

## Milestone 2：可用 Alpha（约 2–3 周）

目标：让 5–10 名内部用户真实使用会议 + 音乐场景。

范围：

- 刘海静止态、点击展开和收起
- 3–5 个应用行、滑杆、静音、活动状态
- 按 bundle ID 的音量记忆
- 无刘海菜单栏入口
- 引擎健康状态与一键恢复
- 基础自动更新/分发方案评估

暂不做：

- 输出设备手动选择
- 全局快捷键
- 高级动画
- 自动会议 Ducking

Alpha 指标：

- 核心任务中位数 ≤ 2 秒
- 一周内无“必须重启电脑”的音频事故
- ≥70% 测试用户在一周内至少使用 3 天
- 紫色隐私指示器不构成多数用户的退出原因

## Milestone 3：可靠 Beta（约 3–6 周）

目标：从“能用”进入“可以公开测试”。

范围：

- 更完整的蓝牙、HDMI、USB 设备矩阵
- 全屏、Spaces、多显示器和合盖行为
- 快捷键与键盘/VoiceOver 操作
- 输出设备选择器（验证通过后）
- 诊断包、崩溃报告、恢复历史
- 性能、能耗和长时间运行优化
- 安装、权限、卸载和故障恢复文档

Beta 退出条件：

- 24 小时 soak test 通过
- 支持矩阵中的设备切换成功率 ≥95%
- P95 控制生效延迟 ≤100 ms
- 已知无声类问题均可自动恢复或通过一次操作恢复

## Milestone 4：差异化验证（Beta 后）

按用户数据只选择一个方向实验：

1. 会议开始时自动压低指定音乐，结束后平滑恢复；或
2. 一键静音当前发声应用；或
3. 每应用最大音量保护。

不要同时开发三项。每项用一周原型验证使用频率，再决定是否进入正式版。

## 建议代码组织（创建工程后）

```text
NotchMixer/
├── App/
│   ├── NotchMixerApp.swift
│   └── AppLifecycle.swift
├── AudioCore/
│   ├── ProcessDiscovery/
│   ├── TapGraphObjCxx/
│   ├── MixerDSPCpp/
│   ├── Devices/
│   └── Recovery/
├── MixerDomain/
│   ├── Models/
│   ├── Settings/
│   └── UseCases/
├── MixerUI/
│   ├── NotchWindow/
│   ├── MixerPanel/
│   ├── MenuBarFallback/
│   └── Onboarding/
├── Diagnostics/
└── Tests/
    ├── AudioCoreTests/
    ├── MixerDomainTests/
    └── IntegrationTests/
```

真实工程是否使用多个 Swift Package/target，在 Milestone 0 根据构建复杂度决定；先保持模块边界，不为架构形式本身增加负担。

## 首批任务 Backlog

| ID | 任务 | 依赖 | 完成定义 |
|---|---|---|---|
| ENV-01 | 安装并选择完整 Xcode | 无 | `xcodebuild -version` 成功 |
| APP-01 | 创建 macOS 15+ 原生 App | ENV-01 | 本地签名运行，测试 target 通过 |
| TST-01 | 建立双音源与输出回环基线 | APP-01 | 可重复测量增益、串扰、延迟、声道和瞬态 |
| AUD-01 | 枚举 Audio Process | APP-01 | 输出 PID/bundle ID/running output，并监听变化 |
| AUD-02 | 完成单应用 Tap | AUD-01 | 独立捕获一个目标应用 |
| AUD-03 | 安全接管与原声回退 | AUD-02 | 引擎读取时处理音频，停止后原声恢复 |
| AUD-04 | 单通道 Gain/Mute | AUD-03 | 0/25/50/100% 和 mute 可重复验证 |
| AUD-05 | 三通道混音 | AUD-04 | 三应用独立控制，无串扰和明显削波 |
| DEV-01 | 默认输出设备监听 | AUD-03 | 设备/采样率变化产生串行重建事件 |
| REC-01 | 恢复状态机 | DEV-01 | 失败优先回退原声，支持有限重试 |
| OBS-01 | 实时安全诊断 | AUD-02 | 记录生命周期和指标，不记录音频内容 |
| UI-01 | 菜单栏调试面板 | AUD-04 | 可选择应用并实时调节 |
| UI-02 | 刘海窗口几何 | Spike Go | 内屏/外屏/全屏定位测试通过 |
| UI-03 | Mixer P0 交互 | UI-02, AUD-05 | 3–5 行应用完成两秒调音任务 |

## 评审节奏

- 每天结束保留一段可运行演示或测量结果，不以“代码已写”为完成。
- Day 2、Day 5 设置强制 Go/No-Go 评审。
- 每个音频故障都记录：触发条件、设备、采样率、OSStatus、是否自动恢复、恢复耗时。
- Spike 结束只回答三个问题：是否独立、是否稳定、是否安全回退。
