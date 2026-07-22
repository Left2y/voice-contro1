import XCTest
@testable import NotchMixer

final class NotchScreenGeometryTests: XCTestCase {
    func testResolvesPhysicalNotchFromAuxiliaryAreas() {
        let geometry = NotchScreenGeometry.resolve(
            frameWidth: 1_512,
            safeAreaTop: 32,
            leftAuxiliaryWidth: 656,
            rightAuxiliaryWidth: 656,
            visibleMenuBarHeight: 33,
            statusBarThickness: 24
        )

        XCTAssertEqual(geometry.notchWidth, 200)
        XCTAssertEqual(geometry.notchHeight, 32)
        XCTAssertTrue(geometry.hasPhysicalNotch)
    }

    func testFallsBackToVisibleMenuBarWithoutNotch() {
        let geometry = NotchScreenGeometry.resolve(
            frameWidth: 1_920,
            safeAreaTop: 0,
            leftAuxiliaryWidth: 0,
            rightAuxiliaryWidth: 0,
            visibleMenuBarHeight: 25,
            statusBarThickness: 24
        )

        XCTAssertEqual(geometry.notchWidth, 148)
        XCTAssertEqual(geometry.notchHeight, 25)
        XCTAssertFalse(geometry.hasPhysicalNotch)
    }

    func testUsesSafeWidthWhenAuxiliaryMeasurementsAreUnavailable() {
        let geometry = NotchScreenGeometry.resolve(
            frameWidth: 1_512,
            safeAreaTop: 32,
            leftAuxiliaryWidth: 0,
            rightAuxiliaryWidth: 0,
            visibleMenuBarHeight: 33,
            statusBarThickness: 24
        )

        XCTAssertEqual(geometry.notchWidth, 200)
        XCTAssertTrue(geometry.hasPhysicalNotch)
    }
}

@MainActor
final class NotchIslandPresentationTests: XCTestCase {
    func testThreeModesGrowFromNotchToMixerPanel() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )

        let compact = presentation.visibleSize
        presentation.hoverChanged(true)
        let peek = presentation.visibleSize
        presentation.updateChannelCount(3)
        presentation.expand()
        let expanded = presentation.visibleSize

        XCTAssertEqual(presentation.mode, .expanded)
        XCTAssertGreaterThan(peek.width, compact.width)
        XCTAssertGreaterThan(peek.height, compact.height)
        XCTAssertGreaterThan(expanded.width, peek.width)
        XCTAssertGreaterThan(expanded.height, peek.height)

        presentation.collapse()
        XCTAssertEqual(presentation.mode, .compact)
        XCTAssertEqual(presentation.visibleSize, compact)
    }

    func testGeometryUpdateKeepsCurrentMode() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        presentation.expand()

        presentation.updateGeometry(
            NotchScreenGeometry(
                notchWidth: 148,
                notchHeight: 25,
                hasPhysicalNotch: false
            )
        )

        XCTAssertEqual(presentation.mode, .expanded)
        XCTAssertEqual(presentation.visibleSize.height, 317)
    }
}
