import AppKit
import Combine
import SwiftUI

final class NotchIslandWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchIslandWindowController {
    static let hostSize = CGSize(width: 720, height: 560)

    let window: NSWindow
    let presentation: NotchIslandPresentation

    private let host: NotchIslandHostingView
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var initialTrackingTimer: Timer?
    private var screenChangeObserver: NSObjectProtocol?
    private var sessionLockedObserver: NSObjectProtocol?
    private var sessionUnlockedObserver: NSObjectProtocol?
    private var subscriptions: Set<AnyCancellable> = []
    private var hasReceivedMouseMovement = false
    private var initialTrackingAttempts = 0
    private var isSessionLocked = false

    private static let initialTrackingAttemptLimit = 30

    init(mixer: AppModel) {
        let screen = NotchDisplaySelector.targetScreen()
        presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry.detect(on: screen)
        )

        window = NotchIslandWindow(
            contentRect: NSRect(origin: .zero, size: Self.hostSize),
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
            rootView: NotchIslandView(mixer: mixer, presentation: presentation),
            presentation: presentation
        )
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        presentation.$mode
            .combineLatest(presentation.$geometry, presentation.$channelCount)
            .sink { [weak self] _, _, _ in
                Task { @MainActor in
                    self?.updateMousePassThrough()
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
        window.orderFrontRegardless()
        window.makeKey()
        updateMousePassThrough()
    }

    func invalidate() {
        uninstallMouseTracking()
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

    private func installMouseTracking() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }
        window.ignoresMouseEvents = true
        hasReceivedMouseMovement = false
        initialTrackingAttempts = 0

        let handler: (NSEvent) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.hasReceivedMouseMovement = true
                self.initialTrackingTimer?.invalidate()
                self.initialTrackingTimer = nil
                self.updateMousePassThrough()
            }
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved],
            handler: handler
        )
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            handler(event)
            return event
        }

        initialTrackingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.initialTrackingAttempts += 1
                self.updateMousePassThrough()
                if self.hasReceivedMouseMovement
                    || self.initialTrackingAttempts >= Self.initialTrackingAttemptLimit {
                    self.initialTrackingTimer?.invalidate()
                    self.initialTrackingTimer = nil
                }
            }
        }
    }

    private func uninstallMouseTracking() {
        if let monitor = globalMouseMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localMouseMonitor { NSEvent.removeMonitor(monitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
        initialTrackingTimer?.invalidate()
        initialTrackingTimer = nil
        initialTrackingAttempts = 0
        hasReceivedMouseMovement = false
        window.ignoresMouseEvents = true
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

    private func updateMousePassThrough() {
        let activeSize = presentation.visibleSize
        let activeFrame = NSRect(
            x: window.frame.midX - activeSize.width / 2,
            y: window.frame.maxY - activeSize.height,
            width: activeSize.width,
            height: activeSize.height
        )
        let mouseLocation = NSEvent.mouseLocation
        let localPoint = CGPoint(
            x: mouseLocation.x - activeFrame.minX,
            y: activeFrame.maxY - mouseLocation.y
        )
        let cursorIsInside = NotchIslandHitRegion.contains(localPoint, size: activeSize)
        if window.ignoresMouseEvents == cursorIsInside {
            window.ignoresMouseEvents = !cursorIsInside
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
                self?.uninstallMouseTracking()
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
            uninstallMouseTracking()
            window.orderOut(nil)
            return
        }
        let geometry = NotchScreenGeometry.detect(on: screen)
        presentation.updateGeometry(geometry)

        let size = Self.hostSize
        let screenFrame = screen.frame
        window.setFrame(
            NSRect(
                x: screenFrame.midX - size.width / 2,
                y: screenFrame.maxY - size.height,
                width: size.width,
                height: size.height
            ),
            display: true
        )
        if NotchIslandVisibility.shouldShow(
            geometry: geometry,
            isSessionLocked: isSessionLocked
        ) {
            installMouseTracking()
            window.orderFrontRegardless()
        } else {
            uninstallMouseTracking()
            window.orderOut(nil)
        }
        updateMousePassThrough()
    }
}
