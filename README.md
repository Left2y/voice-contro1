<p align="center">
  <img
    src="NotchMixer/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-256@2x.png"
    width="144"
    height="144"
    alt="Voice Contro1 图标"
  >
</p>

<h1 align="center">Voice Contro1</h1>

<p align="center">
  <strong>让每个应用的声音，回到自己的轨道。</strong><br>
  面向 macOS 的分应用音量控制器，在刘海或状态栏里快速调节正在发声的应用。
</p>

<p align="center">
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-111111?logo=apple">
  <img alt="Voice Contro1 0.5.0" src="https://img.shields.io/badge/version-0.5.0-35D6B4">
  <img alt="Universal Binary" src="https://img.shields.io/badge/Universal-arm64%20%2B%20x86__64-4A90E2">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white">
  <img alt="Internal Beta" src="https://img.shields.io/badge/status-Internal%20Beta-7C6CF2">
</p>

<p align="center">
  <a href="https://github.com/Left2y/voice-contro1/releases/tag/v0.5.0"><strong>下载 0.5.0</strong></a>
  ·
  <a href="CHANGELOG.md">版本记录</a>
  ·
  <a href="#本地开发">本地开发</a>
  ·
  <a href="docs/11-post-v0.4-product-roadmap.md">后续路线图</a>
</p>

<table>
  <tr>
    <td width="55%" align="center" valign="top">
      <a href="docs/images/voice-contro1-mixer-build38.jpg">
        <img
          src="docs/images/voice-contro1-mixer-build38.jpg"
          height="395"
          alt="Voice Contro1 双路应用混音面板"
        >
      </a>
      <br>
      <sub><strong>高频混音面板</strong><br>QQ 音乐 + Safari 双路独立控制，含逐路波形、静音与 Solo。</sub>
    </td>
    <td width="45%" align="center" valign="top">
      <a href="docs/images/voice-contro1-trust-center-build38.jpg">
        <img
          src="docs/images/voice-contro1-trust-center-build38.jpg"
          height="395"
          alt="Voice Contro1 信任与诊断窗口"
        >
      </a>
      <br>
      <sub><strong>信任与诊断</strong><br>明确本机处理边界、权限、输出设备与试用健康信号。</sub>
    </td>
  </tr>
</table>

> 开发中的公开 Beta 候选为 `0.6.0 (38)`；设备保护与睡眠恢复已完成，新增
> 首次成功、Solo、信任中心和当前蓝牙播放设备电量后的真人门禁仍待复核，Developer ID 签名与
> 公证也尚未补齐。当前可下载的稳定内测包仍是 `0.5.0 (26)`。进度见
> [公开 Beta 就绪清单](docs/12-public-beta-readiness.md)。

---

## Voice Contro1 是什么

macOS 的系统音量只能统一改变全部声音。会议、音乐和浏览器同时播放时，
想单独调低其中一个应用，通常还要切回那个应用寻找自己的音量入口。

Voice Contro1 把这条路径缩短为一次展开和一次拖动：

```text
发现某个应用太响
        ↓
展开刘海面板或点击状态栏图标
        ↓
直接调节该应用，不影响其他声音
```

它使用 macOS 公开的 Core Audio Process Tap，在本机为每个发声应用建立独立
控制通道，不安装音频驱动，也不会录制或上传音频。

## 核心能力

| 能力 | 体验 |
|---|---|
| 分应用音量 | 为会议、音乐、浏览器等发声应用分别设置 0–100% 音量 |
| 独立静音 | 只静音目标应用，其他应用和系统总音量不受影响 |
| 临时 Solo | 两路以上已经接管时，一键只保留目标应用；恢复后回到此前精确静音状态，不改写长期偏好 |
| 真实逐路电平 | 每条音频线路显示自己的像素方块波形，不用统一动画伪造 |
| 刘海控制面 | 带物理刘海的 MacBook 支持收起、悬停预览和点击展开 |
| 状态栏控制面 | 所有 Mac 都可以从状态栏打开完整面板，无刘海设备直接使用 |
| 输出设备切换 | 在面板内选择扬声器、屏幕、耳机、AirPlay 或虚拟设备 |
| 设备电量 | 当当前蓝牙播放设备向 macOS 报告可用电量时，在状态和诊断中显示；左右耳与充电盒明细可在信任中心查看 |
| 使用偏好记忆 | 记住每个应用在不同输出设备下的音量、静音和最近使用状态 |
| 高频操作 | 收藏置顶、忽略/恢复应用、点击轨道跳转、触控板连续拖动 |
| 快捷唤起 | 在任意应用按 `⇧⌘M` 打开控制面，不需要辅助功能权限 |
| 安全回退 | 捕获或输出链路异常时优先恢复系统原声，并提供重试入口 |
| 信任与诊断 | 在面板底部查看权限、设备、本机试用计数并主动复制诊断；应用不会自动上传遥测 |

刘海和状态栏只是两个入口。它们共享同一个音频引擎、应用列表和设置，
切换入口不会重建音频线路，也不会丢失刚刚调好的音量。

## 下载

当前封装版本：

| 项目 | 内容 |
|---|---|
| 版本 | `0.5.0` |
| Build | `26` |
| 系统要求 | macOS 15.0 或更高 |
| 架构 | Universal，支持 Apple Silicon 与 Intel |
| 文件 | `Voice.Contro1-0.5.0-build26.zip` |
| SHA-256 | `30af23bfc1cabbc726099ecf46c822fe1740d8380a987541f50f63deb840b591` |

- [GitHub Release 与安装包](https://github.com/Left2y/voice-contro1/releases/tag/v0.5.0)

> 当前是内部测试包，使用稳定的本地临时签名，但尚未使用 Apple Developer ID
> 签名和公证，也没有自动更新。请只从上面的项目 Release 页面下载。

## 安装

1. 下载 `Voice.Contro1-0.5.0-build26.zip` 并解压。
2. 将 `Voice Contro1.app` 移入 `/Applications`，不要长期从下载目录或多个副本运行。
3. 首次启动如果 macOS 提示无法验证开发者，在 Finder 中右键应用并选择
   “打开”；仍被阻止时，前往“系统设置 → 隐私与安全性”选择“仍要打开”。
4. 在系统权限弹窗中允许 Voice Contro1 访问“系统音频录制”，然后重新打开应用。
5. 应用不会显示在 Dock；请从屏幕刘海、状态栏像素图标或 `⇧⌘M` 打开。

Voice Contro1 继续使用稳定的 Bundle ID `com.cyleft.NotchMixer`，这是为了让
已授予的系统音频录制权限在升级和更名后仍能延续。

## 三十秒上手

1. 先让两个应用同时播放声音，例如 Safari 视频和 QQ 音乐。
2. 点击刘海区域，或点击状态栏里的像素波形图标。
3. 点击音量轨道可以直接跳转；按住圆点并使用鼠标或触控板可连续拖动。
4. 点击每行左侧的扬声器按钮，只静音或恢复这一条应用。
5. 两路以上已经进入独立控制后，点击 `SOLO` 可临时只保留目标应用；再次点击或使用底部“恢复 Solo”返回原状态。
6. 点击底部输出设备名称，可以切换当前播放设备；盾牌按钮打开“信任与诊断”。
7. 点击顶部收起按钮、按 `Esc`，或聚焦到其他应用，面板会自动收起。

第一次调节某个应用时，Voice Contro1 会为它建立独立音频通道。创建过程失败时
会保持原声，不会为了接管单个应用而让整台 Mac 静音。

## 权限与隐私

Voice Contro1 只请求完成分应用音量所需的系统音频捕获权限：

- 音频样本只在本机内存中实时处理，不写入录音文件。
- 不上传音频、应用列表、音量设置或诊断信息。
- 音量调节、静音、Solo 和恢复次数只以聚合计数保存在本机；只有用户主动复制诊断时才进入剪贴板。
- 不捕获屏幕画面，也不读取麦克风。
- 应用音量、静音、收藏和设备偏好保存在本机。
- 全局快捷键不依赖辅助功能或输入监控权限。

macOS 可能在菜单栏显示系统音频捕获的隐私指示，这是公开 Process Tap 的正常
系统行为。

## 兼容性与当前边界

| 项目 | 当前状态 |
|---|---|
| MacBook Pro 内置扬声器 | 已完成主要开发与实机验证 |
| Safari + QQ 音乐双路控制 | 已验证独立音量、静音与无串扰 |
| 刘海与状态栏双入口 | 已验证首击、两路拖动、设备菜单与透明区域穿透 |
| Apple Silicon / Intel | Universal Release 已构建验证 |
| AirPods、HDMI、USB 声卡 | 已实现识别与切换，仍需完整设备矩阵验收 |
| 8/24 小时耐久 | 60 秒硬件耐久已通过，长时间 soak 仍属下一阶段 |

还需要注意：

- 控制粒度是应用，不是浏览器标签页；同一浏览器里的多个标签通常聚合为一条。
- 只提供 0–100% 衰减，不做超过 100% 的音量增强。
- 不提供麦克风混音、录音、EQ、Audio Unit 或多设备同时输出。
- 默认输出本身是聚合设备、包含输入通道，或不是可安全处理的 32-bit Float
  格式时，当前版本会保持原声而不强行接管。
- 受 DRM 或系统保护的音频可能不会作为可控制应用出现。

当前版本是交互性能内测版，不在完成更广设备矩阵与 8/24 小时耐久之前标记为
公开 Beta。

## 常见问题

### 找不到正在播放的应用

确认应用此刻确实在输出声音，并检查“系统设置 → 隐私与安全性 →
录屏与系统录音 → 仅系统音频”中已经允许 Voice Contro1。然后回到面板点击刷新。

### 每次启动都重复询问系统音频权限

只保留 `/Applications/Voice Contro1.app` 这一份正式副本，退出旧的
`NotchMixer.app` 或其他构建目录中的副本。在系统权限页关闭再重新打开
Voice Contro1 的权限，然后从固定路径重新启动。

### 调节后没有生效，或通道显示回退状态

先点击对应通道的“重试”。如果输出设备不满足当前安全条件，选择“保持原声”
或“全部原声”，再切回内置扬声器测试。Voice Contro1 的失败策略始终是恢复
原声，而不是继续占用一条异常链路。

### 看不到刘海界面

无物理刘海的 Mac 不会创建模拟刘海窗口，请使用状态栏图标或 `⇧⌘M`。
带刘海设备如果当前使用外接主屏，也可以直接使用状态栏入口。

### 下载后 macOS 拒绝打开

当前内测包尚未公证。请在 Finder 中右键应用选择“打开”，或前往
“系统设置 → 隐私与安全性”确认“仍要打开”。后续公开 Beta 会补齐
Developer ID 签名、公证和更新闭环。

## 发布质量

`0.5.0 (26)` 封版已经完成：

- 完整测试套件：165 项执行，4 个环境型用例按设计跳过，0 失败。
- AddressSanitizer 完整套件：0 失败，无内存诊断。
- Xcode 静态分析通过。
- Universal Release 同时包含 `arm64` 与 `x86_64`。
- 深度签名验证、Bundle 版本、AppIcon rendition 与 ZIP 完整性验证通过。
- 最终安装包的真实触控板连续拖动、第二路滑杆、设备菜单首击、透明区域穿透
  和拖动态圆点已经由用户确认。

更完整的审计和测试记录见
[0.5–0.7 后续路线图](docs/11-post-v0.4-product-roadmap.md)。

## 本地开发

### 环境

- macOS 15+
- Xcode 26 或兼容版本
- XcodeGen 2.46+
- Swift 6

### 生成工程、构建与测试

```bash
make project
make build
make test
```

运行需要系统音频权限、会播放测试音的硬件集成测试：

```bash
make integration-test
```

Safari 与 QQ 音乐同时播放时，可以运行真实应用验收：

```bash
make real-app-test
```

构建 `arm64 + x86_64` Universal Release，并安装到项目上级目录：

```bash
make install-local
```

用 Xcode 打开工程：

```bash
open NotchMixer.xcodeproj
```

工程中的 Debug、Release 和 `install-local` 使用相同 Bundle ID 与稳定
Designated Requirement，避免普通本地迭代因为签名哈希变化而反复丢失系统
音频权限。

## 项目结构

```text
NotchMixer/
├── App/                 应用生命周期与共享状态
├── AudioCore/           Process Tap、共享音频图、DSP 与输出设备
├── MixerUI/
│   ├── NotchIsland/     刘海三态控制面
│   └── MenuBarFallback/ 状态栏完整控制面
├── Diagnostics/         健康状态与诊断信息
└── Resources/           Info.plist、签名要求与 AppIcon

NotchMixerTests/         单元、窗口、交互与音频集成测试
TestAssets/              浏览器音频验收辅助页面
docs/                    产品、架构、审计与路线图
```

## 设计与技术文档

- [产品规格](docs/01-product-spec.md)
- [技术 Spike](docs/02-technical-spike.md)
- [开发路线图](docs/03-development-roadmap.md)
- [决策记录](docs/04-decisions.md)
- [代码与体验审阅](docs/06-code-and-ux-audit.md)
- [0.3 代码与实机审阅](docs/07-v0.3-audit.md)
- [Agent Island 交互审阅](docs/08-agent-island-interaction-review.md)
- [0.4 双形态窗口审阅](docs/09-v0.4-dual-surface-review.md)
- [0.5–0.7 后续路线图](docs/11-post-v0.4-product-roadmap.md)
- [版本记录](CHANGELOG.md)

## 致谢与第三方声明

刘海窗口方向参考了 MIT 许可的
[Agent Island](https://github.com/tristan666666/agent-island)，交互性能设计审阅了
[TokenTracker](https://github.com/xiufengsun/TokenTracker)。Voice Contro1 的
分应用混音、共享音频图、窗口职责拆分、输入策略和像素波形均为本项目实现。

具体第三方许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
