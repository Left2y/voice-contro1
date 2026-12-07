import SwiftUI

struct SystemMonitorTabView: View {
    @ObservedObject var store: SystemMonitorStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sortModeNamespace
    private let accent = PluginPalette.mint
    private let perfColor = PluginPalette.sky
    private let gpuColor = Color(red: 0.56, green: 0.48, blue: 0.96)

    var body: some View {
        ZStack {
            if store.isShowingPowerDetail {
                PowerAndDeviceDetailView(store: store)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity)))
            } else {
                VStack(spacing: 10) {
                    headerBar
                    HStack(alignment: .top, spacing: 12) {
                        leftMetricsColumn.frame(maxWidth: .infinity, alignment: .top)
                        if store.showProcesses { rightProcessesColumn.frame(width: 274, alignment: .top) }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("系统监控面板")
            }
        }
        .clipped()
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 600, maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
    }

    private var headerBar: some View {
        let cpu = store.snapshot.cpu
        let coreText = cpu.efficiencyCores.isEmpty ? "\(cpu.performanceCores.count) 核" : "\(cpu.performanceCores.count)P + \(cpu.efficiencyCores.count)E 核"
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("系统监控").font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("\(coreText) · 每 \(Int(store.refreshIntervalSeconds))s 采样")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.46)).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let message = store.lastActionMessage {
                PluginPillBadge(text: message, color: accent, textOpacity: 1, fillOpacity: 0.12, fontSize: 9, horizontalPadding: 8, verticalPadding: 4)
                    .transition(.opacity)
            }
            Button {
                withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                    store.isShowingPowerDetail = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.batteryblock.fill").font(.system(size: 10, weight: .semibold))
                    Text("电源详情").font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(accent).padding(.horizontal, 8).frame(height: 26).background(accent.opacity(0.13), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.appleTactile(scale: 0.95))
            .accessibilityIdentifier("SystemMonitor.HeaderPowerDetailButton")
            .help("查看电源分流与设备电池详情").accessibilityLabel("查看电源分流与设备电池详情")

            AppleRefreshIconButton(size: 26, iconSize: 11, help: "立即刷新系统指标", accessibilityLabel: "立即刷新系统指标", action: store.refreshNow)
        }
    }

    private var leftMetricsColumn: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                cpuAndThermalCard
                if store.showMemory { memoryCard }
                if store.showNetwork { networkCard }
                if store.showPower { PowerFlowOverviewCard(store: store) }
                if store.showPeripherals, !store.snapshot.peripherals.isEmpty { peripheralsCard }
            }
        }
        .scrollIndicators(.never)
    }

    private var cpuAndThermalCard: some View {
        let cpu = store.snapshot.cpu, thermal = store.snapshot.thermal
        let tempColor: Color = thermal.socCelsius.map { $0 >= 90 ? .red : ($0 >= 75 ? .orange : accent) } ?? Color.white.opacity(0.42)
        let fluid = AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion)
        let cpuFrac = cpu.totalPercent / 100.0
        let gpuFrac = (thermal.gpuUsagePercent ?? 0) / 100.0
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                TelemetryRingBadge(fraction: cpuFrac, valueText: SystemTelemetryFormatter.percent(cpu.totalPercent), label: "CPU", color: perfColor)
                    .animation(fluid, value: cpuFrac)
                TelemetryRingBadge(fraction: gpuFrac, valueText: SystemTelemetryFormatter.percent(thermal.gpuUsagePercent), label: "GPU", color: gpuColor, isUnavailable: thermal.gpuUsagePercent == nil)
                    .animation(fluid, value: gpuFrac)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text("用户 \(SystemTelemetryFormatter.percent(cpu.userPercent, decimals: 1))")
                        Text("系统 \(SystemTelemetryFormatter.percent(cpu.systemPercent, decimals: 1))")
                    }
                    .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.68)).lineLimit(1).minimumScaleFactor(0.82)
                    .contentTransition(.numericText())
                    Label(thermal.socCelsius != nil ? "SoC \(SystemTelemetryFormatter.celsius(thermal.socCelsius))" : "SoC 不可用", systemImage: "thermometer.medium")
                        .font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(tempColor).lineLimit(1)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
            }
            if store.showCPUCores, !cpu.perCoreUsages.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    CPUCoresBarCanvas(performanceCores: cpu.performanceCores, efficiencyCores: cpu.efficiencyCores, performanceColor: perfColor, efficiencyColor: accent)
                        .frame(height: 28).allowsHitTesting(false).accessibilityHidden(true)
                    HStack(spacing: 10) {
                        if !cpu.performanceCores.isEmpty { clusterLegendDot(color: perfColor, title: "P核 \(SystemTelemetryFormatter.percent(cpu.performanceAveragePercent))") }
                        if !cpu.efficiencyCores.isEmpty { clusterLegendDot(color: accent, title: "E核 \(SystemTelemetryFormatter.percent(cpu.efficiencyAveragePercent))") }
                        Spacer()
                    }
                }
            }
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private var memoryCard: some View {
        let mem = store.snapshot.memory
        let pColor = pressureColor(mem.pressure)
        let fluid = AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("内存").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.86))
                Text("\(SystemTelemetryFormatter.memoryBytes(mem.usedBytes)) / \(SystemTelemetryFormatter.memoryBytes(mem.totalBytes))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.64))
                    .contentTransition(.numericText())
                Spacer()
                PluginPillBadge(text: mem.pressure.localizedTitle, color: pColor, textOpacity: 1, fillOpacity: 0.14, fontSize: 8.5, horizontalPadding: 6, verticalPadding: 2)
            }
            MemoryPressureBarCanvas(wiredFraction: mem.wiredFraction, activeFraction: mem.activeFraction, compressedFraction: mem.compressedFraction, pressure: mem.pressure)
                .frame(height: 8).allowsHitTesting(false).accessibilityHidden(true)
                .animation(fluid, value: mem.wiredFraction + mem.activeFraction + mem.compressedFraction)
            HStack(spacing: 10) {
                Text("压缩 \(SystemTelemetryFormatter.memoryBytes(mem.compressedBytes))").contentTransition(.numericText())
                Text("交换 \(SystemTelemetryFormatter.memoryBytes(mem.swapUsedBytes))").contentTransition(.numericText())
                Spacer()
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.46))
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private var networkCard: some View {
        let net = store.snapshot.network
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("网络").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.86))
                if let iface = net.activeInterfaceName {
                    PluginPillBadge(text: net.isTunnelDeduplicated ? "\(iface) · 去重" : iface, color: .white, textOpacity: 0.48, fillOpacity: 0.06, fontSize: 8.5, design: .monospaced, horizontalPadding: 5, verticalPadding: 1.5)
                }
                Spacer()
            }
            HStack(spacing: 12) {
                Label(SystemTelemetryFormatter.rate(net.downloadBytesPerSec), systemImage: "arrow.down").foregroundStyle(accent).contentTransition(.numericText())
                Label(SystemTelemetryFormatter.rate(net.uploadBytesPerSec), systemImage: "arrow.up").foregroundStyle(gpuColor).contentTransition(.numericText())
                Spacer()
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            HStack(spacing: 10) {
                Text("今日 ↓ \(SystemTelemetryFormatter.transferBytes(net.todayDownloadBytes))").contentTransition(.numericText())
                Text("↑ \(SystemTelemetryFormatter.transferBytes(net.todayUploadBytes))").contentTransition(.numericText())
                Spacer()
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.46))
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private var peripheralsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("外设电量").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.76))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(store.snapshot.peripherals) { d in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Image(systemName: d.kind.symbolName).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(accent)
                            Text(d.name).font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.86)).lineLimit(1)
                            Spacer(minLength: 2)
                            Text("\(d.percent)%").font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(d.percent <= 20 ? .orange : accent).contentTransition(.numericText())
                        }
                        if let sub = d.subLevels {
                            HStack(spacing: 6) {
                                if let l = sub.leftPercent { Text("L \(l)%") }
                                if let r = sub.rightPercent { Text("R \(r)%") }
                                if let b = sub.casePercent { Text("盒 \(b)%") }
                            }
                            .font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.48))
                        }
                    }
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private var rightProcessesColumn: some View {
        let processes = store.snapshot.processes
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("Top 应用").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9))
                if processes.zombieCount > 0 {
                    PluginPillBadge(text: "\(processes.zombieCount) 僵尸", color: .orange, textOpacity: 1, fillOpacity: 0.14, fontSize: 8.5, horizontalPadding: 5, verticalPadding: 1.5)
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    ForEach(ProcessSortMode.allCases) { mode in
                        let selected = store.sortMode == mode
                        Button {
                            withAnimation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                                store.sortMode = mode
                            }
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(selected ? .black : .white.opacity(0.68))
                                .padding(.horizontal, 8).frame(height: 20)
                                .background {
                                    if selected {
                                        Capsule().fill(accent).matchedGeometryEffect(id: "systemSortPill", in: sortModeNamespace)
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.appleTactile(scale: 0.94))
                    }
                }
                .padding(2).background(Color.white.opacity(0.07), in: Capsule())
            }

            if processes.apps.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "cpu").font(.system(size: 20, weight: .medium)).foregroundStyle(accent.opacity(0.7))
                    Text("正在采样进程...").font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 40)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) { ForEach(processes.apps) { processRow($0).id($0.id) } }
                }
                .scrollIndicators(.never)
            }
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private func processRow(_ app: AggregatedAppUsage) -> some View {
        let isCPU = store.sortMode == .cpu
        let tint = isCPU ? perfColor : accent
        let fraction = isCPU ? min(max(app.cpuPercent / 100.0, 0), 1)
            : (store.snapshot.memory.totalBytes > 0 ? min(max(Double(app.memoryBytes) / Double(store.snapshot.memory.totalBytes), 0), 1) : 0)
        let primary = isCPU ? SystemTelemetryFormatter.percent(app.cpuPercent, decimals: 1) : SystemTelemetryFormatter.memoryBytes(app.memoryBytes)
        let secondary = isCPU ? SystemTelemetryFormatter.memoryBytes(app.memoryBytes) : SystemTelemetryFormatter.percent(app.cpuPercent, decimals: 1)

        return HStack(spacing: 7) {
            PluginAppIconView(bundleID: app.bundleID, fallbackTitle: app.displayName, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(app.displayName).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                    if app.processCount > 1 {
                        Text("\(app.processCount)").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.45))
                            .padding(.horizontal, 4).background(Color.white.opacity(0.08), in: Capsule())
                    }
                    if app.isZombieHost {
                        Text("Z").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundStyle(.orange)
                            .padding(.horizontal, 3).background(Color.orange.opacity(0.16), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    Text(primary).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(tint).contentTransition(.numericText())
                }
                HStack(spacing: 6) {
                    ProcessUsageBarCanvas(fraction: fraction, tint: tint).frame(height: 3).allowsHitTesting(false).accessibilityHidden(true)
                        .animation(AppleMotion.geometry(AppleMotion.smooth, reduceMotion: reduceMotion), value: fraction)
                    Text(secondary).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.42)).fixedSize().contentTransition(.numericText())
                }
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .contextMenu {
            Button("退出 \(app.displayName)") { store.quit(app: app) }
            Button("强制退出 \(app.displayName)", role: .destructive) { store.forceQuit(app: app) }
        }
    }

    private func clusterLegendDot(color: Color, title: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(title).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.56))
        }
    }

    private func pressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level { case .normal: accent; case .warning: .orange; case .critical: .red }
    }
}

fileprivate struct TelemetryRingBadge: View {
    var fraction: Double; let valueText, label: String; let color: Color; var isUnavailable: Bool = false

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        ZStack {
            Canvas(rendersAsynchronously: false) { ctx, size in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 3.5, dy: 3.5)
                let center = CGPoint(x: rect.midX, y: rect.midY), r = min(rect.width, rect.height) / 2
                let clamped = min(max(fraction, 0), 1)
                let style = StrokeStyle(lineWidth: 4, lineCap: .round)
                ctx.stroke(Path { $0.addArc(center: center, radius: r, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false) }, with: .color(.white.opacity(0.09)), style: style)
                guard !isUnavailable, clamped > 0.002 else { return }
                ctx.stroke(Path { $0.addArc(center: center, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * clamped), clockwise: false) }, with: .color(color), style: style)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
            VStack(spacing: 0) {
                Text(valueText).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(isUnavailable ? .white.opacity(0.4) : .white).contentTransition(.numericText())
                Text(label).font(.system(size: 7.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.48))
            }
        }
        .frame(width: 44, height: 44)
    }
}

#if compiler(>=6.2)
extension TelemetryRingBadge: @MainActor Animatable {}
#else
extension TelemetryRingBadge: @preconcurrency Animatable {}
#endif

private struct CPUCoresBarCanvas: View {
    let performanceCores, efficiencyCores: [Double]; let performanceColor, efficiencyColor: Color

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            let cores = performanceCores.map { ($0, performanceColor) } + efficiencyCores.map { ($0, efficiencyColor) }
            guard !cores.isEmpty, size.width > 0, size.height > 0 else { return }
            let gap: CGFloat = cores.count > 16 ? 2 : 3
            let w = max((size.width - gap * CGFloat(max(cores.count - 1, 0))) / CGFloat(cores.count), 2), cr = min(w * 0.4, 2.5)
            for (i, core) in cores.enumerated() {
                let x = CGFloat(i) * (w + gap)
                ctx.fill(Path(roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: cr), with: .color(.white.opacity(0.06)))
                let frac = min(max(core.0 / 100.0, 0), 1), h = max(size.height * frac, frac > 0.01 ? 2 : 0)
                if h > 0 { ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - h, width: w, height: h), cornerRadius: cr), with: .color(core.1)) }
            }
        }
    }
}

fileprivate struct MemoryPressureBarCanvas: View {
    var wiredFraction, activeFraction, compressedFraction: Double; let pressure: MemoryPressureLevel

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(wiredFraction, AnimatablePair(activeFraction, compressedFraction)) }
        set { wiredFraction = newValue.first; activeFraction = newValue.second.first; compressedFraction = newValue.second.second }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            guard size.width > 0, size.height > 0 else { return }
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            ctx.fill(track, with: .color(.white.opacity(0.07)))
            let activeColor: Color = switch pressure { case .normal: PluginPalette.mint; case .warning: .orange; case .critical: .red }
            let segments: [(Double, Color)] = [(wiredFraction, Color(red: 0.96, green: 0.56, blue: 0.28)), (activeFraction, activeColor), (compressedFraction, Color(red: 0.56, green: 0.48, blue: 0.96))]
            ctx.drawLayer { layer in
                layer.clip(to: track)
                var x: CGFloat = 0
                for (frac, color) in segments {
                    let w = size.width * min(max(frac, 0), 1)
                    if w > 0 { layer.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(color)); x += w }
                }
            }
        }
    }
}

#if compiler(>=6.2)
extension MemoryPressureBarCanvas: @MainActor Animatable {}
#else
extension MemoryPressureBarCanvas: @preconcurrency Animatable {}
#endif

struct WattageSparklineCanvas: View {
    let samples: [Double]; let lineColor: Color

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            guard size.width > 0, size.height > 0 else { return }
            ctx.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(.white.opacity(0.06)))
            guard samples.count >= 2 else { return }
            let minV = max(0, (samples.min() ?? 0) * 0.85), maxV = max((samples.max() ?? 1) * 1.15, minV + 2), span = max(maxV - minV, 1)
            var line = Path(), area = Path()
            for (i, s) in samples.enumerated() {
                let x = size.width * CGFloat(i) / CGFloat(samples.count - 1)
                let norm = min(max((s - minV) / span, 0), 1)
                let pt = CGPoint(x: x, y: size.height - CGFloat(norm) * (size.height - 3) - 1.5)
                if i == 0 { line.move(to: pt); area.move(to: CGPoint(x: x, y: size.height)); area.addLine(to: pt) }
                else { line.addLine(to: pt); area.addLine(to: pt) }
            }
            if let lastX = samples.indices.last.map({ size.width * CGFloat($0) / CGFloat(samples.count - 1) }) {
                area.addLine(to: CGPoint(x: lastX, y: size.height)); area.closeSubpath()
            }
            ctx.fill(area, with: .linearGradient(Gradient(colors: [lineColor.opacity(0.28), lineColor.opacity(0.02)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(lineColor), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
    }
}

fileprivate struct ProcessUsageBarCanvas: View {
    var fraction: Double; let tint: Color

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            guard size.width > 0, size.height > 0 else { return }
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2), with: .color(.white.opacity(0.06)))
            let c = min(max(fraction, 0), 1), w = max(size.width * c, c > 0.002 ? 2 : 0)
            if w > 0 { ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: size.height), cornerRadius: size.height / 2), with: .color(tint)) }
        }
    }
}

#if compiler(>=6.2)
extension ProcessUsageBarCanvas: @MainActor Animatable {}
#else
extension ProcessUsageBarCanvas: @preconcurrency Animatable {}
#endif
