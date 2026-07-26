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
                level: 0.5,
                phase: 2,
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

    func testEqualizerBarsNeverFillEveryRow() {
        for column in 0..<80 {
            let height = SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: column,
                level: 1,
                phase: 3.2
            )
            XCTAssertGreaterThanOrEqual(height, 1)
            XCTAssertLessThanOrEqual(height, 4)
        }
    }

    func testSilentEqualizerDoesNotDrawGreenBaseline() {
        let heights = (0..<80).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 0,
                phase: 4
            )
        }

        XCTAssertEqual(Set(heights), [0])
    }

    func testEqualizerBarsHaveControlledVariation() {
        let heights = Set((0..<80).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 1,
                phase: 2.4
            )
        })

        XCTAssertGreaterThanOrEqual(heights.count, 3)
        XCTAssertGreaterThanOrEqual(
            (heights.max() ?? 0) - (heights.min() ?? 0),
            2
        )
    }

    func testMusicLevelMakesEqualizerBarsTaller() {
        let quietHeights = (0..<80).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 0,
                phase: 1
            )
        }
        let loudHeights = (0..<80).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 1,
                phase: 1
            )
        }
        let quietAverage = Double(quietHeights.reduce(0, +))
            / Double(quietHeights.count)
        let loudAverage = Double(loudHeights.reduce(0, +))
            / Double(loudHeights.count)

        XCTAssertGreaterThan(loudAverage, quietAverage + 0.5)
    }

    func testPhaseChangesEqualizerPattern() {
        let first = (0..<32).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 0.7,
                phase: 0
            )
        }
        let second = (0..<32).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 0.7,
                phase: 1
            )
        }

        XCTAssertNotEqual(first, second)
    }

    func testPhaseMovesEqualizerPatternOneColumnToTheRight() {
        let initial = (0..<31).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 0.7,
                phase: 0
            )
        }
        let movedRight = (1..<32).map {
            SegmentedVolumeSliderNSView.equalizerBarHeight(
                column: $0,
                level: 0.7,
                phase: 1
            )
        }

        XCTAssertEqual(movedRight, initial)
    }

    func testActiveBlocksHaveVisibleDepthVariation() {
        let tones = (0..<40).flatMap { column in
            (0..<4).map { row in
                SegmentedVolumeSliderNSView.blockTone(
                    row: row,
                    column: column,
                    phase: 2.3
                )
            }
        }

        XCTAssertGreaterThan(
            (tones.max() ?? 0) - (tones.min() ?? 0),
            0.75
        )
    }

    func testBlockDepthTextureMovesToTheRightWithTheBars() {
        let initial = SegmentedVolumeSliderNSView.blockTone(
            row: 2,
            column: 8,
            phase: 0
        )
        let movedRight = SegmentedVolumeSliderNSView.blockTone(
            row: 2,
            column: 9,
            phase: 1
        )

        XCTAssertEqual(movedRight, initial, accuracy: 0.000_001)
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
