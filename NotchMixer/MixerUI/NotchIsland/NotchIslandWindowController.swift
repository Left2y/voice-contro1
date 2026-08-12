import AppKit
import QuartzCore
import SwiftUI

/// The only notch window that receives input.
///
/// It is an opaque rectangle placed wholly inside the island silhouette, so
/// native controls never depend on per-pixel transparency for mouse routing.
final class NotchIslandWindow: NSWindow {
    var onPrimaryMouseDown: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            onPrimaryMouseDown?()
        }
        super.sendEvent(event)
    }
}

/// A purely visual, custom-shaped companion behind the interactive window.
///
/// It never participates in mouse routing. This is the same separation used
/// by the status-bar surface and prevents a transparent compositor layer from
/// ever sitting above a Slider or NSMenu.
final class NotchIslandChromeWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

enum NotchIslandPrimaryClickPolicy {
    static func shouldExpand(
        mode: NotchIslandPresentation.Mode
    ) -> Bool {
        mode == .compact || mode == .peek
    }
}

enum NotchIslandWindowPlacement {
    static func frame(
        notchCenterX: CGFloat,
        screenTop: CGFloat,
        windowSize: CGSize
    ) -> CGRect {
        // Borderless NSWindows are ultimately quantised to whole AppKit
        // points, even on a Retina display. Passing fractional origins lets
        // AppKit round the origin and width independently, which can move the
        // final window centre by 0.5 pt. Choose the width parity explicitly so
        // the integral window frame preserves the nearest physical half-point
        // centre.
        let center = alignedWindowCenter(notchCenterX)
        let width = enclosingWindowWidth(
            windowSize.width,
            centeredAt: center
        )
        let height = max(ceil(windowSize.height), 1)
        let top = screenTop.rounded()
        return CGRect(
            x: center - width / 2,
            y: top - height,
            width: width,
            height: height
        )
    }

    static func contentFrame(inside chromeFrame: CGRect) -> CGRect {
        let horizontalInset = NotchIslandShape.hostingHorizontalInset(
            for: chromeFrame.size
        )
        let availableWidth = max(
            chromeFrame.width - horizontalInset * 2,
            0
        )
        let width = containedWindowWidth(
            availableWidth,
            centeredAt: chromeFrame.midX
        )
        return CGRect(
            x: chromeFrame.midX - width / 2,
            y: chromeFrame.minY,
            width: width,
            height: chromeFrame.height
        )
    }

    private static func alignedWindowCenter(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    private static func enclosingWindowWidth(
        _ proposedWidth: CGFloat,
        centeredAt center: CGFloat
    ) -> CGFloat {
        var width = max(Int(ceil(proposedWidth)), 1)
        let requiredParity = centerParity(center)
        if width % 2 != requiredParity {
            width += 1
        }
        return CGFloat(width)
    }

    private static func containedWindowWidth(
        _ availableWidth: CGFloat,
        centeredAt center: CGFloat
    ) -> CGFloat {
        var width = max(Int(floor(availableWidth)), 0)
        let requiredParity = centerParity(center)
        if width % 2 != requiredParity {
            width -= 1
        }
        return CGFloat(max(width, 0))
    }

    private static func centerParity(_ center: CGFloat) -> Int {
        abs(Int((center * 2).rounded())) % 2
    }
}

enum NotchIslandEscapePolicy {
    /// AppKit ends menu tracking before the local key monitor receives the
    /// Escape key that dismissed the menu. Keep that same key from also
    /// collapsing the island.
    static let menuDismissalGrace: TimeInterval = 0.25

    static func shouldCollapse(
        isExpanded: Bool,
        eventBelongsToIsland: Bool,
        isMenuTracking: Bool,
        timeSinceMenuEnded: TimeInterval?
    ) -> Bool {
        guard isExpanded,
              eventBelongsToIsland,
              !isMenuTracking else {
            return false
        }
        guard let timeSinceMenuEnded else { return true }
        return timeSinceMenuEnded > menuDismissalGrace
    }
}

enum NotchIslandFocusDismissalPolicy {
    /// Gives an internal NSMenu enough time to enter tracking before a
    /// workspace activation notification is interpreted as a real app switch.
    static let evaluationDelay: Duration = .milliseconds(90)

    static func shouldCollapse(
        isExpanded: Bool,
        isMenuTracking: Bool,
        isApplicationActive: Bool
    ) -> Bool {
        isExpanded && !isMenuTracking && !isApplicationActive
    }
}

@MainActor
final class NotchIslandWindowController {
    let window: NotchIslandWindow
    let chromeWindow: NotchIslandChromeWindow
    let presentation: NotchIslandPresentation
    let transitionCoordinator =
        MixerSurfaceTransitionCoordinator()
    var onWillExpand: (() -> Void)?

    private let host: NotchIslandHostingView
    private let visualRefreshCoordinator:
        MixerVisualRefreshCoordinator
    private let targetScreenProvider: @MainActor () -> NSScreen?
    private let geometryResolver:
        @MainActor (NSScreen?) -> NotchScreenGeometry
    private let notchCenterResolver: @MainActor (NSScreen) -> CGFloat
    private let reduceMotionProvider: @MainActor () -> Bool
    private var localKeyMonitor: Any?
    private var screenChangeObserver: NSObjectProtocol?
    private var sessionLockedObserver: NSObjectProtocol?
    private var sessionUnlockedObserver: NSObjectProtocol?
    private var workspaceActivationObserver: NSObjectProtocol?
    private var menuBeginTrackingObserver: NSObjectProtocol?
    private var menuEndTrackingObserver: NSObjectProtocol?
    private var focusDismissalTask: Task<Void, Never>?
    private var modeChangeTask: Task<Void, Never>?
    private var isSessionLocked = false
    private var isMenuTracking = false
    private var lastMenuTrackingEndedAt: TimeInterval?
    private var isShown = false
    private let frameAnimator = NotchIslandFrameAnimator()

    var isFrameTransitionRunning: Bool {
        frameAnimator.isAnimating
    }

    init(
        mixer: AppModel,
        targetScreenProvider: @escaping @MainActor () -> NSScreen? = {
            NotchDisplaySelector.targetScreen()
        },
        geometryResolver:
            @escaping @MainActor (NSScreen?) -> NotchScreenGeometry = {
                NotchScreenGeometry.detect(on: $0)
            },
        notchCenterResolver:
            @escaping @MainActor (NSScreen) -> CGFloat = {
                NotchDisplayAnchor.horizontalCenter(on: $0)
            },
        reduceMotionProvider:
            @escaping @MainActor () -> Bool = {
                NSWorkspace.shared
                    .accessibilityDisplayShouldReduceMotion
            }
    ) {
        visualRefreshCoordinator =
            mixer.visualRefreshCoordinator
        self.targetScreenProvider = targetScreenProvider
        self.geometryResolver = geometryResolver
        self.notchCenterResolver = notchCenterResolver
        self.reduceMotionProvider = reduceMotionProvider

        let screen = targetScreenProvider()
        presentation = NotchIslandPresentation(
            geometry: geometryResolver(screen)
        )

        let initialChromeFrame = CGRect(
            origin: .zero,
            size: presentation.visibleSize
        )
        let initialContentSize = NotchIslandWindowPlacement
            .contentFrame(inside: initialChromeFrame)
            .size
        window = NotchIslandWindow(
            contentRect: NSRect(origin: .zero, size: initialContentSize),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        chromeWindow = NotchIslandChromeWindow(
            contentRect: initialChromeFrame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.level = .popUpMenu
        window.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .fullScreenAuxiliary,
            .ignoresCycle
        ]
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = false

        chromeWindow.isOpaque = false
        chromeWindow.backgroundColor = .clear
        chromeWindow.hasShadow = false
        chromeWindow.level = window.level
        chromeWindow.collectionBehavior = window.collectionBehavior
        chromeWindow.isMovable = false
        chromeWindow.isReleasedWhenClosed = false
        chromeWindow.hidesOnDeactivate = false
        chromeWindow.animationBehavior = .none
        chromeWindow.ignoresMouseEvents = true
        chromeWindow.contentView = NotchIslandChromeNSView()

        host = NotchIslandHostingView(
            rootView: NotchIslandView(mixer: mixer, presentation: presentation),
            presentation: presentation
        )
        // Do not install NSHostingView as NSWindow's root content view.
        // Its fitting size changes immediately when compact/peek/expanded
        // SwiftUI content changes and AppKit can then resize a borderless
        // window before our paired chrome/content frame transition begins.
        // A plain AppKit container has no intrinsic size, so window geometry
        // remains exclusively owned by `applyWindowFrame`.
        let contentContainer = NSView(
            frame: NSRect(origin: .zero, size: initialContentSize)
        )
        contentContainer.autoresizesSubviews = true
        host.autoresizingMask = [.width, .height]
        host.frame = contentContainer.bounds
        contentContainer.addSubview(host)
        window.contentView = contentContainer
        window.onPrimaryMouseDown = { [weak self] in
            guard let self else { return }
            MixerPerformanceTrace.primaryMouseDown(
                surface: "notch"
            )

            self.focusDismissalTask?.cancel()
            self.focusDismissalTask = nil
            if MixerSurfaceFocusRecoveryPolicy.requiresRecovery(
                isApplicationActive: NSApp.isActive,
                isWindowKey: self.window.isKeyWindow
            ) {
                // A visible accessory window can lose key status to an
                // internal NSMenu or another app without being ordered out.
                // Recover before `super.sendEvent` dispatches this same
                // mouse-down so it remains the control click, not a
                // focus-only click.
                self.activateWindowForInteraction()
            }

            // Expanded controls must receive their original mouse-down without
            // repeatedly re-keying an already active window in front of
            // `super.sendEvent`. Compact/peek clicks additionally change the
            // surface underneath this same mouse-down.
            guard NotchIslandPrimaryClickPolicy.shouldExpand(
                mode: self.presentation.mode
            ) else {
                return
            }
            // A status-bar panel can still be inside its short opening/key-loss
            // grace period. Dismiss it explicitly before this window becomes
            // key instead of relying on a resign-key callback to arbitrate two
            // simultaneous input surfaces.
            self.onWillExpand?()
            self.presentation.expand()
        }

        presentation.onModeChange = { [weak self] mode in
            // Let the original compact/peek mouse-down finish dispatching
            // against the view that received it. Geometry starts on the next
            // main-loop turn, while still well before mouse-up, and uses the
            // explicit target mode rather than reading an old @Published value.
            self?.schedulePresentationChange(to: mode)
        }
    }

    func show() {
        installKeyboardHandling()
        observeMenuTracking()
        observeScreenChanges()
        observeSessionState()
        observeFocusChanges()
        isShown = true
        transitionCoordinator.settle(
            at: presentation.mode
        )
        _ = applyWindowFrame(
            size: presentation.visibleSize,
            animated: false
        )
    }

    @discardableResult
    func revealForLaunch() -> Bool {
        guard updateTargetGeometryAndVisibility() else { return false }

        if presentation.mode != .expanded {
            onWillExpand?()
            presentation.expand()
        } else {
            _ = applyWindowFrame(
                size: presentation.size(for: .expanded),
                animated: false
            )
        }
        window.ignoresMouseEvents = false
        chromeWindow.orderFrontRegardless()
        window.orderFrontRegardless()
        activateWindowForInteraction()
        return true
    }

    func collapse() {
        focusDismissalTask?.cancel()
        focusDismissalTask = nil
        guard presentation.mode != .compact else { return }
        presentation.collapse()
    }

    func invalidate() {
        frameAnimator.cancel()
        focusDismissalTask?.cancel()
        focusDismissalTask = nil
        modeChangeTask?.cancel()
        modeChangeTask = nil
        if isMenuTracking {
            visualRefreshCoordinator.resume(
                .nativeMenuTracking
            )
            isMenuTracking = false
        }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        localKeyMonitor = nil
        window.onPrimaryMouseDown = nil
        presentation.onModeChange = nil
        onWillExpand = nil

        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = sessionLockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        if let observer = sessionUnlockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        if let observer = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let observer = menuBeginTrackingObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = menuEndTrackingObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        screenChangeObserver = nil
        sessionLockedObserver = nil
        sessionUnlockedObserver = nil
        workspaceActivationObserver = nil
        menuBeginTrackingObserver = nil
        menuEndTrackingObserver = nil

        window.orderOut(nil)
        chromeWindow.orderOut(nil)
    }

    private func installKeyboardHandling() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown]
        ) { [weak self] event in
            guard event.keyCode == 53, let self else {
                return event
            }
            let timeSinceMenuEnded = self.lastMenuTrackingEndedAt.map {
                ProcessInfo.processInfo.systemUptime - $0
            }
            guard NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: self.presentation.mode == .expanded,
                eventBelongsToIsland: event.window === self.window,
                isMenuTracking: self.isMenuTracking,
                timeSinceMenuEnded: timeSinceMenuEnded
            ) else {
                return event
            }
            Task { @MainActor in
                guard self.presentation.mode == .expanded else { return }
                self.presentation.collapse()
            }
            return nil
        }
    }

    private func presentationDidChange(
        to mode: NotchIslandPresentation.Mode
    ) {
        guard isShown else {
            transitionCoordinator.settle(at: mode)
            return
        }
        guard let transition =
            transitionCoordinator.begin(to: mode) else {
            return
        }

        let signpost = MixerPerformanceTrace
            .beginSurfaceTransition(
                from: transition.from,
                to: transition.to
            )
        visualRefreshCoordinator.suspend(
            .surfaceTransition
        )
        _ = applyWindowFrame(
            size: presentation.size(for: mode),
            animated: true
        ) { [weak self, visualRefreshCoordinator] completed in
            let accepted = self?.transitionCoordinator
                .complete(transition) ?? false
            visualRefreshCoordinator.resume(
                .surfaceTransition
            )
            MixerPerformanceTrace.endSurfaceTransition(
                signpost,
                completed: completed && accepted
            )
        }
    }

    private func schedulePresentationChange(
        to mode: NotchIslandPresentation.Mode
    ) {
        modeChangeTask?.cancel()
        modeChangeTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.modeChangeTask = nil
            self.presentationDidChange(to: mode)
        }
    }

    private func activateWindowForInteraction() {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if !window.isKeyWindow {
            window.makeKey()
        }
    }

    private func observeMenuTracking() {
        guard menuBeginTrackingObserver == nil,
              menuEndTrackingObserver == nil else {
            return
        }
        menuBeginTrackingObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isMenuTracking else {
                    return
                }
                self.focusDismissalTask?.cancel()
                self.focusDismissalTask = nil
                self.isMenuTracking = true
                self.lastMenuTrackingEndedAt = nil
                self.visualRefreshCoordinator.suspend(
                    .nativeMenuTracking
                )
                MixerPerformanceTrace.nativeMenuTracking(
                    isTracking: true
                )
            }
        }
        menuEndTrackingObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isMenuTracking else {
                    return
                }
                self.isMenuTracking = false
                self.lastMenuTrackingEndedAt =
                    ProcessInfo.processInfo.systemUptime
                self.visualRefreshCoordinator.resume(
                    .nativeMenuTracking
                )
                MixerPerformanceTrace.nativeMenuTracking(
                    isTracking: false
                )
                await Task.yield()
                switch NativeMenuRecoveryPolicy.action(
                    isSurfaceVisible: self.window.isVisible,
                    acceptsInteraction:
                        self.presentation.mode == .expanded,
                    isApplicationActive: NSApp.isActive
                ) {
                case .rekey:
                    // Native menus temporarily take key status away from their
                    // parent. Restore the notch input window explicitly so the
                    // next slider or device click is not a focus-only click.
                    self.window.makeKey()
                case .dismiss:
                    self.scheduleFocusDismissal()
                case .ignore:
                    break
                }
            }
        }
    }

    private func observeScreenChanges() {
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                _ = self.applyWindowFrame(
                    size: self.presentation.visibleSize,
                    animated: false
                )
            }
        }
    }

    private func observeSessionState() {
        let center = DistributedNotificationCenter.default()
        sessionLockedObserver = center.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isSessionLocked = true
                self?.window.orderOut(nil)
                self?.chromeWindow.orderOut(nil)
            }
        }
        sessionUnlockedObserver = center.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSessionLocked = false
                _ = self.applyWindowFrame(
                    size: self.presentation.visibleSize,
                    animated: false
                )
            }
        }
    }

    /// Keep the mixer open while it is being adjusted, then get it out of the
    /// way as soon as the user returns to another application.
    private func observeFocusChanges() {
        guard workspaceActivationObserver == nil else { return }
        workspaceActivationObserver =
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let application = notification.userInfo?[
                    NSWorkspace.applicationUserInfoKey
                ] as? NSRunningApplication,
                let self else {
                    return
                }

                Task { @MainActor in
                    if application.processIdentifier
                        == ProcessInfo.processInfo.processIdentifier {
                        self.focusDismissalTask?.cancel()
                        self.focusDismissalTask = nil
                        return
                    }
                    self.scheduleFocusDismissal()
                }
            }
    }

    private func scheduleFocusDismissal() {
        focusDismissalTask?.cancel()
        focusDismissalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                for: NotchIslandFocusDismissalPolicy.evaluationDelay
            )
            guard let self,
                  !Task.isCancelled,
                  NotchIslandFocusDismissalPolicy.shouldCollapse(
                    isExpanded: self.presentation.mode == .expanded,
                    isMenuTracking: self.isMenuTracking,
                    isApplicationActive: NSApp.isActive
                  ) else {
                return
            }
            self.presentation.collapse()
            self.focusDismissalTask = nil
        }
    }

    private func applyWindowFrame(
        size: CGSize,
        animated: Bool,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) -> Bool {
        guard let screen = targetScreenProvider() else {
            frameAnimator.cancel()
            window.orderOut(nil)
            chromeWindow.orderOut(nil)
            completion?(false)
            return false
        }
        let geometry = geometryResolver(screen)
        presentation.updateGeometry(geometry)
        guard NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        ) else {
            frameAnimator.cancel()
            window.orderOut(nil)
            chromeWindow.orderOut(nil)
            completion?(false)
            return false
        }
        window.ignoresMouseEvents = false

        let screenFrame = screen.frame
        let chromeTargetFrame = NotchIslandWindowPlacement.frame(
            notchCenterX: notchCenterResolver(screen),
            screenTop: screenFrame.maxY,
            windowSize: size
        )
        let contentTargetFrame = NotchIslandWindowPlacement.contentFrame(
            inside: chromeTargetFrame
        )
        if chromeWindow.frame != chromeTargetFrame
            || window.frame != contentTargetFrame {
            let shouldAnimate =
                NotchIslandMotionPolicy.shouldAnimate(
                    requested: animated,
                    contentWindowVisible: window.isVisible,
                    chromeWindowVisible: chromeWindow.isVisible,
                    reduceMotion: reduceMotionProvider()
                )
            if shouldAnimate {
                frameAnimator.animate(
                    chromeWindow: chromeWindow,
                    contentWindow: window,
                    to: chromeTargetFrame,
                    duration: NotchIslandMotionPolicy.duration,
                    completion: completion
                )
            } else {
                frameAnimator.cancel()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    chromeWindow.setFrame(
                        chromeTargetFrame,
                        display: true
                    )
                    window.setFrame(
                        contentTargetFrame,
                        display: true
                    )
                }
                completion?(true)
            }
        } else {
            completion?(true)
        }
        if isShown {
            chromeWindow.orderFrontRegardless()
            window.orderFrontRegardless()
        }
        return true
    }

    private func updateTargetGeometryAndVisibility() -> Bool {
        guard let screen = targetScreenProvider() else {
            window.orderOut(nil)
            chromeWindow.orderOut(nil)
            return false
        }
        let geometry = geometryResolver(screen)
        presentation.updateGeometry(geometry)
        let shouldShow = NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        )
        if !shouldShow {
            window.orderOut(nil)
            chromeWindow.orderOut(nil)
        }
        return shouldShow
    }
}
