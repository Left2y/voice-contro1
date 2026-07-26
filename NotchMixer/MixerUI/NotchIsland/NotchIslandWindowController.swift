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
        isCursorInside: Bool
    ) -> Bool {
        mode == .expanded ? false : !isCursorInside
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
    private var windowResignKeyObserver: NSObjectProtocol?
    private var workspaceActivationObserver: NSObjectProtocol?
    private var subscriptions: Set<AnyCancellable> = []
    private var isSessionLocked = false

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
        installMouseTracking()
        observeScreenChanges()
        observeSessionState()
        observeFocusChanges()
        repositionForCurrentScreen()
        NSApp.activate(ignoringOtherApps: true)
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
        if let observer = windowResignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        screenChangeObserver = nil
        sessionLockedObserver = nil
        sessionUnlockedObserver = nil
        windowResignKeyObserver = nil
        workspaceActivationObserver = nil

        subscriptions.removeAll()
        window.orderOut(nil)
    }

    private func installKeyboardHandling() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            Task { @MainActor in
                guard let self, self.presentation.mode == .expanded else { return }
                self.presentation.collapse()
            }
            return nil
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
                self.updateMouseEventsBasedOnCursor(at: cursor)
                if event.type == .leftMouseDown {
                    if self.presentation.mode == .expanded {
                        self.collapseIfCursorIsInsideCloseControl(at: cursor)
                    } else {
                        self.expandIfCursorIsInsideIsland(at: cursor)
                    }
                }
            }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown],
            handler: handler
        )
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown]
        ) { event in
            handler(event)
            return event
        }

        // Global mouse-move monitors are not guaranteed to deliver every event
        // without Input Monitoring permission. Keep a lightweight poll alive
        // so the fixed transparent window always becomes interactive before a
        // normal click, including when the pointer was already over the notch.
        let timer = Timer(
            timeInterval: 0.1,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateMouseEventsBasedOnCursor()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseTrackingTimer = timer
    }

    private func updateMouseEventsBasedOnCursor(
        at cursor: CGPoint = NSEvent.mouseLocation
    ) {
        guard window.isVisible else { return }

        let frame = window.frame
        let topLeftPoint = CGPoint(
            x: cursor.x - frame.minX,
            y: frame.maxY - cursor.y
        )
        let isInside = visibleSurfaceBounds(
            in: frame.size
        ).contains(topLeftPoint)
        let shouldIgnoreMouseEvents = NotchIslandMouseEventPolicy
            .ignoresMouseEvents(
                mode: presentation.mode,
                isCursorInside: isInside
            )

        if window.ignoresMouseEvents != shouldIgnoreMouseEvents {
            window.ignoresMouseEvents = shouldIgnoreMouseEvents
        }
        if presentation.mode == .expanded {
            if wasCursorInside != isInside {
                wasCursorInside = isInside
                if isInside {
                    activateWindowForInteraction()
                }
            }
            return
        }

        if wasCursorInside != isInside {
            wasCursorInside = isInside
            if isInside {
                activateWindowForInteraction()
            }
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
            window.ignoresMouseEvents = false
            window.orderFrontRegardless()
            activateWindowForInteraction()
            wasCursorInside = true
            return
        }

        updateMouseEventsBasedOnCursor()
    }

    private func activateWindowForInteraction() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
    }

    private func visibleSurfaceBounds(in containerSize: CGSize) -> CGRect {
        let surfaceSize = presentation.visibleSize
        return CGRect(
            x: (containerSize.width - surfaceSize.width) / 2,
            y: 0,
            width: surfaceSize.width,
            height: surfaceSize.height
        )
    }

    /// A global mouse-down may arrive before the transparent window has
    /// switched out of click-through mode. Treat a click on the visible
    /// compact/peek island as an explicit expand request so the first click is
    /// never lost. Normal interactive controls remain untouched once expanded.
    private func expandIfCursorIsInsideIsland(at cursor: CGPoint) {
        guard presentation.mode != .expanded else { return }

        let frame = window.frame
        let topLeftPoint = CGPoint(
            x: cursor.x - frame.minX,
            y: frame.maxY - cursor.y
        )
        guard visibleSurfaceBounds(
            in: frame.size
        ).contains(topLeftPoint) else {
            return
        }

        window.ignoresMouseEvents = false
        presentation.expand()
        applyMouseEventPolicy(for: .expanded)
    }

    /// The fixed transparent window can become click-through between a mouse
    /// down and mouse up. Collapse from the top-right control on mouse down so
    /// that transition cannot swallow the release event.
    private func collapseIfCursorIsInsideCloseControl(at cursor: CGPoint) {
        guard presentation.mode == .expanded else { return }

        let frame = window.frame
        let topLeftPoint = CGPoint(
            x: cursor.x - frame.minX,
            y: frame.maxY - cursor.y
        )
        let surfaceBounds = visibleSurfaceBounds(in: frame.size)
        let closeControlBounds = CGRect(
            x: surfaceBounds.maxX - 104,
            y: surfaceBounds.minY,
            width: 104,
            height: max(presentation.geometry.notchHeight, 28)
        )
        guard closeControlBounds.contains(topLeftPoint) else { return }

        presentation.collapse()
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
        guard windowResignKeyObserver == nil,
              workspaceActivationObserver == nil else {
            return
        }

        windowResignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.collapseAfterExternalFocusChange()
            }
        }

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
