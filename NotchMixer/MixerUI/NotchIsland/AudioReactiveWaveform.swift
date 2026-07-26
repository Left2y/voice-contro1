import SwiftUI

struct AudioLevelEnvelope {
    static let sampleCount = 7

    private(set) var history = Array(
        repeating: CGFloat.zero,
        count: sampleCount
    )
    private var smoothedLevel: CGFloat = 0
    private var adaptiveCenter: CGFloat = 0
    private var previousSmoothedLevel: CGFloat = 0
    private var hasAdaptiveCenter = false
    private var silentSampleCount = 0

    static func normalizedLevel(forPeak peak: Float) -> CGFloat {
        guard peak.isFinite, peak > 0 else { return 0 }
        let decibels = 20 * log10(Double(max(peak, 0.000_01)))
        let normalized = min(max((decibels + 52) / 44, 0), 1)
        return CGFloat(normalized)
    }

    static func displayLevel(forNormalizedLevel level: CGFloat) -> CGFloat {
        let expanded = min(max((level - 0.08) / 0.92, 0), 1)
        return pow(expanded, 1.35)
    }

    mutating func push(peak: Float) -> [CGFloat] {
        let target = Self.normalizedLevel(forPeak: peak)
        let response: CGFloat = target > smoothedLevel ? 0.84 : 0.42
        smoothedLevel += (target - smoothedLevel) * response
        if smoothedLevel < 0.006 {
            smoothedLevel = 0
        }

        if target == 0 {
            silentSampleCount += 1
        } else {
            silentSampleCount = 0
        }

        if silentSampleCount >= 8 {
            adaptiveCenter = 0
            hasAdaptiveCenter = false
        } else if !hasAdaptiveCenter, smoothedLevel > 0 {
            adaptiveCenter = smoothedLevel
            hasAdaptiveCenter = true
        } else if hasAdaptiveCenter {
            adaptiveCenter += (smoothedLevel - adaptiveCenter) * 0.08
        }

        let base = Self.displayLevel(forNormalizedLevel: smoothedLevel)
        let transient = smoothedLevel - previousSmoothedLevel
        previousSmoothedLevel = smoothedLevel
        let contrast = (smoothedLevel - adaptiveCenter) * 8
            + transient * 4
        var displayLevel = min(
            max(base * 0.55 + 0.22 + contrast, 0),
            1
        )
        if smoothedLevel == 0 || silentSampleCount >= 8 {
            displayLevel = 0
        }

        history.removeFirst()
        history.append(displayLevel)
        return history
    }
}

@MainActor
private final class AudioLevelMonitor: ObservableObject {
    @Published private(set) var samples = Array(
        repeating: CGFloat.zero,
        count: AudioLevelEnvelope.sampleCount
    )

    private weak var mixer: AppModel?
    private var envelope = AudioLevelEnvelope()
    private var timer: Timer?
    private var pollTask: Task<Void, Never>?

    init(mixer: AppModel) {
        self.mixer = mixer
    }

    func start() {
        guard timer == nil else { return }
        sample()

        let timer = Timer(
            timeInterval: 1.0 / 30.0,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.sample()
            }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pollTask?.cancel()
        pollTask = nil
    }

    private func sample() {
        guard pollTask == nil, let mixer else { return }
        guard mixer.hasControlledChannels else {
            samples = envelope.push(peak: 0)
            return
        }

        pollTask = Task { @MainActor [weak self, weak mixer] in
            guard let self, let mixer else { return }
            let peak = await mixer.combinedOutputLevel()
            guard !Task.isCancelled else { return }
            self.samples = self.envelope.push(peak: peak)
            self.pollTask = nil
        }
    }
}

/// Polls one channel's output level and smooths it through the same envelope
/// as the compact waveform, so the segmented volume bar can dance with the
/// music that channel is playing.
@MainActor
final class ChannelLevelMonitor: ObservableObject {
    struct LevelState: Equatable {
        var level: CGFloat = 0
        /// Horizontal column offset; always advances from left to right.
        var phase: CGFloat = 0
    }

    @Published private(set) var state = LevelState()

    private weak var mixer: AppModel?
    private let channel: AppChannelSnapshot
    private var envelope = AudioLevelEnvelope()
    private var timer: Timer?
    private var pollTask: Task<Void, Never>?
    private var lastTickUptime: TimeInterval?
    private var lastLevelPollUptime: TimeInterval = 0

    init(mixer: AppModel, channel: AppChannelSnapshot) {
        self.mixer = mixer
        self.channel = channel
    }

    func start() {
        guard timer == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastTickUptime = now
        lastLevelPollUptime = now
        sampleLevel()

        let timer = Timer(
            timeInterval: 1.0 / 60.0,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        timer.tolerance = 0.001
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pollTask?.cancel()
        pollTask = nil
        lastTickUptime = nil
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(
            max(now - (lastTickUptime ?? now), 0),
            0.1
        )
        lastTickUptime = now

        let speed = Self.horizontalScrollSpeed(for: state.level)
        let nextPhase = (
            state.phase + CGFloat(elapsed) * speed
        ).truncatingRemainder(dividingBy: 4_096)
        state = LevelState(level: state.level, phase: nextPhase)

        if now - lastLevelPollUptime >= 1.0 / 30.0 {
            lastLevelPollUptime = now
            sampleLevel()
        }
    }

    static func horizontalScrollSpeed(for level: CGFloat) -> CGFloat {
        let clampedLevel = min(max(level, 0), 1)
        return 2.4 + clampedLevel * 3.6
    }

    private func sampleLevel() {
        guard pollTask == nil, let mixer else { return }
        pollTask = Task { @MainActor [weak self, weak mixer] in
            guard let self, let mixer else { return }
            let peak = await mixer.metricsSnapshot(for: channel)?.outputPeak ?? 0
            guard !Task.isCancelled else { return }
            let level = self.envelope.push(peak: peak).last ?? 0
            self.state = LevelState(
                level: level,
                phase: self.state.phase
            )
            self.pollTask = nil
        }
    }
}

struct AudioReactiveWaveform: View {
    @StateObject private var monitor: AudioLevelMonitor

    let accent: Color
    let size: CGSize

    init(
        mixer: AppModel,
        accent: Color,
        size: CGSize = CGSize(width: 30, height: 24)
    ) {
        _monitor = StateObject(
            wrappedValue: AudioLevelMonitor(mixer: mixer)
        )
        self.accent = accent
        self.size = size
    }

    var body: some View {
        Canvas { context, canvasSize in
            let columnCount = AudioLevelEnvelope.sampleCount
            let rowCount = 5
            let horizontalGap = max(0.8, canvasSize.width * 0.035)
            let verticalGap = max(0.8, canvasSize.height * 0.04)
            let blockSize = max(
                1.5,
                min(
                    (
                        canvasSize.width
                            - horizontalGap * CGFloat(columnCount - 1)
                    ) / CGFloat(columnCount),
                    (
                        canvasSize.height
                            - verticalGap * CGFloat(rowCount - 1)
                    ) / CGFloat(rowCount)
                )
            )
            let contentWidth = blockSize * CGFloat(columnCount)
                + horizontalGap * CGFloat(columnCount - 1)
            let contentHeight = blockSize * CGFloat(rowCount)
                + verticalGap * CGFloat(rowCount - 1)
            let origin = CGPoint(
                x: (canvasSize.width - contentWidth) / 2,
                y: (canvasSize.height - contentHeight) / 2
            )

            for column in 0..<columnCount {
                let sampleIndex = Self.sampleIndex(
                    forDisplayColumn: column,
                    columnCount: columnCount
                )
                let energy = min(max(monitor.samples[sampleIndex], 0), 1)
                let illuminatedRows = energy * CGFloat(rowCount)

                for row in 0..<rowCount {
                    let rowFromBottom = rowCount - row - 1
                    let illumination = min(
                        max(illuminatedRows - CGFloat(rowFromBottom), 0),
                        1
                    )
                    let rect = CGRect(
                        x: origin.x
                            + CGFloat(column) * (blockSize + horizontalGap),
                        y: origin.y
                            + CGFloat(row) * (blockSize + verticalGap),
                        width: blockSize,
                        height: blockSize
                    )
                    let path = Path(
                        roundedRect: rect,
                        cornerRadius: blockSize * 0.3
                    )
                    context.fill(
                        path,
                        with: .color(
                            accent.opacity(0.11 + illumination * 0.89)
                        )
                    )
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .onAppear {
            monitor.start()
        }
        .onDisappear {
            monitor.stop()
        }
    }

    /// The envelope stores oldest-to-newest, so reading it in reverse places
    /// the newest beat at the left edge and moves older beats to the right.
    static func sampleIndex(
        forDisplayColumn column: Int,
        columnCount: Int
    ) -> Int {
        guard columnCount > 0 else { return 0 }
        let clampedColumn = min(max(column, 0), columnCount - 1)
        return columnCount - clampedColumn - 1
    }
}
