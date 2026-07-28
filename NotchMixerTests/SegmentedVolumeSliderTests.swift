import AppKit
import SwiftUI
import XCTest
@testable import NotchMixer

@MainActor
final class SegmentedVolumeSliderTests: XCTestCase {
    func testNativeSliderOwnsHitRegionAndUpdatesBinding() {
        var value: Float = 0.47
        let view = NSHostingView(
            rootView: SegmentedVolumeSlider(
                value: Binding(
                    get: { value },
                    set: { value = $0 }
                ),
                waveformSamples: Array(repeating: 0.5, count: 128),
                scrollProgress: 1,
                isMuted: false,
                accent: .green,
                accessibilityLabel: "测试音量"
            )
            .frame(width: 320, height: 30)
        )
        view.frame = NSRect(x: 0, y: 0, width: 320, height: 30)
        view.layoutSubtreeIfNeeded()

        guard let slider = nativeSlider(in: view) else {
            return XCTFail("Expected the segmented control to be a native NSSlider")
        }

        XCTAssertTrue(slider is SegmentedVolumeSliderNSView)
        XCTAssertTrue(slider.isContinuous)
        slider.doubleValue = 0.73
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(value, 0.73, accuracy: 0.001)
    }

    func testTrackpadPointerPositionJumpsToExpectedVolume() {
        var value: Float = 0
        let slider = SegmentedVolumeSliderNSView(
            frame: NSRect(x: 0, y: 0, width: 320, height: 30)
        )
        slider.onValueChange = { value = $0 }

        XCTAssertTrue(slider.setValueFromPointer(at: 160))
        XCTAssertEqual(value, 0.5, accuracy: 0.001)

        XCTAssertTrue(slider.setValueFromPointer(at: 0))
        XCTAssertEqual(value, 0, accuracy: 0.001)

        XCTAssertTrue(slider.setValueFromPointer(at: 320))
        XCTAssertEqual(value, 1, accuracy: 0.001)
    }

    func testPointerMappingMatchesDrawnThumbInsets() {
        XCTAssertEqual(
            SegmentedVolumeSliderNSView.normalizedValue(
                at: 6.6,
                width: 320
            ),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            SegmentedVolumeSliderNSView.normalizedValue(
                at: 313.4,
                width: 320
            ),
            1,
            accuracy: 0.001
        )
    }

    func testSemanticRowsAlwaysStartAtVisualBottom() {
        XCTAssertEqual(
            SegmentedVolumeSliderNSView.rowOriginY(
                for: 0,
                originY: 5,
                rowPitch: 4,
                rowCount: 5,
                isFlipped: false
            ),
            5
        )
        XCTAssertEqual(
            SegmentedVolumeSliderNSView.rowOriginY(
                for: 0,
                originY: 5,
                rowPitch: 4,
                rowCount: 5,
                isFlipped: true
            ),
            21
        )
        XCTAssertEqual(
            SegmentedVolumeSliderNSView.rowOriginY(
                for: 4,
                originY: 5,
                rowPitch: 4,
                rowCount: 5,
                isFlipped: true
            ),
            5
        )
    }

    func testFilledMatrixKeepsEveryCellVisibleAtSilence() {
        for row in 0..<5 {
            let alpha = SegmentedVolumeSliderNSView.matrixCellOpacity(
                intensity: 0,
                isFilled: true,
                row: row,
                isMuted: false
            )
            XCTAssertGreaterThanOrEqual(alpha, 0.11)
        }
    }

    func testCellsAfterThumbRemainQuieterThanFilledMatrix() {
        let filled = SegmentedVolumeSliderNSView.matrixCellOpacity(
            intensity: 0,
            isFilled: true,
            row: 2,
            isMuted: false
        )
        let unfilled = SegmentedVolumeSliderNSView.matrixCellOpacity(
            intensity: 1,
            isFilled: false,
            row: 2,
            isMuted: false
        )

        XCTAssertGreaterThan(filled, unfilled * 3)
    }

    func testMatrixOpacityReflectsCapturedVariation() {
        let pattern: [CGFloat] = [0, 0.08, 0.28, 0.58, 1]
        let samples = (0..<128).map { pattern[$0 % pattern.count] }
        let intensities = (0..<20).flatMap { column in
            (0..<5).map { row in
                SegmentedVolumeSliderNSView.matrixCellIntensity(
                    column: column,
                    row: row,
                    samples: samples,
                    scrollProgress: 1
                )
            }
        }

        XCTAssertGreaterThan(
            (intensities.max() ?? 0) - (intensities.min() ?? 0),
            0.5
        )
    }

    func testLouderHistoryMakesMatrixBrighter() {
        let quietSamples = Array(repeating: CGFloat(0.08), count: 128)
        let loudSamples = Array(repeating: CGFloat(0.8), count: 128)
        let quiet = SegmentedVolumeSliderNSView.matrixCellIntensity(
            column: 10,
            row: 2,
            samples: quietSamples,
            scrollProgress: 1
        )
        let loud = SegmentedVolumeSliderNSView.matrixCellIntensity(
            column: 10,
            row: 2,
            samples: loudSamples,
            scrollProgress: 1
        )

        XCTAssertGreaterThan(loud, quiet + 0.3)
    }

    func testRowsProduceDifferentLuminanceTexture() {
        let samples = (0..<128).map { index in
            CGFloat(index % 5) / 4
        }
        let rows = (0..<5).map { row in
            SegmentedVolumeSliderNSView.matrixCellIntensity(
                column: 7,
                row: row,
                samples: samples,
                scrollProgress: 0.6
            )
        }

        XCTAssertGreaterThan(Set(rows).count, 2)
    }

    func testLowEnergyIsBottomWeightedWithoutHidingUpperCells() {
        let samples = Array(repeating: CGFloat(0.2), count: 128)
        let bottom = SegmentedVolumeSliderNSView.matrixCellIntensity(
            column: 7,
            row: 0,
            samples: samples,
            scrollProgress: 1
        )
        let top = SegmentedVolumeSliderNSView.matrixCellIntensity(
            column: 7,
            row: 4,
            samples: samples,
            scrollProgress: 1
        )

        XCTAssertGreaterThan(bottom - top, 0.65)
        XCTAssertGreaterThan(
            SegmentedVolumeSliderNSView.matrixCellOpacity(
                intensity: top,
                isFilled: true,
                row: 4,
                isMuted: false
            ),
            0.1
        )
    }

    func testBeatOnsetBrightensUpperRows() {
        let onset = [CGFloat(0.72), 0.1]
            + Array(repeating: CGFloat(0.1), count: 126)
        let steady = Array(repeating: CGFloat(0.72), count: 128)
        let onsetTop = SegmentedVolumeSliderNSView.matrixCellIntensity(
            column: 0,
            row: 4,
            samples: onset,
            scrollProgress: 1
        )
        let steadyTop = SegmentedVolumeSliderNSView.matrixCellIntensity(
            column: 0,
            row: 4,
            samples: steady,
            scrollProgress: 1
        )

        XCTAssertGreaterThan(onsetTop, steadyTop + 0.1)
    }

    func testScrollProgressChangesMatrixTexture() {
        let samples = (0..<128).map { index in
            CGFloat(index % 7) / 6
        }
        let first = (0..<32).map {
            SegmentedVolumeSliderNSView.matrixCellIntensity(
                column: $0,
                row: 3,
                samples: samples,
                scrollProgress: 0
            )
        }
        let second = (0..<32).map {
            SegmentedVolumeSliderNSView.matrixCellIntensity(
                column: $0,
                row: 3,
                samples: samples,
                scrollProgress: 1
            )
        }

        XCTAssertNotEqual(first, second)
    }

    func testActiveBlockGradientRunsBrightBottomToDarkTop() {
        let tones = (0..<5).map {
            SegmentedVolumeSliderNSView.blockTone(row: $0)
        }

        XCTAssertEqual(tones.first, 1)
        XCTAssertEqual(tones.last, 0)
        XCTAssertEqual(tones, tones.sorted(by: >))
    }

    func testBlockGradientClampsOutsideTheGrid() {
        XCTAssertEqual(
            SegmentedVolumeSliderNSView.blockTone(row: -1),
            1
        )
        XCTAssertEqual(
            SegmentedVolumeSliderNSView.blockTone(row: 8),
            0
        )
    }

    func testMatrixOpacityChangesContinuouslyWithoutThresholds() {
        let first = SegmentedVolumeSliderNSView.matrixCellOpacity(
            intensity: 0.49,
            isFilled: true,
            row: 2,
            isMuted: false
        )
        let second = SegmentedVolumeSliderNSView.matrixCellOpacity(
            intensity: 0.51,
            isFilled: true,
            row: 2,
            isMuted: false
        )

        XCTAssertGreaterThan(second, first)
        XCTAssertLessThan(second - first, 0.02)
    }

    private func nativeSlider(in view: NSView) -> NSSlider? {
        if let slider = view as? NSSlider {
            return slider
        }
        for subview in view.subviews {
            if let slider = nativeSlider(in: subview) {
                return slider
            }
        }
        return nil
    }
}
