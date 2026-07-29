import AppKit
import Combine
import SwiftUI

final class NotchIslandWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum NotchIslandWindowInteractionPolicy {
    static func keepsPreviousFrameWhileClosing(
        previousMode: NotchIslandPresentation.Mode?,
        mode: NotchIslandPresentation.Mode
    ) -> Bool {
        mode == .compact
            && (previousMode == .peek || previousMode == .expanded)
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
            contentRect: NSRect(origin: .zero, size: presentation.visibleSize),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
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
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = false

        host = NotchIslandHostingView(
            rootView: NotchIslandView(mixer: mixer, presentation: presentation),
            presentation: presentation
        )
        host.autoresizingMask = [.width, .height]
        window.contentView = host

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

    /// Every mode uses the real content window. Its frame never extends below
    /// the visible island, so controls receive the first click directly and no
    /// transparent overlay can intercept input.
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

        window.ignoresMouseEvents = false
        window.orderFrontRegardless()

        if mode == .expanded, previousMode != .expanded {
            activateWindowForInteraction()
        }

        if NotchIslandWindowInteractionPolicy.keepsPreviousFrameWhileClosing(
            previousMode: previousMode,
            mode: mode
        ) {
            collapseInteractionTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(380))
                guard !Task.isCancelled,
                      let self,
                      self.presentation.mode == .compact,
                      let screen = NotchDisplaySelector.targetScreen() else {
                    return
                }
                self.updateWindowFrame(
                    on: screen,
                    size: self.presentation.visibleSize
                )
                self.collapseInteractionTask = nil
            }
            return
        }

        // Data or geometry refreshes during the close spring must not resize
        // the window early and clip the compositor-owned closing animation.
        guard collapseInteractionTask == nil else { return }
        updateWindowFrame(on: screen, size: presentation.visibleSize)
    }

    private func activateWindowForInteraction() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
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
        if NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        ) {
            applyInteractionMode(presentation.mode)
        } else {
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

}
