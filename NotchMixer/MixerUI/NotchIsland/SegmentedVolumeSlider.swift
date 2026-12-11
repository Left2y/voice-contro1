import SwiftUI

/// Volume slider whose native SwiftUI control owns all pointer interaction.
/// Visual waveform Canvas and thumb layers are `.allowsHitTesting(false)` and
/// meter updates are isolated inside `LiveSegmentedVolumeTrack`.
struct SegmentedVolumeSlider: View {
    @Binding var value: Float
    let isMuted: Bool
    let accent: Color
    let accessibilityLabel: String
    let onEditingChanged: (Bool) -> Void
    let onEditingEnded: () -> Void

    private let liveLevelMonitor: ChannelLevelMonitor?
    private let staticWaveformSamples: [CGFloat]
    private let staticScrollProgress: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var dragOverrideValue: Double?
    @State private var isDragging = false
    @State private var isHovering = false

    init(
        value: Binding<Float>,
        waveformSamples: [CGFloat],
        scrollProgress: CGFloat,
        isMuted: Bool,
        accent: Color,
        accessibilityLabel: String,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onEditingEnded: @escaping () -> Void = {}
    ) {
        _value = value
        liveLevelMonitor = nil
        staticWaveformSamples = waveformSamples
        staticScrollProgress = scrollProgress
        self.isMuted = isMuted
        self.accent = accent
        self.accessibilityLabel = accessibilityLabel
        self.onEditingChanged = onEditingChanged
        self.onEditingEnded = onEditingEnded
    }

    init(
        value: Binding<Float>,
        levelMonitor: ChannelLevelMonitor,
        isMuted: Bool,
        accent: Color,
        accessibilityLabel: String,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onEditingEnded: @escaping () -> Void = {}
    ) {
        _value = value
        liveLevelMonitor = levelMonitor
        staticWaveformSamples = []
        staticScrollProgress = 1
        self.isMuted = isMuted
        self.accent = accent
        self.accessibilityLabel = accessibilityLabel
        self.onEditingChanged = onEditingChanged
        self.onEditingEnded = onEditingEnded
    }

    var body: some View {
        let isActivelyDragging = isDragging || dragOverrideValue != nil
        let programmaticAnimation = AppleMotion.geometry(AppleMotion.snappy, reduceMotion: reduceMotion || isActivelyDragging)
        ZStack {
            waveformTrack
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .animation(programmaticAnimation, value: displayedValue)

            Slider(value: sliderBinding, in: 0...1, onEditingChanged: editingChanged)
                .tint(.clear)
                .opacity(SegmentedVolumeTrackDrawing.nativeControlOpacity)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue("\(Int(displayedValue * 100))%")

            SegmentedVolumeThumb(
                value: Float(displayedValue),
                isDragging: isDragging,
                isHovering: isHovering,
                isMuted: isMuted,
                accent: accent
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(programmaticAnimation, value: displayedValue)
        }
        .frame(minHeight: SegmentedVolumeTrackDrawing.controlHeight)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var waveformTrack: some View {
        if let liveLevelMonitor {
            LiveSegmentedVolumeTrack(levelMonitor: liveLevelMonitor, value: Float(displayedValue), isMuted: isMuted, accent: accent)
        } else {
            SegmentedVolumeTrack(value: Float(displayedValue), waveformSamples: staticWaveformSamples, scrollProgress: staticScrollProgress, isMuted: isMuted, accent: accent)
        }
    }

    private var displayedValue: Double {
        if let dragOverrideValue { return dragOverrideValue }
        let safe = value.isFinite ? Double(min(max(value, 0), 1)) : 0
        return safe
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { displayedValue },
            set: { newValue in
                let clamped = newValue.isFinite ? min(max(newValue, 0), 1) : 0
                dragOverrideValue = clamped
                value = Float(clamped)
            }
        )
    }

    private func editingChanged(_ isEditing: Bool) {
        isDragging = isEditing
        if isEditing {
            if dragOverrideValue == nil {
                dragOverrideValue = value.isFinite ? Double(min(max(value, 0), 1)) : 0
            }
            onEditingChanged(true)
            return
        }
        dragOverrideValue = nil
        onEditingChanged(false)
        onEditingEnded()
    }
}

private struct LiveSegmentedVolumeTrack: View {
    @ObservedObject var levelMonitor: ChannelLevelMonitor
    let value: Float
    let isMuted: Bool
    let accent: Color

    var body: some View {
        SegmentedVolumeTrack(
            value: value,
            waveformSamples: levelMonitor.state.history.samples,
            scrollProgress: levelMonitor.state.scrollProgress,
            isMuted: isMuted,
            accent: accent
        )
    }
}

fileprivate struct SegmentedVolumeTrack: View {
    var value: Float
    let waveformSamples: [CGFloat]
    let scrollProgress: CGFloat
    let isMuted: Bool
    let accent: Color

    var animatableData: Double {
        get { Double(value) }
        set { value = Float(newValue) }
    }

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
            draw(in: &context, size: size)
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }

        let trackRect = CGRect(x: 0, y: (size.height - SegmentedVolumeTrackDrawing.trackHeight) / 2, width: size.width, height: SegmentedVolumeTrackDrawing.trackHeight)
        let trackPath = Path(roundedRect: trackRect, cornerRadius: SegmentedVolumeTrackDrawing.trackHeight / 2)
        context.fill(trackPath, with: .color(.black.opacity(0.55)))
        context.stroke(trackPath, with: .color(.white.opacity(0.12)), lineWidth: 0.7)

        let palette = WaveformLuminousPalette.cached(accent: accent, isMuted: isMuted)
        let thumbX = SegmentedVolumeTrackDrawing.thumbPosition(for: CGFloat(value), in: size.width)
        drawFilledTrack(in: &context, trackRect: trackRect, trackPath: trackPath, thumbX: thumbX, palette: palette)

        let square = SegmentedVolumeTrackDrawing.squareSize
        let rows = SegmentedVolumeTrackDrawing.rowCount
        let insetX = SegmentedVolumeTrackDrawing.trackHeight * 0.3
        let colPitch = square + SegmentedVolumeTrackDrawing.columnGap
        let rowPitch = square + SegmentedVolumeTrackDrawing.rowGap
        let cols = max(1, Int((max(size.width - insetX * 2, 0) + SegmentedVolumeTrackDrawing.columnGap) / colPitch))
        let gridHeight = square * CGFloat(rows) + SegmentedVolumeTrackDrawing.rowGap * CGFloat(rows - 1)
        let originY = (size.height - gridHeight) / 2
        let filledSpan = max(thumbX - insetX, 1)
        let dotRadius = square * 0.44

        var filledCells: [(rect: CGRect, alpha: CGFloat, heat: CGFloat, bloom: CGFloat)] = []
        filledCells.reserveCapacity(cols * rows)
        var unfilledPath = Path()
        var hasBloom = false

        for col in 0..<cols {
            let squareX = insetX + CGFloat(col) * colPitch
            let centerX = squareX + square / 2
            let isBeforeThumb = centerX <= thumbX
            let colProgress = min(max((centerX - insetX) / filledSpan, 0), 1)
            let energies: (energy: CGFloat, olderEnergy: CGFloat) = isBeforeThumb ? SegmentedVolumeTrackDrawing.columnEnergies(column: col, samples: waveformSamples, scrollProgress: scrollProgress) : (0, 0)

            for row in 0..<rows {
                let rect = CGRect(
                    x: squareX,
                    y: SegmentedVolumeTrackDrawing.rowOriginY(for: row, originY: originY, rowPitch: rowPitch, rowCount: rows, isFlipped: true),
                    width: square,
                    height: square
                )
                guard isBeforeThumb else {
                    unfilledPath.addRoundedRect(in: rect, cornerSize: CGSize(width: dotRadius, height: dotRadius))
                    continue
                }
                let intensity = SegmentedVolumeTrackDrawing.matrixCellIntensity(energy: energies.energy, olderEnergy: energies.olderEnergy, row: row, rowCount: rows)
                let alpha = SegmentedVolumeTrackDrawing.matrixCellOpacity(intensity: intensity, isFilled: true, row: row, rowCount: rows, isMuted: isMuted)
                let heat = SegmentedVolumeTrackDrawing.cellHeat(intensity: intensity, columnProgress: colProgress, row: row, rowCount: rows, isFilled: true, isMuted: isMuted)
                let bloom = WaveformLuminousPalette.bloomOpacity(forHeat: heat, isMuted: isMuted)
                if bloom > 0.001 { hasBloom = true }
                filledCells.append((rect, alpha, heat, bloom))
            }
        }

        let fillWidth = min(max(thumbX - trackRect.minX, 0), trackRect.width)
        if fillWidth > 0, hasBloom {
            let clipRect = Path(CGRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height))
            context.drawLayer { bloom in
                bloom.clip(to: trackPath)
                bloom.clip(to: clipRect)
                bloom.addFilter(.blur(radius: 3.2))
                for cell in filledCells where cell.bloom > 0.001 {
                    bloom.fill(Path(ellipseIn: cell.rect.insetBy(dx: -0.95, dy: -0.95)), with: .color(palette.haloColor(forHeat: cell.heat).color(opacity: cell.bloom)))
                }
            }
        }

        if !unfilledPath.isEmpty {
            context.fill(unfilledPath, with: .color(palette.shadow.color(opacity: isMuted ? 0.09 : 0.16)))
        }

        for cell in filledCells {
            let dotOpacity = min(max(cell.alpha * (0.76 + cell.heat * 0.28), 0.14), 1)
            context.fill(Path(roundedRect: cell.rect, cornerRadius: dotRadius), with: .color(palette.cellColor(forHeat: cell.heat).color(opacity: dotOpacity)))
            let coreAlpha = WaveformLuminousPalette.hotCoreOpacity(forHeat: cell.heat, isMuted: isMuted)
            if coreAlpha > 0.001 {
                let coreRect = cell.rect.insetBy(dx: 0.48, dy: 0.48)
                if coreRect.width > 0.2, coreRect.height > 0.2 {
                    context.fill(Path(roundedRect: coreRect, cornerRadius: coreRect.width * 0.48), with: .color(palette.hotCore.color(opacity: coreAlpha)))
                }
            }
        }
    }

    private func drawFilledTrack(in context: inout GraphicsContext, trackRect: CGRect, trackPath: Path, thumbX: CGFloat, palette: WaveformLuminousPalette) {
        let fillWidth = min(max(thumbX - trackRect.minX, 0), trackRect.width)
        guard fillWidth > 0 else { return }
        let recentPeak = min(max(waveformSamples.prefix(8).max() ?? 0, 0), 1)
        let gradient = Gradient(stops: [
            .init(color: palette.shadow.color(opacity: isMuted ? 0.09 : 0.15), location: 0),
            .init(color: palette.mid.color(opacity: isMuted ? 0.13 : 0.21 + recentPeak * 0.04), location: 0.58),
            .init(color: palette.bright.color(opacity: isMuted ? 0.16 : 0.28 + recentPeak * 0.08), location: 1)
        ])
        context.drawLayer { layer in
            layer.clip(to: trackPath)
            layer.clip(to: Path(CGRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height)))
            layer.fill(trackPath, with: .linearGradient(gradient, startPoint: CGPoint(x: trackRect.minX, y: trackRect.midY), endPoint: CGPoint(x: thumbX, y: trackRect.midY)))
            let sheen = Path(roundedRect: trackRect.insetBy(dx: 0.35, dy: 0.35), cornerRadius: max(trackRect.height / 2 - 0.35, 0))
            layer.stroke(sheen, with: .color(palette.bright.color(opacity: isMuted ? 0.08 : 0.18)), lineWidth: 0.7)
        }
    }
}

fileprivate struct SegmentedVolumeThumb: View {
    var value: Float
    let isDragging: Bool
    let isHovering: Bool
    let isMuted: Bool
    let accent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mixerLiquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var animatableData: Double {
        get { Double(value) }
        set { value = Float(newValue) }
    }

    var body: some View {
        let thumbScale: CGFloat = reduceMotion ? 1.0 : (isDragging ? 1.12 : (isHovering ? 1.05 : 1.0))
        let spring = AppleMotion.geometry(AppleMotion.snappy, reduceMotion: reduceMotion)
        GeometryReader { proxy in
            thumbBody
                .frame(width: SegmentedVolumeTrackDrawing.thumbDiameter, height: SegmentedVolumeTrackDrawing.thumbDiameter)
                .scaleEffect(thumbScale)
                .shadow(color: isDragging ? accent.opacity(isMuted ? 0.18 : 0.34) : .black.opacity(0.34), radius: isDragging ? 6 : 2.5, x: 0, y: isDragging ? 2 : 1)
                .animation(spring, value: isDragging)
                .animation(spring, value: isHovering)
                .position(x: SegmentedVolumeTrackDrawing.thumbPosition(for: CGFloat(value), in: proxy.size.width), y: proxy.size.height / 2)
        }
    }

    @ViewBuilder
    private var thumbBody: some View {
        let usesLiquidGlass = liquidGlassEnabled && !reduceTransparency
        let rim = Circle().strokeBorder(.white.opacity(isDragging ? min(SegmentedVolumeTrackDrawing.thumbHighlightOpacity + 0.18, 0.72) : SegmentedVolumeTrackDrawing.thumbHighlightOpacity), lineWidth: 0.65)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), usesLiquidGlass {
            Circle().fill(.white.opacity(SegmentedVolumeTrackDrawing.thumbWhiteContentOpacity))
                .glassEffect(.clear.tint(.white.opacity(SegmentedVolumeTrackDrawing.thumbWhiteTintOpacity)).interactive(false), in: Circle())
                .overlay { rim }
        } else if usesLiquidGlass {
            Circle().fill(.ultraThinMaterial)
                .overlay { Circle().fill(.white.opacity(SegmentedVolumeTrackDrawing.thumbFallbackWhiteOpacity)) }
                .overlay { rim }
        } else {
            Circle().fill(Color(white: 0.88))
                .overlay { rim }
        }
        #else
        if usesLiquidGlass {
            Circle().fill(.ultraThinMaterial)
                .overlay { Circle().fill(.white.opacity(SegmentedVolumeTrackDrawing.thumbFallbackWhiteOpacity)) }
                .overlay { rim }
        } else {
            Circle().fill(Color(white: 0.88))
                .overlay { rim }
        }
        #endif
    }
}

#if compiler(>=6.2)
extension SegmentedVolumeTrack: @MainActor Animatable {}
extension SegmentedVolumeThumb: @MainActor Animatable {}
#else
extension SegmentedVolumeTrack: @preconcurrency Animatable {}
extension SegmentedVolumeThumb: @preconcurrency Animatable {}
#endif

enum SegmentedVolumeTrackDrawing {
    static let controlHeight: CGFloat = 30
    static let trackHeight: CGFloat = 20
    static let squareSize: CGFloat = 2.6
    static let rowGap: CGFloat = 1.2
    static let columnGap: CGFloat = 1.4
    static let rowCount = 5
    static let thumbDiameter: CGFloat = 22
    static let thumbWhiteContentOpacity = 0.06
    static let thumbWhiteTintOpacity = 0.18
    static let thumbFallbackWhiteOpacity = 0.16
    static let thumbHighlightOpacity = 0.46
    static let nativeControlOpacity = 0.001

    static func thumbPosition(for value: CGFloat, in width: CGFloat) -> CGFloat {
        let inset = thumbDiameter / 2
        return inset + min(max(value, 0), 1) * max(width - inset * 2, 1)
    }

    static func rowOriginY(for row: Int, originY: CGFloat, rowPitch: CGFloat, rowCount: Int, isFlipped: Bool) -> CGFloat {
        let clamped = min(max(row, 0), max(rowCount - 1, 0))
        return originY + CGFloat(isFlipped ? max(rowCount - 1 - clamped, 0) : clamped) * rowPitch
    }

    static func columnEnergies(column: Int, samples: [CGFloat], scrollProgress: CGFloat) -> (energy: CGFloat, olderEnergy: CGFloat) {
        let pos = CGFloat(max(column, 0))
        return (
            min(max(ChannelWaveformHistory.energy(in: samples, atPosition: pos, scrollProgress: scrollProgress), 0), 1),
            ChannelWaveformHistory.energy(in: samples, atPosition: pos + 0.9, scrollProgress: scrollProgress)
        )
    }

    static func matrixCellIntensity(column: Int, row: Int, samples: [CGFloat], scrollProgress: CGFloat, rowCount: Int = 5) -> CGFloat {
        let pair = columnEnergies(column: column, samples: samples, scrollProgress: scrollProgress)
        return matrixCellIntensity(energy: pair.energy, olderEnergy: pair.olderEnergy, row: row, rowCount: rowCount)
    }

    static func matrixCellIntensity(energy: CGFloat, olderEnergy: CGFloat, row: Int, rowCount: Int = 5) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        let rowPos = rowCount > 1 ? CGFloat(min(max(row, 0), rowCount - 1)) / CGFloat(rowCount - 1) : 0
        let threshold = 0.10 + rowPos * 0.72
        let activation = smoothStep(edge0: threshold - 0.14, edge1: threshold + 0.12, value: energy)
        let onset = min(max(energy - olderEnergy, 0) * 3.2, 1)
        return min(max(activation * 0.82 + pow(energy, 1.15) * 0.18 + onset * (0.10 + rowPos * 0.24), 0), 1)
    }

    static func smoothStep(edge0: CGFloat, edge1: CGFloat, value: CGFloat) -> CGFloat {
        WaveformLuminousPalette.smoothStep(edge0: edge0, edge1: edge1, value: value)
    }

    static func matrixCellOpacity(intensity: CGFloat, isFilled: Bool, row: Int, rowCount: Int = 5, isMuted: Bool) -> CGFloat {
        guard isFilled else { return isMuted ? 0.018 : 0.032 }
        let tone = blockTone(row: row, rowCount: rowCount)
        let baseAlpha = 0.11 + tone * 0.04
        var alpha = baseAlpha + (0.84 + tone * 0.12 - baseAlpha) * pow(min(max(intensity, 0), 1), 0.82)
        if isMuted { alpha *= 0.52 }
        return alpha
    }

    static func blockTone(row: Int, rowCount: Int = 5) -> CGFloat {
        guard rowCount > 1 else { return rowCount == 1 ? 1 : 0 }
        return 1 - CGFloat(min(max(row, 0), rowCount - 1)) / CGFloat(rowCount - 1)
    }

    static func cellHeat(intensity: CGFloat, columnProgress: CGFloat, row: Int, rowCount: Int = 5, isFilled: Bool, isMuted: Bool) -> CGFloat {
        guard isFilled else { return 0 }
        let rowPos = rowCount > 1 ? CGFloat(min(max(row, 0), rowCount - 1)) / CGFloat(rowCount - 1) : 0
        let energy = min(max(intensity, 0), 1)
        let crest = smoothStep(edge0: 0.62, edge1: 0.96, value: energy) * smoothStep(edge0: 0.55, edge1: 1.0, value: rowPos) * 0.14
        var heat = min(max(energy * (0.20 + rowPos * 0.68 + min(max(columnProgress, 0), 1) * 0.07) + crest, 0), 1)
        if isMuted { heat *= 0.60 }
        return heat
    }
}
