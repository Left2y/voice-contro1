import AppKit
import Combine
import QuartzCore
import SwiftUI

enum MenuBarPanelPalette {
    static let background = NSColor(srgbRed: 0.035, green: 0.038, blue: 0.043, alpha: 1)
}

enum MenuBarPanelShape {
    static let cornerRadius: CGFloat = 24
    static let hostingInset: CGFloat = cornerRadius + 2

    static func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect)
    }
}

@MainActor
final class MenuBarPanelChromeNSView: MixerChromeSilhouetteNSView {
    init(frame frameRect: NSRect = .zero) {
        super.init(
            frame: frameRect,
            style: .rounded(cornerRadius: MenuBarPanelShape.cornerRadius, strokeWhiteAlpha: 0.10, fillColor: MenuBarPanelPalette.background)
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

@MainActor
final class MenuBarPanelViewState: ObservableObject {
    @Published var isPresented = false
    @Published var isMorphing = false
    @Published var targetContentSize: CGSize?
}

enum MenuBarPanelPlacement {
    static let gap: CGFloat = 7
    static let edgeInset: CGFloat = 10

    static func frame(
        anchorFrame: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat = gap,
        edgeInset: CGFloat = edgeInset
    ) -> CGRect {
        let size = CGSize(
            width: min(panelSize.width, max(visibleFrame.width - edgeInset * 2, 1)),
            height: min(panelSize.height, max(visibleFrame.height - edgeInset * 2, 1))
        )
        let x = min(max(anchorFrame.midX - size.width / 2, visibleFrame.minX + edgeInset), visibleFrame.maxX - edgeInset - size.width)
        let y = min(max(anchorFrame.minY - gap - size.height, visibleFrame.minY + edgeInset), visibleFrame.maxY - gap - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

enum MenuBarPanelDismissalPolicy {
    static let openingGrace: TimeInterval = 0.30
    static let menuDismissalGrace: TimeInterval = 0.30

    static func remainingProtectionDuration(isMenuTracking: Bool, timeSinceShown: TimeInterval, timeSinceMenuEnded: TimeInterval?) -> TimeInterval? {
        guard !isMenuTracking else { return nil }
        return max(max(openingGrace - timeSinceShown, 0), timeSinceMenuEnded.map { max(menuDismissalGrace - $0, 0) } ?? 0)
    }

    static func shouldDismissAfterResign(isMenuTracking: Bool, timeSinceShown: TimeInterval, timeSinceMenuEnded: TimeInterval?) -> Bool {
        guard !isMenuTracking, timeSinceShown > openingGrace else { return false }
        return timeSinceMenuEnded.map { $0 > menuDismissalGrace } ?? true
    }
}

enum NativeMenuRecoveryAction: Equatable {
    case ignore, rekey, dismiss
}

enum NativeMenuRecoveryPolicy {
    static func action(isSurfaceVisible: Bool, acceptsInteraction: Bool, isApplicationActive: Bool) -> NativeMenuRecoveryAction {
        guard isSurfaceVisible, acceptsInteraction else { return .ignore }
        return isApplicationActive ? .rekey : .dismiss
    }
}

enum MixerSurfaceFocusRecoveryPolicy {
    static func requiresRecovery(isApplicationActive: Bool, isWindowKey: Bool) -> Bool {
        !isApplicationActive || !isWindowKey
    }
}

enum MixerSurfaceRoute: Equatable {
    case notch, statusBar

    static func preferred(geometry: NotchScreenGeometry?, isSessionLocked: Bool) -> MixerSurfaceRoute {
        guard let geometry, NotchIslandVisibility.shouldShow(geometry: geometry, isSessionLocked: isSessionLocked) else {
            return .statusBar
        }
        return .notch
    }
}

@MainActor
final class MenuBarPanelController: NSObject, NSWindowDelegate {
    static let preferredContentSize = CGSize(width: 438, height: 560)
    static let preferredPanelSize = CGSize(width: preferredContentSize.width + MenuBarPanelShape.hostingInset * 2, height: preferredContentSize.height)
    static let minimumContentHeight: CGFloat = 360

    static func contentSize(forChannelCount count: Int) -> CGSize {
        let normalized = max(count, 0)
        guard normalized > 0 else { return CGSize(width: preferredContentSize.width, height: minimumContentHeight) }
        let requested = 222 + 16 + CGFloat(normalized) * 90 + CGFloat(normalized - 1) * 8
        return CGSize(width: preferredContentSize.width, height: min(preferredContentSize.height, max(minimumContentHeight, requested)))
    }

    static func contentSize(for plugin: (any IslandPlugin)?, channelCount: Int) -> CGSize {
        guard let plugin else { return CGSize(width: preferredContentSize.width, height: minimumContentHeight) }
        if plugin.id == AudioMixerPlugin.pluginID { return contentSize(forChannelCount: channelCount) }
        let spec = plugin.panelLayoutSpec
        let width = (spec?.preferredWidth ?? PluginPanelLayoutSpec.compactWidth) > PluginPanelLayoutSpec.compactWidth
            ? (spec?.preferredWidth ?? PluginPanelLayoutSpec.wideWidth)
            : preferredContentSize.width
        let rawHeight = spec?.heightProvider() ?? 460
        let safeHeight = rawHeight.isFinite ? ceil(rawHeight) : 460
        return CGSize(width: width, height: min(max(safeHeight, minimumContentHeight), 660))
    }

    static func panelSize(forContentSize contentSize: CGSize) -> CGSize {
        CGSize(width: contentSize.width + MenuBarPanelShape.hostingInset * 2, height: contentSize.height)
    }

    let statusItem: NSStatusItem
    let panel: MenuBarPanel
    let chromeWindow: MenuBarPanelChromeWindow
    var onWillShow: (() -> Void)?
    var onOpenControlCenter: ((ControlCenterDestination) -> Void)?
    var isPresented: Bool { viewState.isPresented }
    var isMorphing: Bool { viewState.isMorphing }
    var targetContentSizeForTesting: CGSize? { viewState.targetContentSize }

    private let model: AppModel
    private let reduceMotionProvider: @MainActor () -> Bool
    private let viewState = MenuBarPanelViewState()
    private let menuTracker = MixerSurfaceMenuTracker()
    private let frameAnimator = DualWindowFrameAnimator()
    private var modelSubscription: AnyCancellable?
    private var appearanceSubscriptions: Set<AnyCancellable> = []
    private var tabSelectionListenerToken: UUID?
    private var notificationObservers: [NSObjectProtocol] = []
    private var localKeyMonitor: Any?
    private var dismissalTask: Task<Void, Never>?
    private var rekeyTask: Task<Void, Never>?
    private var pendingStatusUpdate = false
    private var shownAt: TimeInterval = 0
    private var lastStatusState: StatusState?
    private var presentedTabID: String?
    private var presentationContentSize = preferredContentSize
    private var presentationPanelSize = preferredPanelSize
    private var tabTransitionRevision: UInt64 = 0
    private var hasActiveTabTransitionSuspension = false
    private var revealRevision: UInt64 = 0
    private var hostingView: (any MixerSurfaceHostingInspectable)?

    init(
        model: AppModel,
        reduceMotionProvider: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.model = model
        self.reduceMotionProvider = reduceMotionProvider
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        panel = MenuBarPanel(contentRect: NSRect(origin: .zero, size: Self.preferredContentSize), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        chromeWindow = MenuBarPanelChromeWindow(contentRect: NSRect(origin: .zero, size: Self.preferredPanelSize), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()

        configureStatusItem()
        configurePanel()
        observeModel()
        tabSelectionListenerToken = model.pluginRegistry.addTabSelectionListener { [weak self] _ in
            self?.handleSelectedTabChanged()
        }
        installObservers()
        installKeyboardHandling()
    }

    var isVisible: Bool { viewState.isPresented }

    func toggle() { panel.isVisible ? hide() : show() }

    func show() {
        guard statusItem.button != nil else { return }
        dismissalTask?.cancel()
        dismissalTask = nil
        onWillShow?()
        let wasVisible = panel.isVisible
        viewState.isPresented = true
        let activePlugin = model.pluginRegistry.selectedPlugin
        presentedTabID = activePlugin?.id
        presentationContentSize = Self.contentSize(for: activePlugin, channelCount: model.visibleChannels.count)
        presentationPanelSize = Self.panelSize(forContentSize: presentationContentSize)
        positionPanel(animated: false)
        model.pluginRegistry.setSurface(.menuBarPanel, active: true)
        shownAt = ProcessInfo.processInfo.systemUptime

        revealRevision &+= 1
        let activeReveal = revealRevision
        let shouldFadeIn = !wasVisible && !reduceMotionProvider()
        if shouldFadeIn {
            chromeWindow.alphaValue = 0.08
            panel.alphaValue = 0.08
        } else {
            chromeWindow.alphaValue = 1.0
            panel.alphaValue = 1.0
        }

        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        chromeWindow.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()

        if shouldFadeIn {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = NotchIslandMotionPolicy.timingFunction(for: .expand)
                context.allowsImplicitAnimation = true
                chromeWindow.animator().alphaValue = 1.0
                panel.animator().alphaValue = 1.0
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.revealRevision == activeReveal, self.panel.isVisible else { return }
                    self.chromeWindow.alphaValue = 1.0
                    self.panel.alphaValue = 1.0
                }
            }
        }

        rekeyTask?.cancel()
        rekeyTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, self.panel.isVisible, !self.menuTracker.isTracking else { return }
            self.panel.makeKey()
        }
    }

    func hide() {
        frameAnimator.cancel(notifyIncomplete: true)
        hostingView?.isWindowMorphing = false
        viewState.isMorphing = false
        viewState.targetContentSize = nil
        dismissalTask?.cancel()
        dismissalTask = nil
        rekeyTask?.cancel()
        rekeyTask = nil
        revealRevision &+= 1
        tabTransitionRevision &+= 1
        endTabTransitionSuspensionIfNeeded()
        presentedTabID = nil
        viewState.isPresented = false
        model.pluginRegistry.isShowingSettings = false
        model.pluginRegistry.setSurface(.menuBarPanel, active: false)
        panel.orderOut(nil)
        chromeWindow.orderOut(nil)
        panel.alphaValue = 1.0
        chromeWindow.alphaValue = 1.0
    }

    func invalidate() {
        hide()
        if let token = tabSelectionListenerToken {
            model.pluginRegistry.removeTabSelectionListener(token)
            tabSelectionListenerToken = nil
        }
        menuTracker.resetOnTeardown(visualRefreshCoordinator: model.visualRefreshCoordinator)
        modelSubscription?.cancel()
        modelSubscription = nil
        appearanceSubscriptions.removeAll()
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        notificationObservers.removeAll()
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        panel.delegate = nil
        panel.onPrimaryMouseDown = nil
        statusItem.button?.target = nil
        statusItem.button?.action = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func windowDidResignKey(_ notification: Notification) { scheduleDismissalAfterResign() }
    func windowDidBecomeKey(_ notification: Notification) {
        dismissalTask?.cancel()
        dismissalTask = nil
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemPressed(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        button.imagePosition = .imageOnly
        button.toolTip = "Voice Contro1"
        updateStatusItem()
    }

    private func configurePanel() {
        panel.delegate = self
        MixerSurfaceWindowKit.configureWindowPair(
            contentWindow: panel,
            chromeWindow: chromeWindow,
            contentBackground: MixerSurfaceWindowKit.interactiveBackingColor,
            collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle],
            chromeHasShadow: true
        )
        panel.onPrimaryMouseDown = { [weak self] in
            guard let self else { return }
            MixerPerformanceTrace.primaryMouseDown(surface: "statusBar")
            self.dismissalTask?.cancel()
            self.dismissalTask = nil
            if MixerSurfaceFocusRecoveryPolicy.requiresRecovery(isApplicationActive: NSApp.isActive, isWindowKey: self.panel.isKeyWindow) {
                MixerSurfaceWindowKit.activateForInteraction(self.panel)
            }
        }
        let chromeView = MenuBarPanelChromeNSView()
        chromeView.glassConfig = model.pluginRegistry.glassAppearanceConfig
        chromeWindow.contentView = chromeView
        let host = MenuBarPanelHostingView(
            rootView: MenuBarContentView(model: model, panelState: viewState).environment(\.colorScheme, .dark)
        )
        host.autoresizingMask = [.width, .height]
        hostingView = host
        panel.contentView = host
        installAppearanceSync(registry: model.pluginRegistry)
    }

    private func installAppearanceSync(registry: PluginRegistry) {
        registry.$glassAppearanceConfig
            .sink { [weak self] config in
                guard let self, let chrome = self.chromeWindow.contentView as? MixerChromeSilhouetteNSView else { return }
                chrome.glassConfig = config
            }
            .store(in: &appearanceSubscriptions)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    (self?.chromeWindow.contentView as? MixerChromeSilhouetteNSView)?.refreshAppearance()
                }
            }
            .store(in: &appearanceSubscriptions)

        DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    (self?.chromeWindow.contentView as? MixerChromeSilhouetteNSView)?.refreshAppearance()
                }
            }
            .store(in: &appearanceSubscriptions)
    }

    private func observeModel() {
        modelSubscription = model.objectWillChange.sink { [weak self] _ in
            guard let self, !self.pendingStatusUpdate else { return }
            self.pendingStatusUpdate = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingStatusUpdate = false
                self.updateStatusItem()
            }
        }
    }

    private func handleSelectedTabChanged() {
        guard panel.isVisible else { return }
        let activePlugin = model.pluginRegistry.selectedPlugin
        guard activePlugin?.id != presentedTabID else { return }
        presentedTabID = activePlugin?.id
        presentationContentSize = Self.contentSize(for: activePlugin, channelCount: model.visibleChannels.count)
        presentationPanelSize = Self.panelSize(forContentSize: presentationContentSize)
        positionPanel(animated: true)
        hostingView?.scheduleScrollerSuppressionIfNeeded()
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let symbolName = model.hasControlledChannels ? "slider.horizontal.3" : (model.hasRunningOutput ? "waveform" : "speaker.wave.2")
        let summary: String
        if model.activeChannelCount > 0 {
            summary = "Voice Contro1，正在独立控制 \(model.activeChannelCount) 个应用"
        } else if model.runningOutputCount > 0 {
            summary = "Voice Contro1，\(model.runningOutputCount) 个应用正在发声"
        } else {
            summary = "Voice Contro1，当前没有应用发声"
        }
        let state = StatusState(symbolName: symbolName, accessibilitySummary: summary)
        guard state != lastStatusState else { return }
        lastStatusState = state
        let image = NSImage(systemSymbolName: state.symbolName, accessibilityDescription: state.accessibilitySummary)
        image?.isTemplate = true
        button.image = image
        button.setAccessibilityLabel(state.accessibilitySummary)
    }

    @objc private func statusItemPressed(_ sender: Any?) {
        if let event = NSApp?.currentEvent,
           event.type == .rightMouseUp || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
           let button = statusItem.button {
            if isVisible { hide() }
            let menu = NSMenu()
            let openItem = NSMenuItem(
                title: "打开 Voice Contro1 控制中心",
                action: #selector(openControlCenterMenuItem(_:)),
                keyEquivalent: ""
            )
            openItem.target = self
            menu.addItem(openItem)

            let appearanceItem = NSMenuItem(
                title: "外观与液态玻璃...",
                action: #selector(openAppearanceMenuItem(_:)),
                keyEquivalent: ""
            )
            appearanceItem.target = self
            menu.addItem(appearanceItem)

            let updateTitle: String = if let tag = model.updateManager.availableUpdateTag {
                "发现新版本 \(tag)..."
            } else {
                "检查更新..."
            }
            let updatesItem = NSMenuItem(
                title: updateTitle,
                action: #selector(openUpdatesMenuItem(_:)),
                keyEquivalent: ""
            )
            updatesItem.target = self
            menu.addItem(updatesItem)

            menu.addItem(.separator())

            let panelItem = NSMenuItem(
                title: "打开菜单栏面板",
                action: #selector(openMenuPanelMenuItem(_:)),
                keyEquivalent: ""
            )
            panelItem.target = self
            menu.addItem(panelItem)

            menu.addItem(.separator())

            let quitItem = NSMenuItem(
                title: "退出 Voice Contro1",
                action: #selector(quitAppMenuItem(_:)),
                keyEquivalent: "q"
            )
            quitItem.target = self
            menu.addItem(quitItem)

            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
            return
        }
        toggle()
    }

    @objc private func openControlCenterMenuItem(_ sender: Any?) {
        let destination: ControlCenterDestination = .plugin(model.pluginRegistry.selectedTabID ?? AudioMixerPlugin.pluginID)
        if let onOpenControlCenter {
            onOpenControlCenter(destination)
        } else {
            model.pluginRegistry.requestOpenControlCenter(destination)
        }
    }

    @objc private func openAppearanceMenuItem(_ sender: Any?) {
        if let onOpenControlCenter {
            onOpenControlCenter(.appearance)
        } else {
            model.pluginRegistry.requestOpenControlCenter(.appearance)
        }
    }

    @objc private func openUpdatesMenuItem(_ sender: Any?) {
        if let onOpenControlCenter {
            onOpenControlCenter(.updates)
        } else {
            model.pluginRegistry.requestOpenControlCenter(.updates)
        }
        switch model.updateManager.state {
        case .idle, .upToDate, .failed:
            model.updateManager.checkForUpdates(userInitiated: true)
        case .checking, .available, .downloading, .verifying, .readyToInstall, .installing:
            break
        }
    }

    @objc private func openMenuPanelMenuItem(_ sender: Any?) {
        show()
    }

    @objc private func quitAppMenuItem(_ sender: Any?) {
        NSApplication.shared.terminate(nil)
    }

    private func positionPanel(animated: Bool = false) {
        let anchorFrame = statusItemAnchorFrame()
        let targetScreen = NSScreen.screens.first { $0.frame.intersects(anchorFrame) || $0.frame.contains(CGPoint(x: anchorFrame.midX, y: anchorFrame.midY)) }
            ?? statusItem.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return }

        let targetFrame = MenuBarPanelPlacement.frame(anchorFrame: anchorFrame, panelSize: presentationPanelSize, visibleFrame: targetScreen.visibleFrame)
        let inset = min(MenuBarPanelShape.hostingInset, max((targetFrame.width - 1) / 2, 0))
        let contentTargetFrame = targetFrame.insetBy(dx: inset, dy: 0)
        let sizeChanged = chromeWindow.frame.size != targetFrame.size

        if animated && !reduceMotionProvider() && panel.isVisible && chromeWindow.isVisible
            && (chromeWindow.frame != targetFrame || panel.frame != contentTargetFrame) {
            chromeWindow.order(.below, relativeTo: panel.windowNumber)
            tabTransitionRevision &+= 1
            let revision = tabTransitionRevision
            if !hasActiveTabTransitionSuspension {
                hasActiveTabTransitionSuspension = true
                model.visualRefreshCoordinator.suspend(.surfaceTransition)
            }
            hostingView?.isWindowMorphing = true
            viewState.targetContentSize = contentTargetFrame.size
            viewState.isMorphing = true
            let visibleFrame = targetScreen.visibleFrame
            let startPanelSize = chromeWindow.frame.size
            frameAnimator.start(
                hostWindow: chromeWindow,
                from: startPanelSize,
                to: targetFrame.size,
                duration: 0.22,
                kind: .tabMorph,
                onStep: { [weak self] stepSize in
                    guard let self else { return }
                    let stepAnchor = self.statusItemAnchorFrame()
                    let stepChrome = MenuBarPanelPlacement.frame(anchorFrame: stepAnchor, panelSize: stepSize, visibleFrame: visibleFrame)
                    let stepInset = min(MenuBarPanelShape.hostingInset, max((stepChrome.width - 1) / 2, 0))
                    let stepContent = stepChrome.insetBy(dx: stepInset, dy: 0)
                    self.commitPairedFrames(chromeFrame: stepChrome, contentFrame: stepContent, reorderChrome: false)
                },
                completion: { [weak self] completed in
                    guard let self, self.tabTransitionRevision == revision else { return }
                    if self.panel.isVisible, self.chromeWindow.isVisible {
                        self.chromeWindow.order(.below, relativeTo: self.panel.windowNumber)
                    }
                    if sizeChanged, self.chromeWindow.isVisible { self.chromeWindow.invalidateShadow() }
                    if completed {
                        self.hostingView?.isWindowMorphing = false
                        self.viewState.isMorphing = false
                        self.viewState.targetContentSize = nil
                    }
                    self.endTabTransitionSuspensionIfNeeded()
                }
            )
        } else {
            frameAnimator.cancel(notifyIncomplete: true)
            hostingView?.isWindowMorphing = false
            viewState.isMorphing = false
            viewState.targetContentSize = nil
            tabTransitionRevision &+= 1
            endTabTransitionSuspensionIfNeeded()
            commitPairedFrames(chromeFrame: targetFrame, contentFrame: contentTargetFrame, reorderChrome: true)
            if sizeChanged { chromeWindow.invalidateShadow() }
        }
    }

    private func commitPairedFrames(chromeFrame: CGRect, contentFrame: CGRect, reorderChrome: Bool = false) {
        guard chromeWindow.frame != chromeFrame || panel.frame != contentFrame else {
            if reorderChrome, panel.isVisible, chromeWindow.isVisible {
                chromeWindow.order(.below, relativeTo: panel.windowNumber)
            }
            return
        }

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let isShrinking = contentFrame.width < panel.frame.width || contentFrame.height < panel.frame.height
        if isShrinking {
            panel.applyManagedFrame(contentFrame, display: false)
            chromeWindow.applyManagedFrame(chromeFrame, display: false)
            (chromeWindow.contentView as? MixerChromeSilhouetteNSView)?.syncForCurrentBounds()
        } else {
            chromeWindow.applyManagedFrame(chromeFrame, display: false)
            (chromeWindow.contentView as? MixerChromeSilhouetteNSView)?.syncForCurrentBounds()
            panel.applyManagedFrame(contentFrame, display: false)
        }
        if reorderChrome, panel.isVisible, chromeWindow.isVisible {
            chromeWindow.order(.below, relativeTo: panel.windowNumber)
        }

        CATransaction.commit()
        NSAnimationContext.endGrouping()
    }

    private func endTabTransitionSuspensionIfNeeded() {
        guard hasActiveTabTransitionSuspension else { return }
        hasActiveTabTransitionSuspension = false
        model.visualRefreshCoordinator.resume(.surfaceTransition)
    }

    private func statusItemAnchorFrame() -> CGRect {
        guard let button = statusItem.button, let window = button.window else {
            let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
            return CGRect(x: vf.maxX - 32, y: vf.maxY, width: 22, height: 22)
        }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func installKeyboardHandling() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53, let self else { return event }
            let sinceMenu = self.menuTracker.lastEndedAt.map { ProcessInfo.processInfo.systemUptime - $0 }
            guard NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: self.panel.isVisible,
                eventBelongsToIsland: event.window === self.panel,
                isMenuTracking: self.menuTracker.isTracking,
                timeSinceMenuEnded: sinceMenu
            ) else { return event }
            Task { @MainActor [weak self] in self?.hide() }
            return nil
        }
    }

    private func installObservers() {
        menuTracker.install(
            visualRefreshCoordinator: model.visualRefreshCoordinator,
            canAcceptMenu: { [weak self] in self?.panel.isVisible == true },
            onBegin: { [weak self] in
                self?.dismissalTask?.cancel()
                self?.dismissalTask = nil
            },
            onDidEndAndYield: { [weak self] in
                guard let self else { return }
                switch NativeMenuRecoveryPolicy.action(
                    isSurfaceVisible: self.panel.isVisible,
                    acceptsInteraction: true,
                    isApplicationActive: NSApp.isActive
                ) {
                case .rekey: self.panel.makeKey()
                case .dismiss: self.scheduleDismissalAfterResign()
                case .ignore: break
                }
            }
        )
        let center = NotificationCenter.default
        notificationObservers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.positionPanel()
            }
        })
        notificationObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleDismissalAfterResign() }
        })
    }

    private func scheduleDismissalAfterResign() {
        dismissalTask?.cancel()
        dismissalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            while let self, !Task.isCancelled, self.panel.isVisible, !self.panel.isKeyWindow {
                guard !self.menuTracker.isTracking else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let sinceMenu = self.menuTracker.lastEndedAt.map { now - $0 }
                let remaining = MenuBarPanelDismissalPolicy.remainingProtectionDuration(isMenuTracking: false, timeSinceShown: now - self.shownAt, timeSinceMenuEnded: sinceMenu) ?? 0
                if remaining > 0 {
                    try? await Task.sleep(for: .milliseconds(Int64(ceil((remaining + 0.01) * 1_000))))
                    continue
                }
                guard MenuBarPanelDismissalPolicy.shouldDismissAfterResign(isMenuTracking: false, timeSinceShown: now - self.shownAt, timeSinceMenuEnded: sinceMenu) else {
                    return
                }
                self.hide()
                return
            }
        }
    }

    private struct StatusState: Equatable {
        let symbolName: String
        let accessibilitySummary: String
    }
}
