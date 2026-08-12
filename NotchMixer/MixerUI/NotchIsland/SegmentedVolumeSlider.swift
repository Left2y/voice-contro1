import SwiftUI

/// A volume slider whose native SwiftUI control owns all pointer interaction.
///
/// The system `Slider` remains the only interactive view, preserving the
/// direct click, trackpad drag, keyboard, and accessibility behavior that was
/// reliable in v0.1. The square waveform is drawn by a pure SwiftUI `Canvas`
/// above it and is explicitly excluded from hit testing. No AppKit wrapper is
/// allowed in this subtree because even an inert `NSViewRepresentable` can
/// leave a hosting hit region that blocks later rows and the device menu.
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

    /// Keeps the native slider's tracking value local while a pointer sequence
    /// is active. Core Audio and meter updates publish back through `AppModel`
    /// during a drag; reading those refreshes directly from the external
    /// binding can reconfigure the AppKit slider between mouse-down and
    /// mouse-up. The local override follows the same pattern as other reliable
    /// macOS mixer controls and is cleared only after native tracking ends.
    @State private var dragOverrideValue: Double?
    @State private var isEditing = false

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

    /// Production initializer for a live per-channel waveform.
    ///
    /// The monitor is deliberately observed by the visual child only. Its
    /// shared 30 Hz publications therefore redraw the Canvas without
    /// invalidating the sibling native Slider while AppKit owns a trackpad
    /// mouse sequence.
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
        ZStack {
            // Keep the native Slider as the only input view. A non-zero
            // opacity preserves its AppKit hit-testing/tracking identity while
            // the opaque, non-interactive Canvas above it masks every native
            // pressed/hover visual without intercepting the pointer sequence.
            Slider(
                value: sliderBinding,
                in: 0...1,
                onEditingChanged: editingChanged
            )
            .tint(.clear)
            .opacity(
                SegmentedVolumeTrackDrawing.nativeControlOpacity
            )
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue("\(Int(displayedValue * 100))%")

            waveformTrack
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // Keep one inert visual thumb above the nearly transparent native
            // control. On macOS 26 it uses Apple's real Liquid Glass material;
            // older systems receive a matching material fallback. The native
            // Slider still owns the complete pointer sequence.
            SegmentedVolumeThumb(
                value: Float(displayedValue),
                isPressed: isEditing
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(minHeight: SegmentedVolumeTrackDrawing.controlHeight)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var waveformTrack: some View {
        if let liveLevelMonitor {
            LiveSegmentedVolumeTrack(
                levelMonitor: liveLevelMonitor,
                value: Float(displayedValue),
                isMuted: isMuted,
                accent: accent
            )
        } else {
            SegmentedVolumeTrack(
                value: Float(displayedValue),
                waveformSamples: staticWaveformSamples,
                scrollProgress: staticScrollProgress,
                isMuted: isMuted,
                accent: accent
            )
        }
    }

    private var displayedValue: Double {
        dragOverrideValue ?? Double(min(max(value, 0), 1))
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { displayedValue },
            set: { newValue in
                let clampedValue = min(max(newValue, 0), 1)
                dragOverrideValue = clampedValue
                value = Float(clampedValue)
            }
        )
    }

    private func editingChanged(_ isEditing: Bool) {
        self.isEditing = isEditing
        if isEditing {
            if dragOverrideValue == nil {
                dragOverrideValue = Double(min(max(value, 0), 1))
            }
            onEditingChanged(true)
            return
        }

        dragOverrideValue = nil
        onEditingChanged(false)
        onEditingEnded()
    }
}

/// The only view subscribed to high-frequency meter publications.
///
/// Keeping this subscription below `SegmentedVolumeSlider` is an input
/// invariant: waveform animation may redraw the Canvas, but must never cause
/// SwiftUI to update or replace the native Slider sibling during tracking.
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

private struct SegmentedVolumeTrack: View {
    let value: Float
    let waveformSamples: [CGFloat]
    let scrollProgress: CGFloat
    let isMuted: Bool
    let accent: Color

    var body: some View {
        Canvas(
            opaque: true,
            colorMode: .nonLinear,
            rendersAsynchronously: false
        ) { context, size in
            draw(in: &context, size: size)
        }
    }

    private func draw(
        in context: inout GraphicsContext,
        size: CGSize
    ) {
        guard size.width > 0, size.height > 0 else { return }

        let bounds = CGRect(origin: .zero, size: size)
        context.fill(Path(bounds), with: .color(.black))

        let trackRect = CGRect(
            x: 0,
            y: (size.height - SegmentedVolumeTrackDrawing.trackHeight) / 2,
            width: size.width,
            height: SegmentedVolumeTrackDrawing.trackHeight
        )
        let trackPath = Path(
            roundedRect: trackRect,
            cornerRadius: SegmentedVolumeTrackDrawing.trackHeight / 2
        )
        context.fill(trackPath, with: .color(.white.opacity(0.06)))

        let thumbX = SegmentedVolumeTrackDrawing.thumbPosition(
            for: CGFloat(value),
            in: size.width
        )
        drawFilledTrack(
            in: &context,
            trackRect: trackRect,
            trackPath: trackPath,
            thumbX: thumbX
        )

        // The matrix owns the complete horizontal track. The former 6-point
        // inset became a conspicuous 12-pixel empty cap on Retina displays.
        // Clip the edge cells to the capsule instead, so the pixels meet both
        // ends while retaining the real rounded silhouette.
        context.clip(to: trackPath)
        let matrixRect = trackRect.insetBy(
            dx: SegmentedVolumeTrackDrawing.matrixHorizontalInset,
            dy: 0
        )
        let columnLayout = SegmentedVolumeTrackDrawing.matrixColumnLayout(
            in: matrixRect.width
        )
        let rowPitch = SegmentedVolumeTrackDrawing.squareSize
            + SegmentedVolumeTrackDrawing.rowGap
        let gridHeight = SegmentedVolumeTrackDrawing.squareSize
            * CGFloat(SegmentedVolumeTrackDrawing.rowCount)
            + SegmentedVolumeTrackDrawing.rowGap
                * CGFloat(SegmentedVolumeTrackDrawing.rowCount - 1)
        let originY = (size.height - gridHeight) / 2

        for column in 0..<columnLayout.count {
            let squareX = matrixRect.minX
                + CGFloat(column) * columnLayout.pitch
            let centerX = squareX
                + SegmentedVolumeTrackDrawing.squareSize / 2
            let isBeforeThumb = centerX <= thumbX

            for row in 0..<SegmentedVolumeTrackDrawing.rowCount {
                let rowY = SegmentedVolumeTrackDrawing.rowOriginY(
                    for: row,
                    originY: originY,
                    rowPitch: rowPitch,
                    rowCount: SegmentedVolumeTrackDrawing.rowCount,
                    isFlipped: true
                )
                let rect = CGRect(
                    x: squareX,
                    y: rowY,
                    width: SegmentedVolumeTrackDrawing.squareSize,
                    height: SegmentedVolumeTrackDrawing.squareSize
                )
                let path = Path(
                    roundedRect: rect,
                    cornerRadius: SegmentedVolumeTrackDrawing.squareSize * 0.28
                )
                let intensity = SegmentedVolumeTrackDrawing.matrixCellIntensity(
                    column: column,
                    row: row,
                    samples: waveformSamples,
                    scrollProgress: scrollProgress,
                    rowCount: SegmentedVolumeTrackDrawing.rowCount
                )
                let tone = SegmentedVolumeTrackDrawing.blockTone(
                    row: row,
                    rowCount: SegmentedVolumeTrackDrawing.rowCount
                )
                let alpha = SegmentedVolumeTrackDrawing.matrixCellOpacity(
                    intensity: intensity,
                    isFilled: isBeforeThumb,
                    row: row,
                    rowCount: SegmentedVolumeTrackDrawing.rowCount,
                    isMuted: isMuted
                )
                let baseColor = isMuted
                    ? Color(red: 0.95, green: 0.62, blue: 0.25)
                    : accent
                let depth = 0.62 + tone * 0.38
                context.fill(
                    path,
                    with: .color(baseColor.opacity(Double(alpha * depth)))
                )

                if isBeforeThumb {
                    context.fill(
                        path,
                        with: .color(
                            .white.opacity(Double(alpha * tone * 0.045))
                        )
                    )
                }
            }
        }

    }

    private func drawFilledTrack(
        in context: inout GraphicsContext,
        trackRect: CGRect,
        trackPath: Path,
        thumbX: CGFloat
    ) {
        let fillWidth = min(
            max(thumbX - trackRect.minX, 0),
            trackRect.width
        )
        guard fillWidth > 0 else { return }

        let fillColor = isMuted
            ? Color(red: 0.95, green: 0.62, blue: 0.25)
            : accent
        let gradient = Gradient(colors: [
            .white.opacity(0.055),
            fillColor.opacity(isMuted ? 0.08 : 0.13)
        ])

        context.drawLayer { layer in
            layer.clip(to: trackPath)
            layer.clip(to: Path(CGRect(
                x: trackRect.minX,
                y: trackRect.minY,
                width: fillWidth,
                height: trackRect.height
            )))
            layer.fill(
                trackPath,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(
                        x: trackRect.minX,
                        y: trackRect.midY
                    ),
                    endPoint: CGPoint(x: thumbX, y: trackRect.midY)
                )
            )
        }
    }
}

/// Visual-only Liquid Glass thumb drawn above the native Slider.
///
/// This view never participates in hit testing. It only mirrors the Slider's
/// current value, so every row retains the proven native click and trackpad
/// tracking path while presenting one consistent glass handle.
private struct SegmentedVolumeThumb: View {
    let value: Float
    let isPressed: Bool

    var body: some View {
        GeometryReader { proxy in
            SegmentedVolumeThumbSurface(isPressed: isPressed)
                .frame(
                    width: SegmentedVolumeTrackDrawing.thumbDiameter,
                    height: SegmentedVolumeTrackDrawing.thumbDiameter
                )
                .position(
                    x: SegmentedVolumeTrackDrawing.thumbPosition(
                        for: CGFloat(value),
                        in: proxy.size.width
                    ),
                    y: proxy.size.height / 2
                )
        }
    }
}

private struct SegmentedVolumeThumbSurface: View {
    let isPressed: Bool

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                liquidGlassThumb
            } else {
                materialFallbackThumb
            }
        }
        .shadow(
            color: .black.opacity(0.34),
            radius: 2.5,
            x: 0,
            y: 1
        )
    }

    @available(macOS 26.0, *)
    private var liquidGlassThumb: some View {
        Circle()
            .fill(
                .white.opacity(
                    SegmentedVolumeTrackDrawing.thumbContentOpacity(
                        isPressed: isPressed
                    )
                )
            )
            .glassEffect(
                .regular
                    .tint(
                        .white.opacity(
                            SegmentedVolumeTrackDrawing.thumbWhiteTintOpacity
                        )
                    )
                    .interactive(false),
                in: Circle()
            )
            .overlay {
                Circle()
                    .strokeBorder(
                        .white.opacity(
                            SegmentedVolumeTrackDrawing
                                .thumbHighlightOpacity
                        ),
                        lineWidth: 0.65
                    )
            }
    }

    private var materialFallbackThumb: some View {
        Circle()
            .fill(.ultraThinMaterial)
            .overlay {
                Circle()
                    .fill(
                        .white.opacity(
                            isPressed
                                ? SegmentedVolumeTrackDrawing
                                    .thumbPressedWhiteContentOpacity
                                : SegmentedVolumeTrackDrawing
                                    .thumbFallbackWhiteOpacity
                        )
                    )
            }
            .overlay {
                Circle()
                    .strokeBorder(
                        .white.opacity(
                            SegmentedVolumeTrackDrawing
                                .thumbHighlightOpacity
                        ),
                        lineWidth: 0.65
                    )
            }
    }
}

/// Pure waveform and geometry functions shared by drawing and regression
/// tests. Keeping them independent from AppKit prevents the visual layer from
/// accidentally becoming an input view again.
enum SegmentedVolumeTrackDrawing {
    static let controlHeight: CGFloat = 30
    static let trackHeight: CGFloat = 20
    static let squareSize: CGFloat = 2.6
    static let rowGap: CGFloat = 1.2
    static let columnGap: CGFloat = 1.4
    static let rowCount = 5
    static let thumbDiameter: CGFloat = 22
    static let thumbWhiteContentOpacity = 0.06
    static let thumbPressedWhiteContentOpacity = 0.22
    static let thumbWhiteTintOpacity = 0.18
    static let thumbFallbackWhiteOpacity = 0.16
    static let thumbHighlightOpacity = 0.46
    static let nativeControlOpacity = 0.001
    static let matrixHorizontalInset: CGFloat = 0

    static func thumbContentOpacity(isPressed: Bool) -> Double {
        isPressed
            ? thumbPressedWhiteContentOpacity
            : thumbWhiteContentOpacity
    }

    /// Fits the first and last matrix cells exactly against the two track
    /// edges. The tiny pitch adjustment is spread over every gap, remaining
    /// visually indistinguishable from `columnGap` while avoiding a special
    /// empty cap or a visibly compressed final column.
    static func matrixColumnLayout(
        in width: CGFloat
    ) -> (count: Int, pitch: CGFloat) {
        let clampedWidth = max(width, 0)
        guard clampedWidth > 0 else { return (0, 0) }
        guard clampedWidth > squareSize else { return (1, 0) }

        let nominalPitch = squareSize + columnGap
        let count = max(
            2,
            Int(floor((clampedWidth + columnGap) / nominalPitch))
        )
        let pitch = (clampedWidth - squareSize) / CGFloat(count - 1)
        return (count, pitch)
    }

    static func thumbPosition(
        for value: CGFloat,
        in width: CGFloat
    ) -> CGFloat {
        // The visual layer clips to its own bounds, so the thumb's centre must
        // stay at least one radius away from both ends; otherwise the 0% and
        // 100% positions draw a flat, half-sliced thumb.
        let inset = thumbDiameter / 2
        let usable = max(width - inset * 2, 1)
        return inset + min(max(value, 0), 1) * usable
    }

    /// Converts a semantic bottom-up row into the drawing coordinate system.
    /// SwiftUI Canvas is flipped relative to the traditional AppKit system,
    /// so increasing Y travels downward on screen.
    static func rowOriginY(
        for row: Int,
        originY: CGFloat,
        rowPitch: CGFloat,
        rowCount: Int,
        isFlipped: Bool
    ) -> CGFloat {
        let clampedRow = min(max(row, 0), max(rowCount - 1, 0))
        let coordinateRow = isFlipped
            ? max(rowCount - 1 - clampedRow, 0)
            : clampedRow
        return originY + CGFloat(coordinateRow) * rowPitch
    }

    static func matrixCellIntensity(
        column: Int,
        row: Int,
        samples: [CGFloat],
        scrollProgress: CGFloat,
        rowCount: Int = 5
    ) -> CGFloat {
        guard rowCount > 0 else { return 0 }
        let clampedRow = min(max(row, 0), rowCount - 1)
        let rowPosition = rowCount > 1
            ? CGFloat(clampedRow) / CGFloat(rowCount - 1)
            : 0
        // Every row in a column represents the exact same audio instant.
        let samplePosition = CGFloat(max(column, 0))
        let energy = ChannelWaveformHistory.energy(
            in: samples,
            atPosition: samplePosition,
            scrollProgress: scrollProgress
        )
        let olderEnergy = ChannelWaveformHistory.energy(
            in: samples,
            atPosition: samplePosition + 0.9,
            scrollProgress: scrollProgress
        )
        let clampedEnergy = min(max(energy, 0), 1)
        let threshold = 0.10 + rowPosition * 0.72
        let activation = smoothStep(
            edge0: threshold - 0.14,
            edge1: threshold + 0.12,
            value: clampedEnergy
        )
        let onset = min(max(clampedEnergy - olderEnergy, 0) * 3.2, 1)
        let intensity = activation * 0.82
            + pow(clampedEnergy, 1.15) * 0.18
            + onset * (0.10 + rowPosition * 0.24)
        return min(max(intensity, 0), 1)
    }

    static func smoothStep(
        edge0: CGFloat,
        edge1: CGFloat,
        value: CGFloat
    ) -> CGFloat {
        guard edge1 > edge0 else { return value >= edge1 ? 1 : 0 }
        let normalized = min(max((value - edge0) / (edge1 - edge0), 0), 1)
        return normalized * normalized * (3 - 2 * normalized)
    }

    static func matrixCellOpacity(
        intensity: CGFloat,
        isFilled: Bool,
        row: Int,
        rowCount: Int = 5,
        isMuted: Bool
    ) -> CGFloat {
        if !isFilled {
            return isMuted ? 0.018 : 0.032
        }

        let tone = blockTone(row: row, rowCount: rowCount)
        let baseAlpha = 0.11 + tone * 0.04
        let peakAlpha = 0.84 + tone * 0.12
        var alpha = baseAlpha
            + (peakAlpha - baseAlpha)
                * pow(min(max(intensity, 0), 1), 0.82)
        if isMuted {
            alpha *= 0.52
        }
        return alpha
    }

    static func blockTone(
        row: Int,
        rowCount: Int = 5
    ) -> CGFloat {
        guard rowCount > 1 else { return rowCount == 1 ? 1 : 0 }
        let clampedRow = min(max(row, 0), rowCount - 1)
        return 1 - CGFloat(clampedRow) / CGFloat(rowCount - 1)
    }
}
