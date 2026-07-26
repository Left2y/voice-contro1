import AppKit
import Combine
import QuartzCore
import SwiftUI

final class NotchIslandWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchIslandWindowController {
    let window: NSWindow
    let presentation: NotchIslandPresentation

    private let host: NotchIslandHostingView
    private var localKeyMonitor: Any?
    private var screenChangeObserver: NSObjectProtocol?
    private var sessionLockedObserver: NSObjectProtocol?
    private var sessionUnlockedObserver: NSObjectProtocol?
    private var subscriptions: Set<AnyCancellable> = []
    private var isSessionLocked = false

    init(mixer: AppModel) {
        let screen = NotchDisplaySelector.targetScreen()
        presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry.detect(on: screen)
        )

        window = NotchIslandWindow(
            contentRect: NSRect(origin: .zero, size: presentation.visibleSize),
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

        host = NotchIslandHostingView(
            rootView: NotchIslandView(mixer: mixer, presentation: presentation)
        )
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        presentation.$mode
            .combineLatest(presentation.$geometry, presentation.$channelCount)
            .sink { [weak self] _, _, _ in
                Task { @MainActor in
                    self?.updateWindowFrame(animated: true)
                }
            }
            .store(in: &subscriptions)
    }

    func show() {
        installKeyboardHandling()
        observeScreenChanges()
        observeSessionState()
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

        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            presentation.expand()
        }
        updateWindowFrame(animated: true)
        window.ignoresMouseEvents = false
        window.orderFrontRegardless()
        window.makeKey()
    }

    func invalidate() {
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        localKeyMonitor = nil

        if let observer = screenChangeObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = sessionLockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        if let observer = sessionUnlockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        screenChangeObserver = nil
        sessionLockedObserver = nil
        sessionUnlockedObserver = nil

        subscriptions.removeAll()
        window.orderOut(nil)
    }

    private func installKeyboardHandling() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            Task { @MainActor in
                guard let self, self.presentation.mode == .expanded else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                    self.presentation.collapse()
                }
            }
            return nil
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

    private func repositionForCurrentScreen() {
        guard let screen = NotchDisplaySelector.targetScreen() else {
            window.orderOut(nil)
            return
        }
        let geometry = NotchScreenGeometry.detect(on: screen)
        presentation.updateGeometry(geometry)
        updateWindowFrame(on: screen, animated: false)
        if NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        ) {
            window.ignoresMouseEvents = false
            window.orderFrontRegardless()
        } else {
            window.orderOut(nil)
        }
    }

    private func updateWindowFrame(animated: Bool) {
        guard let screen = NotchDisplaySelector.targetScreen() else { return }
        updateWindowFrame(on: screen, animated: animated)
    }

    private func updateWindowFrame(on screen: NSScreen, animated: Bool) {
        let size = presentation.visibleSize
        let screenFrame = screen.frame
        let targetFrame = NSRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        guard window.frame != targetFrame else { return }

        if animated, window.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(
                    controlPoints: 0.22,
                    0.78,
                    0.24,
                    1
                )
                window.animator().setFrame(targetFrame, display: true)
            }
        } else {
            window.setFrame(targetFrame, display: true)
        }
    }
}
