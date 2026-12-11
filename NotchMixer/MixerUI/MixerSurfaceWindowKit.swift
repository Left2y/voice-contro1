import AppKit
import QuartzCore
import SwiftUI

enum MixerNativeGlassStyle: String, CaseIterable, Sendable, Equatable {
    case clear
    case regular

    var displayTitle: String {
        switch self {
        case .clear: return "清透玻璃"
        case .regular: return "标准玻璃"
        }
    }

    var subtitle: String {
        switch self {
        case .clear: return "高通透屈光边缘 · Clear"
        case .regular: return "苹果默认磨砂材质 · Regular"
        }
    }
}

enum MixerGlassAppearanceMode: String, CaseIterable, Sendable, Equatable {
    case dark
    case light
    case automatic

    var displayTitle: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .automatic: return "跟随系统"
        }
    }

    @MainActor
    func resolvedNSAppearance() -> NSAppearance? {
        switch self {
        case .dark:
            return NSAppearance(named: .darkAqua)
        case .light:
            return NSAppearance(named: .aqua)
        case .automatic:
            if NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua {
                return NSAppearance(named: .aqua)
            }
            return NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    func resolvedColorScheme() -> ColorScheme {
        switch self {
        case .dark:
            return .dark
        case .light:
            return .light
        case .automatic:
            if NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua {
                return .light
            }
            return .dark
        }
    }
}

enum MixerGlassTintPreset: String, CaseIterable, Sendable, Equatable {
    case none
    case mint
    case sky
    case violet
    case amber

    var displayTitle: String {
        switch self {
        case .none: return "原色"
        case .mint: return "薄荷"
        case .sky: return "冰蓝"
        case .violet: return "星紫"
        case .amber: return "琥珀"
        }
    }

    var nsTintColor: NSColor? {
        switch self {
        case .none:
            return nil
        case .mint:
            return NSColor(srgbRed: 0.35, green: 0.86, blue: 0.72, alpha: 0.22)
        case .sky:
            return NSColor(srgbRed: 0.36, green: 0.74, blue: 0.98, alpha: 0.22)
        case .violet:
            return NSColor(srgbRed: 0.62, green: 0.50, blue: 0.96, alpha: 0.22)
        case .amber:
            return NSColor(srgbRed: 0.96, green: 0.72, blue: 0.34, alpha: 0.22)
        }
    }

    var swatchColor: Color {
        switch self {
        case .none:
            return Color.white.opacity(0.78)
        case .mint:
            return Color(red: 0.35, green: 0.86, blue: 0.72)
        case .sky:
            return Color(red: 0.36, green: 0.74, blue: 0.98)
        case .violet:
            return Color(red: 0.62, green: 0.50, blue: 0.96)
        case .amber:
            return Color(red: 0.96, green: 0.72, blue: 0.34)
        }
    }
}

struct MixerGlassAppearanceConfig: Equatable, Sendable {
    static let clarityRange: ClosedRange<Double> = 0.20...0.80
    static let defaultClarity: Double = 0.62
    static let darkTintRange: ClosedRange<Double> = 0.00...0.45
    static let defaultDarkTint: Double = 0.10
    static let blurRange: ClosedRange<Double> = 0.00...1.00
    static let defaultBlur: Double = 0.00

    var usesLiquidGlass: Bool = true
    var nativeStyle: MixerNativeGlassStyle = .clear
    var appearanceMode: MixerGlassAppearanceMode = .dark
    var tintPreset: MixerGlassTintPreset = .none
    var blurAmount: Double = defaultBlur
    var clarity: Double = defaultClarity
    var darkTint: Double = defaultDarkTint

    static func clampBlur(_ value: Double) -> Double {
        value.isFinite ? min(max(value, blurRange.lowerBound), blurRange.upperBound) : defaultBlur
    }

    static func clampClarity(_ value: Double) -> Double {
        value.isFinite ? min(max(value, clarityRange.lowerBound), clarityRange.upperBound) : defaultClarity
    }

    static func clampDarkTint(_ value: Double) -> Double {
        value.isFinite ? min(max(value, darkTintRange.lowerBound), darkTintRange.upperBound) : defaultDarkTint
    }
}

private struct MixerLiquidGlassEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

private struct MixerGlassColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme = .dark
}

extension EnvironmentValues {
    var mixerLiquidGlassEnabled: Bool {
        get { self[MixerLiquidGlassEnabledKey.self] }
        set { self[MixerLiquidGlassEnabledKey.self] = newValue }
    }

    var mixerGlassColorScheme: ColorScheme {
        get { self[MixerGlassColorSchemeKey.self] }
        set { self[MixerGlassColorSchemeKey.self] = newValue }
    }
}

enum MixerLiquidGlassFeather: Sendable {
    struct Stop: Equatable, Sendable {
        let location: Double
        let alpha: Double
    }

    static func notchStops(
        height: CGFloat,
        notchHeight: CGFloat,
        clarity: Double,
        darkTint: Double,
        glassAlpha: CGFloat = 1.0,
        steps: Int = 24
    ) -> (blackHoldLoc: CGFloat, clearStartLoc: CGFloat, stops: [Stop]) {
        let clampedClarity = MixerGlassAppearanceConfig.clampClarity(clarity)
        let floorOpacity = MixerGlassAppearanceConfig.clampDarkTint(darkTint)
        let u = (0.80 - clampedClarity) / 0.60

        let safeHeight = max(height, 1)
        let effectiveNotchHeight = max(notchHeight, 32)
        let minNotchHideLoc = min((effectiveNotchHeight + 4) / safeHeight, 0.44)
        let preferredBlackHoldLoc = safeHeight >= 200
            ? max((effectiveNotchHeight + 16) / safeHeight, 0.06 + pow(u, 1.35) * 0.44)
            : minNotchHideLoc
        let blackHoldLoc = min(max(preferredBlackHoldLoc, minNotchHideLoc), 0.56)
        let targetClearLoc = safeHeight >= 200 ? (0.34 + u * 0.42) : 0.72
        let clearStartLoc = min(max(targetClearLoc, blackHoldLoc + 0.18), 0.94)
        let span = max(clearStartLoc - blackHoldLoc, 0.01)

        let safeSteps = max(steps, 1)
        let clampedGlassAlpha = Double(min(max(glassAlpha, 0), 1))
        let exponent = 2.0 - u * 0.5

        var stops: [Stop] = [Stop(location: 0.0, alpha: 1.0)]
        stops.reserveCapacity(safeSteps + 3)
        for i in 0...safeSteps {
            let t = Double(i) / Double(safeSteps)
            let location = Double(blackHoldLoc) + Double(span) * t
            let smooth = t * t * (3.0 - 2.0 * t)
            let weight = pow(1.0 - smooth, exponent)
            let targetAlpha = floorOpacity + (1.0 - floorOpacity) * weight
            let effectiveAlpha = 1.0 - (1.0 - targetAlpha) * clampedGlassAlpha
            stops.append(Stop(location: location, alpha: effectiveAlpha))
        }
        let finalAlpha = 1.0 - (1.0 - floorOpacity) * clampedGlassAlpha
        stops.append(Stop(location: 1.0, alpha: finalAlpha))
        return (blackHoldLoc, clearStartLoc, stops)
    }
}

@MainActor
class MixerManagedFrameWindow: NSWindow {
    var locksFrameToManagedUpdates = false {
        didSet {
            if locksFrameToManagedUpdates, managedFrame == nil {
                managedFrame = frame
            }
        }
    }
    private var isApplyingManagedFrame = false
    private(set) var managedFrame: NSRect?
    private(set) var rejectedUnmanagedFrameMutationCount = 0

    func applyManagedFrame(_ frameRect: NSRect, display flag: Bool) {
        let wasApplying = isApplyingManagedFrame
        isApplyingManagedFrame = true
        managedFrame = frameRect
        defer { isApplyingManagedFrame = wasApplying }
        super.setFrame(frameRect, display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if locksFrameToManagedUpdates && !isApplyingManagedFrame {
            rejectedUnmanagedFrameMutationCount += 1
            return
        }
        super.setFrame(frameRect, display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        if locksFrameToManagedUpdates && !isApplyingManagedFrame {
            rejectedUnmanagedFrameMutationCount += 1
            return
        }
        super.setFrame(frameRect, display: displayFlag, animate: animateFlag)
    }

    override func setContentSize(_ size: NSSize) {
        if locksFrameToManagedUpdates && !isApplyingManagedFrame {
            rejectedUnmanagedFrameMutationCount += 1
            return
        }
        super.setContentSize(size)
    }

    override func setFrameOrigin(_ point: NSPoint) {
        if locksFrameToManagedUpdates && !isApplyingManagedFrame {
            rejectedUnmanagedFrameMutationCount += 1
            return
        }
        super.setFrameOrigin(point)
    }

    override func setFrameTopLeftPoint(_ point: NSPoint) {
        if locksFrameToManagedUpdates && !isApplyingManagedFrame {
            rejectedUnmanagedFrameMutationCount += 1
            return
        }
        super.setFrameTopLeftPoint(point)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if locksFrameToManagedUpdates && !isApplyingManagedFrame {
            return managedFrame ?? frameRect
        }
        return super.constrainFrameRect(frameRect, to: screen)
    }
}

/// Interactive surface window for both Notch Island and Menu Bar panel.
final class MixerInteractiveWindow: MixerManagedFrameWindow {
    var onPrimaryMouseDown: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onPrimaryMouseDown?() }
        super.sendEvent(event)
    }
}

typealias NotchIslandWindow = MixerInteractiveWindow
typealias MenuBarPanel = MixerInteractiveWindow

/// Backing visual-only chrome window; never becomes key or receives mouse events.
final class MixerChromeWindow: MixerManagedFrameWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Keep NSGlassEffectView in Apple's active 0.75pt crystal-glass state
    // while this decorative chrome window remains non-key and click-through.
    @objc(hasKeyAppearance)
    private nonisolated func chromeKeyAppearance() -> Bool { true }
}

typealias NotchIslandChromeWindow = MixerChromeWindow
typealias MenuBarPanelChromeWindow = MixerChromeWindow

private final class NotificationObserverToken: @unchecked Sendable {
    var token: NSObjectProtocol?
    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}

@MainActor
enum HostedScrollViewScrollerSuppressor {
    @discardableResult
    static func suppressLegacyScrollers(in rootView: NSView) -> Int {
        var mutatedCount = 0
        var stack: [NSView] = [rootView]
        while let current = stack.popLast() {
            if let scrollView = current as? NSScrollView, suppress(scrollView) {
                mutatedCount += 1
            }
            stack.append(contentsOf: current.subviews)
        }
        return mutatedCount
    }

    private static func suppress(_ scrollView: NSScrollView) -> Bool {
        var didMutate = false
        if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay; didMutate = true }
        if scrollView.hasVerticalScroller { scrollView.hasVerticalScroller = false; didMutate = true }
        if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false; didMutate = true }
        if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true; didMutate = true }
        if let v = scrollView.verticalScroller, !v.isHidden { v.isHidden = true; didMutate = true }
        if let h = scrollView.horizontalScroller, !h.isHidden { h.isHidden = true; didMutate = true }
        if didMutate { scrollView.tile() }
        return didMutate
    }
}

@MainActor
protocol MixerSurfaceHostingInspectable: NSView {
    var sizingOptions: NSHostingSizingOptions { get }
    var safeAreaRegions: SafeAreaRegions { get }
    var sceneBridgingOptions: NSHostingSceneBridgingOptions { get }
    var isWindowMorphing: Bool { get set }
    func scheduleScrollerSuppressionIfNeeded()
}

@MainActor
class MixerSurfaceHostingView<Content: View>: NSHostingView<Content>, MixerSurfaceHostingInspectable {
    private let scrollerStyleObserver = NotificationObserverToken()
    private var lastSuppressedSize = CGSize.zero
    private var lastSubviewCount = -1
    private var hasScheduledScrollerSuppression = false
    private var hasPendingScrollerSuppression = false
    private(set) var scrollerSuppressionRunCount = 0

    var isWindowMorphing = false {
        didSet {
            guard oldValue, !isWindowMorphing else { return }
            guard hasPendingScrollerSuppression || lastSuppressedSize != bounds.size || lastSubviewCount != subviews.count else {
                return
            }
            lastSuppressedSize = bounds.size
            lastSubviewCount = subviews.count
            hasPendingScrollerSuppression = false
            scheduleDeferredScrollerSuppression()
        }
    }

    @MainActor required dynamic init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
        sceneBridgingOptions = []
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.isOpaque = false
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        if isWindowMorphing {
            if lastSuppressedSize != bounds.size || lastSubviewCount != subviews.count {
                hasPendingScrollerSuppression = true
            }
            return
        }
        if lastSuppressedSize != bounds.size || lastSubviewCount != subviews.count {
            lastSuppressedSize = bounds.size
            lastSubviewCount = subviews.count
            hasPendingScrollerSuppression = false
            scheduleDeferredScrollerSuppression()
        }
    }

    func scheduleScrollerSuppressionIfNeeded() {
        if isWindowMorphing {
            hasPendingScrollerSuppression = true
            return
        }
        scheduleDeferredScrollerSuppression()
    }

    private func scheduleDeferredScrollerSuppression() {
        guard !hasScheduledScrollerSuppression else { return }
        hasScheduledScrollerSuppression = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hasScheduledScrollerSuppression = false
                guard self.window != nil else { return }
                if self.isWindowMorphing {
                    self.hasPendingScrollerSuppression = true
                    return
                }
                self.scrollerSuppressionRunCount &+= 1
                HostedScrollViewScrollerSuppressor.suppressLegacyScrollers(in: self)
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let token = scrollerStyleObserver.token {
            NotificationCenter.default.removeObserver(token)
            scrollerStyleObserver.token = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        if scrollerStyleObserver.token == nil {
            scrollerStyleObserver.token = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scrollerSuppressionRunCount &+= 1
                    HostedScrollViewScrollerSuppressor.suppressLegacyScrollers(in: self)
                }
            }
        }
        scrollerSuppressionRunCount &+= 1
        HostedScrollViewScrollerSuppressor.suppressLegacyScrollers(in: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

typealias MenuBarPanelHostingView<Content: View> = MixerSurfaceHostingView<Content>

@MainActor
final class ChromeOverlayNSView: NSView {
    private static let disabledLayerActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "path": NSNull(),
        "colors": NSNull(),
        "locations": NSNull(),
        "startPoint": NSNull(),
        "endPoint": NSNull(),
        "hidden": NSNull(),
        "fillColor": NSNull(),
        "strokeColor": NSNull(),
        "lineWidth": NSNull(),
        "opacity": NSNull(),
        "sublayers": NSNull(),
        "contents": NSNull(),
        "mask": NSNull()
    ]

    var style: MixerChromeSilhouetteNSView.SilhouetteStyle = .notch {
        didSet { needsLayerSync = true }
    }
    var notchHeight: CGFloat = 38 {
        didSet {
            if abs(oldValue - notchHeight) > 0.1 {
                needsLayerSync = true
            }
        }
    }
    var glassConfig = MixerGlassAppearanceConfig() {
        didSet {
            if oldValue != glassConfig {
                needsLayerSync = true
            }
        }
    }
    var renderedPath = CGPath(rect: .zero, transform: nil) {
        didSet { needsLayerSync = true }
    }

    private let compactBlackLayer = CAShapeLayer()
    private let clippedContainerLayer = CALayer()
    private let bodyMaskLayer = CAShapeLayer()
    private let bodyGradientLayer = CAGradientLayer()
    private let rimGradientLayer = CAGradientLayer()
    private let rimMaskLayer = CAShapeLayer()

    private var layersInstalled = false
    private var needsLayerSync = true
    private var lastSyncedSize = CGSize.zero
    private var lastSyncedScale: CGFloat = 0
    private var lastSyncedNotchHeight: CGFloat = -1
    private var lastSyncedGlassConfig: MixerGlassAppearanceConfig?
    private var lastSyncedReduceTransparency: Bool?
    private var lastSyncedIncreaseContrast: Bool?
    private var lastRimSize = CGSize.zero
    private var lastRimStyleWasNotch: Bool?
    private var lastNotchGlassAlpha: CGFloat = -1
    private var lastNotchLiquidActive: Bool?
    private var lastNotchReduceTransparency: Bool?
    private var lastNotchIncreaseContrast: Bool?
    private var lastNotchGradientConfig: MixerGlassAppearanceConfig?
    private var lastRoundedVisualKey: RoundedVisualKey?
    private var cachedRimPath = CGPath(rect: .zero, transform: nil)

    var isRimVisibleForTesting: Bool { !rimGradientLayer.isHidden }
    var rimLineWidthForTesting: CGFloat { rimMaskLayer.lineWidth }

    private struct RoundedVisualKey: Equatable {
        let strokeWhiteAlpha: CGFloat
        let fillColor: NSColor
        let liquidActive: Bool
        let reduceTransparency: Bool
        let increaseContrast: Bool
        let darkTint: Double
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        installLayerTreeIfNeeded()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncLayers(for: CGRect(origin: .zero, size: bounds.size))
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayerSync = true
        syncLayers(for: CGRect(origin: .zero, size: bounds.size))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncLayers(for: CGRect(origin: .zero, size: newSize))
    }

    override func layout() {
        super.layout()
        syncLayers(for: CGRect(origin: .zero, size: bounds.size))
    }

    override func updateLayer() {
        syncLayers(for: CGRect(origin: .zero, size: bounds.size))
    }

    func invalidateAppearance() {
        needsLayerSync = true
        lastSyncedGlassConfig = nil
        lastSyncedReduceTransparency = nil
        lastSyncedIncreaseContrast = nil
    }

    func syncLayers(for localBounds: CGRect) {
        installLayerTreeIfNeeded()
        let currentScale = resolvedBackingScale()
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        guard needsLayerSync
            || lastSyncedSize != localBounds.size
            || lastSyncedScale != currentScale
            || abs(lastSyncedNotchHeight - notchHeight) > 0.1
            || lastSyncedGlassConfig != glassConfig
            || lastSyncedReduceTransparency != reduceTransparency
            || lastSyncedIncreaseContrast != increaseContrast else {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        needsLayerSync = false
        lastSyncedSize = localBounds.size
        lastSyncedNotchHeight = notchHeight
        lastSyncedGlassConfig = glassConfig
        lastSyncedReduceTransparency = reduceTransparency
        lastSyncedIncreaseContrast = increaseContrast

        if lastSyncedScale != currentScale {
            lastSyncedScale = currentScale
            applyContentsScale(currentScale)
        }

        let layerBounds = CGRect(origin: .zero, size: localBounds.size)
        guard layerBounds.width > 0, layerBounds.height > 0 else {
            compactBlackLayer.isHidden = true
            clippedContainerLayer.isHidden = true
            return
        }

        switch style {
        case .notch:
            syncNotchChrome(
                localBounds: layerBounds,
                reduceTransparency: reduceTransparency,
                increaseContrast: increaseContrast
            )
        case let .rounded(cornerRadius, strokeWhiteAlpha, fillColor):
            syncRoundedChrome(
                localBounds: layerBounds,
                cornerRadius: cornerRadius,
                strokeWhiteAlpha: strokeWhiteAlpha,
                fillColor: fillColor,
                reduceTransparency: reduceTransparency,
                increaseContrast: increaseContrast
            )
        }
    }

    private func installLayerTreeIfNeeded() {
        guard !layersInstalled else { return }
        if layer == nil { wantsLayer = true }
        guard let rootLayer = layer else { return }
        layersInstalled = true

        rootLayer.backgroundColor = NSColor.clear.cgColor
        rootLayer.isOpaque = false
        rootLayer.actions = Self.disabledLayerActions

        compactBlackLayer.isHidden = true
        compactBlackLayer.fillColor = NSColor.black.cgColor
        compactBlackLayer.strokeColor = nil
        compactBlackLayer.actions = Self.disabledLayerActions

        clippedContainerLayer.isHidden = true
        clippedContainerLayer.backgroundColor = NSColor.clear.cgColor
        clippedContainerLayer.isOpaque = false
        clippedContainerLayer.mask = bodyMaskLayer
        clippedContainerLayer.actions = Self.disabledLayerActions

        bodyMaskLayer.fillColor = NSColor.white.cgColor
        bodyMaskLayer.strokeColor = nil
        bodyMaskLayer.actions = Self.disabledLayerActions

        bodyGradientLayer.type = .axial
        bodyGradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        bodyGradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        bodyGradientLayer.actions = Self.disabledLayerActions

        rimMaskLayer.fillColor = nil
        rimMaskLayer.strokeColor = NSColor.white.cgColor
        rimMaskLayer.lineWidth = 0.5
        rimMaskLayer.lineJoin = .round
        rimMaskLayer.lineCap = .round
        rimMaskLayer.actions = Self.disabledLayerActions

        rimGradientLayer.type = .axial
        rimGradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        rimGradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        rimGradientLayer.mask = rimMaskLayer
        rimGradientLayer.actions = Self.disabledLayerActions

        clippedContainerLayer.addSublayer(bodyGradientLayer)
        clippedContainerLayer.addSublayer(rimGradientLayer)

        rootLayer.addSublayer(compactBlackLayer)
        rootLayer.addSublayer(clippedContainerLayer)
    }

    private func resolvedBackingScale() -> CGFloat {
        let raw = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        return raw.isFinite && raw > 0 ? raw : 2.0
    }

    private func applyContentsScale(_ scale: CGFloat) {
        layer?.contentsScale = scale
        compactBlackLayer.contentsScale = scale
        clippedContainerLayer.contentsScale = scale
        bodyMaskLayer.contentsScale = scale
        bodyGradientLayer.contentsScale = scale
        rimGradientLayer.contentsScale = scale
        rimMaskLayer.contentsScale = scale
    }

    private func syncNotchChrome(localBounds: CGRect, reduceTransparency: Bool, increaseContrast: Bool) {
        let glassAlpha = MixerChromeSilhouetteNSView.notchGlassAlpha(forHeight: localBounds.height, notchHeight: notchHeight)
        if glassAlpha <= 0.001 {
            compactBlackLayer.frame = localBounds
            compactBlackLayer.path = renderedPath
            compactBlackLayer.isHidden = false
            clippedContainerLayer.isHidden = true
            rimGradientLayer.isHidden = true
            return
        }

        compactBlackLayer.isHidden = true
        clippedContainerLayer.isHidden = false
        clippedContainerLayer.frame = localBounds
        bodyMaskLayer.frame = localBounds
        bodyMaskLayer.path = renderedPath

        let liquidActive = glassConfig.usesLiquidGlass && !reduceTransparency
        let usesNativeMacOS26Glass: Bool = {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) { return liquidActive }
            #endif
            return false
        }()
        let feather = MixerLiquidGlassFeather.notchStops(
            height: localBounds.height,
            notchHeight: notchHeight,
            clarity: glassConfig.clarity,
            darkTint: glassConfig.darkTint,
            glassAlpha: glassAlpha
        )
        let blackHoldLoc = feather.blackHoldLoc
        let clearStartLoc = feather.clearStartLoc

        bodyGradientLayer.frame = localBounds
        let configChanged = lastNotchGradientConfig != glassConfig
            || lastNotchLiquidActive != liquidActive
            || lastNotchReduceTransparency != reduceTransparency
            || lastNotchIncreaseContrast != increaseContrast
        let alphaChanged = abs(lastNotchGlassAlpha - glassAlpha) > 0.0001 || lastRimStyleWasNotch != true || configChanged

        if liquidActive {
            bodyGradientLayer.locations = feather.stops.map { NSNumber(value: $0.location) }

            if alphaChanged {
                bodyGradientLayer.colors = feather.stops.map {
                    NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: $0.alpha).cgColor
                }
            }
        } else {
            bodyGradientLayer.locations = [
                0 as NSNumber,
                NSNumber(value: Double(blackHoldLoc)),
                NSNumber(value: Double(clearStartLoc)),
                1.0 as NSNumber
            ]
            if alphaChanged {
                let bodyColor = NSColor(
                    srgbRed: 0.047 * Double(glassAlpha),
                    green: 0.055 * Double(glassAlpha),
                    blue: 0.075 * Double(glassAlpha),
                    alpha: 1.0
                ).cgColor
                bodyGradientLayer.colors = [
                    NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0).cgColor,
                    NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0).cgColor,
                    bodyColor,
                    bodyColor
                ]
            }
        }

        if usesNativeMacOS26Glass && !increaseContrast {
            rimGradientLayer.isHidden = true
        } else {
            if alphaChanged {
                rimMaskLayer.lineWidth = 0.5
                if usesNativeMacOS26Glass && increaseContrast {
                    rimGradientLayer.colors = [
                        NSColor(calibratedWhite: 1, alpha: 0).cgColor,
                        NSColor(calibratedWhite: 1, alpha: 0).cgColor,
                        NSColor(calibratedWhite: 1, alpha: 0.18 * glassAlpha).cgColor,
                        NSColor(calibratedWhite: 1, alpha: 0.30 * glassAlpha).cgColor,
                        NSColor(calibratedWhite: 1, alpha: 0.30 * glassAlpha).cgColor
                    ]
                } else if liquidActive {
                    let fallbackRimAlpha: CGFloat = increaseContrast ? 0.30 : 0.24
                    rimGradientLayer.colors = [
                        NSColor(calibratedWhite: 1, alpha: 0).cgColor,
                        NSColor(calibratedWhite: 1, alpha: 0).cgColor,
                        NSColor(calibratedWhite: 1, alpha: fallbackRimAlpha * 0.55 * glassAlpha).cgColor,
                        NSColor(calibratedWhite: 1, alpha: fallbackRimAlpha * glassAlpha).cgColor,
                        NSColor(calibratedWhite: 1, alpha: fallbackRimAlpha * glassAlpha).cgColor
                    ]
                } else {
                    let solidRimAlpha: CGFloat = (reduceTransparency || increaseContrast) ? 0.30 : 0.12
                    rimGradientLayer.colors = [
                        NSColor(calibratedWhite: 1, alpha: 0).cgColor,
                        NSColor(calibratedWhite: 1, alpha: 0).cgColor,
                        NSColor(calibratedWhite: 1, alpha: solidRimAlpha * 0.65 * glassAlpha).cgColor,
                        NSColor(calibratedWhite: 1, alpha: solidRimAlpha * glassAlpha).cgColor,
                        NSColor(calibratedWhite: 1, alpha: solidRimAlpha * glassAlpha).cgColor
                    ]
                }
            }

            let rimFadeStart = min(max(blackHoldLoc, 0.08), 0.50)
            let rimMidLoc = min(max(clearStartLoc, rimFadeStart + 0.08), 0.78)
            let rimLowerLoc = min(max(0.84, rimMidLoc + 0.04), 0.95)
            if lastRimSize != localBounds.size || lastRimStyleWasNotch != true {
                lastRimSize = localBounds.size
                lastRimStyleWasNotch = true
                cachedRimPath = NotchIslandShape(inset: 0.5).path(in: localBounds).cgPath
            }
            rimGradientLayer.frame = localBounds
            rimGradientLayer.locations = [
                0 as NSNumber,
                NSNumber(value: Double(rimFadeStart)),
                NSNumber(value: Double(rimMidLoc)),
                NSNumber(value: Double(rimLowerLoc)),
                1.0 as NSNumber
            ]
            rimMaskLayer.frame = localBounds
            rimMaskLayer.path = cachedRimPath
            rimGradientLayer.isHidden = false
        }

        if alphaChanged {
            lastNotchGlassAlpha = glassAlpha
            lastNotchLiquidActive = liquidActive
            lastNotchReduceTransparency = reduceTransparency
            lastNotchIncreaseContrast = increaseContrast
            lastNotchGradientConfig = glassConfig
        }
    }

    private func syncRoundedChrome(
        localBounds: CGRect,
        cornerRadius: CGFloat,
        strokeWhiteAlpha: CGFloat,
        fillColor: NSColor,
        reduceTransparency: Bool,
        increaseContrast: Bool
    ) {
        compactBlackLayer.isHidden = true
        clippedContainerLayer.isHidden = false
        clippedContainerLayer.frame = localBounds
        bodyMaskLayer.frame = localBounds
        bodyMaskLayer.path = renderedPath

        let liquidActive = glassConfig.usesLiquidGlass && !reduceTransparency
        let usesNativeMacOS26Glass: Bool = {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) { return liquidActive }
            #endif
            return false
        }()
        let darkTint = MixerGlassAppearanceConfig.clampDarkTint(glassConfig.darkTint)
        let visualKey = RoundedVisualKey(
            strokeWhiteAlpha: strokeWhiteAlpha,
            fillColor: fillColor,
            liquidActive: liquidActive,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast,
            darkTint: darkTint
        )
        if lastRoundedVisualKey != visualKey || lastRimStyleWasNotch != false {
            lastRoundedVisualKey = visualKey
            lastNotchGlassAlpha = -1
            rimMaskLayer.lineWidth = 0.5
            if !liquidActive {
                bodyGradientLayer.colors = [
                    fillColor.withAlphaComponent(0.96).cgColor,
                    fillColor.withAlphaComponent(0.96).cgColor
                ]
                bodyGradientLayer.locations = [0 as NSNumber, 1 as NSNumber]
                let rimAlpha: CGFloat = (reduceTransparency || increaseContrast) ? 0.30 : max(strokeWhiteAlpha, 0.12)
                rimGradientLayer.colors = [
                    NSColor(calibratedWhite: 1, alpha: rimAlpha).cgColor,
                    NSColor(calibratedWhite: 1, alpha: rimAlpha * 0.85).cgColor,
                    NSColor(calibratedWhite: 1, alpha: rimAlpha).cgColor
                ]
            } else if usesNativeMacOS26Glass {
                let topWash = min(0.45, darkTint + 0.04)
                bodyGradientLayer.colors = [
                    fillColor.withAlphaComponent(topWash).cgColor,
                    fillColor.withAlphaComponent(darkTint).cgColor,
                    fillColor.withAlphaComponent(darkTint).cgColor
                ]
                bodyGradientLayer.locations = [0 as NSNumber, 0.40 as NSNumber, 1.0 as NSNumber]
                rimGradientLayer.colors = [
                    NSColor(calibratedWhite: 1, alpha: 0.30).cgColor,
                    NSColor(calibratedWhite: 1, alpha: 0.30).cgColor,
                    NSColor(calibratedWhite: 1, alpha: 0.30).cgColor
                ]
            } else {
                bodyGradientLayer.colors = [
                    fillColor.withAlphaComponent(0.36).cgColor,
                    fillColor.withAlphaComponent(0.26).cgColor
                ]
                bodyGradientLayer.locations = [0 as NSNumber, 1 as NSNumber]
                let rimAlpha: CGFloat = increaseContrast ? 0.30 : max(strokeWhiteAlpha, 0.24)
                rimGradientLayer.colors = [
                    NSColor(calibratedWhite: 1, alpha: rimAlpha).cgColor,
                    NSColor(calibratedWhite: 1, alpha: rimAlpha * 0.55).cgColor,
                    NSColor(calibratedWhite: 1, alpha: rimAlpha).cgColor
                ]
            }
            rimGradientLayer.locations = [0 as NSNumber, 0.5 as NSNumber, 1 as NSNumber]
        }
        bodyGradientLayer.frame = localBounds

        if usesNativeMacOS26Glass && !increaseContrast {
            rimGradientLayer.isHidden = true
            return
        }

        if lastRimSize != localBounds.size || lastRimStyleWasNotch != false {
            lastRimSize = localBounds.size
            lastRimStyleWasNotch = false
            cachedRimPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .path(in: localBounds.insetBy(dx: 0.5, dy: 0.5))
                .cgPath
        }
        rimGradientLayer.frame = localBounds
        rimMaskLayer.frame = localBounds
        rimMaskLayer.path = cachedRimPath
        rimGradientLayer.isHidden = false
    }
}

@MainActor
class MixerChromeSilhouetteNSView: NSView {
    enum SilhouetteStyle {
        case notch
        case rounded(cornerRadius: CGFloat, strokeWhiteAlpha: CGFloat, fillColor: NSColor)
    }

    private let style: SilhouetteStyle
    private let backdropView: NSView
    private var regularBlurGlassView: NSView?
    private var frostBackdropView: NSVisualEffectView?
    private let overlayView = ChromeOverlayNSView()
    private var previousLayoutBounds = CGRect.null
    private var lastDrawnSize = CGSize.zero
    private var renderedPath = CGPath(rect: .zero, transform: nil)
    private var isSyncingBounds = false
    private var lastSyncedBounds = CGRect.null
    private var lastBackdropCornerRadius: CGFloat = -1
    private var lastFrostMaskSize = CGSize.zero
    private var lastFrostMaskNotchHeight: CGFloat = -1
    private var lastFrostMaskIsNotch = false

    var notchHeight: CGFloat = 38 {
        didSet {
            guard abs(oldValue - notchHeight) > 0.1 else { return }
            overlayView.notchHeight = notchHeight
            lastSyncedBounds = .null
            syncForCurrentBounds()
        }
    }

    var glassConfig = MixerGlassAppearanceConfig() {
        didSet {
            guard oldValue != glassConfig else { return }
            overlayView.glassConfig = glassConfig
            lastSyncedBounds = .null
            syncForCurrentBounds()
        }
    }

    var primaryGlassStyleIsRegularForTesting: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = backdropView as? NSGlassEffectView {
            return glass.style == .regular
        }
        #endif
        return false
    }

    var activeTintColorForTesting: NSColor? {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = backdropView as? NSGlassEffectView {
            return glass.tintColor
        }
        #endif
        return nil
    }

    var regularBlendGlassAlphaForTesting: CGFloat {
        guard let regularBlurGlassView, !regularBlurGlassView.isHidden else { return 0 }
        return regularBlurGlassView.alphaValue
    }

    var frostBackdropAlphaForTesting: CGFloat {
        guard let frostBackdropView, !frostBackdropView.isHidden else { return 0 }
        return frostBackdropView.alphaValue
    }

    var isDecorativeRimHiddenForTesting: Bool {
        !overlayView.isRimVisibleForTesting
    }

    var decorativeRimLineWidthForTesting: CGFloat {
        overlayView.rimLineWidthForTesting
    }

    func refreshAppearance() {
        overlayView.invalidateAppearance()
        lastSyncedBounds = .null
        lastBackdropCornerRadius = -1
        syncForCurrentBounds()
    }

    static func notchGlassAlpha(forHeight height: CGFloat, notchHeight: CGFloat) -> CGFloat {
        let compactThreshold = max(notchHeight + 2, 38)
        return min(max((height - compactThreshold) / 36, 0), 1)
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(frame frameRect: NSRect = .zero, style: SilhouetteStyle) {
        self.style = style
        self.backdropView = Self.makeBackdropView(nativeStyle: .clear)
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        overlayView.style = style
        overlayView.notchHeight = notchHeight
        overlayView.glassConfig = glassConfig
        addSubview(backdropView)
        addSubview(overlayView)
        syncForCurrentBounds()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        lastSyncedBounds = .null
        lastBackdropCornerRadius = -1
        syncForCurrentBounds()
    }

    private static func makeBackdropView(nativeStyle: MixerNativeGlassStyle) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = nativeStyle == .regular ? .regular : .clear
            glass.tintColor = nil
            glass.appearance = NSAppearance(named: .darkAqua)
            glass.wantsLayer = true
            glass.clipsToBounds = true
            glass.layer?.cornerCurve = .continuous
            glass.layer?.masksToBounds = true
            return glass
        }
        #endif
        return makeFrostBackdropView()
    }

    private static func makeRegularBlendGlassView() -> NSView? {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.tintColor = nil
            glass.appearance = NSAppearance(named: .darkAqua)
            glass.wantsLayer = true
            glass.clipsToBounds = true
            glass.layer?.cornerCurve = .continuous
            glass.layer?.masksToBounds = true
            glass.isHidden = true
            glass.alphaValue = 0
            return glass
        }
        #endif
        return nil
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private static func applyGlassClip(_ glass: NSGlassEffectView, radius: CGFloat) {
        glass.cornerRadius = radius
        glass.wantsLayer = true
        glass.clipsToBounds = true
        glass.layer?.cornerRadius = radius
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
    }
    #endif

    private static func makeFrostBackdropView() -> NSVisualEffectView {
        let vfx = NSVisualEffectView()
        vfx.material = .hudWindow
        vfx.blendingMode = .behindWindow
        vfx.state = .active
        vfx.appearance = NSAppearance(named: .darkAqua)
        vfx.wantsLayer = true
        vfx.layer?.masksToBounds = true
        vfx.isHidden = true
        vfx.alphaValue = 0
        return vfx
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncForCurrentBounds()
    }

    override func layout() {
        super.layout()
        guard !isSyncingBounds, bounds != previousLayoutBounds else { return }
        previousLayoutBounds = bounds
        syncForCurrentBounds()
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
    }

    func syncForCurrentBounds() {
        guard !isSyncingBounds else { return }
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        guard localBounds != lastSyncedBounds else { return }

        isSyncingBounds = true
        defer { isSyncingBounds = false }
        lastSyncedBounds = localBounds
        previousLayoutBounds = bounds
        rebuildPathIfNeeded()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlayView.renderedPath = renderedPath
        if overlayView.frame != localBounds {
            overlayView.frame = localBounds
        }
        overlayView.syncLayers(for: localBounds)

        let resolvedAppearance = glassConfig.appearanceMode.resolvedNSAppearance()
        if let hostWindow = window, hostWindow.appearance !== resolvedAppearance {
            hostWindow.appearance = resolvedAppearance
        }
        syncGlassStyleAndAppearance(resolvedAppearance)

        let liquidActive = glassConfig.usesLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let targetBackdropFrame: CGRect
        let targetRadius: CGFloat
        let targetAlpha: CGFloat
        let shouldHide: Bool
        switch style {
        case .notch:
            let topCurl = min(NotchIslandShape.topCurl, localBounds.width / 4, localBounds.height / 2)
            let bodyWidth = max(localBounds.width - topCurl * 2, 0)
            targetRadius = NotchIslandShape.bottomCornerRadius(in: localBounds)
            let topOvershoot = max(targetRadius, topCurl)
            targetAlpha = Self.notchGlassAlpha(forHeight: localBounds.height, notchHeight: notchHeight)
            targetBackdropFrame = CGRect(
                x: topCurl,
                y: -topOvershoot,
                width: bodyWidth,
                height: localBounds.height + topOvershoot
            )
            shouldHide = !liquidActive || targetAlpha <= 0.001
        case let .rounded(cornerRadius, _, _):
            targetBackdropFrame = localBounds
            targetRadius = cornerRadius
            targetAlpha = 1.0
            shouldHide = !liquidActive
        }

        if backdropView.frame != targetBackdropFrame {
            backdropView.frame = targetBackdropFrame
        }
        if let regularBlurGlassView, regularBlurGlassView.frame != targetBackdropFrame {
            regularBlurGlassView.frame = targetBackdropFrame
        }
        if lastBackdropCornerRadius != targetRadius || backdropNeedsClipSync(targetRadius) {
            lastBackdropCornerRadius = targetRadius
            applyBackdropCornerRadius(targetRadius)
        }

        if shouldHide {
            if !backdropView.isHidden { backdropView.isHidden = true }
            if let regularBlurGlassView, !regularBlurGlassView.isHidden {
                regularBlurGlassView.isHidden = true
                regularBlurGlassView.alphaValue = 0
            }
            if let frostBackdropView, !frostBackdropView.isHidden {
                frostBackdropView.isHidden = true
                frostBackdropView.alphaValue = 0
            }
        } else {
            let blur = MixerGlassAppearanceConfig.clampBlur(glassConfig.blurAmount)
            var regularWeight: CGFloat = 0
            var frostWeight: CGFloat = 0
            if #available(macOS 26.0, *) {
                if glassConfig.nativeStyle == .clear {
                    regularWeight = blur <= 0.005 ? 0 : CGFloat(min(max(blur / 0.60, 0), 1))
                    frostWeight = blur <= 0.45 ? 0 : CGFloat(min(max((blur - 0.45) / 0.55, 0), 1)) * 0.72
                } else {
                    regularWeight = 0
                    frostWeight = blur <= 0.005 ? 0 : CGFloat(min(max(blur, 0), 1)) * 0.78
                }
            }

            let targetPrimaryAlpha = regularWeight >= 0.999 ? 0 : targetAlpha
            if abs(backdropView.alphaValue - targetPrimaryAlpha) > 0.0005 {
                backdropView.alphaValue = targetPrimaryAlpha
            }
            if backdropView.isHidden { backdropView.isHidden = false }

            let targetRegularAlpha = regularWeight * targetAlpha
            if targetRegularAlpha > 0.005 {
                if regularBlurGlassView == nil, let created = Self.makeRegularBlendGlassView() {
                    created.frame = targetBackdropFrame
                    created.appearance = resolvedAppearance
                    #if compiler(>=6.2)
                    if #available(macOS 26.0, *), let blend = created as? NSGlassEffectView {
                        blend.tintColor = glassConfig.tintPreset.nsTintColor
                        Self.applyGlassClip(blend, radius: targetRadius)
                    }
                    #endif
                    addSubview(created, positioned: .above, relativeTo: backdropView)
                    regularBlurGlassView = created
                }
                if let regularBlurGlassView {
                    if regularBlurGlassView.frame != targetBackdropFrame {
                        regularBlurGlassView.frame = targetBackdropFrame
                    }
                    #if compiler(>=6.2)
                    if #available(macOS 26.0, *),
                       let blend = regularBlurGlassView as? NSGlassEffectView,
                       blend.cornerRadius != targetRadius
                        || blend.layer?.cornerRadius != targetRadius
                        || blend.layer?.masksToBounds != true {
                        Self.applyGlassClip(blend, radius: targetRadius)
                    }
                    #endif
                    if abs(regularBlurGlassView.alphaValue - targetRegularAlpha) > 0.0005 {
                        regularBlurGlassView.alphaValue = targetRegularAlpha
                    }
                    if regularBlurGlassView.isHidden { regularBlurGlassView.isHidden = false }
                }
            } else if let regularBlurGlassView {
                if !regularBlurGlassView.isHidden { regularBlurGlassView.isHidden = true }
                if regularBlurGlassView.alphaValue != 0 { regularBlurGlassView.alphaValue = 0 }
            }

            let targetFrostAlpha = frostWeight * targetAlpha
            if targetFrostAlpha > 0.005 && localBounds.width > 0 && localBounds.height > 0 {
                let frost: NSVisualEffectView
                if let existing = frostBackdropView {
                    frost = existing
                } else {
                    let created = Self.makeFrostBackdropView()
                    created.frame = localBounds
                    created.appearance = resolvedAppearance
                    addSubview(created, positioned: .below, relativeTo: overlayView)
                    frostBackdropView = created
                    frost = created
                }
                if frost.frame != localBounds {
                    frost.frame = localBounds
                }
                syncFrostMaskIfNeeded(localBounds: localBounds, frostView: frost)
                if abs(frost.alphaValue - targetFrostAlpha) > 0.0005 {
                    frost.alphaValue = targetFrostAlpha
                }
                if frost.isHidden { frost.isHidden = false }
            } else if let frostBackdropView {
                if !frostBackdropView.isHidden { frostBackdropView.isHidden = true }
                if frostBackdropView.alphaValue != 0 { frostBackdropView.alphaValue = 0 }
            }
        }
        CATransaction.commit()
    }

    private func syncGlassStyleAndAppearance(_ resolvedAppearance: NSAppearance?) {
        if backdropView.appearance !== resolvedAppearance {
            backdropView.appearance = resolvedAppearance
        }
        if let regularBlurGlassView, regularBlurGlassView.appearance !== resolvedAppearance {
            regularBlurGlassView.appearance = resolvedAppearance
        }
        if let frostBackdropView, frostBackdropView.appearance !== resolvedAppearance {
            frostBackdropView.appearance = resolvedAppearance
        }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let targetStyle: NSGlassEffectView.Style = glassConfig.nativeStyle == .regular ? .regular : .clear
            let targetTint = glassConfig.tintPreset.nsTintColor
            if let primaryGlass = backdropView as? NSGlassEffectView {
                if primaryGlass.style != targetStyle { primaryGlass.style = targetStyle }
                if primaryGlass.tintColor != targetTint { primaryGlass.tintColor = targetTint }
            }
            if let blendGlass = regularBlurGlassView as? NSGlassEffectView {
                if blendGlass.style != .regular { blendGlass.style = .regular }
                if blendGlass.tintColor != targetTint { blendGlass.tintColor = targetTint }
            }
        }
        #endif
    }

    private func syncFrostMaskIfNeeded(localBounds: CGRect, frostView: NSVisualEffectView) {
        let isNotch: Bool
        if case .notch = style {
            isNotch = true
        } else {
            isNotch = false
        }
        guard lastFrostMaskSize != localBounds.size
            || (isNotch && abs(lastFrostMaskNotchHeight - notchHeight) > 0.1)
            || lastFrostMaskIsNotch != isNotch else {
            return
        }
        lastFrostMaskSize = localBounds.size
        lastFrostMaskNotchHeight = notchHeight
        lastFrostMaskIsNotch = isNotch

        let path = renderedPath
        let maskImage = NSImage(size: localBounds.size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        maskImage.isTemplate = false
        frostView.maskImage = maskImage
    }

    private func backdropNeedsClipSync(_ radius: CGFloat) -> Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = backdropView as? NSGlassEffectView {
            if !glass.clipsToBounds
                || glass.layer?.masksToBounds != true
                || glass.layer?.cornerCurve != .continuous
                || abs((glass.layer?.cornerRadius ?? -1) - radius) > 0.01 {
                return true
            }
            if let blend = regularBlurGlassView as? NSGlassEffectView,
               !blend.clipsToBounds
                || blend.layer?.masksToBounds != true
                || blend.layer?.cornerCurve != .continuous
                || abs((blend.layer?.cornerRadius ?? -1) - radius) > 0.01 {
                return true
            }
            return false
        }
        #endif
        return backdropView.layer?.masksToBounds != true
            || backdropView.layer?.cornerCurve != .continuous
            || abs((backdropView.layer?.cornerRadius ?? -1) - radius) > 0.01
    }

    private func applyBackdropCornerRadius(_ radius: CGFloat) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if let glass = backdropView as? NSGlassEffectView {
                Self.applyGlassClip(glass, radius: radius)
            }
            if let blendGlass = regularBlurGlassView as? NSGlassEffectView {
                Self.applyGlassClip(blendGlass, radius: radius)
            }
            return
        }
        #endif
        backdropView.layer?.cornerRadius = radius
        backdropView.layer?.cornerCurve = .continuous
        backdropView.layer?.masksToBounds = true
    }

    var renderedPathBounds: CGRect { renderedPath.boundingBoxOfPath }

    private func rebuildPathIfNeeded() {
        guard lastDrawnSize != bounds.size else { return }
        lastDrawnSize = bounds.size
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        switch style {
        case .notch:
            renderedPath = NotchIslandShape().path(in: localBounds).cgPath
        case let .rounded(cornerRadius, _, _):
            renderedPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: localBounds).cgPath
        }
    }
}

@MainActor
enum MixerSurfaceWindowKit {
    static let interactiveBackingColor = NSColor(srgbRed: 0.02, green: 0.024, blue: 0.034, alpha: 0.01)

    static func configureWindowPair(
        contentWindow: NSWindow,
        chromeWindow: NSWindow,
        contentBackground: NSColor,
        collectionBehavior: NSWindow.CollectionBehavior,
        chromeHasShadow: Bool
    ) {
        let darkAppearance = NSAppearance(named: .darkAqua)
        contentWindow.appearance = darkAppearance
        contentWindow.isOpaque = false
        contentWindow.backgroundColor = contentBackground
        contentWindow.hasShadow = false
        contentWindow.level = .popUpMenu
        contentWindow.collectionBehavior = collectionBehavior
        contentWindow.isMovable = false
        contentWindow.isReleasedWhenClosed = false
        contentWindow.hidesOnDeactivate = false
        contentWindow.animationBehavior = .none
        contentWindow.acceptsMouseMovedEvents = true
        contentWindow.ignoresMouseEvents = false
        (contentWindow as? MixerManagedFrameWindow)?.locksFrameToManagedUpdates = true

        chromeWindow.appearance = darkAppearance
        chromeWindow.isOpaque = false
        chromeWindow.backgroundColor = .clear
        chromeWindow.hasShadow = chromeHasShadow
        chromeWindow.level = contentWindow.level
        chromeWindow.collectionBehavior = collectionBehavior
        chromeWindow.isMovable = false
        chromeWindow.isReleasedWhenClosed = false
        chromeWindow.hidesOnDeactivate = false
        chromeWindow.animationBehavior = .none
        chromeWindow.ignoresMouseEvents = true
        (chromeWindow as? MixerManagedFrameWindow)?.locksFrameToManagedUpdates = true
    }

    static func activateForInteraction(_ window: NSWindow) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        if !window.isKeyWindow { window.makeKey() }
    }
}

/// Coordinates NSMenu tracking depth, visual-refresh suspension, and post-menu key recovery.
@MainActor
final class MixerSurfaceMenuTracker {
    private var beginObserver: NSObjectProtocol?
    private var endObserver: NSObjectProtocol?
    private var trackingDepth = 0
    private(set) var lastEndedAt: TimeInterval?

    var isTracking: Bool { trackingDepth > 0 }

    func install(
        visualRefreshCoordinator: MixerVisualRefreshCoordinator,
        canAcceptMenu: @escaping @MainActor () -> Bool,
        onBegin: @escaping @MainActor () -> Void,
        onDidEndAndYield: @escaping @MainActor () -> Void
    ) {
        guard beginObserver == nil, endObserver == nil else { return }
        beginObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak visualRefreshCoordinator] _ in
            MainActor.assumeIsolated {
                guard let self, let coordinator = visualRefreshCoordinator, canAcceptMenu() else { return }
                let wasTracking = self.trackingDepth > 0
                self.trackingDepth += 1
                self.lastEndedAt = nil
                onBegin()
                if !wasTracking {
                    coordinator.suspend(.nativeMenuTracking)
                    MixerPerformanceTrace.nativeMenuTracking(isTracking: true)
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak visualRefreshCoordinator] _ in
            MainActor.assumeIsolated {
                guard let self, let coordinator = visualRefreshCoordinator, self.trackingDepth > 0 else { return }
                self.trackingDepth -= 1
                guard self.trackingDepth == 0 else { return }
                self.lastEndedAt = ProcessInfo.processInfo.systemUptime
                coordinator.resume(.nativeMenuTracking)
                MixerPerformanceTrace.nativeMenuTracking(isTracking: false)
                Task { @MainActor in
                    await Task.yield()
                    onDidEndAndYield()
                }
            }
        }
    }

    func resetOnTeardown(visualRefreshCoordinator: MixerVisualRefreshCoordinator) {
        if let beginObserver { NotificationCenter.default.removeObserver(beginObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        beginObserver = nil
        endObserver = nil
        if trackingDepth > 0 {
            trackingDepth = 0
            visualRefreshCoordinator.resume(.nativeMenuTracking)
        }
        lastEndedAt = nil
    }
}
