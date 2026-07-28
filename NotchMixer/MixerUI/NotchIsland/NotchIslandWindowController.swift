import AppKit
import Combine
import SwiftUI

final class NotchIslandWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum NotchIslandMouseEventPolicy {
    static func ignoresMouseEvents(
        mode: NotchIslandPresentation.Mode,
        isCursorInside: Bool,
        isPointerGestureActive: Bool = false
    ) -> Bool {
        _ = mode
        return !isCursorInside && !isPointerGestureActive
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
    let window: NSWindow
    let presentation: NotchIslandPresentation

    private let host: NotchIslandHostingView
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var mouseTrackingTimer: Timer?
    private var wasCursorInside: Bool?
    private var screenChangeObserver: NSObjectProtocol?
    private var sessionLockedObserver: NSObjectProtocol?
    private var sessionUnlockedObserver: NSObjectProtocol?
    private var workspaceActivationObserver: NSObjectProtocol?
    private var menuBeginTrackingObserver: NSObjectProtocol?
    private var menuEndTrackingObserver: NSObjectProtocol?
    private var subscriptions: Set<AnyCancellable> = []
    private var isSessionLocked = false
    private var isPointerGestureActive = false
    private var isMenuTracking = false
    private var lastMenuTrackingEndedAt: TimeInterval?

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

        host = NotchIslandHostingView(
            rootView: NotchIslandView(mixer: mixer, presentation: presentation),
            presentation: presentation
        )
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        presentation.$mode
            .combineLatest(presentation.$channelCount)
            .sink { [weak self] mode, _ in
                self?.applyMouseEventPolicy(for: mode)
            }
            .store(in: &subscriptions)
    }

    func show() {
        installKeyboardHandling()
        observeMenuTracking()
        installMouseTracking()
        observeScreenChanges()
        observeSessionState()
        observeFocusChanges()
        repositionForCurrentScreen()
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
        window.orderFrontRegardless()
        window.makeKey()
        applyMouseEventPolicy(for: .expanded)
    }

    func invalidate() {
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localMouseMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = globalMouseMonitor { NSEvent.removeMonitor(monitor) }
        localKeyMonitor = nil
        localMouseMonitor = nil
        globalMouseMonitor = nil
        mouseTrackingTimer?.invalidate()
        mouseTrackingTimer = nil

        if let observer = screenChangeObserver { NotificationCenter.default.removeObserver(observer) }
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
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            // Let an open menu/popover consume Escape first. Only collapse
            // when the key event belongs to the island window itself.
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
                self?.lastMenuTrackingEndedAt = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    /// The fixed canvas is deliberately much larger than the compact island.
    /// Ignore mouse events everywhere except the visible silhouette so the
    /// transparent area never steals clicks from apps underneath it.
    private func installMouseTracking() {
        guard localMouseMonitor == nil, globalMouseMonitor == nil else { return }
        window.ignoresMouseEvents = true

        let handler: (NSEvent) -> Void = { [weak self] event in
            let cursor = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self else { return }
                let isInside = self.isCursorInsideSurface(at: cursor)
                switch event.type {
                case .leftMouseDown:
                    if self.presentation.mode == .expanded {
                        if isInside {
                            self.isPointerGestureActive = true
                            self.activateWindowForInteraction()
                        }
                    } else if isInside {
                        self.expandIfCursorIsInsideIsland(at: cursor)
                    }
                case .leftMouseUp:
                    self.isPointerGestureActive = false
                default:
                    break
                }
                self.updateMouseEventsBasedOnCursor(at: cursor)
            }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp],
            handler: handler
        )
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { event in
            handler(event)
            return event
        }

        // Global mouse-move monitors are not guaranteed to deliver every event
        // without Input Monitoring permission. Keep a lightweight poll alive
        // so the fixed transparent window always becomes interactive before a
        // normal click, including when the pointer was already over the notch.
        let timer = Timer(
            timeInterval: 1.0 / 60.0,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateMouseEventsBasedOnCursor()
            }
        }
        timer.tolerance = 0.006
        RunLoop.main.add(timer, forMode: .common)
        mouseTrackingTimer = timer
    }

    private func updateMouseEventsBasedOnCursor(
        at cursor: CGPoint = NSEvent.mouseLocation
    ) {
        guard window.isVisible else { return }

        let isInside = isCursorInsideSurface(at: cursor)
        let shouldIgnoreMouseEvents = NotchIslandMouseEventPolicy
            .ignoresMouseEvents(
                mode: presentation.mode,
                isCursorInside: isInside,
                isPointerGestureActive: isPointerGestureActive
            )

        if window.ignoresMouseEvents != shouldIgnoreMouseEvents {
            window.ignoresMouseEvents = shouldIgnoreMouseEvents
        }
        if presentation.mode == .expanded {
            if wasCursorInside != isInside {
                wasCursorInside = isInside
            }
            return
        }

        if wasCursorInside != isInside {
            wasCursorInside = isInside
            presentation.hoverChanged(isInside)
        }
    }

    /// Expanded mode is a real interactive window state, not a side effect of
    /// cursor polling. Apply it synchronously with the presentation change so
    /// the first trackpad click after expansion cannot pass through the panel.
    private func applyMouseEventPolicy(
        for mode: NotchIslandPresentation.Mode
    ) {
        if mode == .expanded {
            window.orderFrontRegardless()
        }
        updateMouseEventsBasedOnCursor()
    }

    private func activateWindowForInteraction() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
    }

    private func isCursorInsideSurface(at cursor: CGPoint) -> Bool {
        let frame = window.frame
        let topLeftPoint = CGPoint(
            x: cursor.x - frame.minX,
            y: frame.maxY - cursor.y
        )
        let surfaceSize = presentation.visibleSize
        return NotchIslandHitRegion.contains(
            topLeftPoint,
            containerSize: frame.size,
            surfaceSize: surfaceSize
        )
    }

    /// A global mouse-down may arrive before the transparent window has
    /// switched out of click-through mode. Treat a click on the visible
    /// compact/peek island as an explicit expand request so the first click is
    /// never lost. Normal interactive controls remain untouched once expanded.
    private func expandIfCursorIsInsideIsland(at cursor: CGPoint) {
        guard presentation.mode != .expanded else { return }

        guard isCursorInsideSurface(at: cursor) else { return }

        window.ignoresMouseEvents = false
        presentation.expand()
        window.orderFrontRegardless()
        activateWindowForInteraction()
        wasCursorInside = true
    }

    private func observeScreenChanges() {
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.repositionForCurrentScreen()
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
            }
        }
    }

    /// Keep the mixer open while it is being adjusted, then get it out of the
    /// way as soon as the user returns to another application.
    private func observeFocusChanges() {
        guard workspaceActivationObserver == nil else { return }

        // Do not collapse merely because the panel temporarily resigns key
        // status: SwiftUI menus and popovers do that while the user is still
        // operating inside Notch Mixer. Collapse only when another app truly
        // becomes active.
        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[
                NSWorkspace.applicationUserInfoKey
            ] as? NSRunningApplication,
            application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                return
            }

            Task { @MainActor in
                self?.collapseAfterExternalFocusChange()
            }
        }
    }

    private func collapseAfterExternalFocusChange() {
        guard presentation.mode == .expanded else { return }
        presentation.collapse()
    }

    private func repositionForCurrentScreen() {
        guard let screen = NotchDisplaySelector.targetScreen() else {
            window.orderOut(nil)
            return
        }
        let geometry = NotchScreenGeometry.detect(on: screen)
        presentation.updateGeometry(geometry)
        updateWindowFrame(on: screen)
        if NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        ) {
            window.orderFrontRegardless()
            updateMouseEventsBasedOnCursor()
        } else {
            window.orderOut(nil)
        }
    }

    private func updateWindowFrame(on screen: NSScreen) {
        let size = presentation.windowSize
        let screenFrame = screen.frame
        let targetFrame = NSRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        guard window.frame != targetFrame else { return }
        window.setFrame(targetFrame, display: true)
    }
}
