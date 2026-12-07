import AppKit
import os
import QuartzCore
import SwiftUI

@MainActor
final class ScreenCleanOverlayState: ObservableObject {
    @Published var totalSeconds: Int
    @Published var remainingSeconds: Int

    init(totalSeconds: Int = 30) {
        let n = max(1, totalSeconds)
        self.totalSeconds = n; self.remainingSeconds = n
    }

    var progress: Double { totalSeconds > 0 ? min(max(Double(remainingSeconds) / Double(totalSeconds), 0), 1) : 0 }
}

@MainActor
protocol ScreenCleanOverlayPresenting: AnyObject, Sendable {
    func presentOverlays(state: ScreenCleanOverlayState, onDismissRequested: @escaping @MainActor @Sendable () -> Void)
    func dismissOverlays()
}

private final class ScreenCleanOverlayWindow: NSWindow {
    var canBecomeKeyWindowFlag = false
    var onEscapePressed: (@MainActor @Sendable () -> Void)?

    override var canBecomeKey: Bool { canBecomeKeyWindowFlag }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscapePressed?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscapePressed?(); return }
        super.keyDown(with: event)
    }
}

private struct UncheckedOverlayToken: @unchecked Sendable { let value: Any }

private final class OverlayMonitorBag: @unchecked Sendable {
    private let lock = NSLock()
    private var eventMonitors: [UncheckedOverlayToken] = []
    private var screenObserver: NSObjectProtocol?

    deinit { removeAll() }

    func addEventMonitor(_ monitor: Any?) {
        guard let monitor else { return }
        lock.withLock { eventMonitors.append(UncheckedOverlayToken(value: monitor)) }
    }

    func setScreenObserver(_ token: NSObjectProtocol) {
        lock.withLock {
            if let old = screenObserver { NotificationCenter.default.removeObserver(old) }
            screenObserver = token
        }
    }

    func removeAll() {
        let (monitors, observer) = lock.withLock { () -> ([UncheckedOverlayToken], NSObjectProtocol?) in
            defer { eventMonitors.removeAll(); screenObserver = nil }
            return (eventMonitors, screenObserver)
        }
        if Thread.isMainThread {
            monitors.forEach { NSEvent.removeMonitor($0.value) }
            if let observer { NotificationCenter.default.removeObserver(observer) }
        } else if !monitors.isEmpty || observer != nil {
            DispatchQueue.main.async {
                monitors.forEach { NSEvent.removeMonitor($0.value) }
                if let observer { NotificationCenter.default.removeObserver(observer) }
            }
        }
    }
}

@MainActor
final class AppKitScreenCleanOverlayPresenter: ScreenCleanOverlayPresenting {
    private var windows: [ScreenCleanOverlayWindow] = []
    private let monitorBag = OverlayMonitorBag()
    private weak var activeState: ScreenCleanOverlayState?
    private weak var previousFrontmostApp: NSRunningApplication?
    private var dismissHandler: (@MainActor @Sendable () -> Void)?

    func presentOverlays(state: ScreenCleanOverlayState, onDismissRequested: @escaping @MainActor @Sendable () -> Void) {
        dismissOverlays()
        if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current {
            previousFrontmostApp = front
        }
        activeState = state
        dismissHandler = onDismissRequested
        rebuildWindows(state: state, onDismissRequested: onDismissRequested, animated: true)

        monitorBag.addEventMonitor(NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.keyCode == 53, !self.windows.isEmpty else { return event }
            Task { @MainActor in onDismissRequested() }
            return nil
        })
        monitorBag.addEventMonitor(NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor in onDismissRequested() }
        })
        monitorBag.setScreenObserver(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let state = self.activeState, let handler = self.dismissHandler else { return }
                self.rebuildWindows(state: state, onDismissRequested: handler, animated: false)
            }
        })
    }

    func dismissOverlays() {
        monitorBag.removeAll()
        for w in windows { w.onEscapePressed = nil; w.orderOut(nil); w.contentView = nil }
        windows.removeAll()
        activeState = nil
        dismissHandler = nil
        if let app = previousFrontmostApp, !app.isTerminated {
            app.activate()
        }
        previousFrontmostApp = nil
    }

    private func rebuildWindows(state: ScreenCleanOverlayState, onDismissRequested: @escaping @MainActor @Sendable () -> Void, animated: Bool) {
        for w in windows { w.onEscapePressed = nil; w.orderOut(nil); w.contentView = nil }
        windows.removeAll()
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let primary = NSScreen.main ?? screens[0]
        let bg = NSColor(srgbRed: 0.028, green: 0.030, blue: 0.035, alpha: 1.0)
        let shouldFadeIn = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        for screen in screens {
            let isPrimary = screen == primary
            let w = ScreenCleanOverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
            w.canBecomeKeyWindowFlag = isPrimary
            w.onEscapePressed = onDismissRequested
            w.isOpaque = true; w.backgroundColor = bg; w.hasShadow = false
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            w.isMovable = false; w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false
            w.animationBehavior = .none; w.ignoresMouseEvents = false
            w.alphaValue = shouldFadeIn ? 0 : 1

            let host = NSHostingView(rootView: ScreenCleanOverlayView(state: state, isPrimaryDisplay: isPrimary, onDismissRequested: onDismissRequested).environment(\.colorScheme, .dark))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.sceneBridgingOptions = []
            host.frame = NSRect(origin: .zero, size: screen.frame.size)
            host.autoresizingMask = [.width, .height]
            w.contentView = host
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            if isPrimary { NSApplication.shared.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) }
            windows.append(w)
        }

        if shouldFadeIn, !windows.isEmpty {
            let createdWindows = windows
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                context.timingFunction = NotchIslandMotionPolicy.timingFunction(for: .expand)
                context.allowsImplicitAnimation = true
                for w in createdWindows { w.animator().alphaValue = 1 }
            }
        }
    }
}

@MainActor
private struct ScreenCleanOverlayView: View {
    @ObservedObject var state: ScreenCleanOverlayState
    let isPrimaryDisplay: Bool
    let onDismissRequested: @MainActor @Sendable () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var holdProgress: Double = 0
    @State private var isHolding = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color(red: 0.028, green: 0.030, blue: 0.035).ignoresSafeArea()
            if isPrimaryDisplay { primaryHUD } else { secondaryHUD }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear(perform: cancelHold)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("屏幕清洁模式，剩余 \(state.remainingSeconds) 秒")
    }

    private var primaryHUD: some View {
        VStack(spacing: 20) {
            ZStack {
                ScreenCleanCountdownRing(progress: state.progress)
                    .frame(width: 96, height: 96)
                    .animation(AppleMotion.geometry(.easeInOut(duration: 0.35), reduceMotion: reduceMotion), value: state.progress)

                VStack(spacing: 2) {
                    Image(systemName: "sparkles").font(.system(size: 16, weight: .semibold)).foregroundStyle(PluginPalette.mint)
                    Text("\(state.remainingSeconds)s")
                        .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .contentTransition(.numericText(countsDown: true))
                }
            }

            VStack(spacing: 6) {
                Text("屏幕清洁模式").font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                Text("深色哑光遮罩已覆盖所有显示器 · 按 Esc 或长按下方按钮立即退出").font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.52))
            }

            holdToExitButton
        }
        .padding(32)
    }

    private var secondaryHUD: some View {
        VStack(spacing: 8) {
            Text("屏幕清洁模式 · \(state.remainingSeconds)s")
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .contentTransition(.numericText(countsDown: true))
            Text("按 Esc 或主屏长按按钮退出").font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.35))
        }
    }

    private var holdToExitButton: some View {
        ZStack {
            Capsule().fill(.white.opacity(0.08)).overlay(Capsule().strokeBorder(.white.opacity(isHolding ? 0.28 : 0.16), lineWidth: 1))
            GeometryReader { proxy in
                ScreenCleanHoldFill(progress: holdProgress)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipShape(Capsule())
            }
            .allowsHitTesting(false)
            HStack(spacing: 8) {
                Image(systemName: isHolding ? "hand.tap.fill" : "xmark.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(isHolding ? "继续按住以退出..." : "长按退出清洁").font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.white.opacity(0.9))
        }
        .frame(width: 196, height: 42).contentShape(Capsule())
        .scaleEffect(reduceMotion ? 1.0 : (isHolding ? 0.965 : 1.0))
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in beginHoldIfNeeded() }.onEnded { _ in cancelHold() })
        .accessibilityAddTraits(.isButton).accessibilityLabel("长按退出清洁")
        .accessibilityAction { onDismissRequested() }
    }

    private func beginHoldIfNeeded() {
        guard !isHolding else { return }
        withAnimation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)) {
            isHolding = true
        }
        holdProgress = 0; holdTask?.cancel()
        holdTask = Task { @MainActor in
            for step in 1...25 {
                try? await Task.sleep(for: .milliseconds(32))
                guard !Task.isCancelled, isHolding else { return }
                let target = Double(step) / 25.0
                if reduceMotion { holdProgress = target }
                else { withAnimation(.linear(duration: 0.036)) { holdProgress = target } }
                if step == 25 { isHolding = false; onDismissRequested(); return }
            }
        }
    }

    private func cancelHold() {
        holdTask?.cancel(); holdTask = nil
        guard isHolding || holdProgress > 0 else { return }
        withAnimation(AppleMotion.resolve(AppleMotion.snappy, reduceMotion: reduceMotion)) {
            isHolding = false
            holdProgress = 0
        }
    }
}

fileprivate struct ScreenCleanCountdownRing: View {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.10)), lineWidth: 4)
            var arc = Path()
            arc.addArc(center: CGPoint(x: size.width / 2, y: size.height / 2), radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * progress), clockwise: false)
            ctx.stroke(arc, with: .color(PluginPalette.mint), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        }
        .allowsHitTesting(false)
    }
}

fileprivate struct ScreenCleanHoldFill: View {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let w = max(0, min(size.width, size.width * progress))
            if w > 0 { ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: size.height)), with: .color(PluginPalette.mint.opacity(0.45))) }
        }
        .allowsHitTesting(false)
    }
}

#if compiler(>=6.2)
extension ScreenCleanCountdownRing: @MainActor Animatable {}
extension ScreenCleanHoldFill: @MainActor Animatable {}
#else
extension ScreenCleanCountdownRing: @preconcurrency Animatable {}
extension ScreenCleanHoldFill: @preconcurrency Animatable {}
#endif

@MainActor
final class ScreenCleanOverlayController: ObservableObject {
    typealias SleepHandler = @Sendable (Duration) async throws -> Void
    static let defaultDurationSeconds = 30

    @Published private(set) var isActive = false
    @Published private(set) var remainingSeconds = 0
    var onStateChanged: ((Bool) -> Void)?

    private struct CleanupState: Sendable { var task: Task<Void, Never>?; var isPresented = false }
    let state: ScreenCleanOverlayState
    nonisolated let presenter: any ScreenCleanOverlayPresenting
    private let defaultDurationSeconds: Int
    private let sleepHandler: SleepHandler
    private nonisolated let cleanupLock = OSAllocatedUnfairLock(initialState: CleanupState())
    private var countdownRevision: UInt64 = 0

    init(
        durationSeconds: Int = ScreenCleanOverlayController.defaultDurationSeconds,
        presenter: any ScreenCleanOverlayPresenting = AppKitScreenCleanOverlayPresenter(),
        sleepHandler: @escaping SleepHandler = { try await Task.sleep(for: $0) }
    ) {
        let normalized = max(1, durationSeconds)
        self.defaultDurationSeconds = normalized
        self.state = ScreenCleanOverlayState(totalSeconds: normalized)
        self.presenter = presenter
        self.sleepHandler = sleepHandler
    }

    deinit {
        let (task, wasPresented) = cleanupLock.withLock { s -> (Task<Void, Never>?, Bool) in
            defer { s.task = nil; s.isPresented = false }
            return (s.task, s.isPresented)
        }
        task?.cancel()
        if wasPresented {
            let p = presenter
            Task { @MainActor in p.dismissOverlays() }
        }
    }

    var isCountdownRunning: Bool { cleanupLock.withLock { $0.task != nil } }

    func start(durationSeconds: Int? = nil) {
        let seconds = max(1, durationSeconds ?? defaultDurationSeconds)
        cancelCountdownTask()
        countdownRevision &+= 1
        let activeRev = countdownRevision
        state.totalSeconds = seconds; state.remainingSeconds = seconds; remainingSeconds = seconds; isActive = true
        cleanupLock.withLock { $0.isPresented = true }
        presenter.presentOverlays(state: state) { [weak self] in self?.dismiss() }
        onStateChanged?(true)

        let handler = sleepHandler
        let task = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.countdownRevision == activeRev, self.isActive {
                do { try await handler(.seconds(1)) } catch { return }
                guard !Task.isCancelled, self.countdownRevision == activeRev, self.isActive else { return }
                self.tick()
            }
        }
        cleanupLock.withLock { $0.task = task }
    }

    func tick() {
        guard isActive else { return }
        if remainingSeconds > 1 { remainingSeconds -= 1; state.remainingSeconds = remainingSeconds }
        else { dismiss() }
    }

    func dismiss() {
        countdownRevision &+= 1
        cancelCountdownTask()
        let wasActive = isActive
        isActive = false; remainingSeconds = 0; state.remainingSeconds = 0
        cleanupLock.withLock { $0.isPresented = false }
        presenter.dismissOverlays()
        if wasActive { onStateChanged?(false) }
    }

    private func cancelCountdownTask() {
        let t = cleanupLock.withLock { s -> Task<Void, Never>? in defer { s.task = nil }; return s.task }
        t?.cancel()
    }
}
