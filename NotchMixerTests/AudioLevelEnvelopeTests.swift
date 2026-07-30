import XCTest
@testable import NotchMixer

final class AudioLevelEnvelopeTests: XCTestCase {
    func testNormalizesSilenceAndClampsFullScalePeak() {
        XCTAssertEqual(AudioLevelEnvelope.normalizedLevel(forPeak: 0), 0)
        XCTAssertEqual(AudioLevelEnvelope.normalizedLevel(forPeak: .nan), 0)
        XCTAssertEqual(AudioLevelEnvelope.normalizedLevel(forPeak: 1), 1)
        XCTAssertEqual(AudioLevelEnvelope.normalizedLevel(forPeak: 2), 1)
    }

    func testEnvelopeRespondsQuicklyInBothDirections() {
        var envelope = AudioLevelEnvelope()

        let attack = envelope.push(peak: 1).last ?? 0
        let release = envelope.push(peak: 0).last ?? 0

        XCTAssertGreaterThan(attack, 0.7)
        XCTAssertLessThan(release, attack)
        XCTAssertLessThan(release, 0.25)
    }

    func testDisplayMappingExpandsTypicalMusicDynamics() {
        let quiet = AudioLevelEnvelope.displayLevel(forNormalizedLevel: 0.4)
        let medium = AudioLevelEnvelope.displayLevel(forNormalizedLevel: 0.6)
        let loud = AudioLevelEnvelope.displayLevel(forNormalizedLevel: 0.8)

        XCTAssertLessThan(quiet, 0.3)
        XCTAssertGreaterThan(loud - medium, 0.2)
        XCTAssertEqual(
            AudioLevelEnvelope.displayLevel(forNormalizedLevel: 0),
            0
        )
        XCTAssertEqual(
            AudioLevelEnvelope.displayLevel(forNormalizedLevel: 1),
            1
        )
    }

    func testAdaptiveCenterMakesMusicalChangesVisuallyDistinct() {
        var envelope = AudioLevelEnvelope()
        var steady: CGFloat = 0

        for _ in 0..<40 {
            steady = envelope.push(peak: 0.1).last ?? 0
        }
        let accent = envelope.push(peak: 0.35).last ?? 0
        let drop = envelope.push(peak: 0.025).last ?? 0

        XCTAssertGreaterThan(accent - steady, 0.25)
        XCTAssertGreaterThan(accent - drop, 0.45)
    }

    func testSustainedSilenceClearsEveryBlock() {
        var envelope = AudioLevelEnvelope()
        _ = envelope.push(peak: 0.2)

        var samples: [CGFloat] = []
        for _ in 0..<14 {
            samples = envelope.push(peak: 0)
        }

        XCTAssertEqual(samples.last, 0)
    }

    func testCompactWaveformMovesNewestBeatFromLeftToRight() {
        XCTAssertEqual(
            AudioReactiveWaveform.sampleIndex(
                forDisplayColumn: 0,
                columnCount: 7
            ),
            6
        )
        XCTAssertEqual(
            AudioReactiveWaveform.sampleIndex(
                forDisplayColumn: 6,
                columnCount: 7
            ),
            0
        )
    }

    func testCompactWaveformKeepsItsPixelGridVisuallySmall() {
        XCTAssertEqual(
            AudioReactiveWaveform.compactSize,
            CGSize(width: 23, height: 18)
        )
        XCTAssertLessThan(AudioReactiveWaveform.compactSize.width, 30)
        XCTAssertLessThan(AudioReactiveWaveform.compactSize.height, 24)
    }

    func testCompactWaveformTransitionIsContinuousAndEased() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let duration = AudioWaveformFrame.transitionDuration

        XCTAssertEqual(
            AudioWaveformFrame.transitionProgress(
                from: start,
                to: start
            ),
            0
        )
        XCTAssertEqual(
            AudioWaveformFrame.transitionProgress(
                from: start,
                to: start.addingTimeInterval(duration / 2)
            ),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            AudioWaveformFrame.transitionProgress(
                from: start,
                to: start.addingTimeInterval(duration)
            ),
            1
        )
    }

    func testCompactWaveformInterpolatesBrightnessWithoutJumping() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let frame = AudioWaveformFrame(
            previousSamples: [0, 0],
            samples: [1, 0.5],
            transitionStartedAt: start
        )
        let midpoint = start.addingTimeInterval(
            AudioWaveformFrame.transitionDuration / 2
        )

        XCTAssertEqual(
            frame.energy(at: 0, date: midpoint),
            0.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            frame.energy(at: 1, date: midpoint),
            0.25,
            accuracy: 0.000_001
        )
    }

    func testChannelHistoryMovesOldSampleRightAsNewSampleEnters() {
        let history = ChannelWaveformHistory(
            samples: [1, 0.25, 0.6]
        )

        XCTAssertEqual(
            history.energy(atColumn: 0, scrollProgress: 0),
            0.25,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            history.energy(atColumn: 0, scrollProgress: 0.5),
            0.625,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            history.energy(atColumn: 0, scrollProgress: 1),
            1,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            history.energy(atColumn: 1, scrollProgress: 1),
            history.energy(atColumn: 0, scrollProgress: 0),
            accuracy: 0.000_001
        )
    }

    func testChannelsKeepIndependentWaveformHistories() {
        var video = ChannelWaveformHistory()
        var music = ChannelWaveformHistory()

        video.push(0.9)
        music.push(0.18)

        XCTAssertNotEqual(video, music)
        XCTAssertEqual(video.samples.first, 0.9)
        XCTAssertEqual(music.samples.first, 0.18)
    }

    func testEqualRouteSignalsProduceExactlyEqualVisualAmplitudes() {
        var firstRoute = ChannelWaveformEnvelope()
        var secondRoute = ChannelWaveformEnvelope()
        let frames: [(peak: Float, rms: Float)] = [
            (0.18, 0.07),
            (0.64, 0.23),
            (0.31, 0.12),
            (0.88, 0.36),
            (0.22, 0.08)
        ]

        for frame in frames {
            XCTAssertEqual(
                firstRoute.push(peak: frame.peak, rms: frame.rms),
                secondRoute.push(peak: frame.peak, rms: frame.rms),
                accuracy: 0.000_001
            )
        }
    }

    @MainActor
    func testChannelMonitorKeepsTheRouteIdentityItWasCreatedFor() {
        let channel = AppChannelSnapshot(
            id: "com.example.music",
            bundleID: "com.example.music",
            displayName: "Music",
            processObjectIDs: [42],
            processIDs: [420],
            isRunningOutput: true
        )
        let monitor = ChannelLevelMonitor(
            mixer: AppModel(
                discovery: EnvelopeTestProcessDiscovery(),
                settingsStore: EnvelopeTestSettingsStore(),
                startsMonitoring: false,
                restoresStoredChannels: false
            ),
            channel: channel
        )

        XCTAssertEqual(monitor.channelID, channel.id)
    }

    func testChannelWaveformUsesRMSForPerceivedLoudness() {
        var speechEnvelope = ChannelWaveformEnvelope()
        var musicEnvelope = ChannelWaveformEnvelope()
        let speechLike = speechEnvelope.push(
            peak: 0.8,
            rms: 0.05
        )
        let musicLike = musicEnvelope.push(
            peak: 0.8,
            rms: 0.3
        )

        XCTAssertGreaterThan(musicLike, speechLike)
    }

    func testChannelWaveformExpandsChangesAroundItsOwnBaseline() {
        var envelope = ChannelWaveformEnvelope()
        var steady: CGFloat = 0
        for _ in 0..<20 {
            steady = envelope.push(peak: 0.3, rms: 0.14)
        }

        let accent = envelope.push(peak: 0.85, rms: 0.38)

        XCTAssertGreaterThan(accent, steady + 0.2)
    }

    func testChannelWaveformClearsAfterSustainedSilence() {
        var envelope = ChannelWaveformEnvelope()
        _ = envelope.push(peak: 0.5, rms: 0.2)

        var level: CGFloat = 1
        for _ in 0..<2 {
            level = envelope.push(peak: 0, rms: 0)
        }

        XCTAssertEqual(level, 0)
    }

    @MainActor
    func testChannelMeterSamplesFastEnoughToRetainPercussiveAttacks() {
        XCTAssertEqual(
            ChannelLevelMonitor.sampleInterval,
            1.0 / 30.0,
            accuracy: 0.000_001
        )
    }

    @MainActor
    func testChannelMeterPausesDuringNativeControlTracking() {
        XCTAssertEqual(ChannelLevelMonitor.timerRunLoopMode, .default)
        XCTAssertNotEqual(ChannelLevelMonitor.timerRunLoopMode, .common)
    }

    func testChannelWaveformReactsStronglyToABeatAfterSteadyAudio() {
        var envelope = ChannelWaveformEnvelope()
        var steady: CGFloat = 0
        for _ in 0..<20 {
            steady = envelope.push(peak: 0.22, rms: 0.09)
        }

        let beat = envelope.push(peak: 0.92, rms: 0.42)

        XCTAssertGreaterThan(beat - steady, 0.3)
        XCTAssertGreaterThan(beat, 0.85)
    }

    func testCompressedMusicStillShowsClearRelativeDynamics() {
        var envelope = ChannelWaveformEnvelope()
        var steady: CGFloat = 0
        for _ in 0..<40 {
            steady = envelope.push(peak: 0.72, rms: 0.31)
        }

        let beat = envelope.push(peak: 0.94, rms: 0.39)
        let dip = envelope.push(peak: 0.48, rms: 0.18)

        XCTAssertLessThan(steady, 0.55)
        XCTAssertGreaterThan(beat - steady, 0.35)
        XCTAssertLessThan(dip, beat - 0.25)
    }
}

private struct EnvelopeTestProcessDiscovery: AudioProcessDiscovering {
    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        []
    }
}

private struct EnvelopeTestSettingsStore: MixerSettingsStoring {
    func load() -> [String: StoredMixerSetting] {
        [:]
    }

    func save(_ settings: [String: StoredMixerSetting]) {}
}
