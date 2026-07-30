import AppKit
import Combine
import SwiftUI

enum MenuBarPanelPalette {
    static let background = NSColor(
        srgbRed: 0.035,
        green: 0.038,
        blue: 0.043,
        alpha: 1
    )
}

/// The status-bar surface is a real, programmable AppKit window instead of a
/// `MenuBarExtra`. Its lifetime is independent from the audio model, and its
/// exact content bounds own every native button and slider hit region.
@MainActor
final class MenuBarPanel: NSWindow {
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

@MainActor
final class MenuBarPanelChromeWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class MenuBarPanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

enum MenuBarPanelShape {
    static let cornerRadius: CGFloat = 24
    static let hostingInset: CGFloat = cornerRadius + 2

    static func path(in rect: CGRect) -> Path {
        RoundedRectangle(
            cornerRadius: cornerRadius,
            style: .continuous
        )
        .path(in: rect)
    }

}

/// An AppKit-drawn silhouette gives WindowServer a per-pixel mouse region.
///
/// A SwiftUI-only clip looks rounded, but its hosting surface can still be a
/// rectangular window hit target. Clearing the backing store and then drawing
/// the continuous shape makes transparent corners truly pass through.
@MainActor
final class MenuBarPanelChromeNSView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let localBounds = CGRect(origin: .zero, size: bounds.size)

        context.saveGState()
        context.setBlendMode(.copy)
        context.setFillColor(NSColor.clear.cgColor)
        context.fill(localBounds)
        context.restoreGState()

        let shapePath = MenuBarPanelShape.path(in: localBounds).cgPath
        context.addPath(shapePath)
        context.setFillColor(MenuBarPanelPalette.background.cgColor)
        context.fillPath()

        context.addPath(
            MenuBarPanelShape.path(
                in: localBounds.insetBy(dx: 0.5, dy: 0.5)
            ).cgPath
        )
        context.setStrokeColor(
            NSColor(calibratedWhite: 1, alpha: 0.10).cgColor
        )
        context.setLineWidth(1)
        context.strokePath()
    }
}

@MainActor
final class MenuBarPanelViewState: ObservableObject {
    @Published var isPresented = false
}

enum MenuBarPanelPlacement {
    static let gap: CGFloat = 7
    static let edgeInset: CGFloat = 10

    static func frame(
        anchorFrame: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat = gap,
        edgeInset: CGFloat = edgeInset
    ) -> CGRect {
        let availableWidth = max(visibleFrame.width - edgeInset * 2, 1)
        let availableHeight = max(visibleFrame.height - edgeInset * 2, 1)
        let size = CGSize(
            width: min(panelSize.width, availableWidth),
            height: min(panelSize.height, availableHeight)
        )

        let minimumX = visibleFrame.minX + edgeInset
        let maximumX = visibleFrame.maxX - edgeInset - size.width
        let centeredX = anchorFrame.midX - size.width / 2
        let x = min(max(centeredX, minimumX), maximumX)

        let minimumY = visibleFrame.minY + edgeInset
        // The status-item gap is the intentional top inset. Applying the
        // general edge inset again would move the panel farther down than its
        // visual anchor and make it appear detached from the menu-bar icon.
        let maximumY = visibleFrame.maxY - gap - size.height
        let belowMenuBarY = anchorFrame.minY - gap - size.height
        let y = min(max(belowMenuBarY, minimumY), maximumY)

        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

enum MenuBarPanelDismissalPolicy {
    static let openingGrace: TimeInterval = 0.30
    static let menuDismissalGrace: TimeInterval = 0.30

    /// Returns how much longer a resign-key event must remain protected.
    ///
    /// A one-shot delayed check is insufficient: if it fires inside the
    /// opening or post-menu grace period, the panel can remain visible forever
    /// after the application has already deactivated. The controller sleeps
    /// through the remaining protection and evaluates the actual window state
    /// again.
    static func remainingProtectionDuration(
        isMenuTracking: Bool,
        timeSinceShown: TimeInterval,
        timeSinceMenuEnded: TimeInterval?
    ) -> TimeInterval? {
        guard !isMenuTracking else { return nil }
        let openingRemaining = max(openingGrace - timeSinceShown, 0)
        let menuRemaining = timeSinceMenuEnded.map {
            max(menuDismissalGrace - $0, 0)
        } ?? 0
        return max(openingRemaining, menuRemaining)
    }

    static func shouldDismissAfterResign(
        isMenuTracking: Bool,
        timeSinceShown: TimeInterval,
        timeSinceMenuEnded: TimeInterval?
    ) -> Bool {
        guard !isMenuTracking, timeSinceShown > openingGrace else {
            return false
        }
        guard let timeSinceMenuEnded else { return true }
        return timeSinceMenuEnded > menuDismissalGrace
    }
}

enum NativeMenuRecoveryAction: Equatable {
    case ignore
    case rekey
    case dismiss
}

enum NativeMenuRecoveryPolicy {
    static func action(
        isSurfaceVisible: Bool,
        acceptsInteraction: Bool,
        isApplicationActive: Bool
    ) -> NativeMenuRecoveryAction {
        guard isSurfaceVisible, acceptsInteraction else { return .ignore }
        return isApplicationActive ? .rekey : .dismiss
    }
}

enum MixerSurfaceFocusRecoveryPolicy {
    static func requiresRecovery(
        isApplicationActive: Bool,
        isWindowKey: Bool
    ) -> Bool {
        !isApplicationActive || !isWindowKey
    }
}

enum MixerSurfaceRoute: Equatable {
    case notch
    case statusBar

    static func preferred(
        geometry: NotchScreenGeometry?,
        isSessionLocked: Bool
    ) -> MixerSurfaceRoute {
        guard let geometry,
              NotchIslandVisibility.shouldShow(
                geometry: geometry,
                isSessionLocked: isSessionLocked
              ) else {
            return .statusBar
        }
        return .notch
    }
}

/// Owns the always-available status item and the no-notch/secondary mixer
/// panel. The app-scoped `AppModel` remains alive while this panel opens,
/// closes, or moves between displays.
@MainActor
final class MenuBarPanelController: NSObject, NSWindowDelegate {
    static let preferredContentSize = CGSize(width: 438, height: 560)
    static let preferredPanelSize = CGSize(
        width: preferredContentSize.width
            + MenuBarPanelShape.hostingInset * 2,
        height: preferredContentSize.height
    )
    static let minimumContentHeight: CGFloat = 360

    /// Chooses the status-panel height before it opens.
    ///
    /// The header and footer consume 162 pt. Each normal app card consumes
    /// 90 pt, with 8 pt between cards and 20 pt of list padding. Four or more
    /// apps use the fixed maximum height and scroll. The chosen size is frozen
    /// for the complete presentation so process refreshes can never resize a
    /// window underneath an active Slider or NSMenu tracking session.
    static func contentSize(forChannelCount count: Int) -> CGSize {
        let normalizedCount = max(count, 0)
        guard normalizedCount > 0 else {
            return CGSize(
                width: preferredContentSize.width,
                height: minimumContentHeight
            )
        }

        let headerAndFooterHeight: CGFloat = 162
        let listPadding: CGFloat = 20
        let channelRowHeight: CGFloat = 90
        let channelSpacing: CGFloat = 8
        let requestedHeight = headerAndFooterHeight
            + listPadding
            + CGFloat(normalizedCount) * channelRowHeight
            + CGFloat(max(normalizedCount - 1, 0)) * channelSpacing
        return CGSize(
            width: preferredContentSize.width,
            height: min(
                preferredContentSize.height,
                max(minimumContentHeight, requestedHeight)
            )
        )
    }

    static func panelSize(forContentSize contentSize: CGSize) -> CGSize {
        CGSize(
            width: contentSize.width
                + MenuBarPanelShape.hostingInset * 2,
            height: contentSize.height
        )
    }

    let statusItem: NSStatusItem
    let panel: MenuBarPanel
    let chromeWindow: MenuBarPanelChromeWindow
    var onWillShow: (() -> Void)?
    var isPresented: Bool { viewState.isPresented }

    private let model: AppModel
    private let viewState: MenuBarPanelViewState
    private var modelSubscription: AnyCancellable?
    private var menuBeginTrackingObserver: NSObjectProtocol?
    private var menuEndTrackingObserver: NSObjectProtocol?
    private var screenChangeObserver: NSObjectProtocol?
    private var applicationResignObserver: NSObjectProtocol?
    private var localKeyMonitor: Any?
    private var dismissalTask: Task<Void, Never>?
    private var rekeyTask: Task<Void, Never>?
    private var isMenuTracking = false
    private var shownAt: TimeInterval = 0
    private var lastMenuTrackingEndedAt: TimeInterval?
    private var lastStatusState: StatusState?
    private var presentationContentSize = preferredContentSize
    private var presentationPanelSize = preferredPanelSize

    init(model: AppModel) {
        self.model = model
        viewState = MenuBarPanelViewState()
        statusItem = NSStatusBar.system.statusItem(
            withLength: NSStatusItem.squareLength
        )
        panel = MenuBarPanel(
            contentRect: NSRect(
                origin: .zero,
                size: Self.preferredContentSize
            ),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        chromeWindow = MenuBarPanelChromeWindow(
            contentRect: NSRect(
                origin: .zero,
                size: Self.preferredPanelSize
            ),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        configureStatusItem()
        configurePanel()
        observeModel()
        observeMenuTracking()
        observeScreenChanges()
        observeApplicationState()
        installKeyboardHandling()
    }

    func toggle() {
        panel.isVisible ? hide() : show()
    }

    func show() {
        guard statusItem.button != nil else { return }
        dismissalTask?.cancel()
        dismissalTask = nil
        onWillShow?()
        viewState.isPresented = true
        presentationContentSize = Self.contentSize(
            forChannelCount: model.visibleChannels.count
        )
        presentationPanelSize = Self.panelSize(
            forContentSize: presentationContentSize
        )
        positionPanel()
        shownAt = ProcessInfo.processInfo.systemUptime
        lastMenuTrackingEndedAt = nil

        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        chromeWindow.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()

        // The status button action fires on mouse-down. Re-key once AppKit has
        // finished tracking that same status-item click so the first click in
        // the panel goes straight to its native control.
        rekeyTask?.cancel()
        rekeyTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self,
                  !Task.isCancelled,
                  self.panel.isVisible,
                  !self.isMenuTracking else {
                return
            }
            self.panel.makeKey()
        }
    }

    func hide() {
        dismissalTask?.cancel()
        dismissalTask = nil
        rekeyTask?.cancel()
        rekeyTask = nil
        viewState.isPresented = false
        panel.orderOut(nil)
        chromeWindow.orderOut(nil)
    }

    func invalidate() {
        hide()
        if isMenuTracking {
            model.visualRefreshCoordinator.resume(
                .nativeMenuTracking
            )
            isMenuTracking = false
        }
        modelSubscription?.cancel()
        modelSubscription = nil

        if let observer = menuBeginTrackingObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = menuEndTrackingObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = applicationResignObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        menuBeginTrackingObserver = nil
        menuEndTrackingObserver = nil
        screenChangeObserver = nil
        applicationResignObserver = nil

        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }

        panel.delegate = nil
        panel.onPrimaryMouseDown = nil
        statusItem.button?.target = nil
        statusItem.button?.action = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func windowDidResignKey(_ notification: Notification) {
        scheduleDismissalAfterResign()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        dismissalTask?.cancel()
        dismissalTask = nil
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemPressed(_:))
        button.sendAction(on: [.leftMouseDown])
        button.imagePosition = .imageOnly
        button.toolTip = "Voice Contro1"
        updateStatusItem()
    }

    private func configurePanel() {
        panel.delegate = self
        panel.isOpaque = true
        panel.backgroundColor = MenuBarPanelPalette.background
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .ignoresCycle
        ]
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = false
        panel.onPrimaryMouseDown = { [weak self] in
            MixerPerformanceTrace.primaryMouseDown(
                surface: "statusBar"
            )
            self?.recoverFocusForPrimaryInteraction()
        }

        chromeWindow.isOpaque = false
        chromeWindow.backgroundColor = .clear
        chromeWindow.hasShadow = true
        chromeWindow.level = panel.level
        chromeWindow.collectionBehavior = panel.collectionBehavior
        chromeWindow.isMovable = false
        chromeWindow.isReleasedWhenClosed = false
        chromeWindow.hidesOnDeactivate = false
        chromeWindow.animationBehavior = .none
        chromeWindow.ignoresMouseEvents = true
        chromeWindow.contentView = MenuBarPanelChromeNSView()

        let host = MenuBarPanelHostingView(
            rootView: MenuBarContentView(
                model: model,
                panelState: viewState
            )
                .environment(\.colorScheme, .dark)
        )
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
    }

    private func observeModel() {
        modelSubscription = model.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    // Published properties notify from willSet. Let the new
                    // status reach the model before deriving the menu icon.
                    await Task.yield()
                    self?.updateStatusItem()
                }
            }
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if model.hasControlledChannels {
            symbolName = "slider.horizontal.3"
        } else if model.hasRunningOutput {
            symbolName = "waveform"
        } else {
            symbolName = "speaker.wave.2"
        }
        let state = StatusState(
            symbolName: symbolName,
            accessibilitySummary: statusAccessibilitySummary
        )
        guard state != lastStatusState else { return }
        lastStatusState = state

        let image = NSImage(
            systemSymbolName: state.symbolName,
            accessibilityDescription: state.accessibilitySummary
        )
        image?.isTemplate = true
        button.image = image
        button.setAccessibilityLabel(state.accessibilitySummary)
    }

    private var statusAccessibilitySummary: String {
        if model.activeChannelCount > 0 {
            return "Voice Contro1，正在独立控制 \(model.activeChannelCount) 个应用"
        }
        if model.runningOutputCount > 0 {
            return "Voice Contro1，\(model.runningOutputCount) 个应用正在发声"
        }
        return "Voice Contro1，当前没有应用发声"
    }

    @objc
    private func statusItemPressed(_ sender: Any?) {
        toggle()
    }

    private func positionPanel() {
        let anchorFrame = statusItemAnchorFrame()
        let targetScreen = screen(containing: anchorFrame)
            ?? statusItem.button?.window?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let targetScreen else { return }

        let targetFrame = MenuBarPanelPlacement.frame(
            anchorFrame: anchorFrame,
            panelSize: presentationPanelSize,
            visibleFrame: targetScreen.visibleFrame
        )
        chromeWindow.setFrame(targetFrame, display: true)
        chromeWindow.invalidateShadow()
        let horizontalInset = min(
            MenuBarPanelShape.hostingInset,
            max((targetFrame.width - 1) / 2, 0)
        )
        panel.setFrame(
            targetFrame.insetBy(dx: horizontalInset, dy: 0),
            display: true
        )
    }

    private func statusItemAnchorFrame() -> CGRect {
        guard let button = statusItem.button,
              let window = button.window else {
            let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?
                .visibleFrame ?? .zero
            return CGRect(
                x: visibleFrame.maxX - 32,
                y: visibleFrame.maxY,
                width: 22,
                height: 22
            )
        }
        let buttonFrameInWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(buttonFrameInWindow)
    }

    private func screen(containing anchorFrame: CGRect) -> NSScreen? {
        NSScreen.screens.first {
            $0.frame.intersects(anchorFrame)
                || $0.frame.contains(
                    CGPoint(x: anchorFrame.midX, y: anchorFrame.midY)
                )
        }
    }

    private func installKeyboardHandling() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown]
        ) { [weak self] event in
            guard event.keyCode == 53,
                  let self,
                  event.window === self.panel,
                  !self.isMenuTracking else {
                return event
            }
            Task { @MainActor in
                self.hide()
            }
            return nil
        }
    }

    private func observeMenuTracking() {
        menuBeginTrackingObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isMenuTracking else {
                    return
                }
                self.dismissalTask?.cancel()
                self.dismissalTask = nil
                self.isMenuTracking = true
                self.lastMenuTrackingEndedAt = nil
                self.model.visualRefreshCoordinator.suspend(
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
                self.model.visualRefreshCoordinator.resume(
                    .nativeMenuTracking
                )
                MixerPerformanceTrace.nativeMenuTracking(
                    isTracking: false
                )
                await Task.yield()
                switch NativeMenuRecoveryPolicy.action(
                    isSurfaceVisible: self.panel.isVisible,
                    acceptsInteraction: true,
                    isApplicationActive: NSApp.isActive
                ) {
                case .rekey:
                    self.panel.makeKey()
                case .dismiss:
                    // A real application switch can happen while an NSMenu is
                    // tracking. Re-evaluate after the post-menu grace instead
                    // of leaving a non-key panel stranded on screen.
                    self.scheduleDismissalAfterResign()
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
                guard let self, self.panel.isVisible else { return }
                self.positionPanel()
            }
        }
    }

    private func observeApplicationState() {
        applicationResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Menu tracking can briefly change key/active state. Use the
                // same deferred policy as a normal key loss so the device
                // picker is never closed by the click that opened it.
                self?.scheduleDismissalAfterResign()
            }
        }
    }

    private func recoverFocusForPrimaryInteraction() {
        dismissalTask?.cancel()
        dismissalTask = nil
        guard MixerSurfaceFocusRecoveryPolicy.requiresRecovery(
            isApplicationActive: NSApp.isActive,
            isWindowKey: panel.isKeyWindow
        ) else {
            return
        }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if !panel.isKeyWindow {
            panel.makeKey()
        }
    }

    private func scheduleDismissalAfterResign() {
        dismissalTask?.cancel()
        dismissalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            while let self,
                  !Task.isCancelled,
                  self.panel.isVisible,
                  !self.panel.isKeyWindow {
                let now = ProcessInfo.processInfo.systemUptime
                let timeSinceMenuEnded = self.lastMenuTrackingEndedAt.map {
                    now - $0
                }
                guard !self.isMenuTracking else {
                    // `didEndTracking` will either restore key status or
                    // schedule a fresh dismissal check.
                    return
                }
                let remaining =
                    MenuBarPanelDismissalPolicy.remainingProtectionDuration(
                        isMenuTracking: false,
                        timeSinceShown: now - self.shownAt,
                        timeSinceMenuEnded: timeSinceMenuEnded
                    ) ?? 0
                if remaining > 0 {
                    try? await Task.sleep(
                        for: .milliseconds(
                            Int64(ceil((remaining + 0.01) * 1_000))
                        )
                    )
                    continue
                }
                guard MenuBarPanelDismissalPolicy.shouldDismissAfterResign(
                    isMenuTracking: false,
                    timeSinceShown: now - self.shownAt,
                    timeSinceMenuEnded: timeSinceMenuEnded
                ) else {
                    return
                }
                self.hide()
                return
            }
        }
    }

    private struct StatusState: Equatable {
        let symbolName: String
        let accessibilitySummary: String
    }
}
