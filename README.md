# Notch Mixer

Notch Mixer 是一个面向 macOS 的分应用音量控制器。它把正在发声的应用收进刘海下方的展开面板，让用户不离开当前应用，就能单独调低会议、调高音乐或静音某个应用。

当前状态：**Milestone 0 已完成，Audio Spike Day 1 进行中**。仓库已经包含可构建的 macOS 菜单栏调试壳、Core Audio 进程枚举和首批领域测试；尚未创建 Process Tap，也没有接管系统声音。

## 当前产品决定

- 首版目标系统：macOS 15+
- 首版使用公开 Core Audio Process Tap，不做音频驱动
- 控制粒度：应用级，不承诺浏览器标签页级
- 默认入口：内置刘海下沿热区；无刘海屏幕退化为菜单栏入口
- 第一优先级：音频稳定与故障恢复；刘海动效在技术 Spike 通过后实施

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

用 Xcode 打开：

```bash
open NotchMixer.xcodeproj
```

当前调试壳是菜单栏应用。点击波形图标可查看 Core Audio 已连接的进程、bundle ID、进程聚合结果和 `IsRunningOutput` 状态。绿色状态点只表示进程正在运行输出 I/O，不代表已经验证到实际音频电平。

## 下一里程碑

完成单应用 Process Tap → Gain/Mute → 当前物理输出闭环，并验证引擎停止读取后原生声音自动恢复；通过后再扩展到三应用并发混音。
