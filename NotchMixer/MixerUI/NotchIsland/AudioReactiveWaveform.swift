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

struct AudioWaveformFrame: Equatable {
    static let transitionDuration: TimeInterval = 1.0 / 10.0

    let previousSamples: [CGFloat]
    let samples: [CGFloat]
    let transitionStartedAt: Date

    static func silence(at date: Date = .now) -> AudioWaveformFrame {
        let samples = Array(
            repeating: CGFloat.zero,
            count: AudioLevelEnvelope.sampleCount
        )
        return AudioWaveformFrame(
            previousSamples: samples,
            samples: samples,
            transitionStartedAt: date
        )
    }

    var hasVisibleEnergy: Bool {
        previousSamples.contains(where: { $0 > 0.001 })
            || samples.contains(where: { $0 > 0.001 })
    }

    func renderedSamples(at date: Date) -> [CGFloat] {
        let progress = Self.transitionProgress(
            from: transitionStartedAt,
            to: date
        )
        let count = min(previousSamples.count, samples.count)
        guard count > 0 else { return [] }

        return (0..<count).map { index in
            previousSamples[index]
                + (samples[index] - previousSamples[index]) * progress
        }
    }

    func energy(at sampleIndex: Int, date: Date) -> CGFloat {
        let count = min(previousSamples.count, samples.count)
        guard count > 0 else { return 0 }
        let index = min(max(sampleIndex, 0), count - 1)
        let progress = Self.transitionProgress(
            from: transitionStartedAt,
            to: date
        )
        return previousSamples[index]
            + (samples[index] - previousSamples[index]) * progress
    }

    static func transitionProgress(
        from start: Date,
        to date: Date
    ) -> CGFloat {
        let linear = min(
            max(date.timeIntervalSince(start) / transitionDuration, 0),
            1
        )
        let progress = CGFloat(linear)
        return progress * progress * (3 - 2 * progress)
    }
}

@MainActor
private final class AudioLevelMonitor: ObservableObject {
    @Published private(set) var frame = AudioWaveformFrame.silence()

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
            timeInterval: AudioWaveformFrame.transitionDuration,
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
            publish(envelope.push(peak: 0))
            return
        }

        pollTask = Task { @MainActor [weak self, weak mixer] in
            guard let self, let mixer else { return }
            let peak = await mixer.combinedOutputLevel()
            guard !Task.isCancelled else { return }
            self.publish(self.envelope.push(peak: peak))
            self.pollTask = nil
        }
    }

    private func publish(_ samples: [CGFloat]) {
        let now = Date.now
        frame = AudioWaveformFrame(
            previousSamples: frame.renderedSamples(at: now),
            samples: samples,
            transitionStartedAt: now
        )
    }
}

struct ChannelWaveformEnvelope {
    private var displayedEnergy: CGFloat = 0
    private var slowEnergy: CGFloat = 0
    private var previousInstantaneous: CGFloat = 0
    private var hasPreviousSample = false
    private var silentSampleCount = 0

    mutating func push(
        peak: Float,
        rms: Float
    ) -> CGFloat {
        let safePeak = peak.isFinite ? min(max(peak, 0), 1) : 0
        let safeRMS = rms.isFinite ? min(max(rms, 0), 1) : 0
        let isSilent = safePeak < 0.000_01 && safeRMS < 0.000_01
        silentSampleCount = isSilent ? silentSampleCount + 1 : 0

        let peakLevel = AudioLevelEnvelope.normalizedLevel(forPeak: safePeak)
        let rmsLevel = AudioLevelEnvelope.normalizedLevel(forPeak: safeRMS)
        // RMS follows perceived loudness while peak preserves short attacks.
        // Expanding the combined level avoids the compressed, almost-flat
        // result produced by adapting every song back toward a fixed centre.
        let instantaneous = pow(
            min(max(rmsLevel * 0.78 + peakLevel * 0.22, 0), 1),
            1.55
        )
        let isFirstSample = !hasPreviousSample
        let onset = isFirstSample
            ? 0
            : max(instantaneous - previousInstantaneous, 0)
        let crest = min(max((peakLevel - rmsLevel) * 1.7, 0), 1)
        previousInstantaneous = instantaneous
        hasPreviousSample = true

        if isSilent {
            displayedEnergy *= 0.28
            if silentSampleCount >= 2 {
                displayedEnergy = 0
                slowEnergy = 0
                previousInstantaneous = 0
                hasPreviousSample = false
            }
            return displayedEnergy
        }

        let target: CGFloat
        if isFirstSample {
            slowEnergy = instantaneous
            target = instantaneous * 0.70 + crest * 0.05
        } else {
            // Modern masters often keep absolute RMS almost constant. Compare
            // each 33 ms window with a deliberately slow local baseline so a
            // kick or syllable remains visible even in compressed material.
            let relativePulse = 0.26
                + (instantaneous - slowEnergy) * 6.8
                + onset * 3.0
            target = min(
                max(
                    relativePulse * 0.82
                        + instantaneous * 0.18
                        + crest * 0.05,
                    0
                ),
                1
            )
            slowEnergy += (instantaneous - slowEnergy) * 0.045
        }
        let response: CGFloat = target > displayedEnergy ? 0.92 : 0.60
        displayedEnergy += (target - displayedEnergy) * response
        return min(max(displayedEnergy, 0), 1)
    }
}

struct ChannelWaveformHistory: Equatable {
    static let sampleCount = 128

    private(set) var samples: [CGFloat]

    init(samples: [CGFloat] = []) {
        let normalized = samples.prefix(Self.sampleCount).map {
            min(max($0, 0), 1)
        }
        self.samples = normalized
            + Array(
                repeating: 0,
                count: max(Self.sampleCount - normalized.count, 0)
            )
    }

    mutating func push(_ sample: CGFloat) {
        samples.insert(min(max(sample, 0), 1), at: 0)
        if samples.count > Self.sampleCount {
            samples.removeLast(samples.count - Self.sampleCount)
        }
    }

    /// A newly captured sample starts just outside the left edge. During the
    /// next sample interval, the previous columns travel one slot to the
    /// right while the new value eases into column zero.
    func energy(
        atColumn column: Int,
        scrollProgress: CGFloat
    ) -> CGFloat {
        Self.energy(
            in: samples,
            atPosition: CGFloat(max(column, 0)),
            scrollProgress: scrollProgress
        )
    }

    static func energy(
        in samples: [CGFloat],
        atColumn column: Int,
        scrollProgress: CGFloat
    ) -> CGFloat {
        energy(
            in: samples,
            atPosition: CGFloat(max(column, 0)),
            scrollProgress: scrollProgress
        )
    }

    static func energy(
        in samples: [CGFloat],
        atPosition position: CGFloat,
        scrollProgress: CGFloat
    ) -> CGFloat {
        guard !samples.isEmpty else { return 0 }
        let progress = Self.easedProgress(scrollProgress)
        let coordinate = max(position, 0) + (1 - progress)
        let lowerIndex = Int(floor(coordinate))
        guard lowerIndex < samples.count else { return 0 }
        let upperIndex = min(lowerIndex + 1, samples.count - 1)
        let fraction = coordinate - CGFloat(lowerIndex)
        return samples[lowerIndex]
            + (samples[upperIndex] - samples[lowerIndex]) * fraction
    }

    static func easedProgress(_ progress: CGFloat) -> CGFloat {
        let clamped = min(max(progress, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }
}

/// Polls one channel's own output metrics and stores an independent amplitude
/// history. The slider renders that real history instead of applying the same
/// decorative waveform to every application.
@MainActor
final class ChannelLevelMonitor: ObservableObject {
    struct LevelState: Equatable {
        var history = ChannelWaveformHistory()
        var scrollProgress: CGFloat = 1
    }

    /// Thirty meter samples per second retain drum and speech attacks without
    /// forcing the UI to redraw at audio-callback frequency.
    static let sampleInterval: TimeInterval = 1.0 / 30.0
    static let meterPollInterval: TimeInterval = 1.0 / 60.0

    @Published private(set) var state = LevelState()

    private weak var mixer: AppModel?
    /// Immutable route identity. A refreshed process snapshot may change its
    /// process IDs, but this monitor must never move to another app's worker.
    let channelID: String
    private var envelope = ChannelWaveformEnvelope()
    private var timer: Timer?
    private var pollTask: Task<Void, Never>?
    private var lastTickUptime: TimeInterval?
    private var lastLevelPollUptime: TimeInterval = 0
    private var lastMeterUpdateCount: UInt64 = 0

    init(mixer: AppModel, channel: AppChannelSnapshot) {
        self.mixer = mixer
        channelID = channel.id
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

        let nextProgress = min(
            state.scrollProgress
                + CGFloat(elapsed / Self.sampleInterval),
            1
        )
        if abs(nextProgress - state.scrollProgress) > 0.0001 {
            state = LevelState(
                history: state.history,
                scrollProgress: nextProgress
            )
        }

        if now - lastLevelPollUptime >= Self.meterPollInterval {
            lastLevelPollUptime = now
            sampleLevel()
        }
    }

    private func sampleLevel() {
        guard pollTask == nil, let mixer else { return }
        pollTask = Task { @MainActor [weak self, weak mixer] in
            guard let self, let mixer else { return }
            let metrics = await mixer.metricsSnapshot(
                forChannelID: self.channelID
            )
            guard !Task.isCancelled else { return }
            self.pollTask = nil
            guard let metrics else { return }
            guard metrics.meterUpdateCount != self.lastMeterUpdateCount else {
                return
            }
            self.lastMeterUpdateCount = metrics.meterUpdateCount
            let level = self.envelope.push(
                // Visualise the app's source signal, not the post-fader output.
                // Moving the volume thumb must not change the apparent rhythm.
                peak: metrics.meterInputPeak,
                rms: metrics.meterInputRMS
            )
            var history = self.state.history
            history.push(level)
            self.state = LevelState(
                history: history,
                scrollProgress: 0
            )
        }
    }
}

struct AudioReactiveWaveform: View {
    nonisolated static let compactSize = CGSize(width: 23, height: 18)

    @StateObject private var monitor: AudioLevelMonitor

    let accent: Color
    let size: CGSize

    init(
        mixer: AppModel,
        accent: Color,
        size: CGSize = AudioReactiveWaveform.compactSize
    ) {
        _monitor = StateObject(
            wrappedValue: AudioLevelMonitor(mixer: mixer)
        )
        self.accent = accent
        self.size = size
    }

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: 1.0 / 30.0,
                paused: !monitor.frame.hasVisibleEnergy
            )
        ) { timeline in
            waveformCanvas(at: timeline.date)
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

    private func waveformCanvas(at date: Date) -> some View {
        Canvas(rendersAsynchronously: true) { context, canvasSize in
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
                let energy = min(
                    max(
                        monitor.frame.energy(
                            at: sampleIndex,
                            date: date
                        ),
                        0
                    ),
                    1
                )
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
    }

    /// The envelope stores oldest-to-newest, so reading it in reverse places
    /// the newest beat at the left edge and moves older beats to the right.
    nonisolated static func sampleIndex(
        forDisplayColumn column: Int,
        columnCount: Int
    ) -> Int {
        guard columnCount > 0 else { return 0 }
        let clampedColumn = min(max(column, 0), columnCount - 1)
        return columnCount - clampedColumn - 1
    }
}
