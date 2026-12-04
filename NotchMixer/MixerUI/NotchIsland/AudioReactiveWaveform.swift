import AppKit
import os
import SwiftUI

struct AudioLevelEnvelope {
    static let sampleCount = 7
    private(set) var history = Array(repeating: CGFloat.zero, count: sampleCount)
    private var smoothedLevel: CGFloat = 0, adaptiveCenter: CGFloat = 0, previousSmoothedLevel: CGFloat = 0
    private var hasAdaptiveCenter = false, silentSampleCount = 0

    static func normalizedLevel(forPeak peak: Float) -> CGFloat {
        guard peak.isFinite, peak > 0 else { return 0 }
        return CGFloat(min(max((20 * log10(Double(max(peak, 0.000_01))) + 52) / 44, 0), 1))
    }
    static func displayLevel(forNormalizedLevel level: CGFloat) -> CGFloat { pow(min(max((level - 0.08) / 0.92, 0), 1), 1.35) }

    mutating func push(peak: Float) -> [CGFloat] {
        let target = Self.normalizedLevel(forPeak: peak)
        smoothedLevel += (target - smoothedLevel) * (target > smoothedLevel ? 0.84 : 0.42)
        if smoothedLevel < 0.006 { smoothedLevel = 0 }
        silentSampleCount = target == 0 ? (silentSampleCount + 1) : 0
        if silentSampleCount >= 8 { adaptiveCenter = 0; hasAdaptiveCenter = false }
        else if !hasAdaptiveCenter, smoothedLevel > 0 { adaptiveCenter = smoothedLevel; hasAdaptiveCenter = true }
        else if hasAdaptiveCenter { adaptiveCenter += (smoothedLevel - adaptiveCenter) * 0.08 }

        let base = Self.displayLevel(forNormalizedLevel: smoothedLevel), transient = smoothedLevel - previousSmoothedLevel
        previousSmoothedLevel = smoothedLevel
        var level = min(max(base * 0.55 + 0.22 + (smoothedLevel - adaptiveCenter) * 8 + transient * 4, 0), 1)
        if smoothedLevel == 0 || silentSampleCount >= 8 { level = 0 }
        history.removeFirst(); history.append(level); return history
    }
}

struct AudioWaveformFrame: Equatable {
    static let transitionDuration: TimeInterval = 1.0 / 15.0
    let previousSamples, samples: [CGFloat]; let transitionStartedAt: Date

    static func silence(at date: Date = .now) -> AudioWaveformFrame {
        let z = Array(repeating: CGFloat.zero, count: AudioLevelEnvelope.sampleCount)
        return AudioWaveformFrame(previousSamples: z, samples: z, transitionStartedAt: date)
    }
    var hasVisibleEnergy: Bool { previousSamples.contains(where: { $0 > 0.001 }) || samples.contains(where: { $0 > 0.001 }) }

    func renderedSamples(at date: Date) -> [CGFloat] {
        let p = Self.transitionProgress(from: transitionStartedAt, to: date), n = min(previousSamples.count, samples.count)
        return (0..<n).map { previousSamples[$0] + (samples[$0] - previousSamples[$0]) * p }
    }
    func energy(at sampleIndex: Int, date: Date) -> CGFloat {
        let n = min(previousSamples.count, samples.count); guard n > 0 else { return 0 }
        let idx = min(max(sampleIndex, 0), n - 1), p = Self.transitionProgress(from: transitionStartedAt, to: date)
        return previousSamples[idx] + (samples[idx] - previousSamples[idx]) * p
    }
    static func transitionProgress(from start: Date, to date: Date) -> CGFloat {
        WaveformLuminousPalette.smoothStep(edge0: 0, edge1: CGFloat(transitionDuration), value: CGFloat(date.timeIntervalSince(start)))
    }
}

@MainActor
final class AudioLevelMonitor: ObservableObject {
    static let sampleInterval: TimeInterval = 1.0 / 15.0
    @Published private(set) var frame = AudioWaveformFrame.silence()
    @Published private(set) var isRefreshPaused = true

    private weak var refreshCoordinator: MixerVisualRefreshCoordinator?
    private var envelope = AudioLevelEnvelope(); private(set) var isRunning = false
    init(mixer: AppModel) { refreshCoordinator = mixer.visualRefreshCoordinator }
    func start() { guard !isRunning else { return }; isRunning = true; refreshCoordinator?.attach(self) }
    func stop() { guard isRunning else { return }; isRunning = false; refreshCoordinator?.detach(self) }
    func setRefreshPaused(_ isPaused: Bool) { guard isRefreshPaused != isPaused else { return }; isRefreshPaused = isPaused }

    func ingest(peak: Float) {
        guard isRunning, !isRefreshPaused else { return }
        let samples = envelope.push(peak: peak)
        guard frame.hasVisibleEnergy || samples.contains(where: { $0 > 0.001 }) else { return }
        let now = Date.now
        frame = AudioWaveformFrame(previousSamples: frame.renderedSamples(at: now), samples: samples, transitionStartedAt: now)
    }
}

struct ChannelWaveformEnvelope {
    private var displayedEnergy: CGFloat = 0, slowEnergy: CGFloat = 0, previousInstantaneous: CGFloat = 0
    private var hasPreviousSample = false, silentSampleCount = 0

    mutating func push(peak: Float, rms: Float) -> CGFloat {
        let safePeak = peak.isFinite ? min(max(peak, 0), 1) : 0, safeRMS = rms.isFinite ? min(max(rms, 0), 1) : 0
        let isSilent = safePeak < 0.000_01 && safeRMS < 0.000_01
        silentSampleCount = isSilent ? silentSampleCount + 1 : 0
        let peakLvl = AudioLevelEnvelope.normalizedLevel(forPeak: safePeak), rmsLvl = AudioLevelEnvelope.normalizedLevel(forPeak: safeRMS)
        let inst = pow(min(max(rmsLvl * 0.78 + peakLvl * 0.22, 0), 1), 1.55), isFirst = !hasPreviousSample
        let onset = isFirst ? 0 : max(inst - previousInstantaneous, 0), crest = min(max((peakLvl - rmsLvl) * 1.7, 0), 1)
        previousInstantaneous = inst; hasPreviousSample = true

        if isSilent {
            displayedEnergy *= 0.28
            if silentSampleCount >= 2 { displayedEnergy = 0; slowEnergy = 0; previousInstantaneous = 0; hasPreviousSample = false }
            return displayedEnergy
        }
        let target: CGFloat
        if isFirst { slowEnergy = inst; target = inst * 0.70 + crest * 0.05 }
        else { target = min(max((0.26 + (inst - slowEnergy) * 6.8 + onset * 3.0) * 0.82 + inst * 0.18 + crest * 0.05, 0), 1); slowEnergy += (inst - slowEnergy) * 0.045 }
        displayedEnergy += (target - displayedEnergy) * (target > displayedEnergy ? 0.92 : 0.60)
        return min(max(displayedEnergy, 0), 1)
    }
}

struct ChannelWaveformHistory: Equatable {
    static let sampleCount = 128
    private(set) var samples: [CGFloat]; private(set) var hasVisibleEnergy: Bool

    init(samples: [CGFloat] = []) {
        let norm = samples.prefix(Self.sampleCount).map { min(max($0, 0), 1) }
        self.samples = norm + Array(repeating: 0, count: max(Self.sampleCount - norm.count, 0))
        self.hasVisibleEnergy = norm.contains(where: { $0 > 0.001 })
    }
    mutating func push(_ sample: CGFloat) {
        let c = min(max(sample, 0), 1); samples.insert(c, at: 0)
        if samples.count > Self.sampleCount { samples.removeLast(samples.count - Self.sampleCount) }
        hasVisibleEnergy = c > 0.001 || samples.contains(where: { $0 > 0.001 })
    }
    func energy(atColumn column: Int, scrollProgress: CGFloat) -> CGFloat { Self.energy(in: samples, atPosition: CGFloat(max(column, 0)), scrollProgress: scrollProgress) }
    static func energy(in samples: [CGFloat], atPosition position: CGFloat, scrollProgress: CGFloat) -> CGFloat {
        guard !samples.isEmpty else { return 0 }
        let coord = max(position, 0) + (1 - easedProgress(scrollProgress)), lo = Int(floor(coord))
        guard lo < samples.count else { return 0 }; let hi = min(lo + 1, samples.count - 1)
        return samples[lo] + (samples[hi] - samples[lo]) * (coord - CGFloat(lo))
    }
    static func easedProgress(_ progress: CGFloat) -> CGFloat { WaveformLuminousPalette.smoothStep(edge0: 0, edge1: 1, value: progress) }
}

@MainActor
final class ChannelLevelMonitor: ObservableObject {
    struct LevelState: Equatable { var history = ChannelWaveformHistory(); var scrollProgress: CGFloat = 1 }
    static let sampleInterval: TimeInterval = 1.0 / 30.0, timerRunLoopMode: RunLoop.Mode = .default
    @Published private(set) var state = LevelState()

    private weak var refreshCoordinator: MixerVisualRefreshCoordinator?
    let channelID: String
    private var envelope = ChannelWaveformEnvelope(), lastMeterUpdateCount: UInt64 = 0; private(set) var isRunning = false
    init(mixer: AppModel, channel: AppChannelSnapshot) { refreshCoordinator = mixer.visualRefreshCoordinator; channelID = channel.id }
    func start() { guard !isRunning else { return }; isRunning = true; refreshCoordinator?.attach(self) }
    func stop() { guard isRunning else { return }; isRunning = false; refreshCoordinator?.detach(self) }

    func advanceScroll(elapsed: TimeInterval) {
        guard isRunning, state.scrollProgress < 1 else { return }
        let next = min(state.scrollProgress + CGFloat(elapsed / Self.sampleInterval), 1)
        if abs(next - state.scrollProgress) > 0.0001 { state = LevelState(history: state.history, scrollProgress: next) }
    }
    func ingest(_ metrics: AudioChannelMetricsSnapshot, at _: TimeInterval) {
        guard isRunning, metrics.meterUpdateCount != lastMeterUpdateCount else { return }
        lastMeterUpdateCount = metrics.meterUpdateCount
        let level = envelope.push(peak: metrics.meterInputPeak, rms: metrics.meterInputRMS)
        guard level > 0.001 || state.history.hasVisibleEnergy || state.scrollProgress < 1 else { return }
        var h = state.history; h.push(level); state = LevelState(history: h, scrollProgress: 0)
    }
}

struct AudioReactiveWaveform: View {
    nonisolated static let compactSize = CGSize(width: 23, height: 18)
    @StateObject private var monitor: AudioLevelMonitor
    let accent: Color; let size: CGSize

    init(mixer: AppModel, accent: Color, size: CGSize = AudioReactiveWaveform.compactSize) {
        _monitor = StateObject(wrappedValue: AudioLevelMonitor(mixer: mixer)); self.accent = accent; self.size = size
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: monitor.isRefreshPaused || !monitor.frame.hasVisibleEnergy)) { waveformCanvas(at: $0.date) }
            .frame(width: size.width, height: size.height).allowsHitTesting(false).accessibilityHidden(true)
            .onAppear(perform: monitor.start).onDisappear(perform: monitor.stop)
    }

    private func waveformCanvas(at date: Date) -> some View {
        Canvas(rendersAsynchronously: true) { ctx, cs in
            let cols = AudioLevelEnvelope.sampleCount, rows = 5, hGap = max(0.8, cs.width * 0.035), vGap = max(0.8, cs.height * 0.04)
            let block = max(1.5, min((cs.width - hGap * CGFloat(cols - 1)) / CGFloat(cols), (cs.height - vGap * CGFloat(rows - 1)) / CGFloat(rows)))
            let origin = CGPoint(x: (cs.width - (block * CGFloat(cols) + hGap * CGFloat(cols - 1))) / 2, y: (cs.height - (block * CGFloat(rows) + vGap * CGFloat(rows - 1))) / 2)
            let palette = WaveformLuminousPalette.cached(accent: accent, isMuted: false), maxCol = CGFloat(max(cols - 1, 1)), maxRow = CGFloat(max(rows - 1, 1)), rad = block * 0.44
            var lit: [(rect: CGRect, illum: CGFloat, heat: CGFloat, bloom: CGFloat)] = []; lit.reserveCapacity(cols * rows)
            var unlit = Path(), hasBloom = false

            for col in 0..<cols {
                let energy = min(max(monitor.frame.energy(at: Self.sampleIndex(forDisplayColumn: col, columnCount: cols), date: date), 0), 1)
                let litRows = energy * CGFloat(rows), sheen = (1 - CGFloat(col) / maxCol) * 0.08, x = origin.x + CGFloat(col) * (block + hGap)
                for row in 0..<rows {
                    let fromBottom = rows - row - 1, illum = min(max(litRows - CGFloat(fromBottom), 0), 1), rect = CGRect(x: x, y: origin.y + CGFloat(row) * (block + vGap), width: block, height: block)
                    guard illum > 0.01 else { unlit.addRoundedRect(in: rect, cornerSize: CGSize(width: rad, height: rad)); continue }
                    let rowRatio = CGFloat(fromBottom) / maxRow
                    let spark = WaveformLuminousPalette.smoothStep(edge0: 0.65, edge1: 1, value: illum) * WaveformLuminousPalette.smoothStep(edge0: 0.60, edge1: 1, value: rowRatio) * 0.14
                    let heat = min(max(illum * (0.22 + rowRatio * 0.66 + sheen) + spark, 0), 1), bloom = WaveformLuminousPalette.bloomOpacity(forHeat: heat, isMuted: false)
                    if bloom > 0.001 { hasBloom = true }; lit.append((rect, illum, heat, bloom))
                }
            }
            if hasBloom {
                ctx.drawLayer { b in
                    b.addFilter(.blur(radius: 2.2))
                    for c in lit where c.bloom > 0.001 { b.fill(Path(ellipseIn: c.rect.insetBy(dx: -0.65, dy: -0.65)), with: .color(palette.haloColor(forHeat: c.heat).color(opacity: c.bloom * 0.72))) }
                }
            }
            if !unlit.isEmpty { ctx.fill(unlit, with: .color(palette.shadow.color(opacity: 0.24))) }
            for c in lit {
                ctx.fill(Path(roundedRect: c.rect, cornerRadius: rad), with: .color(palette.cellColor(forHeat: c.heat).color(opacity: 0.24 + c.illum * 0.76)))
                let ca = WaveformLuminousPalette.hotCoreOpacity(forHeat: c.heat, isMuted: false)
                if ca > 0.001 { let cr = c.rect.insetBy(dx: block * 0.22, dy: block * 0.22); if cr.width > 0.2, cr.height > 0.2 { ctx.fill(Path(roundedRect: cr, cornerRadius: cr.width * 0.48), with: .color(palette.hotCore.color(opacity: ca))) } }
            }
        }
    }

    nonisolated static func sampleIndex(forDisplayColumn column: Int, columnCount: Int) -> Int {
        guard columnCount > 0 else { return 0 }; return columnCount - min(max(column, 0), columnCount - 1) - 1
    }
}

struct WaveformRGBColor: Equatable, Sendable, Hashable {
    static let white = WaveformRGBColor(r: 1, g: 1, b: 1)
    let r, g, b: CGFloat
    init(r: CGFloat, g: CGFloat, b: CGFloat) { self.r = min(max(r, 0), 1); self.g = min(max(g, 0), 1); self.b = min(max(b, 0), 1) }
    init(hue: CGFloat, saturation: CGFloat, brightness: CGFloat) {
        let w = hue.truncatingRemainder(dividingBy: 1), c = NSColor(calibratedHue: w < 0 ? w + 1 : w, saturation: min(max(saturation, 0), 1), brightness: min(max(brightness, 0), 1), alpha: 1).usingColorSpace(.sRGB)
        self.init(r: c?.redComponent ?? 1, g: c?.greenComponent ?? 1, b: c?.blueComponent ?? 1)
    }
    var luminance: CGFloat { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var saturation: CGFloat { let mx = max(r, g, b), mn = min(r, g, b); return mx > 0.0001 ? (mx - mn) / mx : 0 }
    func mixed(with other: WaveformRGBColor, amount: CGFloat) -> WaveformRGBColor { let t = min(max(amount, 0), 1); return WaveformRGBColor(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t) }
    func color(opacity: CGFloat) -> Color { Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: Double(min(max(opacity, 0), 1))) }
}

struct WaveformLuminousPalette: Equatable, Sendable {
    private struct CacheKey: Hashable { let rgb: WaveformRGBColor; let isMuted: Bool }
    private static let cacheLock = OSAllocatedUnfairLock<[CacheKey: WaveformLuminousPalette]>(initialState: [:])
    let shadow, mid, bright, hotCore: WaveformRGBColor

    static func cached(accent: Color, isMuted: Bool) -> WaveformLuminousPalette {
        let base = baseRGB(for: accent, isMuted: isMuted), key = CacheKey(rgb: base, isMuted: isMuted)
        if let hit = cacheLock.withLock({ $0[key] }) { return hit }
        let created = WaveformLuminousPalette(baseRGB: base, isMuted: isMuted)
        cacheLock.withLock { if $0.count > 64 { $0.removeAll(keepingCapacity: true) }; $0[key] = created }
        return created
    }

    init(accent: Color, isMuted: Bool = false) { self.init(baseRGB: Self.baseRGB(for: accent, isMuted: isMuted), isMuted: isMuted) }
    init(baseRGB: WaveformRGBColor, isMuted: Bool = false) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        NSColor(srgbRed: baseRGB.r, green: baseRGB.g, blue: baseRGB.b, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let isWarm = h < 0.19 || h > 0.78, isNeutral = s < 0.05
        shadow = WaveformRGBColor(hue: h + (isWarm ? -0.045 : 0.035), saturation: isNeutral ? s : min(max(s * 1.25, 0.72), 1), brightness: max(b * 0.45, 0.28))
        mid = WaveformRGBColor(hue: h, saturation: isNeutral ? s : min(max(s * 1.18, 0.76), 1), brightness: min(max(b * 1.04, 0.78), 1))
        bright = WaveformRGBColor(hue: h + (isWarm ? 0.040 : -0.030), saturation: isNeutral ? s * 0.5 : min(max(s * 0.82, 0.48), 0.92), brightness: 1)
        hotCore = bright.mixed(with: .white, amount: isMuted ? 0.36 : 0.88)
    }

    func cellColor(forHeat heat: CGFloat) -> WaveformRGBColor {
        let h = min(max(heat, 0), 1)
        if h <= 0.50 { return shadow.mixed(with: mid, amount: h / 0.50) }
        return h <= 0.86 ? mid.mixed(with: bright, amount: (h - 0.50) / 0.36) : bright.mixed(with: hotCore, amount: (h - 0.86) / 0.14)
    }
    func haloColor(forHeat heat: CGFloat) -> WaveformRGBColor { mid.mixed(with: bright, amount: min(max(heat, 0), 1) * 0.85) }
    static func bloomOpacity(forHeat h: CGFloat, isMuted: Bool) -> CGFloat { h > 0.40 ? smoothStep(edge0: 0.40, edge1: 1.0, value: h) * (isMuted ? 0.20 : 0.58) : 0 }
    static func hotCoreOpacity(forHeat h: CGFloat, isMuted: Bool) -> CGFloat { h > 0.84 ? smoothStep(edge0: 0.84, edge1: 1.0, value: h) * (isMuted ? 0.22 : 0.90) : 0 }
    static func smoothStep(edge0: CGFloat, edge1: CGFloat, value: CGFloat) -> CGFloat {
        guard edge1 > edge0 else { return value >= edge1 ? 1 : 0 }; let t = min(max((value - edge0) / (edge1 - edge0), 0), 1); return t * t * (3 - 2 * t)
    }
    private static func baseRGB(for accent: Color, isMuted: Bool) -> WaveformRGBColor {
        if isMuted { return WaveformRGBColor(r: 0.95, g: 0.62, b: 0.25) }
        if let s = NSColor(accent).usingColorSpace(.sRGB) { return WaveformRGBColor(r: s.redComponent, g: s.greenComponent, b: s.blueComponent) }
        return WaveformRGBColor(r: 0.35, g: 0.86, b: 0.72)
    }
}
