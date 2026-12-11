import AppKit
import Combine
import SwiftUI

@MainActor
final class ControlCenterViewState: ObservableObject {
    @Published var isPresented: Bool = false
    @Published var destination: ControlCenterDestination = .plugin(AudioMixerPlugin.pluginID)
    var onRevealNotch: (@MainActor () -> Void)?
}

@MainActor
final class ControlCenterHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
        sceneBridgingOptions = []
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

@MainActor
final class ControlCenterBackdropNSView: NSView {
    private let primaryGlassView: NSView
    private var regularBlurGlassView: NSView?
    private var frostBackdropView: NSVisualEffectView?
    private let scrimOverlayView = NonInteractiveScrimNSView()
    private let ambientAuroraView = AmbientAuroraOverlayNSView()

    var isAmbientAuroraVisibleForTesting: Bool {
        !ambientAuroraView.isHidden
    }

    var glassConfig = MixerGlassAppearanceConfig() {
        didSet {
            guard oldValue != glassConfig else { return }
            syncAppearance()
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect = .zero) {
        self.primaryGlassView = Self.makePrimaryGlassView()
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false

        for subview in [primaryGlassView, scrimOverlayView, ambientAuroraView] {
            subview.autoresizingMask = [.width, .height]
            subview.frame = bounds
            addSubview(subview)
        }
        syncAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        syncAppearance()
    }

    override func layout() {
        super.layout()
        let localBounds = bounds
        primaryGlassView.frame = localBounds
        regularBlurGlassView?.frame = localBounds
        frostBackdropView?.frame = localBounds
        scrimOverlayView.frame = localBounds
        ambientAuroraView.frame = localBounds
    }

    func refreshAppearance() {
        syncAppearance()
    }

    private func syncAppearance() {
        let resolvedAppearance = glassConfig.appearanceMode.resolvedNSAppearance()
        if let hostWindow = window, hostWindow.appearance !== resolvedAppearance {
            hostWindow.appearance = resolvedAppearance
        }
        primaryGlassView.appearance = resolvedAppearance
        regularBlurGlassView?.appearance = resolvedAppearance
        frostBackdropView?.appearance = resolvedAppearance

        let liquidActive = glassConfig.usesLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let darkTint = MixerGlassAppearanceConfig.clampDarkTint(glassConfig.darkTint)

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let targetStyle: NSGlassEffectView.Style = glassConfig.nativeStyle == .regular ? .regular : .clear
            let targetTint = glassConfig.tintPreset.nsTintColor
            if let glass = primaryGlassView as? NSGlassEffectView {
                if glass.style != targetStyle { glass.style = targetStyle }
                if glass.tintColor != targetTint { glass.tintColor = targetTint }
            }
            if let blend = regularBlurGlassView as? NSGlassEffectView {
                if blend.style != .regular { blend.style = .regular }
                if blend.tintColor != targetTint { blend.tintColor = targetTint }
            }
        }
        #endif

        if !liquidActive {
            primaryGlassView.isHidden = true
            regularBlurGlassView?.isHidden = true
            frostBackdropView?.isHidden = true
            ambientAuroraView.updateAurora(isVisible: false, tintPreset: glassConfig.tintPreset)
            scrimOverlayView.fillColor = NSColor(srgbRed: 0.055, green: 0.062, blue: 0.082, alpha: 0.96)
            return
        }

        primaryGlassView.isHidden = false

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
        } else {
            frostWeight = CGFloat(0.65 + blur * 0.30)
        }

        primaryGlassView.alphaValue = regularWeight >= 0.999 ? 0 : 1.0

        if regularWeight > 0.005 {
            if regularBlurGlassView == nil, let created = Self.makeRegularBlendGlassView() {
                created.frame = bounds
                created.autoresizingMask = [.width, .height]
                created.appearance = resolvedAppearance
                #if compiler(>=6.2)
                if #available(macOS 26.0, *), let blend = created as? NSGlassEffectView {
                    blend.tintColor = glassConfig.tintPreset.nsTintColor
                }
                #endif
                addSubview(created, positioned: .above, relativeTo: primaryGlassView)
                regularBlurGlassView = created
            }
            if let blend = regularBlurGlassView {
                blend.isHidden = false
                blend.alphaValue = regularWeight
            }
        } else if let blend = regularBlurGlassView {
            blend.isHidden = true
            blend.alphaValue = 0
        }

        if frostWeight > 0.005 {
            let frost: NSVisualEffectView
            if let existing = frostBackdropView {
                frost = existing
            } else {
                let created = Self.makeFrostBackdropView()
                created.frame = bounds
                created.autoresizingMask = [.width, .height]
                created.appearance = resolvedAppearance
                addSubview(created, positioned: .below, relativeTo: scrimOverlayView)
                frostBackdropView = created
                frost = created
            }
            frost.isHidden = false
            frost.alphaValue = frostWeight
        } else if let frost = frostBackdropView {
            frost.isHidden = true
            frost.alphaValue = 0
        }

        let isResolvedLight = resolvedAppearance?.bestMatch(from: [.darkAqua, .aqua]) == .aqua
        let effectiveScrim = isResolvedLight ? max(darkTint, 0.22) : darkTint
        scrimOverlayView.fillColor = NSColor(srgbRed: 0.03, green: 0.035, blue: 0.05, alpha: CGFloat(effectiveScrim))
        ambientAuroraView.updateAurora(isVisible: !isResolvedLight, tintPreset: glassConfig.tintPreset)
    }

    private static func makePrimaryGlassView() -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .clear
            glass.tintColor = nil
            glass.appearance = NSAppearance(named: .darkAqua)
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
            glass.isHidden = true
            glass.alphaValue = 0
            return glass
        }
        #endif
        return nil
    }

    private static func makeFrostBackdropView() -> NSVisualEffectView {
        let vfx = NSVisualEffectView()
        vfx.material = .hudWindow
        vfx.blendingMode = .behindWindow
        vfx.state = .active
        vfx.appearance = NSAppearance(named: .darkAqua)
        vfx.isHidden = true
        vfx.alphaValue = 0
        return vfx
    }
}

@MainActor
private final class NonInteractiveScrimNSView: NSView {
    var fillColor: NSColor = .clear {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = fillColor.cgColor
            CATransaction.commit()
        }
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

@MainActor
private final class AmbientAuroraOverlayNSView: NSView {
    private static let disabledLayerActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "colors": NSNull(),
        "locations": NSNull(),
        "startPoint": NSNull(),
        "endPoint": NSNull(),
        "hidden": NSNull(),
        "opacity": NSNull()
    ]

    private let topGlowLayer = CAGradientLayer()
    private let secondaryGlowLayer = CAGradientLayer()
    private var lastTintPreset: MixerGlassTintPreset?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        layer?.actions = Self.disabledLayerActions

        topGlowLayer.type = .radial
        topGlowLayer.startPoint = CGPoint(x: 0.52, y: 0.08)
        topGlowLayer.endPoint = CGPoint(x: 1.05, y: 0.72)
        topGlowLayer.locations = [0, 0.55, 1]
        topGlowLayer.opacity = 0.15
        topGlowLayer.actions = Self.disabledLayerActions

        secondaryGlowLayer.type = .radial
        secondaryGlowLayer.startPoint = CGPoint(x: 0.86, y: 0.84)
        secondaryGlowLayer.endPoint = CGPoint(x: 0.36, y: 0.32)
        secondaryGlowLayer.locations = [0, 0.60, 1]
        secondaryGlowLayer.opacity = 0.10
        secondaryGlowLayer.actions = Self.disabledLayerActions

        layer?.addSublayer(topGlowLayer)
        layer?.addSublayer(secondaryGlowLayer)
        updateAurora(isVisible: false, tintPreset: .none)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        topGlowLayer.frame = localBounds
        secondaryGlowLayer.frame = localBounds
        CATransaction.commit()
    }

    func updateAurora(isVisible: Bool, tintPreset: MixerGlassTintPreset) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = !isVisible
        if isVisible && lastTintPreset != tintPreset {
            lastTintPreset = tintPreset
            let (primary, secondary) = Self.colors(for: tintPreset)
            topGlowLayer.colors = [
                primary.withAlphaComponent(0.90).cgColor,
                primary.withAlphaComponent(0.35).cgColor,
                NSColor.clear.cgColor
            ]
            secondaryGlowLayer.colors = [
                secondary.withAlphaComponent(0.85).cgColor,
                secondary.withAlphaComponent(0.28).cgColor,
                NSColor.clear.cgColor
            ]
        }
        CATransaction.commit()
    }

    private static func colors(for tintPreset: MixerGlassTintPreset) -> (NSColor, NSColor) {
        switch tintPreset {
        case .none, .mint:
            return (
                NSColor(srgbRed: 0.35, green: 0.86, blue: 0.72, alpha: 1),
                NSColor(srgbRed: 0.35, green: 0.72, blue: 0.98, alpha: 1)
            )
        case .sky:
            return (
                NSColor(srgbRed: 0.36, green: 0.74, blue: 0.98, alpha: 1),
                NSColor(srgbRed: 0.32, green: 0.82, blue: 0.92, alpha: 1)
            )
        case .violet:
            return (
                NSColor(srgbRed: 0.62, green: 0.50, blue: 0.96, alpha: 1),
                NSColor(srgbRed: 0.36, green: 0.58, blue: 0.98, alpha: 1)
            )
        case .amber:
            return (
                NSColor(srgbRed: 0.96, green: 0.72, blue: 0.34, alpha: 1),
                NSColor(srgbRed: 0.96, green: 0.44, blue: 0.46, alpha: 1)
            )
        }
    }
}

@MainActor
final class ControlCenterWindowController: NSObject, NSWindowDelegate {
    static let defaultWindowSize = NSSize(width: 860, height: 600)
    static let minimumWindowSize = NSSize(width: 720, height: 500)

    let model: AppModel
    let window: NSWindow
    var onWillShow: (() -> Void)?
    var onRequestRevealNotch: (() -> Void)?

    private let viewState = ControlCenterViewState()
    private let backdropView = ControlCenterBackdropNSView()
    private let hostingView: ControlCenterHostingView<ControlCenterMainView>
    private var appearanceSubscriptions: Set<AnyCancellable> = []
    private var hasPositionedOnce = false
    private var isInvalidated = false

    var isVisible: Bool { window.isVisible }
    var destinationForTesting: ControlCenterDestination { viewState.destination }
    var isAmbientAuroraVisibleForTesting: Bool { backdropView.isAmbientAuroraVisibleForTesting }

    init(model: AppModel) {
        self.model = model
        self.window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let rootState = viewState
        self.hostingView = ControlCenterHostingView(
            rootView: ControlCenterMainView(
                model: model,
                registry: model.pluginRegistry,
                viewState: rootState
            )
        )
        super.init()
        viewState.onRevealNotch = { [weak self] in
            self?.onRequestRevealNotch?()
        }
        configureWindow()
        installAppearanceSync(registry: model.pluginRegistry)
    }

    private func configureWindow() {
        window.title = "Voice Contro1 控制中心"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.minSize = Self.minimumWindowSize
        window.collectionBehavior = [.managed, .participatesInCycle, .fullScreenAuxiliary]
        window.appearance = model.pluginRegistry.glassAppearanceConfig.appearanceMode.resolvedNSAppearance()
        window.delegate = self

        let container = NSView(frame: NSRect(origin: .zero, size: Self.defaultWindowSize))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        container.layer?.isOpaque = false

        backdropView.frame = container.bounds
        backdropView.autoresizingMask = [.width, .height]
        backdropView.glassConfig = model.pluginRegistry.glassAppearanceConfig

        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        hostingView.appearance = NSAppearance(named: .darkAqua)

        container.addSubview(backdropView)
        container.addSubview(hostingView)
        window.contentView = container
    }

    private func installAppearanceSync(registry: PluginRegistry) {
        registry.$glassAppearanceConfig
            .sink { [weak self] config in
                guard let self else { return }
                self.backdropView.glassConfig = config
                let resolved = config.appearanceMode.resolvedNSAppearance()
                if self.window.appearance !== resolved {
                    self.window.appearance = resolved
                }
            }
            .store(in: &appearanceSubscriptions)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.backdropView.refreshAppearance()
                }
            }
            .store(in: &appearanceSubscriptions)

        DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let resolved = self.model.pluginRegistry.glassAppearanceConfig.appearanceMode.resolvedNSAppearance()
                    if self.window.appearance !== resolved {
                        self.window.appearance = resolved
                    }
                    self.backdropView.refreshAppearance()
                }
            }
            .store(in: &appearanceSubscriptions)
    }

    func show(destination: ControlCenterDestination? = nil) {
        guard !isInvalidated else { return }
        if let destination {
            viewState.destination = destination
            if case let .plugin(pluginID) = destination {
                if model.pluginRegistry.isShowingSettings {
                    model.pluginRegistry.isShowingSettings = false
                }
                model.pluginRegistry.selectTab(pluginID)
            }
        }
        onWillShow?()
        if !hasPositionedOnce {
            hasPositionedOnce = true
            centerOnPreferredScreen()
        }
        viewState.isPresented = true
        model.pluginRegistry.setSurface(.desktopWindow, active: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp?.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func closeWindow() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        viewState.isPresented = false
        model.pluginRegistry.setSurface(.desktopWindow, active: false)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        viewState.isPresented = false
        model.pluginRegistry.setSurface(.desktopWindow, active: false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard !isInvalidated else { return }
        viewState.isPresented = true
        model.pluginRegistry.setSurface(.desktopWindow, active: true)
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        viewState.isPresented = false
        appearanceSubscriptions.removeAll()
        window.delegate = nil
        window.close()
        model.pluginRegistry.setSurface(.desktopWindow, active: false)
    }

    private func centerOnPreferredScreen() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            window.center()
            return
        }
        let visible = screen.visibleFrame
        let size = window.frame.size
        let origin = CGPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2
        )
        window.setFrameOrigin(origin)
    }
}
