import AppKit
import QuartzCore
import SwiftUI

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
}

@MainActor
class MixerSurfaceHostingView<Content: View>: NSHostingView<Content>, MixerSurfaceHostingInspectable {
    private let scrollerStyleObserver = NotificationObserverToken()
    private var lastSuppressedSize = CGSize.zero
    private var lastSubviewCount = -1
    private var hasScheduledScrollerSuppression = false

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
        if lastSuppressedSize != bounds.size || lastSubviewCount != subviews.count {
            lastSuppressedSize = bounds.size
            lastSubviewCount = subviews.count
            scheduleDeferredScrollerSuppression()
        }
    }

    private func scheduleDeferredScrollerSuppression() {
        guard !hasScheduledScrollerSuppression else { return }
        hasScheduledScrollerSuppression = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hasScheduledScrollerSuppression = false
                guard self.window != nil else { return }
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
                    HostedScrollViewScrollerSuppressor.suppressLegacyScrollers(in: self)
                }
            }
        }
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
    var style: MixerChromeSilhouetteNSView.SilhouetteStyle = .notch
    var renderedPath = CGPath(rect: .zero, transform: nil)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        guard localBounds.width > 0, localBounds.height > 0 else { return }

        context.saveGState()
        context.setBlendMode(.copy)
        context.setFillColor(NSColor.clear.cgColor)
        context.fill(localBounds)
        context.restoreGState()

        switch style {
        case .notch:
            drawNotchChrome(in: context, localBounds: localBounds)
        case let .rounded(cornerRadius, strokeWhiteAlpha, fillColor):
            drawRoundedChrome(in: context, localBounds: localBounds, cornerRadius: cornerRadius, strokeWhiteAlpha: strokeWhiteAlpha, fillColor: fillColor)
        }
    }

    private func drawNotchChrome(in context: CGContext, localBounds: CGRect) {
        let glassAlpha = min(max((localBounds.height - 36) / 28, 0), 1)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        context.saveGState()
        context.addPath(renderedPath)
        context.clip()

        if glassAlpha <= 0.001 {
            context.setFillColor(NSColor.black.cgColor)
            context.fill(localBounds)
            context.restoreGState()
            return
        }

        let topBandLoc = min(max(30 / max(localBounds.height, 1), 0.05), 0.72)
        let midLoc = min(topBandLoc + 0.22, 0.90)
        let gradColors = [
            NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.98).cgColor,
            NSColor(srgbRed: 0.015, green: 0.018, blue: 0.028, alpha: 0.88 - 0.18 * glassAlpha).cgColor,
            NSColor(srgbRed: 0.024, green: 0.029, blue: 0.044, alpha: 0.90 - 0.44 * glassAlpha).cgColor,
            NSColor(srgbRed: 0.032, green: 0.038, blue: 0.056, alpha: 0.92 - 0.58 * glassAlpha).cgColor
        ] as CFArray
        let gradLocs: [CGFloat] = [0, topBandLoc, midLoc, 1.0]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: gradLocs) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: localBounds.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        // Match contentWindow's translucent interior veil in the side margins so
        // no vertical seam appears between chromeWindow and contentWindow.
        let contentRect = NotchIslandWindowPlacement.contentFrame(inside: localBounds)
        if contentRect.width > 0, contentRect.height > 0 {
            context.saveGState()
            let maskPath = CGMutablePath()
            maskPath.addPath(renderedPath)
            maskPath.addRect(contentRect)
            context.addPath(maskPath)
            context.clip(using: .evenOdd)
            context.setFillColor(MixerSurfaceWindowKit.interactiveBackingColor.withAlphaComponent(0.12 * glassAlpha).cgColor)
            context.fill(localBounds)
            context.restoreGState()
        }

        // Specular Liquid Glass perimeter rim, invisible at the top display bezel and
        // catching crisp light around the lower body and continuous bottom corners.
        let topFadeLoc = min(max(16 / max(localBounds.height, 1), 0.05), 0.45)
        let rimColors = [
            NSColor(calibratedWhite: 1, alpha: 0).cgColor,
            NSColor(calibratedWhite: 1, alpha: 0.06 * glassAlpha).cgColor,
            NSColor(calibratedWhite: 1, alpha: 0.14 * glassAlpha).cgColor,
            NSColor(calibratedWhite: 1, alpha: 0.30 * glassAlpha).cgColor
        ] as CFArray
        let rimLocs: [CGFloat] = [0, topFadeLoc, 0.62, 1.0]
        if let rimGradient = CGGradient(colorsSpace: colorSpace, colors: rimColors, locations: rimLocs) {
            context.saveGState()
            let rimPath = NotchIslandShape(inset: 0.5).path(in: localBounds).cgPath
            context.addPath(rimPath)
            context.setLineWidth(1.0)
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(rimGradient, start: .zero, end: CGPoint(x: 0, y: localBounds.height), options: [])
            context.restoreGState()
        }

        context.restoreGState()
    }

    private func drawRoundedChrome(
        in context: CGContext,
        localBounds: CGRect,
        cornerRadius: CGFloat,
        strokeWhiteAlpha: CGFloat,
        fillColor: NSColor
    ) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        context.saveGState()
        context.addPath(renderedPath)
        context.clip()

        let gradColors = [
            fillColor.withAlphaComponent(0.48).cgColor,
            fillColor.withAlphaComponent(0.36).cgColor
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: [0, 1]) {
            context.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: localBounds.height), options: [])
        }

        let inset = min(MenuBarPanelShape.hostingInset, max((localBounds.width - 1) / 2, 0))
        let contentRect = localBounds.insetBy(dx: inset, dy: 0)
        if contentRect.width > 0, contentRect.height > 0 {
            context.saveGState()
            let maskPath = CGMutablePath()
            maskPath.addPath(renderedPath)
            maskPath.addRect(contentRect)
            context.addPath(maskPath)
            context.clip(using: .evenOdd)
            context.setFillColor(MixerSurfaceWindowKit.interactiveBackingColor.cgColor)
            context.fill(localBounds)
            context.restoreGState()
        }

        let borderPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: localBounds.insetBy(dx: 0.5, dy: 0.5)).cgPath
        let rimColors = [
            NSColor(calibratedWhite: 1, alpha: max(strokeWhiteAlpha, 0.26)).cgColor,
            NSColor(calibratedWhite: 1, alpha: max(strokeWhiteAlpha, 0.10)).cgColor,
            NSColor(calibratedWhite: 1, alpha: max(strokeWhiteAlpha, 0.20)).cgColor
        ] as CFArray
        if let rimGrad = CGGradient(colorsSpace: colorSpace, colors: rimColors, locations: [0, 0.5, 1]) {
            context.saveGState()
            context.addPath(borderPath)
            context.setLineWidth(1.0)
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(rimGrad, start: .zero, end: CGPoint(x: 0, y: localBounds.height), options: [])
            context.restoreGState()
        }

        context.restoreGState()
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
    private let overlayView = ChromeOverlayNSView()
    private var previousLayoutBounds = CGRect.null
    private var lastDrawnSize = CGSize.zero
    private var renderedPath = CGPath(rect: .zero, transform: nil)
    private var isSyncingBounds = false
    private var lastSyncedBounds = CGRect.null
    private var lastBackdropCornerRadius: CGFloat = -1

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(frame frameRect: NSRect = .zero, style: SilhouetteStyle) {
        self.style = style
        self.backdropView = Self.makeBackdropView()
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
        overlayView.style = style
        addSubview(backdropView)
        addSubview(overlayView)
        syncForCurrentBounds()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func makeBackdropView() -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.tintColor = NSColor(srgbRed: 0.035, green: 0.040, blue: 0.060, alpha: 0.42)
            glass.wantsLayer = true
            return glass
        }
        #endif
        let vfx = NSVisualEffectView()
        vfx.material = .hudWindow
        vfx.blendingMode = .behindWindow
        vfx.state = .active
        vfx.appearance = NSAppearance(named: .darkAqua)
        vfx.wantsLayer = true
        vfx.layer?.masksToBounds = true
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
        if overlayView.frame != localBounds {
            overlayView.frame = localBounds
        }
        overlayView.renderedPath = renderedPath

        let targetBackdropFrame: CGRect
        let targetRadius: CGFloat
        let targetAlpha: CGFloat
        let shouldHide: Bool
        switch style {
        case .notch:
            let topCurl = min(NotchIslandShape.topCurl, localBounds.width / 4, localBounds.height / 2)
            let bodyWidth = max(localBounds.width - topCurl * 2, 0)
            targetRadius = NotchIslandShape.bottomCornerRadius(in: localBounds)
            targetAlpha = min(max((localBounds.height - 36) / 28, 0), 1)
            targetBackdropFrame = CGRect(
                x: topCurl,
                y: -targetRadius,
                width: bodyWidth,
                height: localBounds.height + targetRadius
            )
            shouldHide = targetAlpha <= 0.001
        case let .rounded(cornerRadius, _, _):
            targetBackdropFrame = localBounds
            targetRadius = cornerRadius
            targetAlpha = 1.0
            shouldHide = false
        }

        if backdropView.frame != targetBackdropFrame {
            backdropView.frame = targetBackdropFrame
        }
        if lastBackdropCornerRadius != targetRadius {
            lastBackdropCornerRadius = targetRadius
            applyBackdropCornerRadius(targetRadius)
        }
        if abs(backdropView.alphaValue - targetAlpha) > 0.0005 {
            backdropView.alphaValue = targetAlpha
        }
        if backdropView.isHidden != shouldHide {
            backdropView.isHidden = shouldHide
        }
        CATransaction.commit()
        overlayView.needsDisplay = true
    }

    private func applyBackdropCornerRadius(_ radius: CGFloat) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = backdropView as? NSGlassEffectView {
            glass.cornerRadius = radius
            return
        }
        #endif
        backdropView.layer?.cornerRadius = radius
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setBlendMode(.copy)
        context.setFillColor(NSColor.clear.cgColor)
        context.fill(bounds)
        context.restoreGState()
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
    static let interactiveBackingColor = NSColor(srgbRed: 0.02, green: 0.024, blue: 0.034, alpha: 0.12)

    static func configureWindowPair(
        contentWindow: NSWindow,
        chromeWindow: NSWindow,
        contentBackground: NSColor,
        collectionBehavior: NSWindow.CollectionBehavior,
        chromeHasShadow: Bool
    ) {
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
