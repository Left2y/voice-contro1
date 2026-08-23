<p align="center">
  <img src="NotchMixer/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-256@2x.png" width="128" height="128" alt="Voice Contro1 Logo">
</p>

<h1 align="center">Voice Contro1</h1>

<p align="center">
  <strong>让每个应用的声音，回到自己的轨道。</strong><br>
  面向 macOS 15+ 的原生分应用音量控制器 · 刘海 & 状态栏双控制面 · 零驱动零延迟
</p>

<p align="center">
  <a href="https://github.com/Left2y/voice-contro1/releases/tag/v0.5.0"><img alt="Download Release" src="https://img.shields.io/badge/Download-v0.5.0--build26-35D6B4?style=for-the-badge&logo=apple"></a>
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15.0%2B-111111?style=for-the-badge&logo=apple">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6.0-F05138?style=for-the-badge&logo=swift&logoColor=white">
  <img alt="Universal Binary" src="https://img.shields.io/badge/Universal-arm64%20%7C%20x86__64-4A90E2?style=for-the-badge">
  <img alt="Privacy" src="https://img.shields.io/badge/Privacy-100%25%20On--Device-7C6CF2?style=for-the-badge">
</p>

<p align="center">
  <a href="#-痛点与解决方案">痛点与解决方案</a> •
  <a href="#-核心能力">核心能力</a> •
  <a href="#-与传统方案对比">方案对比</a> •
  <a href="#-安装与快速上手">安装与上手</a> •
  <a href="#-技术架构与工程亮点">技术架构</a> •
  <a href="#-隐私与安全承诺">隐私与安全</a> •
  <a href="#-常见问题-faq">FAQ</a> •
  <a href="#-本地开发">本地开发</a>
</p>

---

<table>
  <tr>
    <td width="50%" align="center" valign="top">
      <a href="docs/images/voice-contro1-mixer-build38.jpg">
        <img src="docs/images/voice-contro1-mixer-build38.jpg" width="100%" alt="Voice Contro1 双路应用混音面板">
      </a>
      <br>
      <sub><strong>高频独立混音面板</strong><br>QQ 音乐 + Safari 双路独立控制，含逐路像素波形、静音与 Solo。</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <a href="docs/images/voice-contro1-trust-center-build38.jpg">
        <img src="docs/images/voice-contro1-trust-center-build38.jpg" width="100%" alt="Voice Contro1 信任与诊断窗口">
      </a>
      <br>
      <sub><strong>信任与诊断中心</strong><br>透明展示本机处理边界、输出设备状态、耳机电量与系统音频诊断。</sub>
    </td>
  </tr>
</table>

> 💡 **版本说明**：当前稳定发布版为 **`v0.5.0 (Build 26)`**。正在迭代中的 Beta 候选版为 **`v0.6.0 (Build 38)`**（已包含设备保护、睡眠恢复、临时 Solo、蓝牙耳机电量展示与信任诊断中心）。

---

## 🎯 痛点与解决方案

### 为什么需要 Voice Contro1？

在 macOS 上，系统音量只能**全局统一调节**。当你正在参加 Zoom/腾讯会议、同时背景播放音乐或网页视频时：
- 会议声音太响，调低系统音量会把音乐也一起切小；
- 浏览器弹出广告爆音，你必须切回浏览器找到对应标签页手动点静音；
- 传统的第三方音频控制软件往往需要安装内核驱动（Kext/Audio Driver）、占用内存大、设置繁琐且价格昂贵。

### 我们的解决方案

**Voice Contro1** 将繁琐的交互路径压缩为**一次展开 + 一次拖动**：

```text
发现某个应用音量不合适
        │
        ▼
点击 MacBook 刘海下沿 或 状态栏图标（或按 ⇧⌘M）
        │
        ▼
直接拖动该应用的独立音量条 / 一键静音 / 一键 Solo
```

基于 macOS 15+ 原生 Core Audio `Process Tap` 技术，Voice Contro1 能够在**无音频驱动、零音频延迟、不写录音文件**的前提下，为每个发声应用建立独立的音量控制通道。

---

## ✨ 核心能力

| 功能 | 体验与技术描述 |
|---|---|
| 🎚️ **分应用独立音量** | 为会议、音乐、浏览器、游戏等发声应用分别设置 0–100% 音量衰减，互不干扰 |
| 🔇 **一键独立静音** | 单独静音目标应用，恢复时精确还原此前音量，不影响其他应用与系统主音量 |
| 🎯 **临时 Solo 模式** | 多路应用同时发声时，一键临时隔离只听目标应用；解除 Solo 自动精确还原原有静音与音量偏好 |
| 📊 **真实逐路像素波形** | 实时采集各通道 PCM Peak/RMS 能量，驱动复古像素方块波形滚动，拒绝虚假动画 |
| 🏝️ **刘海控制面 (Notch)** | 适配带物理刘海的 MacBook，支持收起、悬停预览与流畅展开，采用 macOS 26 Liquid Glass 质感 |
| 📍 **状态栏控制面 (Menu Bar)** | 适配所有 Mac（含无刘海设备及外接显示器），点击状态栏图标实时展开完整混音面板 |
| 🎧 **输出设备切换 & 电量** | 面板内无缝切换扬声器、AirPods、HDMI、USB 声卡；实时显示已连接蓝牙耳机的左右耳与充电盒电量 |
| 📌 **高频效率与偏好记忆** | 支持应用收藏置顶、忽略无用应用；记住每个应用在不同输出设备下的音量偏好 |
| ⚡ **全局快捷唤起** | 按 `⇧⌘M` 随时在屏幕中央/状态栏唤起面板，**无需**辅助功能或输入监控权限 |
| 🛡️ **极致隐私与零驱动** | 100% 本机内存实时处理，不写录音文件，不上传遥测数据，不读取麦克风与屏幕 |
| 🩹 **无感安全回退** | 当 Core Audio 异常或设备断开时，优先无缝恢复系统原声，绝不导致整机持续无声 |

---

## ⚖️ 与传统方案对比

| 维度 | 系统主音量 | 传统音频工具 (如 SoundSource) | 动态岛类面板小工具 | **Voice Contro1** |
|---|---|---|---|---|
| **控制粒度** | 全局统一 | 分应用 / 多通道 | 无或仅控制系统 | **分应用独立控制 (0-100%)** |
| **驱动依赖** | 无 | 需要安装 Virtual Audio Driver | 无 | **零驱动 (Core Audio Process Tap)** |
| **呼出速度** | 快捷键 | 菜单栏多级点击 | 刘海点击 | **刘海点击 / 状态栏 / `⇧⌘M` (< 2秒)** |
| **音频延迟** | 0 ms | 存在额外缓冲延迟 | 不适用 | **< 20 ms 稳态延迟 (无感)** |
| **系统安全性** | 极高 | 驱动崩溃可能导致整机无声 | 较高 | **全自动安全回退原生输出** |
| **隐私保护** | 100% | 视软件而定 | 视软件而定 | **100% 本机处理，零网络上传** |

---

## 🚀 安装与快速上手

### 系统要求

- **操作系统**：macOS 15.0 (Sequoia) 或更高版本
- **芯片架构**：Universal Binary（同时原生支持 Apple Silicon M1/M2/M3/M4 与 Intel 芯片）

### 30 秒安装步骤

1. 前往 [GitHub Releases](https://github.com/Left2y/voice-contro1/releases/tag/v0.5.0) 下载最新安装包 `Voice.Contro1-0.5.0-build26.zip` 并解压。
2. 将 `Voice Contro1.app` 拖入 `/Applications`（应用程序）文件夹。
3. 首次启动时，若 macOS 提示“无法验证开发者”：
   - 在 Finder 中右键点击 `Voice Contro1.app` 选择 **“打开”**；
   - 或前往 **系统设置 → 隐私与安全性**，点击 **“仍要打开”**。
4. 首次运行时，在系统权限弹窗中允许 **“系统音频录制”**（仅用于 Process Tap 捕获，绝不上报或写盘）。
5. 启动后应用驻留于刘海与菜单栏，不占用 Dock 栏。

> ℹ️ **权限说明**：Voice Contro1 使用固定的 Bundle ID `com.cyleft.NotchMixer`，确保后续升级时无需重复授予音频权限。

---

## 🛠️ 技术架构与工程亮点

```text
Voice Contro1/
├── AudioCore/           # Core Audio Engine (Process Tap, Aggregate Device, DSP & Output Router)
├── MixerUI/
│   ├── NotchIsland/     # 刘海控制面 (AppKit Frame 0.24s 动画, Smooth Click-through)
│   └── MenuBarFallback/ # 状态栏面板 (NSStatusItem + NSWindow 极致事件路由)
├── Diagnostics/         # 本机诊断与健康监测中心 (Zero Telemetry)
└── App/                 # 应用生命周期、全局快捷键与持久化设置
```

1. **Core Audio Process Tap 音频引擎**：
   - 使用 macOS 15 新增的 `AudioHardwareCreateProcessTap` API；
   - 单 IOProc 统一调度多路音频 Tap，采用淡入淡出事务平滑增益调整，彻底消除爆音与音画不同步；
   - 看门狗心跳监测 PCM 帧有效性，异常时 100% 自动降级回退系统原声。

2. **双层不透明/透明 AppKit 窗口交互架构**：
   - 解决透明面板在 macOS 上容易遮挡下方网页/应用点击的痛点；
   - 前端 Key 内容窗与底层装饰窗同轴同步网格对齐，实现**透明区域 100% 鼠标穿透**，点击控件 100% 实时响应。

3. **高性能 UI 渲染与 RunLoop 调度**：
   - 将所有通道波形更新统一合并至应用级 30 Hz 时钟快照；
   - 用户拖动 Slider 或展开菜单期间，自动暂停波形绘制，确保触控板拖动极度丝滑流畅。

---

## 🔒 隐私与安全承诺

Voice Contro1 严格遵循**隐私第一**原则：

- 🛡️ **仅内存实时处理**：所有音频数据仅在 RAM 中进行增益计算，绝不写入任何临时文件或录音文件。
- 🚫 **零网络上传**：软件没有任何远程遥测、数据追踪或云端分析 SDK，不上传任何个人信息与播放历史。
- 🎙️ **无敏感权限请求**：**不请求**麦克风权限，**不请求**屏幕录制/截屏权限，**不请求**辅助功能权限。
- 📋 **透明可查**：提供“信任与诊断中心”，用户可一键查看本机权限状态、音频设备状态与操作计数。

---

## ❓ 常见问题 (FAQ)

### Q1: 为什么面板中看不到我正在播放的应用？
请确认该应用**此时确实正在输出声音**。如果刚安装软件，请检查“系统设置 → 隐私与安全性 → 仅系统音频”中是否已勾选 Voice Contro1，然后在面板中点击刷新。

### Q2: macOS 顶部为什么会出现紫色的音频录制指示点？
这是 macOS 系统对所有使用 `Core Audio Process Tap` API 软件的统一安全提示，代表当前有应用在读取系统音频流。Voice Contro1 仅在本地进行音量衰减计算。

### Q3: 使用蓝牙耳机（如 AirPods）时音量控制生效吗？
完全生效！Voice Contro1 会自动跟随系统默认输出设备的切换，并在切换设备时自动保持你针对不同应用设置的音量比例。在 0.6.0+ 版本中还能直观查看耳机电量。

### Q4: 如何在没有刘海的 Mac 或外接显示器上使用？
无刘海设备或外接显示器上，Voice Contro1 会自动启用**状态栏控制面**。点击顶部状态栏的像素音轨图标即可展开完整混音面板，功能与刘海版完全一致。

---

## 💻 本地开发

如需自行编译或参与开发，请确保开发环境满足：macOS 15+、Xcode 16+、XcodeGen 2.46+、Swift 6。

```bash
# 1. 克隆仓库并生成 Xcode 工程
make project

# 2. 编译项目
make build

# 3. 执行完整单元与窗口集成测试 (180+ Test Cases)
make test

# 4. 执行 Core Audio 硬件集成测试
make integration-test

# 5. 编译 Universal Release 并安装到本地 Applications
make install-local
```

---

## 📜 路线图与致谢

- 详细开发路线图见 [docs/11-post-v0.4-product-roadmap.md](docs/11-post-v0.4-product-roadmap.md)
- 版本变更历史见 [CHANGELOG.md](CHANGELOG.md)
- 第三方开源致谢见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

<p align="center">
  Made with ❤️ for macOS power users.
</p>
