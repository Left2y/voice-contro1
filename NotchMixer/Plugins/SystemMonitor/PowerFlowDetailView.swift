import SwiftUI

struct PowerFlowOverviewCard: View {
    @ObservedObject var store: SystemMonitorStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = store.snapshot.power
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("电源分流").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.86))
                Text(SystemTelemetryFormatter.watts(p.systemLoadWatts ?? p.systemWatts))
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle((p.systemLoadWatts ?? p.systemWatts) == nil ? .white.opacity(0.42) : .orange)
                    .contentTransition(.numericText())
                if let avg = p.averageWatts {
                    Text("均值 \(SystemTelemetryFormatter.watts(avg))")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.48))
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                        store.isShowingPowerDetail = true
                    }
                } label: {
                    HStack(spacing: 3) { Text("详情"); Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)) }
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(PluginPalette.mint)
                        .padding(.horizontal, 8).frame(height: 20).background(PluginPalette.mint.opacity(0.13), in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.appleTactile(scale: 0.94))
                .accessibilityIdentifier("SystemMonitor.PowerDetailButton")
                .accessibilityLabel("展开电源与设备详情")
            }

            if p.batteryInstalled { BatteryChargeCapsuleBar(power: p, compact: true) }
            PowerFlowSankeyCanvas(power: p, compact: true).frame(height: 60)
            WattageSparklineCanvas(samples: p.recentWattsHistory, lineColor: .orange).frame(height: 18).allowsHitTesting(false).accessibilityHidden(true)

            if p.healthPercent != nil || p.cycleCount != nil || p.batteryTemperatureCelsius != nil || p.adapterRatedWatts != nil {
                HStack(spacing: 8) {
                    if let health = p.healthPercent { Text("健康 \(health)%") }
                    if let cycles = p.cycleCount { Text("循环 \(cycles) 次") }
                    if let temp = p.batteryTemperatureCelsius { Text("电池 \(SystemTelemetryFormatter.celsiusPrecise(temp))") }
                    if let rated = p.adapterRatedWatts, p.isPluggedIn { Text("\(rated)W 适配器") }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.46)).lineLimit(1)
            }
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }
}

struct PowerAndDeviceDetailView: View {
    @ObservedObject var store: SystemMonitorStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accent = PluginPalette.mint

    var body: some View {
        let snapshot = store.snapshot, power = snapshot.power
        VStack(spacing: 10) {
            detailHeader(power: power)
            HStack(alignment: .top, spacing: 12) {
                leftDetailColumn(snapshot: snapshot, power: power).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                rightDiagnosticsColumn(snapshot: snapshot, power: power).frame(width: 282).frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("电源与设备状况详情")
    }

    private func detailHeader(power: PowerSnapshot) -> some View {
        let (badgeTitle, badgeColor): (String, Color) = switch power.flowMode {
        case .charging: ("充电分流", Color(red: 0.20, green: 0.78, blue: 0.44))
        case .adapterOnly: ("适配器直供", Color(red: 0.94, green: 0.78, blue: 0.34))
        case .adapterPlusBattery: ("适配器 + 电池协同", .orange)
        case .batteryOnly: ("电池供电", accent)
        case .desktop: ("交流电源直供", PluginPalette.sky)
        }
        return HStack(spacing: 8) {
            Button {
                withAnimation(AppleMotion.resolve(AppleMotion.smooth, reduceMotion: reduceMotion)) {
                    store.isShowingPowerDetail = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                    Text("返回监控").font(.system(size: 11, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(.white.opacity(0.9)).padding(.horizontal, 10).frame(height: 26).background(Color.white.opacity(0.1), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.appleTactile(scale: 0.95))
            .accessibilityIdentifier("SystemMonitor.PowerDetailBackButton").accessibilityLabel("返回系统监控概览")

            PluginPillBadge(text: badgeTitle, color: badgeColor, textOpacity: 1, fillOpacity: 0.15, fontSize: 10, horizontalPadding: 9, verticalPadding: 4)
            Spacer(minLength: 4)
            PluginPillBadge(text: "只读用户态遥测", color: .white, textOpacity: 0.44, fillOpacity: 0.055, fontSize: 9, horizontalPadding: 8, verticalPadding: 4)

            AppleRefreshIconButton(size: 26, iconSize: 11, help: "立即刷新电源与设备数据", accessibilityLabel: "立即刷新电源与设备数据", action: store.refreshNow)
        }
    }

    private func leftDetailColumn(snapshot: SystemMonitorSnapshot, power: PowerSnapshot) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    if power.batteryInstalled { BatteryChargeCapsuleBar(power: power, compact: false) }
                    PowerFlowSankeyCanvas(power: power, compact: false).frame(height: 110)
                    HStack(spacing: 8) {
                        Label("负载 \(SystemTelemetryFormatter.wattsPrecise(power.systemLoadWatts ?? power.systemWatts, decimals: 2))", systemImage: "laptopcomputer")
                        Spacer(minLength: 4)
                        if let avg = power.averageWatts { Text("均值 \(SystemTelemetryFormatter.watts(avg))") }
                    }
                    .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.56))
                    WattageSparklineCanvas(samples: power.recentWattsHistory, lineColor: .orange).frame(height: 18).allowsHitTesting(false).accessibilityHidden(true)
                }
                .pluginCard(cornerRadius: 12, padding: 10)

                highEnergyAppsCard
                deviceHardwareSummaryCard(snapshot: snapshot)
            }
        }
        .scrollIndicators(.never)
    }

    private var highEnergyAppsCard: some View {
        let highEnergy = store.highEnergyApps
        return VStack(alignment: .leading, spacing: 6) {
            if highEnergy.isEmpty {
                HStack {
                    Spacer(minLength: 0)
                    Label("没有高功耗的应用程序", systemImage: "leaf.fill").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.82))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 3)
            } else {
                HStack {
                    Text("高功耗应用").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.86))
                    Spacer()
                    Text("CPU ≥ \(Int(SystemMonitorStore.highEnergyAppCPUThreshold))%").font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundStyle(.orange.opacity(0.86))
                }
                ForEach(highEnergy.prefix(4)) { app in
                    HStack(spacing: 7) {
                        AppIconView(channel: app.iconChannelSnapshot, size: 18)
                        Text(app.displayName).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.88)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(SystemTelemetryFormatter.percent(app.cpuPercent, decimals: 1)).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(.orange)
                        Text(SystemTelemetryFormatter.memoryBytes(app.memoryBytes)).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.48)).frame(width: 54, alignment: .trailing)
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private func deviceHardwareSummaryCard(snapshot: SystemMonitorSnapshot) -> some View {
        let pColor: Color = switch snapshot.memory.pressure { case .normal: accent; case .warning: .orange; case .critical: .red }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("设备现状总览").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.82))
                Spacer()
                PluginPillBadge(text: snapshot.memory.pressure.localizedTitle, color: pColor, textOpacity: 1, fillOpacity: 0.14, fontSize: 8.5, horizontalPadding: 6, verticalPadding: 2)
            }
            HStack(spacing: 8) {
                compactPill("CPU", SystemTelemetryFormatter.percent(snapshot.cpu.totalPercent), PluginPalette.sky)
                compactPill("GPU", SystemTelemetryFormatter.percent(snapshot.thermal.gpuUsagePercent), Color(red: 0.56, green: 0.48, blue: 0.96))
                compactPill("内存", SystemTelemetryFormatter.memoryBytes(snapshot.memory.usedBytes), accent)
            }
            if !snapshot.peripherals.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(snapshot.peripherals) { item in
                            HStack(spacing: 4) {
                                Image(systemName: item.kind.symbolName).font(.system(size: 9)).foregroundStyle(item.percent <= 20 ? .orange : accent)
                                Text(item.name).font(.system(size: 8.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.74)).lineLimit(1)
                                Text("\(item.percent)%").font(.system(size: 8.5, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.86))
                            }
                            .padding(.horizontal, 6).padding(.vertical, 3).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private func rightDiagnosticsColumn(snapshot: SystemMonitorSnapshot, power: PowerSnapshot) -> some View {
        let condColor: Color = (power.batteryCondition?.localizedCaseInsensitiveContains("normal") == true) ? accent : (power.batteryCondition == nil ? .white.opacity(0.56) : .orange)
        let cycleText = power.cycleCount.map { c in
            if let design = power.designCycleCount, design > 0 { return "\(c) / \(design)" }
            return "\(c)"
        } ?? "--"
        let ampsText = power.batteryAmps.flatMap { $0.isFinite ? String(format: $0 < -0.005 ? "-%.2f A" : "%.2f A", abs($0)) : nil } ?? "--"
        let timeLabel = (power.isCharging && power.timeToFullMinutes != nil) ? "充满时间" : ((!power.isPluggedIn && power.timeToEmptyMinutes != nil) ? "预计续航" : "电池时间")
        let timeValue = power.isCharging ? SystemTelemetryFormatter.durationMinutes(power.timeToFullMinutes) : (!power.isPluggedIn ? SystemTelemetryFormatter.durationMinutes(power.timeToEmptyMinutes) : (power.batteryPercent == 100 ? "已充满" : "--"))

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 7) {
                VStack(spacing: 5) {
                    diagRow("battery.100", "设计容量", SystemTelemetryFormatter.capacityMAh(power.designCapacityMAh), power.designCapacityMAh != nil ? "100 %" : nil)
                    diagRow("stethoscope", "最大容量", SystemTelemetryFormatter.capacityMAh(power.fullChargeCapacityMAh), power.maxCapacityPercent.map { "\($0) %" })
                    diagRow("gauge.with.needle", "macOS 容量", SystemTelemetryFormatter.capacityMAh(power.nominalChargeCapacityMAh), power.nominalCapacityPercent.map { "\($0) %" })
                    diagRow("cross.case", "macOS 状态", power.batteryCondition ?? "--", color: condColor)
                    diagRow("arrow.trianglehead.2.counterclockwise", "循环次数", cycleText)
                }
                PluginHairline(opacity: 0.09, horizontalPadding: 0)
                VStack(spacing: 5) {
                    diagRow("flame", "电池温度", SystemTelemetryFormatter.celsiusPrecise(power.batteryTemperatureCelsius))
                    diagRow("thermometer.medium", "SoC 温度", SystemTelemetryFormatter.celsiusPrecise(snapshot.thermal.socCelsius))
                    diagRow("clock", timeLabel, timeValue)
                    diagRow("book.closed", "序列号", power.batterySerial ?? "--")
                }
                PluginHairline(opacity: 0.09, horizontalPadding: 0)
                VStack(spacing: 5) {
                    diagRow("i.square", "电流", ampsText)
                    diagRow("u.square", "电压", SystemTelemetryFormatter.volts(power.batteryVoltageVolts))
                    diagRow("p.square", "功率", SystemTelemetryFormatter.wattsPrecise(power.batteryPowerWatts, decimals: 2))
                    diagRow("laptopcomputer", "系统负载", SystemTelemetryFormatter.wattsPrecise(power.systemLoadWatts ?? power.systemWatts, decimals: 2))
                    diagRow("battery.25", "低电量模式", power.isLowPowerMode ? "已开启" : "已关闭", color: power.isLowPowerMode ? .orange : .white.opacity(0.86))
                }
                PluginHairline(opacity: 0.09, horizontalPadding: 0)
                VStack(spacing: 5) {
                    diagRow("powerplug", "适配器电流", SystemTelemetryFormatter.amps(power.adapterCurrentAmps))
                    diagRow("bolt.circle", "适配器电压", SystemTelemetryFormatter.volts(power.adapterVoltageVolts))
                    diagRow("bolt.fill", "适配器功率", adapterPowerText(power))
                }
            }
        }
        .scrollIndicators(.never)
        .pluginCard(cornerRadius: 12, padding: 10)
    }

    private func diagRow(_ symbol: String, _ title: String, _ primary: String, _ secondary: String? = nil, color: Color = .white.opacity(0.92)) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.54)).frame(width: 14)
            Text("\(title)：").font(.system(size: 9.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.76)).lineLimit(1)
            Spacer(minLength: 4)
            Text(primary).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(color).lineLimit(1).contentTransition(.numericText())
            if let secondary {
                Text(secondary).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.88)).frame(width: 36, alignment: .trailing).lineLimit(1).contentTransition(.numericText())
            }
        }
    }

    private func compactPill(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 8.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5))
            Text(value).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(tint).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 7).padding(.vertical, 5)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func adapterPowerText(_ p: PowerSnapshot) -> String {
        guard p.isPluggedIn else { return "--" }
        switch (p.adapterInputWatts.map { SystemTelemetryFormatter.wattsPrecise($0, decimals: 2) }, p.adapterRatedWatts.map { "\($0) W" }) {
        case let (.some(i), .some(r)): return "\(i) / \(r)"
        case let (.some(i), .none): return i
        case let (.none, .some(r)): return r
        case (.none, .none): return "--"
        }
    }
}

struct BatteryChargeCapsuleBar: View {
    let power: PowerSnapshot; let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fraction = min(max(Double(power.batteryPercent ?? 0) / 100.0, 0), 1)
        let eta: String? = power.isCharging ? power.timeToFullMinutes.map { "充满 \(SystemTelemetryFormatter.durationMinutes($0))" }
            : (!power.isPluggedIn ? power.timeToEmptyMinutes.map { "余 \(SystemTelemetryFormatter.durationMinutes($0))" }
            : (power.isPluggedIn ? (power.batteryPercent == 100 ? "已充满" : "外接电源") : nil))

        ZStack {
            BatteryChargeFillCanvas(fraction: fraction)
                .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: fraction)
            HStack(spacing: 6) {
                Text(power.batteryPercent.map { "\($0)%" } ?? "--%").font(.system(size: compact ? 10 : 11, weight: .bold, design: .monospaced)).foregroundStyle(.white).contentTransition(.numericText())
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    if power.isPluggedIn { Image(systemName: "powerplug.fill").font(.system(size: compact ? 9 : 10, weight: .semibold)) }
                    if power.isCharging { Image(systemName: "bolt.fill").font(.system(size: compact ? 8.5 : 9.5, weight: .bold)) }
                    else if !power.isPluggedIn { Image(systemName: "battery.100").font(.system(size: compact ? 9 : 10, weight: .semibold)) }
                }
                .foregroundStyle(.white.opacity(0.92))
                Spacer(minLength: 4)
                if let eta { Text(eta).font(.system(size: compact ? 8.5 : 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.88)).lineLimit(1).contentTransition(.numericText()) }
            }
            .padding(.horizontal, compact ? 8 : 10)
        }
        .frame(height: compact ? 18 : 22).allowsHitTesting(false).accessibilityHidden(true)
    }
}

fileprivate struct BatteryChargeFillCanvas: View {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            guard size.width > 0, size.height > 0 else { return }
            let radius = size.height / 2
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius), with: .color(.white.opacity(0.11)))
            if fraction > 0.01 {
                let w = min(max(size.height, size.width * CGFloat(fraction)), size.width)
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: size.height), cornerRadius: radius), with: .color(Color(red: 0.16, green: 0.72, blue: 0.36)))
            }
            let mx = size.width * 0.8
            ctx.stroke(Path { $0.move(to: CGPoint(x: mx, y: 3)); $0.addLine(to: CGPoint(x: mx, y: size.height - 3)) }, with: .color(.white.opacity(0.32)), style: StrokeStyle(lineWidth: 1, dash: [2.5, 2.5]))
        }
    }
}

#if compiler(>=6.2)
extension BatteryChargeFillCanvas: @MainActor Animatable {}
#else
extension BatteryChargeFillCanvas: @preconcurrency Animatable {}
#endif

struct PowerFlowSankeyCanvas: View {
    let power: PowerSnapshot; let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let amberGlow = Color(red: 0.78, green: 0.66, blue: 0.30)
    private let adapterYellow = Color(red: 0.96, green: 0.80, blue: 0.34)
    private let batteryGreen = Color(red: 0.24, green: 0.82, blue: 0.46)

    var body: some View {
        let mode = power.flowMode, fractions = power.sankeySplitFractions
        ZStack {
            AnimatedSankeyCanvas(mode: mode, primaryFraction: fractions.primary, secondaryFraction: fractions.secondary, compact: compact, amberGlow: amberGlow, batteryGreen: batteryGreen)
                .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: fractions.primary + fractions.secondary)
            GeometryReader { proxy in
                let l = SankeyLayout(size: proxy.size, compact: compact, mode: mode, fractions: fractions)
                if l.isValid { overlays(l, mode: mode) }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var leftAdapterWatts: Double? {
        power.adapterInputWatts ?? power.systemPowerInWatts ?? power.adapterRatedWatts.map(Double.init) ?? power.systemLoadWatts ?? power.systemWatts
    }

    @ViewBuilder
    private func overlays(_ l: SankeyLayout, mode: PowerFlowMode) -> some View {
        let loadText = SystemTelemetryFormatter.wattsPrecise(power.systemLoadWatts ?? power.systemWatts, decimals: 2)
        switch mode {
        case .charging:
            sourceLabel(rect: l.leftFullNode, symbol: "powerplug.fill", tint: adapterYellow, text: leftAdapterWatts.map { "\(Int($0.rounded()))W" } ?? "--W")
            iconNode(rect: l.upperRightNode, symbol: "battery.100.bolt", alpha: 0.92)
            iconNode(rect: l.lowerRightNode, symbol: "laptopcomputer", alpha: 0.92)
            ribbonText(l.upperChargingRibbon.centerPoint, SystemTelemetryFormatter.wattsPrecise(abs(power.batteryPowerWatts ?? 0), decimals: compact ? 1 : 2))
            ribbonText(l.lowerChargingRibbon.centerPoint, loadText)
        case .adapterOnly:
            sourceLabel(rect: l.leftFullNode, symbol: "powerplug.fill", tint: adapterYellow, text: leftAdapterWatts.map { "\(Int($0.rounded()))W" } ?? "--W")
            iconNode(rect: l.upperRightNode, symbol: "battery.100", alpha: 0.45)
            iconNode(rect: l.lowerRightNode, symbol: "laptopcomputer", alpha: 0.92)
            ribbonText(l.adapterOnlyRibbon.centerPoint, loadText)
        case .adapterPlusBattery:
            sourceLabel(rect: l.upperLeftNode, symbol: "powerplug.fill", tint: adapterYellow, text: leftAdapterWatts.map { "\(Int($0.rounded()))W" } ?? "--W")
            sourceLabel(rect: l.lowerLeftNode, symbol: "battery.75", tint: batteryGreen, text: power.batteryPowerWatts.map(abs).map { String(format: "%.1fW", $0) } ?? "--W")
            iconNode(rect: l.rightFullNode, symbol: "laptopcomputer", alpha: 0.92)
            ribbonText(l.upperMergeRibbon.centerPoint, SystemTelemetryFormatter.wattsPrecise(power.adapterInputWatts ?? power.systemPowerInWatts, decimals: 1))
            ribbonText(l.lowerMergeRibbon.centerPoint, SystemTelemetryFormatter.wattsPrecise(power.batteryPowerWatts.map(abs), decimals: 1))
        case .batteryOnly:
            let w = power.batteryPowerWatts.map(abs) ?? power.systemLoadWatts ?? power.systemWatts
            sourceLabel(rect: l.leftFullNode, symbol: "battery.75", tint: batteryGreen, text: w.map { String(format: "%.1fW", $0) } ?? "--W")
            iconNode(rect: l.rightFullNode, symbol: "laptopcomputer", alpha: 0.92)
            ribbonText(l.fullSpanRibbon.centerPoint, loadText)
        case .desktop:
            sourceLabel(rect: l.leftFullNode, symbol: "powerplug.fill", tint: adapterYellow, text: power.systemWatts.map { "\(Int($0.rounded()))W" } ?? "--W")
            iconNode(rect: l.rightFullNode, symbol: "desktopcomputer", alpha: 0.92)
            ribbonText(l.fullSpanRibbon.centerPoint, SystemTelemetryFormatter.wattsPrecise(power.systemWatts, decimals: 2))
        }
    }

    @ViewBuilder
    private func sourceLabel(rect: CGRect, symbol: String, tint: Color, text: String) -> some View {
        let icon = Image(systemName: symbol).font(.system(size: compact ? (rect.height < 36 ? 9.5 : 11) : (rect.height < 36 ? 11 : 13), weight: .semibold)).foregroundStyle(tint)
        let label = Text(text).font(.system(size: compact ? (rect.height < 36 ? 8.5 : 9.5) : (rect.height < 36 ? 10 : 11.5), weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.94)).lineLimit(1).contentTransition(.numericText())
        Group {
            if rect.height < 36 { HStack(spacing: 2) { icon; label } }
            else { VStack(spacing: compact ? 2 : 4) { icon; label } }
        }
        .position(x: rect.midX, y: rect.midY)
    }

    private func iconNode(rect: CGRect, symbol: String, alpha: Double) -> some View {
        Image(systemName: symbol).font(.system(size: compact ? 12 : 15, weight: .semibold)).foregroundStyle(.white.opacity(alpha)).position(x: rect.midX, y: rect.midY)
    }

    private func ribbonText(_ center: CGPoint, _ text: String) -> some View {
        Text(text).font(.system(size: compact ? 9.5 : 11.5, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.95)).contentTransition(.numericText()).position(center)
    }
}

fileprivate struct AnimatedSankeyCanvas: View {
    let mode: PowerFlowMode
    var primaryFraction: Double
    var secondaryFraction: Double
    let compact: Bool
    let amberGlow: Color
    let batteryGreen: Color

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(primaryFraction, secondaryFraction) }
        set { primaryFraction = newValue.first; secondaryFraction = newValue.second }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            let l = SankeyLayout(size: size, compact: compact, mode: mode, fractions: (primaryFraction, secondaryFraction))
            guard l.isValid else { return }
            switch mode {
            case .charging:
                drawNode(l.leftFullNode, &ctx); drawNode(l.upperRightNode, &ctx); drawNode(l.lowerRightNode, &ctx)
                drawRibbon(l.upperChargingRibbon, amberGlow, &ctx); drawRibbon(l.lowerChargingRibbon, amberGlow, &ctx)
            case .adapterOnly:
                drawNode(l.leftFullNode, &ctx); drawNode(l.upperRightNode, &ctx, alpha: 0.55); drawNode(l.lowerRightNode, &ctx)
                drawRibbon(l.adapterOnlyRibbon, amberGlow, &ctx)
            case .adapterPlusBattery:
                drawNode(l.upperLeftNode, &ctx); drawNode(l.lowerLeftNode, &ctx); drawNode(l.rightFullNode, &ctx)
                drawRibbon(l.upperMergeRibbon, amberGlow, &ctx); drawRibbon(l.lowerMergeRibbon, batteryGreen, &ctx)
            case .batteryOnly:
                drawNode(l.leftFullNode, &ctx); drawNode(l.rightFullNode, &ctx); drawRibbon(l.fullSpanRibbon, batteryGreen, &ctx)
            case .desktop:
                drawNode(l.leftFullNode, &ctx); drawNode(l.rightFullNode, &ctx); drawRibbon(l.fullSpanRibbon, amberGlow, &ctx)
            }
        }
    }

    private func drawNode(_ rect: CGRect, _ ctx: inout GraphicsContext, alpha: Double = 1.0) {
        guard rect.width > 1, rect.height > 1 else { return }
        let p = Path(roundedRect: rect, cornerRadius: compact ? 7 : 10, style: .continuous)
        ctx.fill(p, with: .color(.white.opacity(0.085 * alpha)))
        ctx.stroke(p, with: .color(.white.opacity(0.06 * alpha)), lineWidth: 0.75)
    }

    private func drawRibbon(_ r: SankeyRibbon, _ tint: Color, _ ctx: inout GraphicsContext) {
        guard r.endX > r.startX + 2 else { return }
        let mid = (r.startX + r.endX) / 2.0
        var path = Path()
        path.move(to: CGPoint(x: r.startX, y: r.startTop))
        path.addCurve(to: CGPoint(x: r.endX, y: r.endTop), control1: CGPoint(x: mid, y: r.startTop), control2: CGPoint(x: mid, y: r.endTop))
        path.addLine(to: CGPoint(x: r.endX, y: r.endBottom))
        path.addCurve(to: CGPoint(x: r.startX, y: r.startBottom), control1: CGPoint(x: mid, y: r.endBottom), control2: CGPoint(x: mid, y: r.startBottom))
        path.closeSubpath()
        ctx.fill(path, with: .linearGradient(Gradient(colors: [tint.opacity(0.42), .white.opacity(0.14), .white.opacity(0.11)]), startPoint: CGPoint(x: r.startX, y: r.centerPoint.y), endPoint: CGPoint(x: r.endX, y: r.centerPoint.y)))
    }
}

#if compiler(>=6.2)
extension AnimatedSankeyCanvas: @MainActor Animatable {}
#else
extension AnimatedSankeyCanvas: @preconcurrency Animatable {}
#endif

private struct SankeyRibbon {
    let startX, endX, startTop, startBottom, endTop, endBottom: CGFloat
    var centerPoint: CGPoint { CGPoint(x: (startX + endX) / 2.0, y: (startTop + startBottom + endTop + endBottom) / 4.0) }
}

private struct SankeyLayout {
    let size: CGSize; let compact: Bool; let mode: PowerFlowMode; let fractions: (primary: Double, secondary: Double)
    var nodeWidth: CGFloat { compact ? 44 : 58 }
    var hGap: CGFloat { compact ? 3 : 4 }
    var splitGap: CGFloat { compact ? 4 : 5 }
    var minH: CGFloat { compact ? 22 : 30 }
    var isValid: Bool { size.width > (nodeWidth * 2 + hGap * 2 + 16) && size.height > 28 }
    var sx: CGFloat { nodeWidth + hGap }
    var ex: CGFloat { size.width - nodeWidth - hGap }
    var leftFullNode: CGRect { CGRect(x: 0, y: 0, width: nodeWidth, height: size.height) }
    var rightFullNode: CGRect { CGRect(x: size.width - nodeWidth, y: 0, width: nodeWidth, height: size.height) }
    var upperRightH: CGFloat { let a = max(size.height - splitGap, minH * 2); return mode == .adapterOnly ? minH : min(max(a * CGFloat(fractions.primary), minH), a - minH) }
    var upperRightNode: CGRect { CGRect(x: size.width - nodeWidth, y: 0, width: nodeWidth, height: upperRightH) }
    var lowerRightNode: CGRect { let t = upperRightH + splitGap; return CGRect(x: size.width - nodeWidth, y: t, width: nodeWidth, height: max(minH, size.height - t)) }
    var upperLeftH: CGFloat { let a = max(size.height - splitGap, minH * 2); return min(max(a * CGFloat(fractions.primary), minH), a - minH) }
    var upperLeftNode: CGRect { CGRect(x: 0, y: 0, width: nodeWidth, height: upperLeftH) }
    var lowerLeftNode: CGRect { let t = upperLeftH + splitGap; return CGRect(x: 0, y: t, width: nodeWidth, height: max(minH, size.height - t)) }
    private var leftSplitY: CGFloat { size.height * min(max(upperRightH / max(size.height - splitGap, 1), 0.2), 0.8) }
    private var rightSplitY: CGFloat { size.height * min(max(upperLeftH / max(size.height - splitGap, 1), 0.2), 0.8) }
    var upperChargingRibbon: SankeyRibbon { .init(startX: sx, endX: ex, startTop: 0, startBottom: max(4, leftSplitY - 0.5), endTop: upperRightNode.minY, endBottom: upperRightNode.maxY) }
    var lowerChargingRibbon: SankeyRibbon { .init(startX: sx, endX: ex, startTop: min(size.height - 4, leftSplitY + 0.5), startBottom: size.height, endTop: lowerRightNode.minY, endBottom: lowerRightNode.maxY) }
    var adapterOnlyRibbon: SankeyRibbon { .init(startX: sx, endX: ex, startTop: 0, startBottom: size.height, endTop: lowerRightNode.minY, endBottom: lowerRightNode.maxY) }
    var upperMergeRibbon: SankeyRibbon { .init(startX: sx, endX: ex, startTop: upperLeftNode.minY, startBottom: upperLeftNode.maxY, endTop: 0, endBottom: max(4, rightSplitY - 0.5)) }
    var lowerMergeRibbon: SankeyRibbon { .init(startX: sx, endX: ex, startTop: lowerLeftNode.minY, startBottom: lowerLeftNode.maxY, endTop: min(size.height - 4, rightSplitY + 0.5), endBottom: size.height) }
    var fullSpanRibbon: SankeyRibbon { .init(startX: sx, endX: ex, startTop: 0, startBottom: size.height, endTop: 0, endBottom: size.height) }
}
