# Notch Mixer 工程约束

## 最高优先级：刘海面板输入不能回归

“点击穿透”在本项目里包含两个必须同时成立、不能互相替代的条件：

1. 可见刘海和展开面板必须接收第一次点击，按钮、菜单、音量条点击跳转及触控板连续拖动都必须可用。
2. 固定窗口中不可见的透明区域必须把点击交给下方应用，不能遮挡桌面或其他软件。

任何一项失败都属于阻断发布的问题，不能以“基本可用”或单元测试通过作为交付结论。

## 不得破坏的交互架构

- 保持单一固定尺寸的真实 `NSWindow`，不要增加位于控件之上的透明覆盖窗口。
- 使用全局和本地 `mouseMoved` 更新 `window.ignoresMouseEvents`。
- 使用 `NotchIslandHostingView.hitTest` 将窗口内部命中限制在当前可见刘海外形。
- 保持 `acceptsFirstMouse`，确保其他应用聚焦时第一次点击即可操作。
- 不要用 `leftMouseDragged` 切换整窗事件状态；滑杆按下后必须持续拥有拖动事件。
- compact、peek、expanded 的动画应在固定窗口内部完成，不要让 AppKit 窗口逐帧追随 SwiftUI 动画缩放。
- 展开状态下聚焦其他应用必须自动收起；菜单或弹出控件暂时失去 Key Window 不能误收起。

核心实现：

- `NotchMixer/MixerUI/NotchIsland/NotchIslandWindowController.swift`
- `NotchMixer/MixerUI/NotchIsland/NotchIslandHostingView.swift`
- `NotchMixer/MixerUI/NotchIsland/NotchIslandPresentation.swift`
- `NotchMixer/MixerUI/NotchIsland/NotchIslandView.swift`

架构参考与差异记录见 `docs/08-agent-island-interaction-review.md`。

## 修改交互代码后的强制验证

在宣称修复完成或发布新版本前，必须测试最终安装并正在运行的 `.app`，不能只测试 Xcode 构建目录里的产物。

自动化门禁：

- 运行完整测试套件。
- 运行 `NotchIslandPresentationTests`、`NotchIslandPointerRoutingTests` 和滑杆坐标/绑定测试。
- 执行 `git diff --check`、Release 构建、签名验证；高风险改动还要运行 AddressSanitizer 和静态分析。

真实界面门禁：

1. 先聚焦另一个应用，再第一次点击收起态刘海，确认一次展开。
2. 点击静音并恢复，确认按钮没有被透明层截获。
3. 点击音量轨道直接跳转数值。
4. 使用触控板连续拖动滑块，包含拖出轨道后继续移动。
5. 点击固定窗口中的透明区域，确认下方应用收到点击。
6. 聚焦另一个应用，确认展开面板自动收起。
7. 收起后再次执行首击展开，排除只在首次启动时可用。

如果自动化工具无法真实模拟触控板连续拖动，必须明确标注该项尚需真人验证，不能写成“实机拖动已通过”。

## 版本交付

- 每次交付记录实际安装包的版本号和 build 号。
- 提交前保持用户原有音量、静音状态不被测试改变。
- 交互门禁全部通过后才能提交、打版本标签并推送 Gitea。
