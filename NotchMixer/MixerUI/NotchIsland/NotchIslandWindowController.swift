import AppKit
import QuartzCore
import SwiftUI

enum NotchIslandPrimaryClickPolicy {
    static func shouldExpand(mode: NotchIslandPresentation.Mode) -> Bool {
        mode == .compact || mode == .peek
    }
}

enum NotchIslandWindowPlacement {
    static func frame(notchCenterX: CGFloat, screenTop: CGFloat, windowSize: CGSize) -> CGRect {
        let safeCenterX = notchCenterX.isFinite ? notchCenterX : 0
        let safeScreenTop = screenTop.isFinite ? screenTop : 0
        let rawWidth = windowSize.width.isFinite ? min(max(windowSize.width, 1), 16_384) : 1
        let rawHeight = windowSize.height.isFinite ? min(max(windowSize.height, 1), 16_384) : 1
        let center = (safeCenterX * 2).rounded() / 2
        let width = alignedWidth(Int(ceil(rawWidth)), minimum: 1, adjust: 1, center: center)
        let height = max(ceil(rawHeight), 1)
        let top = safeScreenTop.rounded()
        return CGRect(x: center - width / 2, y: top - height, width: width, height: height)
    }

    static func contentFrame(inside chromeFrame: CGRect) -> CGRect {
        let safeWidth = chromeFrame.width.isFinite ? min(max(chromeFrame.width, 0), 16_384) : 0
        let safeHeight = chromeFrame.height.isFinite ? min(max(chromeFrame.height, 0), 16_384) : 0
        let safeMidX = chromeFrame.midX.isFinite ? chromeFrame.midX : 0
        let safeMinY = chromeFrame.minY.isFinite ? chromeFrame.minY : 0
        let inset = NotchIslandShape.hostingHorizontalInset(for: CGSize(width: safeWidth, height: safeHeight))
        let availableWidth = max(safeWidth - inset * 2, 0)
        let width = alignedWidth(Int(floor(availableWidth)), minimum: 0, adjust: -1, center: safeMidX)
        return CGRect(x: safeMidX - width / 2, y: safeMinY, width: width, height: safeHeight)
    }

    private static func alignedWidth(_ base: Int, minimum: Int, adjust: Int, center: CGFloat) -> CGFloat {
        var width = max(base, minimum)
        let parity = abs(Int((center * 2).rounded())) % 2
        if width % 2 != parity { width += adjust }
        return CGFloat(max(width, minimum))
    }
}

enum NotchIslandEscapePolicy {
    static let menuDismissalGrace: TimeInterval = 0.25

    static func shouldCollapse(
        isExpanded: Bool,
        eventBelongsToIsland: Bool,
        isMenuTracking: Bool,
        timeSinceMenuEnded: TimeInterval?
    ) -> Bool {
        guard isExpanded, eventBelongsToIsland, !isMenuTracking else { return false }
        guard let timeSinceMenuEnded else { return true }
        return timeSinceMenuEnded > menuDismissalGrace
    }
}

enum NotchIslandFocusDismissalPolicy {
    static let evaluationDelay: Duration = .milliseconds(90)

    static func shouldCollapse(isExpanded: Bool, isMenuTracking: Bool, isApplicationActive: Bool) -> Bool {
        isExpanded && !isMenuTracking && !isApplicationActive
    }
}

@MainActor
final class NotchIslandWindowController {
    let window: NotchIslandWindow
    let chromeWindow: NotchIslandChromeWindow
    let presentation: NotchIslandPresentation
    let transitionCoordinator = MixerSurfaceTransitionCoordinator()
    var onWillExpand: (() -> Void)?

    private let host: NotchIslandHostingView
    private weak var mixer: AppModel?
    private let visualRefreshCoordinator: MixerVisualRefreshCoordinator
    private let targetScreenProvider: @MainActor () -> NSScreen?
    private let geometryResolver: @MainActor (NSScreen?) -> NotchScreenGeometry
    private let notchCenterResolver: @MainActor (NSScreen) -> CGFloat
    private let reduceMotionProvider: @MainActor () -> Bool
    private let menuTracker = MixerSurfaceMenuTracker()
    private let frameAnimator = DualWindowFrameAnimator()

    private var localKeyMonitor: Any?
    private var notificationObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var focusDismissalTask: Task<Void, Never>?
    private var modeChangeRevision: UInt64 = 0
    private var tabLayoutScheduleRevision: UInt64 = 0
    private var tabSelectionListenerToken: UUID?
    private var tabTransitionRevision: UInt64 = 0
    private var hasActiveTabTransitionSuspension = false
    private var hasPendingTabLayoutSync = false
    private var isSessionLocked = false
    private var isShown = false

    init(
        mixer: AppModel,
        targetScreenProvider: @escaping @MainActor () -> NSScreen? = { NotchDisplaySelector.targetScreen() },
        geometryResolver: @escaping @MainActor (NSScreen?) -> NotchScreenGeometry = { NotchScreenGeometry.detect(on: $0) },
        notchCenterResolver: @escaping @MainActor (NSScreen) -> CGFloat = { NotchDisplayAnchor.horizontalCenter(on: $0) },
        reduceMotionProvider: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.mixer = mixer
        self.visualRefreshCoordinator = mixer.visualRefreshCoordinator
        self.targetScreenProvider = targetScreenProvider
        self.geometryResolver = geometryResolver
        self.notchCenterResolver = notchCenterResolver
        self.reduceMotionProvider = reduceMotionProvider

        presentation = NotchIslandPresentation(geometry: geometryResolver(targetScreenProvider()))
        presentation.updateChannelCount(mixer.visibleChannels.count)
        presentation.expandedTabLayoutProvider = { [weak mixer] in Self.currentTabLayout(for: mixer) }

        let initialChromeFrame = CGRect(origin: .zero, size: presentation.visibleSize)
        let initialContentSize = NotchIslandWindowPlacement.contentFrame(inside: initialChromeFrame).size
        window = NotchIslandWindow(contentRect: NSRect(origin: .zero, size: initialContentSize), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        chromeWindow = NotchIslandChromeWindow(contentRect: initialChromeFrame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)

        MixerSurfaceWindowKit.configureWindowPair(
            contentWindow: window,
            chromeWindow: chromeWindow,
            contentBackground: MixerSurfaceWindowKit.interactiveBackingColor,
            collectionBehavior: [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle],
            chromeHasShadow: false
        )
        chromeWindow.contentView = NotchIslandChromeNSView()
        host = NotchIslandHostingView(rootView: NotchIslandView(mixer: mixer, presentation: presentation), presentation: presentation)
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        window.onPrimaryMouseDown = { [weak self] in
            self?.handlePrimaryMouseDown()
        }
        presentation.onModeChange = { [weak self] mode in
            self?.schedulePresentationChange(to: mode)
        }
        presentation.onExpandedTabLayoutChange = { [weak self] in
            self?.scheduleTabLayoutTransition()
        }
        tabSelectionListenerToken = mixer.pluginRegistry.addTabSelectionListener { [weak self, weak mixer] _ in
            guard let self, let mixer else { return }
            let layout = Self.currentTabLayout(for: mixer)
            self.presentation.selectExpandedTab(tabID: layout.tabID, preferredWidth: layout.bodyWidth, preferredHeight: layout.bodyHeight)
        }
    }

    var isExpandedOrPeeking: Bool { isShown && presentation.mode != .compact }

    func show() {
        installKeyboardHandling()
        installObservers()
        isShown = true
        transitionCoordinator.settle(at: presentation.mode)
        _ = applyWindowFrame(size: presentation.visibleSize, animated: false)
    }

    @discardableResult
    func revealForLaunch() -> Bool {
        guard resolvedVisibleScreen() != nil else { return false }
        if presentation.mode != .expanded {
            onWillExpand?()
            presentation.expand()
        } else {
            _ = applyWindowFrame(size: presentation.size(for: .expanded), animated: false)
        }
        window.ignoresMouseEvents = false
        chromeWindow.orderFrontRegardless()
        window.orderFrontRegardless()
        chromeWindow.order(.below, relativeTo: window.windowNumber)
        MixerSurfaceWindowKit.activateForInteraction(window)
        return true
    }

    func collapse() {
        focusDismissalTask?.cancel()
        focusDismissalTask = nil
        hasPendingTabLayoutSync = false
        guard presentation.mode != .compact else { return }
        presentation.collapse()
    }

    func invalidate() {
        frameAnimator.cancel(notifyIncomplete: true)
        focusDismissalTask?.cancel()
        focusDismissalTask = nil
        modeChangeRevision &+= 1
        tabLayoutScheduleRevision &+= 1
        tabTransitionRevision &+= 1
        hasPendingTabLayoutSync = false
        endTabTransitionSuspensionIfNeeded()
        if let token = tabSelectionListenerToken {
            mixer?.pluginRegistry.removeTabSelectionListener(token)
            tabSelectionListenerToken = nil
        }
        mixer?.pluginRegistry.isShowingSettings = false
        orderOutAndDeactivateSurfaces()
        isShown = false
        menuTracker.resetOnTeardown(visualRefreshCoordinator: visualRefreshCoordinator)
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        localKeyMonitor = nil
        notificationObservers.forEach { $0.0.removeObserver($0.1) }
        notificationObservers.removeAll()
        window.onPrimaryMouseDown = nil
        presentation.onModeChange = nil
        presentation.onExpandedTabLayoutChange = nil
        presentation.expandedTabLayoutProvider = nil
        onWillExpand = nil
    }

    private func handlePrimaryMouseDown() {
        MixerPerformanceTrace.primaryMouseDown(surface: "notch")
        focusDismissalTask?.cancel()
        focusDismissalTask = nil
        if MixerSurfaceFocusRecoveryPolicy.requiresRecovery(isApplicationActive: NSApp.isActive, isWindowKey: window.isKeyWindow) {
            MixerSurfaceWindowKit.activateForInteraction(window)
        }
        guard NotchIslandPrimaryClickPolicy.shouldExpand(mode: presentation.mode) else { return }
        onWillExpand?()
        mixer?.pluginRegistry.prepareForCompactExpand()
        presentation.expand()
    }

    private func installKeyboardHandling() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53, let self else { return event }
            let sinceMenu = self.menuTracker.lastEndedAt.map { ProcessInfo.processInfo.systemUptime - $0 }
            guard NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: self.presentation.mode == .expanded,
                eventBelongsToIsland: event.window === self.window,
                isMenuTracking: self.menuTracker.isTracking,
                timeSinceMenuEnded: sinceMenu
            ) else { return event }
            Task { @MainActor [weak self] in
                guard let self, self.presentation.mode == .expanded else { return }
                self.presentation.collapse()
            }
            return nil
        }
    }

    private func installObservers() {
        menuTracker.install(
            visualRefreshCoordinator: visualRefreshCoordinator,
            canAcceptMenu: { [weak self] in
                guard let self else { return false }
                return self.isShown && self.window.isVisible && self.presentation.mode == .expanded
            },
            onBegin: { [weak self] in
                self?.focusDismissalTask?.cancel()
                self?.focusDismissalTask = nil
            },
            onDidEndAndYield: { [weak self] in
                guard let self else { return }
                switch NativeMenuRecoveryPolicy.action(
                    isSurfaceVisible: self.window.isVisible,
                    acceptsInteraction: self.presentation.mode == .expanded,
                    isApplicationActive: NSApp.isActive
                ) {
                case .rekey: self.window.makeKey()
                case .dismiss: self.scheduleFocusDismissal()
                case .ignore: break
                }
            }
        )
        guard notificationObservers.isEmpty else { return }
        let defaultCenter = NotificationCenter.default
        let distCenter = DistributedNotificationCenter.default()
        let wsCenter = NSWorkspace.shared.notificationCenter

        let pairs: [(NotificationCenter, Notification.Name, @MainActor () -> Void)] = [
            (defaultCenter, NSApplication.didChangeScreenParametersNotification, { [weak self] in
                guard let self else { return }
                _ = self.applyWindowFrame(size: self.presentation.visibleSize, animated: false)
            }),
            (defaultCenter, NSApplication.didResignActiveNotification, { [weak self] in
                self?.scheduleFocusDismissal()
            }),
            (distCenter, Notification.Name("com.apple.screenIsLocked"), { [weak self] in
                guard let self else { return }
                self.isSessionLocked = true
                self.collapse()
                self.orderOutAndDeactivateSurfaces()
            }),
            (distCenter, Notification.Name("com.apple.screenIsUnlocked"), { [weak self] in
                guard let self else { return }
                self.isSessionLocked = false
                _ = self.applyWindowFrame(size: self.presentation.visibleSize, animated: false)
            })
        ]
        for (center, name, handler) in pairs {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler() }
            }
            notificationObservers.append((center, token))
        }
        let wsToken = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, let activatedPID else { return }
                if activatedPID == ProcessInfo.processInfo.processIdentifier {
                    self.focusDismissalTask?.cancel()
                    self.focusDismissalTask = nil
                } else {
                    self.scheduleFocusDismissal()
                }
            }
        }
        notificationObservers.append((wsCenter, wsToken))
    }

    private func presentationDidChange(to mode: NotchIslandPresentation.Mode) {
        if mode != .expanded { mixer?.pluginRegistry.isShowingSettings = false }
        tabLayoutScheduleRevision &+= 1
        tabTransitionRevision &+= 1
        hasPendingTabLayoutSync = false
        endTabTransitionSuspensionIfNeeded()

        guard isShown else { transitionCoordinator.settle(at: mode); return }
        guard let transition = transitionCoordinator.begin(to: mode) else { return }

        let transitionKind: NotchIslandMotionPolicy.TransitionKind = switch mode {
        case .expanded: .expand
        case .peek: .peek
        case .compact: .collapse
        }
        let signpost = MixerPerformanceTrace.beginSurfaceTransition(from: transition.from, to: transition.to)
        visualRefreshCoordinator.suspend(.surfaceTransition)
        _ = applyWindowFrame(size: presentation.size(for: mode), animated: true, transitionKind: transitionKind) { [weak self, visualRefreshCoordinator] completed in
            let accepted = self?.transitionCoordinator.complete(transition) ?? false
            visualRefreshCoordinator.resume(.surfaceTransition)
            MixerPerformanceTrace.endSurfaceTransition(signpost, completed: completed && accepted)
            guard accepted, let self else { return }
            let shouldSync = self.hasPendingTabLayoutSync && self.presentation.mode == .expanded
            self.hasPendingTabLayoutSync = false
            if shouldSync { self.performTabLayoutTransition() }
        }
    }

    private func schedulePresentationChange(to mode: NotchIslandPresentation.Mode) {
        modeChangeRevision &+= 1
        let revision = modeChangeRevision
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.modeChangeRevision == revision else { return }
                self.presentationDidChange(to: mode)
            }
        }
    }

    private func scheduleTabLayoutTransition() {
        tabLayoutScheduleRevision &+= 1
        let revision = tabLayoutScheduleRevision
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.tabLayoutScheduleRevision == revision else { return }
                self.performTabLayoutTransition()
            }
        }
    }

    private func performTabLayoutTransition() {
        guard isShown, presentation.mode == .expanded else {
            hasPendingTabLayoutSync = false
            return
        }
        if transitionCoordinator.phase.isTransitioning {
            hasPendingTabLayoutSync = true
            return
        }
        hasPendingTabLayoutSync = false

        tabTransitionRevision &+= 1
        let revision = tabTransitionRevision
        if !hasActiveTabTransitionSuspension {
            hasActiveTabTransitionSuspension = true
            visualRefreshCoordinator.suspend(.surfaceTransition)
        }

        let signpost = MixerPerformanceTrace.beginSurfaceTransition(from: .expanded, to: .expanded)
        _ = applyWindowFrame(size: presentation.visibleSize, animated: true, transitionKind: .tabMorph) { [weak self, visualRefreshCoordinator] completed in
            guard let self else {
                visualRefreshCoordinator.resume(.surfaceTransition)
                MixerPerformanceTrace.endSurfaceTransition(signpost, completed: false)
                return
            }
            guard self.tabTransitionRevision == revision else {
                MixerPerformanceTrace.endSurfaceTransition(signpost, completed: false)
                return
            }
            self.endTabTransitionSuspensionIfNeeded()
            MixerPerformanceTrace.endSurfaceTransition(signpost, completed: completed)
        }
    }

    private func endTabTransitionSuspensionIfNeeded() {
        guard hasActiveTabTransitionSuspension else { return }
        hasActiveTabTransitionSuspension = false
        visualRefreshCoordinator.resume(.surfaceTransition)
    }

    private static func currentTabLayout(for mixer: AppModel?) -> NotchIslandPresentation.ExpandedTabLayout {
        guard let mixer, let selected = mixer.pluginRegistry.selectedPlugin else {
            return NotchIslandPresentation.ExpandedTabLayout(
                tabID: AudioMixerPlugin.pluginID,
                bodyWidth: PluginPanelLayoutSpec.compactWidth,
                bodyHeight: AudioMixerPlugin.notchBodyHeight(channelCount: mixer?.visibleChannels.count ?? 0)
            )
        }
        let spec = selected.panelLayoutSpec
        return NotchIslandPresentation.ExpandedTabLayout(
            tabID: selected.id,
            bodyWidth: spec?.preferredWidth ?? PluginPanelLayoutSpec.compactWidth,
            bodyHeight: spec?.heightProvider() ?? 340
        )
    }

    private func scheduleFocusDismissal() {
        focusDismissalTask?.cancel()
        focusDismissalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: NotchIslandFocusDismissalPolicy.evaluationDelay)
            guard let self, !Task.isCancelled,
                  NotchIslandFocusDismissalPolicy.shouldCollapse(
                      isExpanded: self.presentation.mode == .expanded,
                      isMenuTracking: self.menuTracker.isTracking,
                      isApplicationActive: NSApp.isActive
                  ) else { return }
            self.presentation.collapse()
            self.focusDismissalTask = nil
        }
    }

    private func applyWindowFrame(
        size: CGSize,
        animated: Bool,
        transitionKind: NotchIslandMotionPolicy.TransitionKind = .expand,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) -> Bool {
        guard let screen = resolvedVisibleScreen() else {
            collapse()
            completion?(false)
            return false
        }
        window.ignoresMouseEvents = false
        let chromeTargetFrame = NotchIslandWindowPlacement.frame(
            notchCenterX: notchCenterResolver(screen),
            screenTop: screen.frame.maxY,
            windowSize: size
        )
        let contentTargetFrame = NotchIslandWindowPlacement.contentFrame(inside: chromeTargetFrame)

        if chromeWindow.frame != chromeTargetFrame || window.frame != contentTargetFrame {
            if NotchIslandMotionPolicy.shouldAnimate(
                requested: animated,
                contentWindowVisible: window.isVisible,
                chromeWindowVisible: chromeWindow.isVisible,
                reduceMotion: reduceMotionProvider()
            ) {
                let startChromeSize = chromeWindow.frame.size
                frameAnimator.start(
                    hostWindow: chromeWindow,
                    from: startChromeSize,
                    to: size,
                    duration: NotchIslandMotionPolicy.duration,
                    kind: transitionKind,
                    onStep: { [weak self] stepSize in
                        guard let self, let activeScreen = self.targetScreenProvider() else { return }
                        let stepChrome = NotchIslandWindowPlacement.frame(
                            notchCenterX: self.notchCenterResolver(activeScreen),
                            screenTop: activeScreen.frame.maxY,
                            windowSize: stepSize
                        )
                        let stepContent = NotchIslandWindowPlacement.contentFrame(inside: stepChrome)
                        self.commitPairedFrames(chromeFrame: stepChrome, contentFrame: stepContent, reorderChrome: false)
                    },
                    completion: { [weak self] completed in
                        if let self, self.isShown, self.window.isVisible, self.chromeWindow.isVisible {
                            self.chromeWindow.order(.below, relativeTo: self.window.windowNumber)
                        }
                        completion?(completed)
                    }
                )
            } else {
                frameAnimator.cancel(notifyIncomplete: true)
                commitPairedFrames(chromeFrame: chromeTargetFrame, contentFrame: contentTargetFrame, reorderChrome: true)
                completion?(true)
            }
        } else {
            frameAnimator.cancel(notifyIncomplete: true)
            (chromeWindow.contentView as? MixerChromeSilhouetteNSView)?.syncForCurrentBounds()
            completion?(true)
        }

        if isShown {
            chromeWindow.orderFrontRegardless()
            window.orderFrontRegardless()
            chromeWindow.order(.below, relativeTo: window.windowNumber)
            let isExpanded = presentation.mode == .expanded
            mixer?.pluginRegistry.setSurface(.notchExpanded, active: isExpanded)
            mixer?.pluginRegistry.setSurface(.notchCompact, active: !isExpanded)
        }
        return true
    }

    private func commitPairedFrames(chromeFrame: CGRect, contentFrame: CGRect, reorderChrome: Bool = false) {
        guard chromeWindow.frame != chromeFrame || window.frame != contentFrame else {
            if reorderChrome, isShown, window.isVisible, chromeWindow.isVisible {
                chromeWindow.order(.below, relativeTo: window.windowNumber)
            }
            return
        }

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let isShrinking = contentFrame.width < window.frame.width || contentFrame.height < window.frame.height
        if isShrinking {
            window.applyManagedFrame(contentFrame, display: false)
            chromeWindow.applyManagedFrame(chromeFrame, display: false)
            (chromeWindow.contentView as? MixerChromeSilhouetteNSView)?.syncForCurrentBounds()
        } else {
            chromeWindow.applyManagedFrame(chromeFrame, display: false)
            (chromeWindow.contentView as? MixerChromeSilhouetteNSView)?.syncForCurrentBounds()
            window.applyManagedFrame(contentFrame, display: false)
        }
        if reorderChrome, isShown, window.isVisible, chromeWindow.isVisible {
            chromeWindow.order(.below, relativeTo: window.windowNumber)
        }

        CATransaction.commit()
        NSAnimationContext.endGrouping()
    }

    private func resolvedVisibleScreen() -> NSScreen? {
        guard let screen = targetScreenProvider() else {
            orderOutAndDeactivateSurfaces()
            return nil
        }
        let geometry = geometryResolver(screen)
        presentation.updateGeometry(geometry)
        guard NotchIslandVisibility.shouldShow(geometry: geometry, isSessionLocked: isSessionLocked) else {
            orderOutAndDeactivateSurfaces()
            return nil
        }
        return screen
    }

    private func orderOutAndDeactivateSurfaces() {
        mixer?.pluginRegistry.setSurface(.notchExpanded, active: false)
        mixer?.pluginRegistry.setSurface(.notchCompact, active: false)
        window.orderOut(nil)
        chromeWindow.orderOut(nil)
    }
}
