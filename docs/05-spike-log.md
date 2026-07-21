# Notch Mixer Spike 执行日志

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
