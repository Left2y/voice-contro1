import AppKit
import Combine
import SwiftUI

/// The island owns one stable, real content window. Mouse routing is handled
/// by `ignoresMouseEvents` plus the hosting view's precise hit test; no second
/// transparent window sits above the controls.
final class NotchIslandWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum NotchIslandPointerRouting {
    static func surfaceRect(
        containerSize: CGSize,
        surfaceSize: CGSize
    ) -> CGRect {
        CGRect(
            x: (containerSize.width - surfaceSize.width) / 2,
            y: containerSize.height - surfaceSize.height,
            width: surfaceSize.width,
            height: surfaceSize.height
        )
    }

    static func contains(
        _ point: CGPoint,
        containerSize: CGSize,
        surfaceSize: CGSize
    ) -> Bool {
        guard containerSize.width > 0,
              containerSize.height > 0,
              surfaceSize.width > 0,
              surfaceSize.height > 0,
              surfaceSize.width <= containerSize.width,
              surfaceSize.height <= containerSize.height else {
            return false
        }
        return surfaceRect(
            containerSize: containerSize,
            surfaceSize: surfaceSize
        )
        .contains(point)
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

@MainActor
final class NotchIslandWindowController {
    let window: NotchIslandWindow
    let presentation: NotchIslandPresentation

    private let host: NotchIslandHostingView
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var trackingTimer: Timer?
    private var screenChangeObserver: NSObjectProtocol?
    private var sessionLockedObserver: NSObjectProtocol?
    private var sessionUnlockedObserver: NSObjectProtocol?
    private var workspaceActivationObserver: NSObjectProtocol?
    private var menuBeginTrackingObserver: NSObjectProtocol?
    private var menuEndTrackingObserver: NSObjectProtocol?
    private var subscriptions: Set<AnyCancellable> = []
    private var isSessionLocked = false
    private var isMenuTracking = false
    private var lastMenuTrackingEndedAt: TimeInterval?
    private var hasSeenMouseEvent = false
    private var isMouseInsideIsland = false
    private var isShown = false

    init(mixer: AppModel) {
        let screen = NotchDisplaySelector.targetScreen()
        presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry.detect(on: screen)
        )

        window = NotchIslandWindow(
            contentRect: NSRect(origin: .zero, size: presentation.windowSize),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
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
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = true

        host = NotchIslandHostingView(
            rootView: NotchIslandView(mixer: mixer, presentation: presentation),
            presentation: presentation
        )
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        presentation.$mode
            .combineLatest(presentation.$channelCount)
            .sink { [weak self] _, _ in
                // @Published emits during willSet. Defer one main-loop turn
                // so visibleSize reads the committed mode/channel count
                // instead of routing against the previous surface.
                Task { @MainActor in
                    self?.presentationDidChange()
                }
            }
            .store(in: &subscriptions)
    }

    func show() {
        installKeyboardHandling()
        observeMenuTracking()
        observeScreenChanges()
        observeSessionState()
        observeFocusChanges()
        isShown = true
        repositionForCurrentScreen()
        window.orderFrontRegardless()
        installMouseTracking()
        updateMouseEventsBasedOnCursor()
    }

    func revealForLaunch() {
        repositionForCurrentScreen()
        guard NotchIslandVisibility.shouldShow(
            geometry: presentation.geometry,
            isSessionLocked: isSessionLocked
        ) else {
            return
        }

        presentation.expand()
        window.ignoresMouseEvents = false
        window.orderFrontRegardless()
        activateWindowForInteraction()
    }

    func invalidate() {
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localMouseMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalMouseMonitor { NSEvent.removeMonitor(monitor) }
        localKeyMonitor = nil
        localMouseMonitor = nil
        globalMouseMonitor = nil
        trackingTimer?.invalidate()
        trackingTimer = nil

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

        subscriptions.removeAll()
        window.orderOut(nil)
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

    private func installMouseTracking() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else {
            return
        }

        window.ignoresMouseEvents = true
        let handler: (NSEvent) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.hasSeenMouseEvent = true
                self.invalidateTrackingTimerIfReady()
                self.updateMouseEventsBasedOnCursor()
            }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved],
            handler: handler
        )
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved]
        ) { event in
            handler(event)
            return event
        }

        // Agent Island uses the same short-lived safety net: if the cursor is
        // already over the notch when the app launches, no mouseMoved event
        // exists to enable the real window. Stop polling after real movement.
        trackingTimer = Timer.scheduledTimer(
            withTimeInterval: 0.1,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateMouseEventsBasedOnCursor()
            }
        }
    }

    private func invalidateTrackingTimerIfReady() {
        guard hasSeenMouseEvent, let trackingTimer else { return }
        trackingTimer.invalidate()
        self.trackingTimer = nil
    }

    /// This is the Agent Island routing model, adapted for mixer controls:
    ///
    /// 1. one fixed real window owns all SwiftUI content;
    /// 2. global and local mouse movement toggles the entire window between
    ///    interactive and click-through;
    /// 3. `NotchIslandHostingView.hitTest` rejects the transparent area and
    ///    `acceptsFirstMouse` delivers the first click to the actual control.
    private func updateMouseEventsBasedOnCursor() {
        guard isShown,
              !isSessionLocked,
              NotchIslandVisibility.shouldShow(
                geometry: presentation.geometry,
                isSessionLocked: isSessionLocked
              ) else {
            window.ignoresMouseEvents = true
            if isMouseInsideIsland {
                isMouseInsideIsland = false
                presentation.hoverChanged(false)
            }
            return
        }

        let cursor = NSEvent.mouseLocation
        let frame = window.frame
        let local = CGPoint(
            x: cursor.x - frame.minX,
            y: cursor.y - frame.minY
        )
        let inside = NotchIslandPointerRouting.contains(
            local,
            containerSize: frame.size,
            surfaceSize: presentation.visibleSize
        )

        if window.ignoresMouseEvents == inside {
            window.ignoresMouseEvents = !inside
        }

        guard inside != isMouseInsideIsland else { return }
        isMouseInsideIsland = inside
        presentation.hoverChanged(inside)
        if inside {
            activateWindowForInteraction()
        }
    }

    private func presentationDidChange() {
        guard isShown else { return }
        repositionForCurrentScreen()
        updateMouseEventsBasedOnCursor()
    }

    private func activateWindowForInteraction() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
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
                self?.isMenuTracking = true
                self?.lastMenuTrackingEndedAt = nil
            }
        }
        menuEndTrackingObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isMenuTracking = false
                self?.lastMenuTrackingEndedAt =
                    ProcessInfo.processInfo.systemUptime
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
                self?.repositionForCurrentScreen()
                self?.updateMouseEventsBasedOnCursor()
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
                self?.window.ignoresMouseEvents = true
                self?.window.orderOut(nil)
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
                self.repositionForCurrentScreen()
                self.window.orderFrontRegardless()
                self.updateMouseEventsBasedOnCursor()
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
                application.processIdentifier
                    != ProcessInfo.processInfo.processIdentifier else {
                    return
                }

                Task { @MainActor in
                    guard let self,
                          self.presentation.mode == .expanded else {
                        return
                    }
                    self.presentation.collapse()
                }
            }
    }

    private func repositionForCurrentScreen() {
        guard let screen = NotchDisplaySelector.targetScreen() else {
            window.orderOut(nil)
            return
        }
        let geometry = NotchScreenGeometry.detect(on: screen)
        presentation.updateGeometry(geometry)
        guard NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        ) else {
            window.orderOut(nil)
            return
        }

        let size = presentation.windowSize
        let screenFrame = screen.frame
        let targetFrame = NSRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        if window.frame != targetFrame {
            window.setFrame(targetFrame, display: true)
        }
        if isShown {
            window.orderFrontRegardless()
        }
    }
}
