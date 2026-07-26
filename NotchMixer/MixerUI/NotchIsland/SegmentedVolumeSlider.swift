import AppKit
import SwiftUI

/// A native volume slider that draws a matrix of small gradient squares.
///
/// Discrete equalizer columns rise from the bottom of the dim matrix left of
/// the thumb. `level` controls their height while `phase` moves the entire
/// staggered pattern continuously from left to right. The tallest column
/// always leaves one row empty, avoiding a solid filled track.
///
/// The root view is the `NSSlider` itself. There is no SwiftUI or AppKit
/// overlay above its tracking cell, so every mouse-down and drag goes through
/// the system's continuous slider implementation.
struct SegmentedVolumeSlider: NSViewRepresentable {
    @Binding var value: Float
    let level: CGFloat
    let phase: CGFloat
    let isMuted: Bool
    let accent: Color
    let accessibilityLabel: String

    func makeNSView(context: Context) -> SegmentedVolumeSliderNSView {
        let slider = SegmentedVolumeSliderNSView()
        slider.onValueChange = { newValue in
            value = newValue
        }
        updateNSView(slider, context: context)
        return slider
    }

    func updateNSView(_ slider: SegmentedVolumeSliderNSView, context: Context) {
        slider.accent = NSColor(accent).usingColorSpace(.deviceRGB) ?? .systemGreen
        slider.level = level
        slider.phase = phase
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
    var level: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    var phase: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    var isMuted = false {
        didSet { needsDisplay = true }
    }
    var accent: NSColor = .systemGreen {
        didSet { needsDisplay = true }
    }
    var onValueChange: ((Float) -> Void)?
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
        defer { isTrackingMouse = false }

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
        focusRingType = .none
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

        let insetX = trackHeight * 0.3
        let columnPitch = squareSize + columnGap
        let rowPitch = squareSize + rowGap
        let gridWidth = width - insetX * 2
        let columnCount = max(1, Int((gridWidth + columnGap) / columnPitch))
        let gridHeight = squareSize * CGFloat(rowCount)
            + rowGap * CGFloat(rowCount - 1)
        let originY = (height - gridHeight) / 2

        let thumbRadius = thumbDiameter / 2
        let thumbX = thumbPosition(for: CGFloat(doubleValue), in: width)
        let glow = min(max(level, 0), 1)

        for column in 0..<columnCount {
            let squareX = insetX + CGFloat(column) * columnPitch
            let centerX = squareX + squareSize / 2
            let isBeforeThumb = centerX <= thumbX
            let barHeight = isBeforeThumb
                ? Self.equalizerBarHeight(
                    column: column,
                    level: glow,
                    phase: phase,
                    rowCount: rowCount
                )
                : 0
            let gradientFraction = min(
                max(centerX / max(thumbX, 1), 0),
                1
            )
            let isHead = isBeforeThumb && centerX + columnPitch > thumbX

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

                guard row < barHeight else {
                    context.setFillColor(gray: 1, alpha: 0.075)
                    fill(rect: rect, in: context)
                    continue
                }

                let verticalFraction = CGFloat(row)
                    / CGFloat(max(rowCount - 1, 1))
                let cellTone = Self.blockTone(
                    row: row,
                    column: column,
                    phase: phase
                )
                var alpha = 0.64
                    + verticalFraction * 0.14
                    + cellTone * 0.20
                var brighten = glow * (0.05 + verticalFraction * 0.14)
                    + cellTone * 0.06
                if isMuted {
                    alpha *= 0.52
                    brighten = 0
                } else if isHead {
                    brighten += glow * 0.28
                }
                let components = blockColor(
                    horizontalFraction: gradientFraction,
                    verticalFraction: verticalFraction,
                    cellTone: cellTone,
                    brighten: brighten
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

    static func equalizerBarHeight(
        column: Int,
        level: CGFloat,
        phase: CGFloat,
        rowCount: Int = 5
    ) -> Int {
        guard rowCount > 1 else { return max(rowCount, 0) }

        let clampedLevel = min(max(level, 0), 1)
        guard clampedLevel >= 0.015 else { return 0 }

        // Increasing `phase` subtracts from the sampled column, so the value
        // previously drawn at column N appears at column N + 1: a strictly
        // left-to-right conveyor motion. Every frequency shares this same
        // translated coordinate and therefore cannot drift backward.
        let scrollingColumn = CGFloat(column) - phase
        let broadBeat = (sin(scrollingColumn * 0.34) + 1) / 2
        let stagger = (sin(scrollingColumn * 0.83 + 0.7) + 1) / 2
        let pulse = (sin(scrollingColumn * 0.11 + 1.8) + 1) / 2
        let pattern = broadBeat * 0.46 + stagger * 0.38 + pulse * 0.16
        let expandedPattern = min(max((pattern - 0.25) / 0.50, 0), 1)

        // Expand normal music across the full 1...4-row range instead of
        // compressing most columns into adjacent heights. The current level
        // also raises or lowers the whole pattern on beats.
        let maximumHeight = rowCount - 1
        let responsiveLevel = pow(clampedLevel, 0.35)
        let beatLift = (clampedLevel - 0.45) * 0.35
        let rhythmicPattern = min(max(expandedPattern + beatLift, 0), 1)
        let availableRise = min(
            CGFloat(max(maximumHeight - 1, 0)),
            2.15 + responsiveLevel * 0.85
        )
        let height = 1 + Int((rhythmicPattern * availableRise).rounded())
        return min(max(height, 1), maximumHeight)
    }

    static func blockTone(
        row: Int,
        column: Int,
        phase: CGFloat
    ) -> CGFloat {
        let scrollingColumn = CGFloat(column) - phase
        let fineTexture = sin(
            scrollingColumn * 1.37 + CGFloat(row) * 1.91
        )
        let crossTexture = sin(
            scrollingColumn * 0.43 - CGFloat(row) * 0.77 + 1.2
        )
        return min(
            max((fineTexture * 0.62 + crossTexture * 0.38 + 1) / 2, 0),
            1
        )
    }

    private func blockColor(
        horizontalFraction: CGFloat,
        verticalFraction: CGFloat,
        cellTone: CGFloat,
        brighten: CGFloat
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let base: (r: CGFloat, g: CGFloat, b: CGFloat) = isMuted
            ? (0.95, 0.62, 0.25)
            : (accent.redComponent, accent.greenComponent, accent.blueComponent)

        let vertical = min(max(verticalFraction, 0), 1)
        let horizontal = min(max(horizontalFraction, 0), 1)
        let tone = min(max(cellTone, 0), 1)
        let depth = (0.62 + vertical * 0.28) * (0.78 + tone * 0.22)
        let lift = 0.03
            + vertical * 0.14
            + horizontal * 0.08
            + tone * 0.08
        var red = base.r * depth
        var green = base.g * depth
        var blue = base.b * depth
        red += (1 - red) * lift
        green += (1 - green) * lift
        blue += (1 - blue) * lift
        if brighten > 0 {
            let amount = min(brighten, 1)
            red += (1 - red) * amount
            green += (1 - green) * amount
            blue += (1 - blue) * amount
        }
        return (red, green, blue)
    }

}
