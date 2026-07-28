import AppKit
import Combine
import SwiftUI

final class NotchIslandWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class NotchIslandHitWindow: NSPanel {
    // A non-activating panel receives the first mouse event even while another
    // application is focused. The press explicitly expands and activates the
    // real mixer window; hover never steals focus.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchIslandHitView: NSView {
    var onPointerEntered: (() -> Void)?
    var onPointerExited: (() -> Void)?
    var onPointerPressed: (() -> Void)?

    private var pointerTrackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // A compositor-visible alpha keeps the WindowServer hit region alive
        // while remaining visually indistinguishable from transparent.
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.001).cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("展开 Notch Mixer")
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea {
            removeTrackingArea(pointerTrackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [
                .mouseEnteredAndExited,
                .mouseMoved,
                .activeAlways,
                .inVisibleRect
            ],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        pointerTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        onPointerEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        onPointerExited?()
    }

    override func mouseDown(with event: NSEvent) {
        onPointerPressed?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func accessibilityPerformPress() -> Bool {
        onPointerPressed?()
        return true
    }
}

enum NotchIslandWindowInteractionPolicy {
    static func usesHitWindow(
        mode: NotchIslandPresentation.Mode
    ) -> Bool {
        mode != .expanded
    }

    static func mainWindowIgnoresMouseEvents(
        mode: NotchIslandPresentation.Mode,
        isCollapseSettling: Bool = false
    ) -> Bool {
        switch mode {
        case .expanded:
            false
        case .compact:
            !isCollapseSettling
        case .peek:
            true
        }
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
    private let hitWindow: NotchIslandHitWindow
    private let hitView: NotchIslandHitView
    private var localKeyMonitor: Any?
    private var collapseInteractionTask: Task<Void, Never>?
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
    private var appliedInteractionMode: NotchIslandPresentation.Mode?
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

        host = NotchIslandHostingView(
            rootView: NotchIslandView(mixer: mixer, presentation: presentation),
            presentation: presentation
        )
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        hitView = NotchIslandHitView(
            frame: NSRect(origin: .zero, size: presentation.visibleSize)
        )
        hitView.autoresizingMask = [.width, .height]
        hitWindow = NotchIslandHitWindow(
            contentRect: NSRect(origin: .zero, size: presentation.visibleSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hitWindow.isOpaque = false
        hitWindow.backgroundColor = .clear
        hitWindow.hasShadow = false
        hitWindow.level = NSWindow.Level(
            rawValue: window.level.rawValue + 1
        )
        hitWindow.collectionBehavior = window.collectionBehavior
        hitWindow.isMovable = false
        hitWindow.isFloatingPanel = true
        hitWindow.becomesKeyOnlyIfNeeded = true
        hitWindow.isReleasedWhenClosed = false
        hitWindow.isExcludedFromWindowsMenu = true
        hitWindow.hidesOnDeactivate = false
        hitWindow.acceptsMouseMovedEvents = true
        hitWindow.ignoresMouseEvents = false
        hitWindow.contentView = hitView

        hitView.onPointerEntered = { [weak presentation] in
            presentation?.hoverChanged(true)
        }
        hitView.onPointerExited = { [weak presentation] in
            presentation?.hoverChanged(false)
        }
        hitView.onPointerPressed = { [weak self] in
            self?.expandFromHitWindow()
        }

        presentation.$mode
            .combineLatest(presentation.$channelCount)
            .sink { [weak self] mode, _ in
                self?.applyInteractionMode(mode)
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
        applyInteractionMode(presentation.mode)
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
        applyInteractionMode(.expanded)
        activateWindowForInteraction()
    }

    func invalidate() {
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        localKeyMonitor = nil
        collapseInteractionTask?.cancel()
        collapseInteractionTask = nil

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
        hitWindow.orderOut(nil)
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

    /// Mouse routing is deterministic:
    ///
    /// - compact/peek use a clear window whose frame exactly matches the
    ///   visible island, so the very first click is captured without polling;
    /// - expanded mode shrinks the real content window to the visible panel
    ///   and keeps it interactive, leaving no transparent canvas below it.
    private func applyInteractionMode(
        _ mode: NotchIslandPresentation.Mode
    ) {
        guard isShown,
              let screen = NotchDisplaySelector.targetScreen(),
              !isSessionLocked else {
            appliedInteractionMode = mode
            return
        }

        let previousMode = appliedInteractionMode
        if previousMode != mode {
            collapseInteractionTask?.cancel()
            collapseInteractionTask = nil
            appliedInteractionMode = mode
        }

        switch mode {
        case .expanded:
            hitWindow.orderOut(nil)
            updateWindowFrame(
                on: screen,
                size: presentation.visibleSize
            )
            window.ignoresMouseEvents = NotchIslandWindowInteractionPolicy
                .mainWindowIgnoresMouseEvents(mode: mode)
            window.orderFrontRegardless()

        case .peek:
            window.ignoresMouseEvents = NotchIslandWindowInteractionPolicy
                .mainWindowIgnoresMouseEvents(mode: mode)
            updateWindowFrame(
                on: screen,
                size: presentation.windowSize
            )
            updateHitWindowFrame(on: screen)
            window.orderFrontRegardless()
            hitWindow.orderFrontRegardless()

        case .compact:
            updateHitWindowFrame(on: screen)
            window.orderFrontRegardless()
            hitWindow.orderFrontRegardless()

            guard previousMode == .expanded else {
                // A channel-count or geometry refresh must not interrupt an
                // in-flight close spring. The settling task owns the main
                // window until it restores the fixed click-through canvas.
                guard collapseInteractionTask == nil else { return }
                window.ignoresMouseEvents = NotchIslandWindowInteractionPolicy
                    .mainWindowIgnoresMouseEvents(mode: mode)
                updateWindowFrame(
                    on: screen,
                    size: presentation.windowSize
                )
                return
            }

            // Keep the old interactive bounds alive while the black surface
            // contracts. Once the close spring has settled, return the visual
            // window to its large click-through canvas.
            window.ignoresMouseEvents = NotchIslandWindowInteractionPolicy
                .mainWindowIgnoresMouseEvents(
                    mode: mode,
                    isCollapseSettling: true
                )
            collapseInteractionTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(380))
                guard !Task.isCancelled,
                      let self,
                      self.presentation.mode == .compact,
                      let screen = NotchDisplaySelector.targetScreen() else {
                    return
                }
                self.window.ignoresMouseEvents = NotchIslandWindowInteractionPolicy
                    .mainWindowIgnoresMouseEvents(mode: .compact)
                self.updateWindowFrame(
                    on: screen,
                    size: self.presentation.windowSize
                )
                self.updateHitWindowFrame(on: screen)
                self.hitWindow.orderFrontRegardless()
                self.collapseInteractionTask = nil
            }
        }
    }

    private func activateWindowForInteraction() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
    }

    private func expandFromHitWindow() {
        guard presentation.mode != .expanded else { return }
        presentation.expand()
        activateWindowForInteraction()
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
                self?.hitWindow.orderOut(nil)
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
            hitWindow.orderOut(nil)
            window.orderOut(nil)
            return
        }
        let geometry = NotchScreenGeometry.detect(on: screen)
        presentation.updateGeometry(geometry)
        if NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        ) {
            applyInteractionMode(presentation.mode)
        } else {
            hitWindow.orderOut(nil)
            window.orderOut(nil)
        }
    }

    private func updateWindowFrame(
        on screen: NSScreen,
        size: CGSize
    ) {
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

    private func updateHitWindowFrame(on screen: NSScreen) {
        let size = presentation.visibleSize
        let screenFrame = screen.frame
        let targetFrame = NSRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        guard hitWindow.frame != targetFrame else { return }
        hitWindow.setFrame(targetFrame, display: true)
    }
}
