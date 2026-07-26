# Notch Mixer

Notch Mixer 是一个面向 macOS 的分应用音量控制器。它把正在发声的应用收进刘海下方的展开面板，让用户不离开当前应用，就能单独调低会议、调高音乐或静音某个应用。

当前状态：**0.1.0 Alpha 高可用内测版**。已完成分应用 Process Tap、共享输出图中的独立 Gain/Mute、多应用混音、刘海三态控制面、设置记忆、输出拓扑监听、心跳自恢复、单实例保护和故障时优先恢复原声。当前是内置扬声器内测 Alpha，还不等于已完成 8/24 小时和全设备矩阵的 Beta。

## 当前产品决定

- 首版目标系统：macOS 15+
- 首版使用公开 Core Audio Process Tap，不做音频驱动
- 控制粒度：应用级，不承诺浏览器标签页级
- 默认入口：内置刘海下沿热区；无刘海屏幕退化为菜单栏入口
- 第一优先级：音频稳定与故障恢复；刘海界面始终保留菜单栏后备入口

## 已验证能力

- Safari 与 QQ 音乐同时播放：分别应用 25% / 50% 增益。
- 单独静音 Safari：QQ 音乐保持 50%，无串扰。
- 恢复原声：销毁 Tap 后两个音源进程仍继续播放。
- 60 秒硬件耐久测试：回调心跳无停滞，20% / 80% 动态切换，非法样本数为 0。
- Core Audio 启动异常：UI 限时回退并恢复可操作，后台调用迟到返回后自动清理，同一应用禁止并发重试；失败不会改写用户下次启动时的接管意愿。
- 多应用共享一个聚合设备和一个 IOProc，各应用保留独立 DSP 增益，避免多套输出设备争用扬声器导致串扰。
- 刘海控制面：收起、悬停预览、点击展开三态通过；音量、静音、全部原声、刷新和 Escape 收起实机操作通过。
- 多屏与桌面行为：优先选择带刘海的内置屏幕，屏幕参数变化后自动重定位，锁屏隐藏、解锁恢复，透明区域点击穿透。
- 单实例与后备入口：重复启动不会恢复第二套音频 Tap；无物理刘海时仅显示菜单栏入口。
- 界面可用性：滑杆轨道、百分比与电平层级更清楚，关键按钮命中区扩大，复制诊断有成功反馈，VoiceOver 可读出当前控制状态。

## 规划文档

- [产品规格](docs/01-product-spec.md)
- [技术 Spike](docs/02-technical-spike.md)
- [开发路线图](docs/03-development-roadmap.md)
- [决策记录](docs/04-decisions.md)
- [Spike 执行日志](docs/05-spike-log.md)
- [代码与体验审阅](docs/06-code-and-ux-audit.md)

## 本地开发

环境要求：

- macOS 15+
- Xcode 26.6 或兼容版本
- XcodeGen 2.46+

生成工程并运行测试：

```bash
make project
make test
```

权限型硬件测试（会播放测试音）：

```bash
make integration-test
```

Safari + QQ 音乐真实应用验收：先让两个应用同时播放，再运行：

```bash
make real-app-test
```

用 Xcode 打开：

```bash
open NotchMixer.xcodeproj
```

构建通用 Release 并安装到项目上级目录：

```bash
make install-local
```

工程中的 Debug、Release 以及 `install-local` 都会写入同一个稳定的 Designated Requirement，避免每次开发构建因为临时签名哈希变化而丢失“仅系统录音”权限。首次从旧签名迁移时仍需在系统弹窗中允许一次，或在“系统设置 → 隐私与安全性 → 录屏与系统录音 → 仅系统录音”中将 NotchMixer 关闭再开启一次；之后同一 Bundle ID 的本地构建可以沿用授权。

应用启动后会在目标屏幕顶部中央显示刘海控制面：悬停进入预览，点击展开完整应用音量列表，点击顶部箭头或按 Escape 收起。菜单栏波形图标作为无刘海屏幕和异常场景的后备入口。拖动滑杆会首次创建该应用的音频通道。macOS 会请求“系统音频录制”权限；音频只在本机实时处理，不会存储或上传。通道失败时显示回退信息，可重试或保持原声。

刘海窗口架构参考了 MIT 许可的 [Agent Island](https://github.com/tristan666666/agent-island)，具体许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。Notch Mixer 的混音界面、焦点策略和音频交互为本项目实现。

## 当前边界与下一里程碑

- 已验证 macOS 26.5.1 + MacBook Pro 内置扬声器；AirPods、HDMI、USB 声卡和设备热切换还需矩阵验收。
- Alpha 为保护原声，当默认输出本身已是聚合设备、同时暴露输入通道，或输出不是可安全处理的 32-bit Float 格式时，不会接管。
- 已完成刘海三态控制面和菜单栏后备入口；首次权限引导页、更广设备矩阵和 8/24 小时 soak 属于下一阶段。
