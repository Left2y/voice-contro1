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
        repositionForCurrentScreen()
        window.orderFrontRegardless()
        installMouseTracking()
        installKeyboardHandling()
        observeScreenChanges()
        observeSessionState()
    }

    func invalidate() {
        if let monitor = globalMouseMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localMouseMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        globalMouseMonitor = nil
        localMouseMonitor = nil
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

        initialTrackingTimer?.invalidate()
        initialTrackingTimer = nil
        subscriptions.removeAll()
        window.orderOut(nil)
    }

    private func installMouseTracking() {
        window.ignoresMouseEvents = true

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
                self.updateMousePassThrough()
                if self.hasReceivedMouseMovement {
                    self.initialTrackingTimer?.invalidate()
                    self.initialTrackingTimer = nil
                }
            }
        }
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
        let cursorIsInside = activeFrame.contains(NSEvent.mouseLocation)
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
            Task { @MainActor in self?.window.orderOut(nil) }
        }
        sessionUnlockedObserver = center.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.repositionForCurrentScreen()
                self.window.orderFrontRegardless()
            }
        }
    }

    private func repositionForCurrentScreen() {
        guard let screen = NotchDisplaySelector.targetScreen() else { return }
        presentation.updateGeometry(NotchScreenGeometry.detect(on: screen))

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
        updateMousePassThrough()
    }
}
