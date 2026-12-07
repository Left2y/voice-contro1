import SwiftUI

private func systemMemoryTint(for pressure: MemoryPressureLevel) -> Color {
    switch pressure {
    case .normal: PluginPalette.mint
    case .warning: PluginPalette.amber
    case .critical: PluginPalette.coral
    }
}

struct SystemCompactLeadingView: View {
    @ObservedObject var store: SystemMonitorStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mem = store.snapshot.memory
        let tint = systemMemoryTint(for: mem.pressure)
        let fluid = AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion)
        let cpuFrac = store.snapshot.cpu.totalPercent / 100.0
        HStack(spacing: 4) {
            switch store.compactMetricMode {
            case .memoryRemaining:
                MemoryChartGlyph(style: store.compactMemoryChartStyle, fraction: mem.remainingFraction, hasData: mem.totalBytes > 0, tint: tint, size: .leading)
                    .animation(fluid, value: mem.remainingFraction)
                Text(mem.totalBytes > 0 ? SystemTelemetryFormatter.percent(mem.remainingFraction * 100) : "--")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.84)).lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
            case .cpuPercent:
                CompactUtilizationBarCanvas(fraction: cpuFrac, tint: PluginPalette.mint)
                    .frame(width: 14, height: 12).allowsHitTesting(false).accessibilityHidden(true)
                    .animation(fluid, value: cpuFrac)
                Text("CPU").font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.72)).lineLimit(1).fixedSize()
            case .networkSpeed:
                Image(systemName: "network").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(PluginPalette.mint)
                Text("NET").font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.72)).lineLimit(1).fixedSize()
            case .powerWatts:
                Image(systemName: "bolt.fill").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.orange)
                Text("PWR").font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.72)).lineLimit(1).fixedSize()
            }
        }
        .allowsHitTesting(false)
    }
}

struct SystemCompactWidgetView: View {
    @ObservedObject var store: SystemMonitorStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mem = store.snapshot.memory
        let tint = systemMemoryTint(for: mem.pressure)
        let cpuFrac = store.snapshot.cpu.totalPercent / 100.0
        HStack(spacing: 4) {
            switch store.compactMetricMode {
            case .memoryRemaining:
                Text("剩").font(.system(size: 8.5, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.54))
                Text(SystemTelemetryFormatter.compactMemoryBytes(mem.remainingBytes, totalBytes: mem.totalBytes))
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(mem.pressure == .normal ? Color.white.opacity(0.9) : tint).lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
            case .cpuPercent:
                CompactUtilizationBarCanvas(fraction: cpuFrac, tint: PluginPalette.mint)
                    .frame(width: 14, height: 12).allowsHitTesting(false).accessibilityHidden(true)
                    .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: cpuFrac)
                Text(SystemTelemetryFormatter.percent(store.snapshot.cpu.totalPercent))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.86)).lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
            case .networkSpeed:
                Image(systemName: "arrow.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(PluginPalette.mint)
                Text(SystemTelemetryFormatter.rate(store.snapshot.network.downloadBytesPerSec, compact: true))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.86)).lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
            case .powerWatts:
                Image(systemName: "bolt.fill").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.orange)
                Text(SystemTelemetryFormatter.watts(store.snapshot.power.systemWatts))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.86)).lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
            }
        }
        .allowsHitTesting(false)
    }
}

struct SystemCompactPeekView: View {
    @ObservedObject var store: SystemMonitorStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mem = store.snapshot.memory, cpu = store.snapshot.cpu, power = store.snapshot.power
        HStack(spacing: 10) {
            MemoryChartGlyph(style: store.compactMemoryChartStyle, fraction: mem.remainingFraction, hasData: mem.totalBytes > 0, tint: systemMemoryTint(for: mem.pressure), size: .peek)
                .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: mem.remainingFraction)
            VStack(alignment: .leading, spacing: 2) {
                Text(mem.totalBytes > 0 ? "内存剩余 \(SystemTelemetryFormatter.memoryBytes(mem.remainingBytes)) / \(SystemTelemetryFormatter.memoryBytes(mem.totalBytes))" : "正在采集内存与性能数据")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white).lineLimit(1)
                    .contentTransition(.numericText())
                Text("压力 \(mem.pressure.localizedTitle) · CPU \(SystemTelemetryFormatter.percent(cpu.totalPercent)) · 功耗 \(SystemTelemetryFormatter.watts(power.systemWatts))")
                    .font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.48)).lineLimit(1)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.4))
        }
    }
}

private struct MemoryChartGlyph: View {
    enum GlyphSize { case leading, peek }
    let style: SystemCompactMemoryChartStyle
    let fraction: Double
    let hasData: Bool
    let tint: Color
    let size: GlyphSize

    var body: some View {
        Group {
            switch (style, size) {
            case (.pie, .leading): MemoryRemainingPieCanvas(remainingFraction: fraction, hasData: hasData, tint: tint).frame(width: 17, height: 17)
            case (.pie, .peek): MemoryRemainingPieCanvas(remainingFraction: fraction, hasData: hasData, tint: tint).frame(width: 24, height: 24)
            case (.cylinder, .leading): MemoryRemainingCylinderCanvas(remainingFraction: fraction, hasData: hasData, tint: tint).frame(width: 14, height: 19)
            case (.cylinder, .peek): MemoryRemainingCylinderCanvas(remainingFraction: fraction, hasData: hasData, tint: tint).frame(width: 20, height: 24)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct MemoryRemainingPieCanvas: View {
    var remainingFraction: Double; let hasData: Bool; let tint: Color

    var animatableData: Double {
        get { remainingFraction }
        set { remainingFraction = newValue }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            let side = min(size.width, size.height); guard side > 4 else { return }
            let d = side - 2, center = CGPoint(x: size.width / 2, y: size.height / 2), r = d / 2
            let track = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: d, height: d))
            ctx.fill(track, with: .color(.white.opacity(0.14)))
            let clamped = min(max(remainingFraction, 0), 1)
            if hasData && clamped > 0.005 {
                var slice = Path()
                slice.move(to: center)
                slice.addArc(center: center, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * clamped), clockwise: false)
                slice.closeSubpath()
                ctx.fill(slice, with: .color(tint))
            }
            ctx.stroke(track, with: .color(.white.opacity(0.22)), lineWidth: 1)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if compiler(>=6.2)
extension MemoryRemainingPieCanvas: @MainActor Animatable {}
#else
extension MemoryRemainingPieCanvas: @preconcurrency Animatable {}
#endif

struct MemoryRemainingCylinderCanvas: View {
    var remainingFraction: Double; let hasData: Bool; let tint: Color

    var animatableData: Double {
        get { remainingFraction }
        set { remainingFraction = newValue }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            guard size.width > 4, size.height > 6 else { return }
            let bx: CGFloat = 1.5, bw = size.width - 3, eh = max(min(size.height * 0.22, 4.0), 2.4)
            let topY: CGFloat = 1, botY = size.height - 1 - eh
            let topMid = topY + eh / 2, botMid = botY + eh / 2, bh = max(botMid - topMid, 1)

            var shell = Path()
            shell.addRect(CGRect(x: bx, y: topMid, width: bw, height: bh))
            shell.addEllipse(in: CGRect(x: bx, y: botY, width: bw, height: eh))
            ctx.fill(shell, with: .color(.white.opacity(0.14)))

            let clamped = min(max(remainingFraction, 0), 1)
            if hasData && clamped > 0.01 {
                let fh = max(bh * clamped, 1), fMid = botMid - fh
                var liquid = Path()
                liquid.addRect(CGRect(x: bx, y: fMid, width: bw, height: fh))
                liquid.addEllipse(in: CGRect(x: bx, y: botY, width: bw, height: eh))
                ctx.fill(liquid, with: .color(tint.opacity(0.84)))
                let meniscus = Path(ellipseIn: CGRect(x: bx, y: fMid - eh / 2, width: bw, height: eh))
                ctx.fill(meniscus, with: .color(tint))
                ctx.stroke(meniscus, with: .color(.white.opacity(0.32)), lineWidth: 0.6)
            }
            let topRim = Path(ellipseIn: CGRect(x: bx, y: topY, width: bw, height: eh))
            ctx.fill(topRim, with: .color(.white.opacity(0.08)))
            ctx.stroke(topRim, with: .color(.white.opacity(0.28)), lineWidth: 0.8)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if compiler(>=6.2)
extension MemoryRemainingCylinderCanvas: @MainActor Animatable {}
#else
extension MemoryRemainingCylinderCanvas: @preconcurrency Animatable {}
#endif

fileprivate struct CompactUtilizationBarCanvas: View {
    var fraction: Double; let tint: Color

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            guard size.width > 0, size.height > 0 else { return }
            let n = 3, gap: CGFloat = 1.5, w = max((size.width - gap * CGFloat(n - 1)) / CGFloat(n), 1.5)
            let clamped = min(max(fraction, 0), 1)
            for i in 0..<n {
                let fill = min(max((clamped - Double(i) / Double(n)) * Double(n), 0), 1)
                let x = CGFloat(i) * (w + gap)
                ctx.fill(Path(roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: 1), with: .color(.white.opacity(0.14)))
                if fill > 0.02 {
                    let h = max(size.height * fill, 2)
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - h, width: w, height: h), cornerRadius: 1), with: .color(tint))
                }
            }
        }
    }
}

#if compiler(>=6.2)
extension CompactUtilizationBarCanvas: @MainActor Animatable {}
#else
extension CompactUtilizationBarCanvas: @preconcurrency Animatable {}
#endif
