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

    func testIslandVisibilityRequiresPhysicalNotchAndUnlockedSession() {
        let notch = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let noNotch = NotchScreenGeometry(
            notchWidth: 148,
            notchHeight: 25,
            hasPhysicalNotch: false
        )

        XCTAssertTrue(NotchIslandVisibility.shouldShow(geometry: notch, isSessionLocked: false))
        XCTAssertFalse(NotchIslandVisibility.shouldShow(geometry: notch, isSessionLocked: true))
        XCTAssertFalse(NotchIslandVisibility.shouldShow(geometry: noNotch, isSessionLocked: false))
    }

    func testIslandHitRegionExcludesTransparentRoundedCorners() {
        let size = CGSize(width: 468, height: 252)
        let curl = NotchIslandShape.topCurl

        XCTAssertTrue(
            NotchIslandHitRegion.contains(
                CGPoint(x: size.width / 2, y: size.height / 2),
                size: size
            )
        )
        XCTAssertFalse(NotchIslandHitRegion.contains(CGPoint(x: 1, y: 1), size: size))
        XCTAssertTrue(
            NotchIslandHitRegion.contains(
                CGPoint(x: curl, y: 1),
                size: size
            )
        )
        XCTAssertFalse(
            NotchIslandHitRegion.contains(
                CGPoint(x: 1, y: curl + 1),
                size: size
            )
        )
        XCTAssertFalse(
            NotchIslandHitRegion.contains(
                CGPoint(x: 1, y: size.height - 1),
                size: size
            )
        )
        XCTAssertFalse(NotchIslandHitRegion.contains(CGPoint(x: -1, y: 20), size: size))
    }

    func testIslandHitRegionCentersSurfaceInsideFixedWindow() {
        let container = CGSize(width: 500, height: 480)
        let surface = CGSize(width: 300, height: 32)

        XCTAssertTrue(
            NotchIslandHitRegion.contains(
                CGPoint(x: 250, y: 16),
                containerSize: container,
                surfaceSize: surface
            )
        )
        XCTAssertFalse(
            NotchIslandHitRegion.contains(
                CGPoint(x: 40, y: 16),
                containerSize: container,
                surfaceSize: surface
            )
        )
        XCTAssertFalse(
            NotchIslandHitRegion.contains(
                CGPoint(x: 250, y: 60),
                containerSize: container,
                surfaceSize: surface
            )
        )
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
        XCTAssertEqual(expanded.width, 468 + NotchIslandShape.topCurl * 2)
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

    func testFixedWindowContainsEveryAnimatedState() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )

        let window = presentation.windowSize
        var sizes = [presentation.visibleSize]
        presentation.hoverChanged(true)
        sizes.append(presentation.visibleSize)
        presentation.updateChannelCount(20)
        presentation.expand()
        sizes.append(presentation.visibleSize)

        for size in sizes {
            XCTAssertLessThanOrEqual(size.width, window.width)
            XCTAssertLessThanOrEqual(size.height, window.height)
        }
    }
}

final class NotchIslandMouseEventPolicyTests: XCTestCase {
    func testExpandedPanelNeverBecomesClickThrough() {
        XCTAssertFalse(
            NotchIslandMouseEventPolicy.ignoresMouseEvents(
                mode: .expanded,
                isCursorInside: false
            )
        )
        XCTAssertFalse(
            NotchIslandMouseEventPolicy.ignoresMouseEvents(
                mode: .expanded,
                isCursorInside: true
            )
        )
    }

    func testCompactPanelOnlyCapturesMouseInsideVisibleSurface() {
        XCTAssertTrue(
            NotchIslandMouseEventPolicy.ignoresMouseEvents(
                mode: .compact,
                isCursorInside: false
            )
        )
        XCTAssertFalse(
            NotchIslandMouseEventPolicy.ignoresMouseEvents(
                mode: .compact,
                isCursorInside: true
            )
        )
    }
}
