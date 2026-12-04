import SwiftUI

struct AICodingTabView: View {
    @ObservedObject var store: AICodingStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var filterChipNamespace
    @State private var selectedProviderFilter: AIProviderKind?

    var body: some View {
        let smoothMotion = AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)
        VStack(spacing: 10) { headerBar; PluginHairline(); dualColumnBody }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(smoothMotion, value: store.hasWaitingApproval)
            .accessibilityElement(children: .contain).accessibilityLabel("AI 编程监控面板")
    }

    private var headerBar: some View {
        let totalCostText = store.pricingCatalog.formatCost(usd: store.totalEstimatedCostUSD, currency: store.currency)
        let summary = "\(store.activeSessionCount) 活跃会话 · 今日 \(TokenPricingCatalog.formatCompactUSD(store.todayEstimatedCostUSD)) · 累计 \(AITokenBreakdown.formatCompactCount(store.totalTokens.totalTokens)) (\(totalCostText))"

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text("AI 编程").font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    gatewayBadge
                }
                Text(summary).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            if store.hasWaitingApproval {
                HStack(spacing: 4) {
                    Circle().fill(PluginPalette.amber).frame(width: 6, height: 6)
                    Text("待确认").font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(PluginPalette.amber)
                }
                .padding(.horizontal, 8).frame(height: 24).background(PluginPalette.amber.opacity(0.14), in: Capsule())
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
            }
            PluginActionPill(title: store.currency.rawValue, color: .white.opacity(0.82), fillOpacity: 0.08, fontSize: 9.5, horizontalPadding: 8, verticalPadding: 4) {
                withAnimation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                    store.currency = store.currency == .usd ? .cny : .usd
                }
            }.help("切换显示币种 (USD / CNY)")

            AppleRefreshIconButton(
                isRefreshing: store.isRefreshing,
                size: 26,
                iconSize: 11,
                help: "立即刷新 AI 会话与配额",
                accessibilityLabel: "刷新 AI 会话与配额"
            ) {
                Task { @MainActor in await store.refreshNow(forceRemote: true) }
            }
        }
    }

    private var gatewayBadge: some View {
        let hasDirect = store.directConnectedProviderCount > 0
        let (color, label): (Color, String) = switch (hasDirect, store.magpieStatus) {
        case (true, .connected): (PluginPalette.mint, "直连 + Magpie")
        case (true, _): (PluginPalette.mint, "直连探测")
        case (false, .connected): (PluginPalette.mint, "Magpie 已连接")
        case (false, .error): (PluginPalette.coral, "网关异常")
        case (false, .disconnected): (.white.opacity(0.45), store.useMagpieGateway ? "仅本地日志" : "仅本地模式")
        }
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(label).font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(color == PluginPalette.mint ? PluginPalette.mint : .white.opacity(0.62))
        }
        .padding(.horizontal, 7).frame(height: 18).background(Color.white.opacity(0.06), in: Capsule())
    }

    private var dualColumnBody: some View {
        HStack(alignment: .top, spacing: 12) {
            leftProviderColumn.frame(minWidth: 230, idealWidth: 248, maxWidth: 262)
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
            rightSessionColumn.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var leftProviderColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("配额与用量").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.76))
                Spacer()
                PluginActionPill(title: store.quotaDisplayMode.shortLabel, color: .white.opacity(0.72), fillOpacity: 0.08, fontSize: 8.5, horizontalPadding: 6, verticalPadding: 2) {
                    withAnimation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                        store.quotaDisplayMode = store.quotaDisplayMode == .remaining ? .used : .remaining
                    }
                }.help("切换配额显示方式（余量 / 已用）")
                Text(store.currency.symbol).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.4))
            }
            if store.snapshots.isEmpty {
                emptyCard(symbol: "cpu", title: "等待数据", detail: "未连接 Magpie (127.0.0.1:3425)，也未扫描到本地日志")
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) { ForEach(store.snapshots) { AIProviderCardView(snapshot: $0, currency: store.currency, quotaDisplayMode: store.quotaDisplayMode, pricingCatalog: store.pricingCatalog) } }.padding(.bottom, 4)
                }.scrollIndicators(.never)
            }
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private var rightSessionColumn: some View {
        let counts = Dictionary(grouping: store.sessions, by: \.provider).mapValues(\.count)
        let providers = counts.keys.sorted { $0.sortPriority != $1.sortPriority ? $0.sortPriority < $1.sortPriority : $0.rawValue < $1.rawValue }
        let activeFilter = selectedProviderFilter.flatMap { counts[$0] != nil ? $0 : nil }
        let filtered = activeFilter.map { p in store.sessions.filter { $0.provider == p } } ?? store.sessions

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("实时会话").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.76))
                PluginPillBadge(text: "\(filtered.count)", textOpacity: 0.55, fillOpacity: 0.07, fontSize: 9, design: .monospaced)
                    .contentTransition(.numericText())
                Spacer()
                if let fb = store.lastActivationFeedback {
                    Text(fb).font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(PluginPalette.mint.opacity(0.9)).lineLimit(1)
                        .transition(.opacity)
                }
            }
            if providers.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        filterChip("全部", count: store.sessions.count, accent: PluginPalette.mint, selected: activeFilter == nil) {
                            withAnimation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)) { selectedProviderFilter = nil }
                        }
                        ForEach(providers, id: \.rawValue) { p in
                            filterChip(p.shortLabel, count: counts[p] ?? 0, accent: p.accentColor, selected: activeFilter == p) {
                                withAnimation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                                    selectedProviderFilter = activeFilter == p ? nil : p
                                }
                            }
                        }
                    }
                }.scrollIndicators(.never)
            }
            if filtered.isEmpty {
                emptyCard(symbol: "terminal", title: "暂无 AI 编程会话", detail: "支持 Antigravity、Claude Code、Codex、OpenCode、Cursor 与 Gemini，点击会话可直达终端")
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 7) { ForEach(filtered) { s in AISessionRowView(session: s, currency: store.currency, pricingCatalog: store.pricingCatalog) { store.activateSession(s) } } }.padding(.bottom, 4)
                }.scrollIndicators(.never)
                .animation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion), value: activeFilter)
            }
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private func filterChip(_ label: String, count: Int, accent: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) { Text(label); Text("\(count)").foregroundStyle(selected ? accent.opacity(0.9) : .white.opacity(0.45)).contentTransition(.numericText()) }
                .font(.system(size: 8.5, weight: .semibold, design: .rounded)).foregroundStyle(selected ? accent : .white.opacity(0.68))
                .padding(.horizontal, 7).frame(height: 18)
                .background {
                    if selected {
                        Capsule()
                            .fill(accent.opacity(0.20))
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        LinearGradient(colors: [.white.opacity(0.34), accent.opacity(0.32)], startPoint: .top, endPoint: .bottom),
                                        lineWidth: 0.75
                                    )
                                    .allowsHitTesting(false)
                            }
                            .matchedGeometryEffect(id: "aiFilterChipPill", in: filterChipNamespace)
                    } else {
                        Capsule()
                            .fill(Color.black.opacity(0.36))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75).allowsHitTesting(false))
                    }
                }
                .contentShape(Capsule())
        }.buttonStyle(.appleTactile(scale: 0.95))
    }

    private func emptyCard(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(.white.opacity(0.45))
            Text(title).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.84))
            Text(detail).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.42)).multilineTextAlignment(.center).lineLimit(3)
        }.frame(maxWidth: .infinity, minHeight: 160, maxHeight: .infinity).pluginCard(fillOpacity: 0.035, strokeOpacity: 0.06, padding: 14)
    }
}

private struct AIProviderCardView: View {
    let snapshot: AIProviderSnapshot; let currency: AICurrency; let quotaDisplayMode: AIQuotaDisplayMode; let pricingCatalog: TokenPricingCatalog
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(snapshot.provider.accentColor).frame(width: 7, height: 7)
                Text(snapshot.displayName).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                if let plan = snapshot.planName, !plan.isEmpty { PluginPillBadge(text: plan, textOpacity: 0.55, fillOpacity: 0.07, fontSize: 8) }
                Spacer(minLength: 4)
                PluginPillBadge(text: badge.0, color: badge.1, textOpacity: 1, fillOpacity: 0.14, fontSize: 8.5)
            }
            if snapshot.quotas.isEmpty {
                if let bal = snapshot.balanceDisplayText {
                    HStack(spacing: 8) {
                        Circle().fill(PluginPalette.mint).frame(width: 6, height: 6)
                        Text("账户余额").font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.65))
                        Spacer(); Text(bal).font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(PluginPalette.mint)
                    }.padding(.vertical, 2)
                } else {
                    HStack(spacing: 8) {
                        AIQuotaRingCanvas(fraction: nil, accent: snapshot.provider.accentColor, isAvailable: false).frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snapshot.statusMessage ?? "配额未连接").font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.46)).lineLimit(1)
                            AIHorizontalBarCanvas(fraction: nil, accent: snapshot.provider.accentColor, isAvailable: false).frame(height: 4)
                        }
                        Text("—").font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.38))
                    }
                }
            } else { VStack(spacing: 5) { ForEach(snapshot.quotas) { quotaRow($0) } } }
            tokenAndCostSummary
        }.pluginCard(strokeOpacity: 0.065)
    }

    private var badge: (String, Color) {
        switch snapshot.connectionStatus {
        case .connected:
            switch snapshot.source { case .direct: ("直连", PluginPalette.mint); case .magpie: ("Magpie", PluginPalette.mint); case .localCache: ("缓存", PluginPalette.mint); case .localLogs, .unavailable: ("本地活跃", PluginPalette.mint) }
        case .disconnected: (snapshot.source == .localLogs ? "仅本地" : "未连接", .white.opacity(0.48))
        case .error: ("异常", PluginPalette.coral)
        }
    }

    private func quotaRow(_ w: AIQuotaWindow) -> some View {
        let frac = quotaDisplayMode == .remaining ? w.remainingFraction : w.effectiveUsedFraction
        let avail = w.status == .connected && frac != nil, used = w.effectiveUsedFraction
        let tone = used.map { $0 >= 0.90 ? PluginPalette.coral : ($0 >= 0.70 ? PluginPalette.amber : snapshot.provider.accentColor) } ?? .white.opacity(0.3)
        let pct = avail ? (quotaDisplayMode == .remaining ? "余 \(w.remainingPercentageText)" : "已用 \(w.usedPercentageText)") : w.usedPercentageText
        let fluid = AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion)

        return HStack(spacing: 8) {
            AIQuotaRingCanvas(fraction: frac, accent: tone, isAvailable: avail).frame(width: 22, height: 22)
                .animation(fluid, value: frac ?? 0)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(w.label).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.84)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let cd = w.resetCountdownText() { Text(cd).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.48)).contentTransition(.numericText()) }
                    Text(pct).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(avail ? tone : .white.opacity(0.45)).contentTransition(.numericText())
                }
                AIHorizontalBarCanvas(fraction: frac, accent: tone, isAvailable: avail).frame(height: 4)
                    .animation(fluid, value: frac ?? 0)
            }
        }
    }

    private var tokenAndCostSummary: some View {
        let t = snapshot.tokens, hitRate = Int((t.cacheHitRate * 100).rounded())
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                chip("In", t.inputTokens); chip("Out", t.outputTokens); chip("CR", t.cacheReadTokens); chip("CW", t.cacheWriteTokens)
                if t.reasoningTokens > 0 { chip("R", t.reasoningTokens) }
            }
            HStack(spacing: 8) {
                Text("命中 \(t.totalPromptTokens > 0 ? "\(hitRate)%" : "—")").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.55)).contentTransition(.numericText())
                if let bal = snapshot.accountBalanceUSD {
                    Text("余额 \(pricingCatalog.formatCost(usd: bal, currency: currency))").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(PluginPalette.mint.opacity(0.88)).contentTransition(.numericText())
                }
                Spacer()
                Text(pricingCatalog.formatCost(usd: snapshot.estimatedCostUSD, currency: currency)).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(snapshot.estimatedCostUSD != nil ? 0.9 : 0.38)).contentTransition(.numericText())
            }
        }.padding(.top, 2)
    }

    private func chip(_ label: String, _ count: Int) -> some View {
        HStack(spacing: 2) { Text(label).foregroundStyle(.white.opacity(0.38)); Text(AITokenBreakdown.formatCompactCount(count)).foregroundStyle(.white.opacity(0.75)).contentTransition(.numericText()) }.font(.system(size: 8.5, weight: .medium, design: .monospaced))
    }
}

private struct AISessionRowView: View {
    let session: AISessionSummary; let currency: AICurrency; let pricingCatalog: TokenPricingCatalog; let onSelect: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let stateColor: Color = switch session.state { case .running: PluginPalette.mint; case .waitingApproval: PluginPalette.amber; case .compacting: PluginPalette.sky; case .completed: .white.opacity(0.52); case .stale: .white.opacity(0.32) }
        let ctxColor = session.contextFillFraction.map { $0 >= 0.85 ? PluginPalette.coral : ($0 >= 0.65 ? PluginPalette.amber : PluginPalette.mint) } ?? .white.opacity(0.25)

        return Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    PluginPillBadge(text: session.provider.shortLabel, color: session.provider.accentColor, textOpacity: 1, fillOpacity: 0.14)
                    Text(session.title).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) { Circle().fill(stateColor).frame(width: 4.5, height: 4.5); Text(session.state.displayName).font(.system(size: 8.5, weight: .semibold, design: .rounded)).foregroundStyle(stateColor) }
                        .padding(.horizontal, 6).frame(height: 16).background(stateColor.opacity(0.14), in: Capsule())
                }
                HStack(spacing: 6) {
                    if let p = session.projectDisplayName { Label(p, systemImage: "folder").font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5)).lineLimit(1) }
                    if let br = session.gitBranch, !br.isEmpty { PluginPillBadge(text: br, textOpacity: 0.46, fillOpacity: 0.06, design: .monospaced) }
                    Spacer(minLength: 4)
                    Text(relativeAgeText(session.updatedAt)).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.4))
                }
                HStack(spacing: 8) {
                    AIHorizontalBarCanvas(fraction: session.contextFillFraction, accent: ctxColor, isAvailable: session.contextFillFraction != nil).frame(height: 4)
                        .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: session.contextFillFraction ?? 0)
                    Text(session.contextFillFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "—").font(.system(size: 8.5, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(session.contextFillFraction != nil ? 0.68 : 0.36)).frame(width: 28, alignment: .trailing).contentTransition(.numericText())
                    Text(pricingCatalog.formatCost(usd: session.estimatedCostUSD, currency: currency)).font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.75)).contentTransition(.numericText())
                    Image(systemName: "arrow.up.forward.square").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.42))
                }
            }.padding(9).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.38)))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: session.state == .waitingApproval
                                ? [PluginPalette.amber.opacity(0.55), PluginPalette.amber.opacity(0.25)]
                                : [.white.opacity(0.18), .white.opacity(0.07)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }.buttonStyle(.appleTactile(scale: 0.985, hoverBrightness: 0.04)).help("点击切换到终端或编辑器")
    }

    private func relativeAgeText(_ date: Date) -> String {
        let elapsed = max(Date().timeIntervalSince(date), 0)
        guard elapsed.isFinite else { return "刚刚" }
        if elapsed < 60 { return "刚刚" }
        let mins = Int(min(elapsed / 60, Double(365 * 1_440 * 100)))
        return mins < 60 ? "\(mins)m" : (mins < 1440 ? "\(mins / 60)h" : "\(mins / 1440)d")
    }
}

private struct AIQuotaRingCanvas: View, @MainActor Animatable {
    var renderedFraction: Double; let accent: Color; let isAvailable: Bool

    init(fraction: Double?, accent: Color, isAvailable: Bool) {
        self.renderedFraction = isAvailable ? min(max(fraction ?? 0, 0), 1) : 0
        self.accent = accent
        self.isAvailable = isAvailable
    }

    var animatableData: Double {
        get { renderedFraction }
        set { renderedFraction = newValue }
    }

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
            let side = min(size.width, size.height); guard side > 2 else { return }
            let lw = max(2.2, side * 0.14), r = (side - lw) / 2, c = CGPoint(x: size.width / 2, y: size.height / 2)
            var track = Path(); track.addArc(center: c, radius: r, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
            ctx.stroke(track, with: .color(.white.opacity(isAvailable ? 0.14 : 0.09)), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            let clamped = min(max(renderedFraction, 0), 1)
            guard isAvailable, clamped > 0 else { return }
            var arc = Path(); arc.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * clamped), clockwise: false)
            ctx.stroke(arc, with: .color(accent), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct AIHorizontalBarCanvas: View, @MainActor Animatable {
    var renderedFraction: Double; let accent: Color; let isAvailable: Bool

    init(fraction: Double?, accent: Color, isAvailable: Bool) {
        self.renderedFraction = isAvailable ? min(max(fraction ?? 0, 0), 1) : 0
        self.accent = accent
        self.isAvailable = isAvailable
    }

    var animatableData: Double {
        get { renderedFraction }
        set { renderedFraction = newValue }
    }

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
            guard size.width > 0, size.height > 0 else { return }
            let cr = size.height / 2
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: cr), with: .color(.white.opacity(isAvailable ? 0.11 : 0.06)))
            let clamped = min(max(renderedFraction, 0), 1)
            guard isAvailable, clamped > 0 else { return }
            let w = min(max(size.width * CGFloat(clamped), size.height), size.width)
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: size.height), cornerRadius: cr), with: .color(accent))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
