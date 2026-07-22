# Notch Mixer

Notch Mixer 是一个面向 macOS 的分应用音量控制器。它把正在发声的应用收进刘海下方的展开面板，让用户不离开当前应用，就能单独调低会议、调高音乐或静音某个应用。

当前状态：**0.1.0 Alpha 首个可用版本**。已完成分应用 Process Tap、实时 Gain/Mute、多应用独立混音、设置记忆、输出拓扑监听、心跳自恢复和故障时优先恢复原声。当前是已通过内置扬声器实机验收的内测 Alpha，还不等于已完成 8/24 小时和全设备矩阵的 Beta。

## 当前产品决定

- 首版目标系统：macOS 15+
- 首版使用公开 Core Audio Process Tap，不做音频驱动
- 控制粒度：应用级，不承诺浏览器标签页级
- 默认入口：内置刘海下沿热区；无刘海屏幕退化为菜单栏入口
- 第一优先级：音频稳定与故障恢复；刘海动效在技术 Spike 通过后实施

## 已验证能力

- Safari 与 QQ 音乐同时播放：分别应用 25% / 50% 增益。
- 单独静音 Safari：QQ 音乐保持 50%，无串扰。
- 恢复原声：销毁 Tap 后两个音源进程仍继续播放。
- 60 秒硬件耐久测试：回调心跳无停滞，20% / 80% 动态切换，非法样本数为 0。
- Core Audio 启动异常：UI 在 5 秒超时并恢复可操作，后台调用迟到返回后自动清理，同一应用禁止并发重试。

## 规划文档

- [产品规格](docs/01-product-spec.md)
- [技术 Spike](docs/02-technical-spike.md)
- [开发路线图](docs/03-development-roadmap.md)
- [决策记录](docs/04-decisions.md)
- [Spike 执行日志](docs/05-spike-log.md)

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

当前应用使用菜单栏入口。点击波形图标可查看正在发声的应用，拖动滑杆会首次创建该应用的音频通道。macOS 会请求“系统录音”权限；音频只在本机实时处理，不会存储或上传。通道失败时显示“已回退”，可重试或选择“原声”。

## 当前边界与下一里程碑

- 已验证 macOS 26.5.1 + MacBook Pro 内置扬声器；AirPods、HDMI、USB 声卡和设备热切换还需矩阵验收。
- Alpha 为保护原声，当默认输出本身已是聚合设备、同时暴露输入通道，或输出不是可安全处理的 32-bit Float 格式时，不会接管。
- 已完成菜单栏最小控制面；刘海展开窗、权限引导页、更广设备矩阵和 8/24 小时 soak 属于下一阶段。
