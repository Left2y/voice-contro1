import SwiftUI

private func cleanerTint(for bytes: UInt64) -> Color {
    bytes >= 5_000_000_000 ? PluginPalette.coral : (bytes >= 1_000_000_000 ? PluginPalette.amber : PluginPalette.mint)
}

struct SmartCleanerCompactLeadingView: View {
    @ObservedObject var store: SmartCleanerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            SmartCleanerJunkTankCanvas(fillFraction: store.junkFillFraction, hasScanned: store.lastCacheScanAt != nil, tint: cleanerTint(for: store.totalJunkBytes))
                .frame(width: 14, height: 17)
                .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: store.junkFillFraction)
            Text("垃圾").font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.68)).lineLimit(1).fixedSize()
        }.allowsHitTesting(false)
    }
}

struct SmartCleanerCompactTrailingView: View {
    @ObservedObject var store: SmartCleanerStore

    var body: some View {
        let text = store.lastCacheScanAt != nil ? CleanerFormatting.formatCompactBytes(store.totalJunkBytes) : (store.isScanningCaches ? "扫描中" : "--")
        let color: Color = store.lastCacheScanAt == nil ? .white.opacity(0.55) : (store.totalJunkBytes >= 1_000_000_000 ? cleanerTint(for: store.totalJunkBytes) : .white.opacity(0.9))
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(color)
            .lineLimit(1).minimumScaleFactor(0.85).fixedSize().contentTransition(.numericText()).allowsHitTesting(false)
            .accessibilityElement(children: .ignore).accessibilityLabel("垃圾存储 \(text)")
    }
}

struct SmartCleanerCompactPeekView: View {
    @ObservedObject var store: SmartCleanerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let junkText = store.lastCacheScanAt != nil ? CleanerFormatting.formatBytes(store.totalJunkBytes) : (store.isScanningCaches ? "正在统计..." : "待扫描")
        let trashText = CleanerFormatting.formatBytes(store.diskStatus?.trashBytes ?? 0)
        let availText = store.diskStatus.map { CleanerFormatting.formatBytes($0.availableBytes) } ?? "--"
        HStack(spacing: 10) {
            SmartCleanerJunkTankCanvas(fillFraction: store.junkFillFraction, hasScanned: store.lastCacheScanAt != nil, tint: cleanerTint(for: store.totalJunkBytes))
                .frame(width: 20, height: 24)
                .animation(AppleMotion.geometry(AppleMotion.fluid, reduceMotion: reduceMotion), value: store.junkFillFraction)
            VStack(alignment: .leading, spacing: 2) {
                Text("可清理垃圾 \(junkText)").font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.white).lineLimit(1).contentTransition(.numericText())
                Text("废纸篓 \(trashText) · 磁盘可用 \(availText)").font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.48)).lineLimit(1).contentTransition(.numericText())
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.4))
        }
    }
}

fileprivate struct SmartCleanerJunkTankCanvas: View {
    var fillFraction: Double; let hasScanned: Bool; let tint: Color

    var animatableData: Double {
        get { fillFraction }
        set { fillFraction = newValue }
    }
    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            guard size.width > 4, size.height > 6 else { return }
            let lidW = size.width * 0.65
            ctx.fill(Path(roundedRect: CGRect(x: (size.width - lidW) / 2, y: 0.5, width: lidW, height: 2), cornerRadius: 1), with: .color(.white.opacity(0.42)))
            let bodyRect = CGRect(x: 1, y: 3.5, width: size.width - 2, height: size.height - 4.5)
            let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 2.5)
            ctx.fill(bodyPath, with: .color(.white.opacity(0.14)))
            let clamped = min(max(fillFraction, 0), 1)
            if hasScanned && clamped > 0.01 {
                let h = max(bodyRect.height * clamped, 2)
                ctx.drawLayer { layer in
                    layer.clip(to: bodyPath)
                    layer.fill(Path(CGRect(x: bodyRect.minX, y: bodyRect.maxY - h, width: bodyRect.width, height: h)), with: .color(tint.opacity(0.86)))
                }
            }
            ctx.stroke(bodyPath, with: .color(.white.opacity(0.24)), lineWidth: 0.9)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if compiler(>=6.2)
extension SmartCleanerJunkTankCanvas: @MainActor Animatable {}
#else
extension SmartCleanerJunkTankCanvas: @preconcurrency Animatable {}
#endif
