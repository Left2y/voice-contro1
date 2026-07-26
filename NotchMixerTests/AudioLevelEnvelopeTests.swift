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
}
