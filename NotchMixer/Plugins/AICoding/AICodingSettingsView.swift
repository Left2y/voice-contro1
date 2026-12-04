import SwiftUI

struct AICodingSettingsView: View {
    @ObservedObject var store: AICodingStore

    @State private var balanceInputs: [String: String] = [:]
    @State private var newOverrideModelKey = ""
    @State private var newOverrideInputRate = ""
    @State private var newOverrideOutputRate = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("计价与显示") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示币种").font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9))
                        Text("按内置参考汇率 (1 USD ≈ ¥\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), store.pricingCatalog.usdToCNYRate))) 换算")
                            .font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.46))
                    }
                    Spacer()
                    Picker("显示币种", selection: $store.currency) {
                        Text("USD ($)").tag(AICurrency.usd)
                        Text("CNY (¥)").tag(AICurrency.cny)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 148)
                }
            }

            card("直连额度探测（不依赖 Magpie）") {
                PluginToggleRow(title: "启用直连与本地缓存探测", subtitle: "自动探测 Antigravity 本地 RPC、各客户端缓存及多 Agent 会话，不依赖 Magpie", isOn: $store.enableDirectQuotaProbes)
                    .tint(PluginPalette.mint)
                if store.enableDirectQuotaProbes {
                    PluginHairline()
                    PluginToggleRow(title: "查询已登录的云端额度接口", subtitle: "复用 Claude / Codex / Gemini / Cursor / Copilot 本机登录态查询实时额度（120s 缓存防限流）", isOn: $store.enableDirectCloudAPIs)
                        .tint(PluginPalette.mint)
                }
            }

            card("Magpie 本地网关") {
                PluginToggleRow(title: "连接 Magpie 网关获取实时配额", subtitle: "关闭或未运行时自动由直连探测与本地日志接管，不伪造配额数据", isOn: $store.useMagpieGateway)
                    .tint(PluginPalette.mint)
                if store.useMagpieGateway {
                    HStack(spacing: 8) {
                        TextField("http://127.0.0.1:3425", text: $store.magpieGatewayURLString)
                            .textFieldStyle(.roundedBorder).font(.system(size: 11, design: .monospaced))
                        Button("默认") { store.resetMagpieGatewayURL() }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                PluginHairline()
                PluginToggleRow(title: "网关未运行时读取 ~/.config/magpie 本地缓存", subtitle: "可在 Magpie 退出后保留 DeepSeek / Kimi / OpenCode Go 等最近配额与余额", isOn: $store.readLocalMagpieCacheFallback)
                    .tint(PluginPalette.mint)
            }

            card("联动偏好") {
                PluginToggleRow(title: "AI 会话运行时自动保持唤醒", subtitle: "仅在有活跃 Agent 会话期间阻止系统休眠，结束后自动释放", isOn: $store.autoKeepAwakeOnActiveAI)
                    .tint(PluginPalette.mint)
                PluginHairline()
                PluginToggleRow(title: "待确认时短暂压低媒体音量 (Audio Ducking)", subtitle: "当 Agent 进入 waitingApproval 状态时提醒用户审批", isOn: $store.audioDuckOnWaitingApproval)
                    .tint(PluginPalette.mint)
            }

            card("自定义 API 余额") {
                PluginToggleRow(title: "显示手动或网关 API 账户余额", subtitle: "关闭时不显示估算余额，避免误导", isOn: $store.customAPIBalanceEnabled)
                    .tint(PluginPalette.mint)
                if store.customAPIBalanceEnabled {
                    ForEach(AIProviderKind.trackedDefaultProviders, id: \.rawValue) { provider in
                        HStack(spacing: 8) {
                            Text(provider.displayName).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.82)).frame(width: 96, alignment: .leading)
                            TextField("USD 余额 (可选)", text: Binding(
                                get: { balanceInputs[provider.rawValue] ?? "" },
                                set: { v in
                                    balanceInputs[provider.rawValue] = v
                                    let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if t.isEmpty { store.setCustomBalanceUSD(nil, for: provider) }
                                    else if let p = Double(t), p >= 0 { store.setCustomBalanceUSD(p, for: provider) }
                                }
                            )).textFieldStyle(.roundedBorder).font(.system(size: 10.5, design: .monospaced))
                            if store.customBalancesUSD[provider.rawValue] != nil {
                                Button("清除") { balanceInputs[provider.rawValue] = ""; store.setCustomBalanceUSD(nil, for: provider) }
                                    .buttonStyle(.plain).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.55))
                            }
                        }
                    }
                }
            }

            card("自定义模型单价覆盖 ($ / 1M Tokens)") {
                HStack(spacing: 6) {
                    TextField("模型名 (如 claude-sonnet-4-5)", text: $newOverrideModelKey).textFieldStyle(.roundedBorder).font(.system(size: 10, design: .monospaced))
                    TextField("输入 $", text: $newOverrideInputRate).textFieldStyle(.roundedBorder).font(.system(size: 10, design: .monospaced)).frame(width: 68)
                    TextField("输出 $", text: $newOverrideOutputRate).textFieldStyle(.roundedBorder).font(.system(size: 10, design: .monospaced)).frame(width: 68)
                    Button("添加") { addCustomOverride() }.buttonStyle(.bordered).controlSize(.small)
                }
                let overrides = store.pricingCatalog.customOverrides.sorted { $0.key < $1.key }
                if overrides.isEmpty {
                    Text("当前使用内置 Claude / GPT-5 / o3 / Gemini / DeepSeek / Kimi 单价表").font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.45))
                } else {
                    ForEach(overrides, id: \.key) { item in
                        HStack {
                            Text(item.key).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.84))
                            Spacer()
                            Text("In $\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), item.value.inputPerMillionUSD)) · Out $\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), item.value.outputPerMillionUSD))")
                                .font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.white.opacity(0.58))
                            Button("移除") { store.removeCustomModelPricing(forModel: item.key) }
                                .buttonStyle(.plain).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.orange.opacity(0.9))
                        }
                    }
                    Button("恢复全部默认单价") { store.resetCustomModelPricing() }
                        .buttonStyle(.plain).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.56))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear {
            balanceInputs = store.customBalancesUSD.mapValues { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0) }
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.66))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pluginCard(strokeOpacity: 0.065, padding: 12)
    }

    private func addCustomOverride() {
        let key = TokenPricingCatalog.normalizeModelName(newOverrideModelKey)
        guard !key.isEmpty, !TokenPricingCatalog.isSyntheticModel(key),
              let inputRate = Double(newOverrideInputRate.trimmingCharacters(in: .whitespacesAndNewlines)),
              let outputRate = Double(newOverrideOutputRate.trimmingCharacters(in: .whitespacesAndNewlines)),
              inputRate >= 0, outputRate >= 0 else { return }
        store.setCustomModelPricing(ModelPricing(modelKey: key, displayName: key, inputPerMillionUSD: inputRate, outputPerMillionUSD: outputRate))
        newOverrideModelKey = ""; newOverrideInputRate = ""; newOverrideOutputRate = ""
    }
}
