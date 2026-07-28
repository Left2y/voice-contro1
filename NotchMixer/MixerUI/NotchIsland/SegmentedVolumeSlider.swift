import AppKit
import SwiftUI

/// A native volume slider that draws a matrix of small gradient squares.
///
/// Every square left of the thumb stays present, while this channel's own
/// recent Peak + RMS history changes each square's opacity. New samples enter
/// from the left and create a full-height, scrolling luminance texture.
///
/// The root view is the `NSSlider` itself. There is no SwiftUI or AppKit
/// overlay above its tracking cell, so every mouse-down and drag goes through
/// the system's continuous slider implementation.
struct SegmentedVolumeSlider: NSViewRepresentable {
    @Binding var value: Float
    let waveformSamples: [CGFloat]
    let scrollProgress: CGFloat
    let isMuted: Bool
    let accent: Color
    let accessibilityLabel: String
    let onEditingEnded: () -> Void

    init(
        value: Binding<Float>,
        waveformSamples: [CGFloat],
        scrollProgress: CGFloat,
        isMuted: Bool,
        accent: Color,
        accessibilityLabel: String,
        onEditingEnded: @escaping () -> Void = {}
    ) {
        _value = value
        self.waveformSamples = waveformSamples
        self.scrollProgress = scrollProgress
        self.isMuted = isMuted
        self.accent = accent
        self.accessibilityLabel = accessibilityLabel
        self.onEditingEnded = onEditingEnded
    }

    func makeNSView(context: Context) -> SegmentedVolumeSliderNSView {
        let slider = SegmentedVolumeSliderNSView()
        slider.onValueChange = { newValue in
            value = newValue
        }
        slider.onEditingEnded = onEditingEnded
        updateNSView(slider, context: context)
        return slider
    }

    func updateNSView(_ slider: SegmentedVolumeSliderNSView, context: Context) {
        slider.accent = NSColor(accent).usingColorSpace(.deviceRGB) ?? .systemGreen
        slider.waveformSamples = waveformSamples
        slider.scrollProgress = scrollProgress
        slider.isMuted = isMuted
        if !slider.isTrackingMouse {
            slider.doubleValue = Double(min(max(value, 0), 1))
        }
        slider.setAccessibilityLabel(accessibilityLabel)
        slider.setAccessibilityValueDescription("\(Int(value * 100))%")
    }
}

@MainActor
final class SegmentedVolumeSliderNSView: NSSlider {
    var waveformSamples: [CGFloat] = [] {
        didSet {
            if oldValue != waveformSamples {
                needsDisplay = true
            }
        }
    }
    var scrollProgress: CGFloat = 1 {
        didSet {
            if abs(oldValue - scrollProgress) > 0.0001 {
                needsDisplay = true
            }
        }
    }
    var isMuted = false {
        didSet {
            if oldValue != isMuted {
                needsDisplay = true
            }
        }
    }
    var accent: NSColor = .systemGreen {
        didSet {
            if !oldValue.isEqual(accent) {
                needsDisplay = true
            }
        }
    }
    var onValueChange: ((Float) -> Void)?
    var onEditingEnded: (() -> Void)?
    private(set) var isTrackingMouse = false

    private let trackHeight: CGFloat = 20
    private let squareSize: CGFloat = 2.6
    private let rowGap: CGFloat = 1.2
    private let columnGap: CGFloat = 1.4
    private let rowCount = 5
    private let thumbDiameter: CGFloat = 22

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 30)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isTrackingMouse = true
        defer {
            isTrackingMouse = false
            onEditingEnded?()
        }

        // A trackpad tap should jump to the pointed volume immediately. Keep
        // tracking the same mouse sequence ourselves so a press-and-move drag
        // remains continuous even while SwiftUI publishes volume updates.
        updateValue(from: event)

        guard let window else { return }
        let trackedEvents: NSEvent.EventTypeMask = [
            .leftMouseDragged,
            .leftMouseUp
        ]
        while let nextEvent = window.nextEvent(
            matching: trackedEvents,
            until: .distantFuture,
            inMode: .eventTracking,
            dequeue: true
        ) {
            updateValue(from: nextEvent)
            if nextEvent.type == .leftMouseUp {
                break
            }
        }
    }

    private func configure() {
        minValue = 0
        maxValue = 1
        isContinuous = true
        sliderType = .linear
        focusRingType = .default
        target = self
        action = #selector(valueChanged(_:))
    }

    @objc
    private func valueChanged(_ sender: NSSlider) {
        needsDisplay = true
        onValueChange?(Float(sender.doubleValue))
    }

    private func updateValue(from event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setValueFromPointer(at: point.x)
    }

    @discardableResult
    func setValueFromPointer(at x: CGFloat) -> Bool {
        doubleValue = Self.normalizedValue(
            at: x,
            width: bounds.width,
            thumbDiameter: thumbDiameter
        )
        needsDisplay = true
        return sendAction(action, to: target)
    }

    static func normalizedValue(
        at x: CGFloat,
        width: CGFloat,
        thumbDiameter: CGFloat = 22
    ) -> Double {
        let inset = thumbDiameter / 2 * 0.6
        let usable = max(width - inset * 2, 1)
        return Double(min(max((x - inset) / usable, 0), 1))
    }

    /// One mapping for both directions so the thumb and the drag never drift
    /// apart: thumb centre sits `inset` points from the track edge at zero
    /// and `width - inset` at full volume.
    private func thumbPosition(for value: CGFloat, in width: CGFloat) -> CGFloat {
        let inset = thumbDiameter / 2 * 0.6
        let usable = max(width - inset * 2, 1)
        return inset + min(max(value, 0), 1) * usable
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let width = bounds.width
        let height = bounds.height

        // Cover the native slider's visuals while leaving its hit-tested view
        // directly underneath this click-through renderer.
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(bounds)

        let trackRect = CGRect(
            x: 0,
            y: (height - trackHeight) / 2,
            width: width,
            height: trackHeight
        )
        context.setFillColor(gray: 1, alpha: 0.06)
        context.addPath(CGPath(
            roundedRect: trackRect,
            cornerWidth: trackHeight / 2,
            cornerHeight: trackHeight / 2,
            transform: nil
        ))
        context.fillPath()

        let thumbX = thumbPosition(for: CGFloat(doubleValue), in: width)
        drawFilledTrack(
            in: context,
            trackRect: trackRect,
            thumbX: thumbX
        )

        let insetX = trackHeight * 0.3
        let columnPitch = squareSize + columnGap
        let rowPitch = squareSize + rowGap
        let gridWidth = width - insetX * 2
        let columnCount = max(1, Int((gridWidth + columnGap) / columnPitch))
        let gridHeight = squareSize * CGFloat(rowCount)
            + rowGap * CGFloat(rowCount - 1)
        let originY = (height - gridHeight) / 2

        let thumbRadius = thumbDiameter / 2

        for column in 0..<columnCount {
            let squareX = insetX + CGFloat(column) * columnPitch
            let centerX = squareX + squareSize / 2
            let isBeforeThumb = centerX <= thumbX
            for row in 0..<rowCount {
                let rowY = Self.rowOriginY(
                    for: row,
                    originY: originY,
                    rowPitch: rowPitch,
                    rowCount: rowCount,
                    isFlipped: isFlipped
                )
                let rect = CGRect(
                    x: squareX,
                    y: rowY,
                    width: squareSize,
                    height: squareSize
                )

                let intensity = Self.matrixCellIntensity(
                    column: column,
                    row: row,
                    samples: waveformSamples,
                    scrollProgress: scrollProgress,
                    rowCount: rowCount
                )
                let cellTone = Self.blockTone(
                    row: row,
                    rowCount: rowCount
                )
                let alpha = Self.matrixCellOpacity(
                    intensity: intensity,
                    isFilled: isBeforeThumb,
                    row: row,
                    rowCount: rowCount,
                    isMuted: isMuted
                )
                let components = blockColor(
                    cellTone: cellTone,
                    isMuted: isMuted
                )
                context.setFillColor(
                    red: components.r,
                    green: components.g,
                    blue: components.b,
                    alpha: alpha
                )
                fill(rect: rect, in: context)
            }
        }

        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -1),
            blur: 2,
            color: NSColor.black.withAlphaComponent(0.35).cgColor
        )
        context.setFillColor(gray: 1, alpha: 1)
        context.fillEllipse(in: CGRect(
            x: thumbX - thumbRadius,
            y: (height - thumbDiameter) / 2,
            width: thumbDiameter,
            height: thumbDiameter
        ))
        context.restoreGState()
    }

    private func drawFilledTrack(
        in context: CGContext,
        trackRect: CGRect,
        thumbX: CGFloat
    ) {
        let fillWidth = min(
            max(thumbX - trackRect.minX, 0),
            trackRect.width
        )
        guard fillWidth > 0 else { return }

        let fillColor = isMuted
            ? NSColor(
                calibratedRed: 0.95,
                green: 0.62,
                blue: 0.25,
                alpha: 1
            )
            : accent
        let startColor = NSColor(
            calibratedWhite: 0.72,
            alpha: 0.055
        ).cgColor
        let endColor = fillColor.withAlphaComponent(
            isMuted ? 0.08 : 0.13
        ).cgColor
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [startColor, endColor] as CFArray,
            locations: [0, 1]
        ) else { return }

        context.saveGState()
        context.addPath(CGPath(
            roundedRect: trackRect,
            cornerWidth: trackHeight / 2,
            cornerHeight: trackHeight / 2,
            transform: nil
        ))
        context.clip()
        context.clip(to: CGRect(
            x: trackRect.minX,
            y: trackRect.minY,
            width: fillWidth,
            height: trackRect.height
        ))
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: trackRect.minX, y: trackRect.midY),
            end: CGPoint(x: thumbX, y: trackRect.midY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()
    }

    private func fill(rect: CGRect, in context: CGContext) {
        context.addPath(CGPath(
            roundedRect: rect,
            cornerWidth: squareSize * 0.28,
            cornerHeight: squareSize * 0.28,
            transform: nil
        ))
        context.fillPath()
    }

    /// Converts a semantic bottom-up row into the view's actual coordinate
    /// system. SwiftUI can host the native slider in a flipped AppKit view,
    /// where increasing Y travels downward on screen.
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
        // The old row offset made the matrix visually attractive but shifted
        // upper cells away from the beat heard at that moment.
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
        guard isFilled else { return isMuted ? 0.025 : 0.035 }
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

    private func blockColor(
        cellTone: CGFloat,
        isMuted: Bool
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let base: (r: CGFloat, g: CGFloat, b: CGFloat) = isMuted
            ? (0.95, 0.62, 0.25)
            : (accent.redComponent, accent.greenComponent, accent.blueComponent)

        let tone = min(max(cellTone, 0), 1)
        let depth = 0.52 + tone * 0.36
        let lift = 0.01 + tone * 0.12
        var red = base.r * depth
        var green = base.g * depth
        var blue = base.b * depth
        red += (1 - red) * lift
        green += (1 - green) * lift
        blue += (1 - blue) * lift
        return (red, green, blue)
    }

}
