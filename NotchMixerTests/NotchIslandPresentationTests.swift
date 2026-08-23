import XCTest
import SwiftUI
@testable import NotchMixer

final class NotchIslandCompactStatusTests: XCTestCase {
    func testControlledRoutesTakePriorityOverStaleRunningOutputSnapshot() {
        let status = NotchIslandCompactStatusSnapshot(
            controlledChannelCount: 3,
            runningOutputCount: 0
        )

        XCTAssertEqual(status.routeCount, 3)
        XCTAssertTrue(status.hasActivity)
        XCTAssertEqual(status.accessibilityDescription, "当前有 3 路应用已接管")
    }

    func testRunningOutputsRemainVisibleBeforeAnyRouteIsControlled() {
        let status = NotchIslandCompactStatusSnapshot(
            controlledChannelCount: 0,
            runningOutputCount: 2
        )

        XCTAssertEqual(status.routeCount, 2)
        XCTAssertTrue(status.hasActivity)
        XCTAssertEqual(status.accessibilityDescription, "当前有 2 个应用发声")
    }

    func testIdleStatusShowsZeroWithoutActivity() {
        let status = NotchIslandCompactStatusSnapshot(
            controlledChannelCount: 0,
            runningOutputCount: 0
        )

        XCTAssertEqual(status.routeCount, 0)
        XCTAssertFalse(status.hasActivity)
        XCTAssertEqual(status.accessibilityDescription, "当前没有应用发声")
    }
}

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

    func testDisplayAnchorUsesTheMeasuredPhysicalNotchCenter() {
        let screen = CGRect(x: 0, y: 0, width: 1_512, height: 982)
        let left = CGRect(x: 0, y: 950, width: 663, height: 32)
        let right = CGRect(x: 848, y: 950, width: 664, height: 32)

        XCTAssertEqual(
            NotchDisplayAnchor.horizontalCenter(
                screenFrame: screen,
                leftAuxiliaryArea: left,
                rightAuxiliaryArea: right
            ),
            755.5
        )
    }

    func testDisplayAnchorFallsBackToScreenCenterWithoutValidAuxiliaryAreas() {
        let screen = CGRect(x: -300, y: 0, width: 1_920, height: 1_080)

        XCTAssertEqual(
            NotchDisplayAnchor.horizontalCenter(
                screenFrame: screen,
                leftAuxiliaryArea: nil,
                rightAuxiliaryArea: nil
            ),
            screen.midX
        )
        XCTAssertEqual(
            NotchDisplayAnchor.horizontalCenter(
                screenFrame: screen,
                leftAuxiliaryArea: CGRect(x: 500, y: 1_050, width: 300, height: 30),
                rightAuxiliaryArea: CGRect(x: 700, y: 1_050, width: 300, height: 30)
            ),
            screen.midX
        )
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

    func testIslandShapeTracksReferenceCornerProportions() {
        XCTAssertEqual(NotchIslandShape.topCurl, 7)

        let compactBounds = CGRect(
            origin: .zero,
            size: CGSize(width: 317, height: 32)
        )
        let transitionBounds = CGRect(
            origin: .zero,
            size: CGSize(width: 400, height: 72)
        )
        let expandedBounds = CGRect(
            origin: .zero,
            size: CGSize(width: 496, height: 320)
        )

        let compactRadius = NotchIslandShape.bottomCornerRadius(
            in: compactBounds
        )
        let transitionRadius = NotchIslandShape.bottomCornerRadius(
            in: transitionBounds
        )
        let expandedRadius = NotchIslandShape.bottomCornerRadius(
            in: expandedBounds
        )

        XCTAssertEqual(compactRadius, 12, accuracy: 0.001)
        XCTAssertGreaterThan(transitionRadius, compactRadius)
        XCTAssertLessThan(transitionRadius, expandedRadius)
        XCTAssertEqual(expandedRadius, 22, accuracy: 0.001)
        XCTAssertEqual(
            NotchIslandShape.hostingHorizontalInset(
                for: compactBounds.size
            ),
            20,
            accuracy: 0.001
        )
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
    func testModeCallbackObservesTheCommittedMode() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        var observedModes: [NotchIslandPresentation.Mode] = []

        presentation.onModeChange = { mode in
            XCTAssertEqual(presentation.mode, mode)
            observedModes.append(mode)
        }

        presentation.hoverChanged(true)
        presentation.expand()
        presentation.collapse()

        XCTAssertEqual(observedModes, [.peek, .expanded, .compact])
    }

    func testTransitionCoordinatorRejectsStaleCompletion() throws {
        let coordinator = MixerSurfaceTransitionCoordinator()
        let peek = try XCTUnwrap(coordinator.begin(to: .peek))
        let expanded = try XCTUnwrap(
            coordinator.begin(to: .expanded)
        )

        XCTAssertFalse(coordinator.complete(peek))
        XCTAssertEqual(
            coordinator.phase,
            .transitioning(
                from: .peek,
                to: .expanded,
                revision: expanded.revision
            )
        )
        XCTAssertTrue(coordinator.complete(expanded))
        XCTAssertEqual(coordinator.phase, .stable(.expanded))
    }

    func testTransitionCoordinatorCoalescesDuplicateTarget() throws {
        let coordinator = MixerSurfaceTransitionCoordinator()
        let transition = try XCTUnwrap(
            coordinator.begin(to: .expanded)
        )

        XCTAssertNil(coordinator.begin(to: .expanded))
        XCTAssertTrue(coordinator.complete(transition))
        XCTAssertNil(coordinator.begin(to: .expanded))
    }

    func testMotionPolicyHonorsReduceMotionAndWindowVisibility() {
        XCTAssertTrue(
            NotchIslandMotionPolicy.shouldAnimate(
                requested: true,
                contentWindowVisible: true,
                chromeWindowVisible: true,
                reduceMotion: false
            )
        )
        XCTAssertFalse(
            NotchIslandMotionPolicy.shouldAnimate(
                requested: true,
                contentWindowVisible: true,
                chromeWindowVisible: true,
                reduceMotion: true
            )
        )
        XCTAssertFalse(
            NotchIslandMotionPolicy.shouldAnimate(
                requested: true,
                contentWindowVisible: false,
                chromeWindowVisible: true,
                reduceMotion: false
            )
        )
        XCTAssertEqual(NotchIslandMotionPolicy.duration, 0.24)
    }

    func testMotionCurveIsMonotonicAndDoesNotOvershoot() {
        XCTAssertEqual(
            NotchIslandMotionPolicy.easedProgress(0),
            0,
            accuracy: 0.000_1
        )
        XCTAssertEqual(
            NotchIslandMotionPolicy.easedProgress(1),
            1,
            accuracy: 0.000_1
        )
        XCTAssertGreaterThan(
            NotchIslandMotionPolicy.easedProgress(0.25),
            0.25,
            "The configured curve should ease out quickly"
        )

        var previous: CGFloat = 0
        for sample in 0...100 {
            let progress = CGFloat(sample) / 100
            let eased = NotchIslandMotionPolicy.easedProgress(progress)
            XCTAssertGreaterThanOrEqual(eased, previous)
            XCTAssertLessThanOrEqual(eased, 1)
            previous = eased
        }
    }

    func testHostingViewOwnsItsClippedSafeRectangle() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let host = NotchIslandHostingView(
            rootView: NotchIslandView(
                mixer: model,
                presentation: presentation
            ),
            presentation: presentation
        )
        host.frame = CGRect(origin: .zero, size: presentation.visibleSize)

        XCTAssertTrue(host.isFlipped)
        XCTAssertTrue(host.acceptsFirstMouse(for: nil))
        XCTAssertTrue(host.wantsLayer)
        XCTAssertTrue(host.layer?.masksToBounds ?? false)
        XCTAssertNotNil(
            host.hitTest(
                CGPoint(x: host.bounds.midX, y: host.bounds.midY)
            )
        )
        XCTAssertNil(
            host.hitTest(
                CGPoint(x: host.bounds.midX, y: host.bounds.maxY + 1)
            )
        )
        XCTAssertNotNil(
            host.hitTest(
                CGPoint(x: 1, y: host.bounds.maxY - 1)
            )
        )
    }

    func testPeekSurfaceAcceptsClicksAcrossTheWholeVisiblePanel() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let host = NotchIslandHostingView(
            rootView: NotchIslandView(
                mixer: model,
                presentation: presentation
            ),
            presentation: presentation
        )
        presentation.hoverChanged(true)
        host.frame = CGRect(origin: .zero, size: presentation.visibleSize)

        XCTAssertNotNil(host.hitTest(CGPoint(x: 24, y: 50)))
        XCTAssertNotNil(
            host.hitTest(
                CGPoint(x: host.bounds.midX, y: host.bounds.maxY - 14)
            )
        )
        XCTAssertNotNil(
            host.hitTest(
                CGPoint(x: host.bounds.maxX - 24, y: 50)
            )
        )
    }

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

    func testExpandedSizeFreezesChannelCountUntilNextPresentation() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        presentation.updateChannelCount(2)
        presentation.expand()
        let initialExpandedSize = presentation.visibleSize

        presentation.updateChannelCount(6)

        XCTAssertEqual(presentation.channelCount, 6)
        XCTAssertEqual(
            presentation.visibleSize,
            initialExpandedSize,
            "Live discovery must not move a window under an active control"
        )

        presentation.expand()
        XCTAssertEqual(
            presentation.visibleSize,
            initialExpandedSize,
            "A repeated reveal must not recapture geometry mid-presentation"
        )

        presentation.collapse()
        presentation.expand()

        XCTAssertGreaterThan(
            presentation.visibleSize.height,
            initialExpandedSize.height,
            "The next presentation may adopt the latest channel count"
        )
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

final class NotchIslandWindowPlacementTests: XCTestCase {
    func testWindowServerAlignedFrameIsPinnedToTheMeasuredNotchCenter() {
        let frame = NotchIslandWindowPlacement.frame(
            notchCenterX: 755.5,
            screenTop: 982,
            windowSize: CGSize(width: 482, height: 692)
        )

        XCTAssertEqual(frame, CGRect(x: 514, y: 290, width: 483, height: 692))
        XCTAssertEqual(frame.midX, 755.5)
        XCTAssertEqual(frame.maxY, 982)
        XCTAssertEqual(frame.minX.rounded(), frame.minX)
        XCTAssertEqual(frame.width.rounded(), frame.width)
    }

    @MainActor
    func testEveryModeFrameKeepsTheSamePhysicalNotchCenter() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 185,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        let center: CGFloat = 755.5
        let sizes = [
            presentation.size(for: .compact),
            presentation.size(for: .peek),
            presentation.size(for: .expanded)
        ]

        for size in sizes {
            let frame = NotchIslandWindowPlacement.frame(
                notchCenterX: center,
                screenTop: 982,
                windowSize: size
            )
            XCTAssertEqual(frame.midX, center)
        }
    }

    @MainActor
    func testCollapsedHeaderDoesNotMoveWhenHoverOpensPeek() {
        let geometry = NotchScreenGeometry(
            notchWidth: 185,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let presentation = NotchIslandPresentation(geometry: geometry)
        let center: CGFloat = 755.5
        let screenTop: CGFloat = 982
        let compactChromeFrame = NotchIslandWindowPlacement.frame(
            notchCenterX: center,
            screenTop: screenTop,
            windowSize: presentation.size(for: .compact)
        )
        let peekChromeFrame = NotchIslandWindowPlacement.frame(
            notchCenterX: center,
            screenTop: screenTop,
            windowSize: presentation.size(for: .peek)
        )
        let compactContentFrame = NotchIslandWindowPlacement.contentFrame(
            inside: compactChromeFrame
        )
        let peekContentFrame = NotchIslandWindowPlacement.contentFrame(
            inside: peekChromeFrame
        )
        let headerWidth = NotchIslandCollapsedHeaderLayout.headerWidth(
            compactChromeSize: presentation.size(for: .compact),
            centerWidth: geometry.notchWidth
        )
        let compactHeaderFrame = NotchIslandCollapsedHeaderLayout.frame(
            inside: compactContentFrame,
            headerWidth: headerWidth,
            height: geometry.notchHeight
        )
        let peekHeaderFrame = NotchIslandCollapsedHeaderLayout.frame(
            inside: peekContentFrame,
            headerWidth: headerWidth,
            height: geometry.notchHeight
        )

        XCTAssertEqual(compactHeaderFrame, peekHeaderFrame)
        for sample in 0...60 {
            let chromeFrame = NotchIslandMotionGeometry.chromeFrame(
                from: compactChromeFrame,
                to: peekChromeFrame,
                progress: CGFloat(sample) / 60
            )
            let contentFrame = NotchIslandWindowPlacement.contentFrame(
                inside: chromeFrame
            )
            let headerFrame = NotchIslandCollapsedHeaderLayout.frame(
                inside: contentFrame,
                headerWidth: headerWidth,
                height: geometry.notchHeight
            )
            XCTAssertEqual(
                headerFrame,
                compactHeaderFrame,
                "Header jittered at transition sample \(sample)"
            )
        }
        XCTAssertGreaterThanOrEqual(
            NotchIslandCollapsedHeaderLayout.sideSlotWidth(
                headerWidth: headerWidth,
                centerWidth: geometry.notchWidth
            ),
            36,
            "The live pixel matrix must keep its full compact width"
        )
    }

    @MainActor
    func testEveryModeHostingRectangleStaysInsideIslandShape() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 185,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )

        for mode in [
            NotchIslandPresentation.Mode.compact,
            .peek,
            .expanded
        ] {
            let size = presentation.size(for: mode)
            let inset = NotchIslandShape.hostingHorizontalInset(for: size)
            let points = [
                CGPoint(x: inset + 0.5, y: 0.5),
                CGPoint(x: size.width - inset - 0.5, y: 0.5),
                CGPoint(x: inset + 0.5, y: size.height - 0.5),
                CGPoint(
                    x: size.width - inset - 0.5,
                    y: size.height - 0.5
                )
            ]

            for point in points {
                XCTAssertTrue(
                    NotchIslandHitRegion.contains(point, size: size),
                    "\(mode) host corner \(point) escaped \(size)"
                )
            }
        }
    }

    @MainActor
    func testEveryIntermediateChromeFrameFillsItsCenteredWindowBounds() {
        let chrome = NotchIslandChromeNSView()
        let widths: [CGFloat] = [303, 336, 388, 421, 482]
        let heights: [CGFloat] = [32, 58, 94, 176, 324]

        for (width, height) in zip(widths, heights) {
            chrome.frame = CGRect(
                origin: .zero,
                size: CGSize(width: width, height: height)
            )
            chrome.layout()

            XCTAssertEqual(
                chrome.renderedPathBounds.midX,
                chrome.bounds.midX,
                accuracy: 0.001
            )
            XCTAssertEqual(
                chrome.renderedPathBounds.width,
                chrome.bounds.width,
                accuracy: 0.001
            )
            XCTAssertEqual(
                chrome.renderedPathBounds.height,
                chrome.bounds.height,
                accuracy: 0.001
            )
        }
    }

    @MainActor
    func testInteractiveContentFrameStaysInsideEveryChromeFrame() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 185,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        let sizes = [
            presentation.size(for: .compact),
            CGSize(width: 356, height: 64),
            presentation.size(for: .peek),
            CGSize(width: 438, height: 186),
            presentation.size(for: .expanded)
        ]

        for size in sizes {
            let chromeFrame = CGRect(origin: .zero, size: size)
            let contentFrame = NotchIslandWindowPlacement.contentFrame(
                inside: chromeFrame
            )
            let shape = NotchIslandShape().path(in: chromeFrame)
            let points = [
                CGPoint(
                    x: contentFrame.minX + 0.5,
                    y: contentFrame.minY + 0.5
                ),
                CGPoint(
                    x: contentFrame.maxX - 0.5,
                    y: contentFrame.minY + 0.5
                ),
                CGPoint(
                    x: contentFrame.minX + 0.5,
                    y: contentFrame.maxY - 0.5
                ),
                CGPoint(
                    x: contentFrame.maxX - 0.5,
                    y: contentFrame.maxY - 0.5
                )
            ]

            XCTAssertEqual(
                contentFrame.midX,
                chromeFrame.midX,
                accuracy: 0.001
            )
            for point in points {
                XCTAssertTrue(shape.contains(point))
            }
        }
    }

    @MainActor
    func testMotionFramesKeepInputRectangleInsideCurrentShell() {
        let center: CGFloat = 755.5
        let screenTop: CGFloat = 982
        let start = NotchIslandWindowPlacement.frame(
            notchCenterX: center,
            screenTop: screenTop,
            windowSize: CGSize(width: 303, height: 32)
        )
        let target = NotchIslandWindowPlacement.frame(
            notchCenterX: center,
            screenTop: screenTop,
            windowSize: CGSize(width: 389, height: 94)
        )

        for sample in 0...24 {
            let progress = CGFloat(sample) / 24
            let chromeFrame = NotchIslandMotionGeometry.chromeFrame(
                from: start,
                to: target,
                progress: progress
            )
            let contentFrame = NotchIslandWindowPlacement.contentFrame(
                inside: chromeFrame
            )
            let localChrome = CGRect(
                origin: .zero,
                size: chromeFrame.size
            )
            let localContent = CGRect(
                x: contentFrame.minX - chromeFrame.minX,
                y: 0,
                width: contentFrame.width,
                height: contentFrame.height
            )
            let shape = NotchIslandShape().path(in: localChrome)
            let points = [
                CGPoint(
                    x: localContent.minX + 0.5,
                    y: localContent.minY + 0.5
                ),
                CGPoint(
                    x: localContent.maxX - 0.5,
                    y: localContent.minY + 0.5
                ),
                CGPoint(
                    x: localContent.minX + 0.5,
                    y: localContent.maxY - 0.5
                ),
                CGPoint(
                    x: localContent.maxX - 0.5,
                    y: localContent.maxY - 0.5
                )
            ]

            XCTAssertEqual(chromeFrame.midX, center, accuracy: 0.001)
            XCTAssertEqual(chromeFrame.maxY, screenTop, accuracy: 0.001)
            XCTAssertEqual(
                contentFrame.midX,
                chromeFrame.midX,
                accuracy: 0.001
            )
            XCTAssertEqual(contentFrame.height, chromeFrame.height)
            for point in points {
                XCTAssertTrue(
                    shape.contains(point),
                    "Input corner escaped at transition sample \(sample)"
                )
            }
        }
    }

    func testPrimaryMouseDownExpandsCompactAndPeekButNotExpanded() {
        XCTAssertTrue(
            NotchIslandPrimaryClickPolicy.shouldExpand(mode: .compact)
        )
        XCTAssertTrue(
            NotchIslandPrimaryClickPolicy.shouldExpand(mode: .peek)
        )
        XCTAssertFalse(
            NotchIslandPrimaryClickPolicy.shouldExpand(mode: .expanded)
        )
    }
}

final class MixerSurfaceRouteTests: XCTestCase {
    func testPhysicalNotchUsesIslandWhenSessionIsUnlocked() {
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )

        XCTAssertEqual(
            MixerSurfaceRoute.preferred(
                geometry: geometry,
                isSessionLocked: false
            ),
            .notch
        )
    }

    func testNoNotchAndLockedSessionRouteToStatusBarPanel() {
        let noNotch = NotchScreenGeometry(
            notchWidth: 148,
            notchHeight: 25,
            hasPhysicalNotch: false
        )
        let notch = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )

        XCTAssertEqual(
            MixerSurfaceRoute.preferred(
                geometry: noNotch,
                isSessionLocked: false
            ),
            .statusBar
        )
        XCTAssertEqual(
            MixerSurfaceRoute.preferred(
                geometry: notch,
                isSessionLocked: true
            ),
            .statusBar
        )
        XCTAssertEqual(
            MixerSurfaceRoute.preferred(
                geometry: nil,
                isSessionLocked: false
            ),
            .statusBar
        )
    }
}

final class MenuBarPanelPlacementTests: XCTestCase {
    @MainActor
    func testContentHeightAdaptsBeforePresentationAndCapsAtMaximum() {
        XCTAssertEqual(
            MenuBarPanelController.contentSize(forChannelCount: 0),
            CGSize(width: 438, height: 360)
        )
        XCTAssertEqual(
            MenuBarPanelController.contentSize(forChannelCount: 1),
            CGSize(width: 438, height: 360)
        )
        XCTAssertEqual(
            MenuBarPanelController.contentSize(forChannelCount: 2),
            CGSize(width: 438, height: 370)
        )
        XCTAssertEqual(
            MenuBarPanelController.contentSize(forChannelCount: 3),
            CGSize(width: 438, height: 468)
        )
        XCTAssertEqual(
            MenuBarPanelController.contentSize(forChannelCount: 4),
            MenuBarPanelController.preferredContentSize
        )
        XCTAssertEqual(
            MenuBarPanelController.contentSize(forChannelCount: 40),
            MenuBarPanelController.preferredContentSize
        )
    }

    @MainActor
    func testPanelSizeAddsOnlyNonInteractiveChromeMargins() {
        let contentSize = MenuBarPanelController.contentSize(
            forChannelCount: 2
        )
        let panelSize = MenuBarPanelController.panelSize(
            forContentSize: contentSize
        )

        XCTAssertEqual(panelSize.height, contentSize.height)
        XCTAssertEqual(
            panelSize.width - contentSize.width,
            MenuBarPanelShape.hostingInset * 2
        )
    }

    func testPanelIsCenteredBelowStatusItem() {
        let anchor = CGRect(x: 1_000, y: 874, width: 24, height: 24)
        let visible = CGRect(x: 0, y: 0, width: 1_512, height: 874)
        let frame = MenuBarPanelPlacement.frame(
            anchorFrame: anchor,
            panelSize: CGSize(width: 438, height: 560),
            visibleFrame: visible
        )

        XCTAssertEqual(frame.midX, anchor.midX)
        XCTAssertEqual(
            frame.maxY,
            anchor.minY - MenuBarPanelPlacement.gap
        )
    }

    func testPanelClampsToBothScreenEdges() {
        let visible = CGRect(x: -1_920, y: 0, width: 1_920, height: 1_055)
        let size = CGSize(width: 438, height: 560)

        let left = MenuBarPanelPlacement.frame(
            anchorFrame: CGRect(x: -1_915, y: 1_055, width: 24, height: 24),
            panelSize: size,
            visibleFrame: visible
        )
        let right = MenuBarPanelPlacement.frame(
            anchorFrame: CGRect(x: -25, y: 1_055, width: 24, height: 24),
            panelSize: size,
            visibleFrame: visible
        )

        XCTAssertEqual(
            left.minX,
            visible.minX + MenuBarPanelPlacement.edgeInset
        )
        XCTAssertEqual(
            right.maxX,
            visible.maxX - MenuBarPanelPlacement.edgeInset
        )
    }

    func testPanelShrinksInsideAConstrainedVisibleFrame() {
        let visible = CGRect(x: 0, y: 0, width: 360, height: 430)
        let frame = MenuBarPanelPlacement.frame(
            anchorFrame: CGRect(x: 160, y: 430, width: 24, height: 24),
            panelSize: CGSize(width: 438, height: 560),
            visibleFrame: visible
        )

        XCTAssertTrue(visible.contains(frame))
        XCTAssertGreaterThanOrEqual(
            frame.minX,
            visible.minX + MenuBarPanelPlacement.edgeInset
        )
        XCTAssertGreaterThanOrEqual(
            frame.minY,
            visible.minY + MenuBarPanelPlacement.edgeInset
        )
    }

    @MainActor
    func testInteractiveContentRectangleStaysInsideRoundedChrome() {
        let outer = CGRect(
            origin: .zero,
            size: MenuBarPanelController.preferredPanelSize
        )
        let inner = outer.insetBy(
            dx: MenuBarPanelShape.hostingInset,
            dy: 0
        )
        let shape = MenuBarPanelShape.path(in: outer)
        let points = [
            CGPoint(x: inner.minX + 0.5, y: inner.minY + 0.5),
            CGPoint(x: inner.maxX - 0.5, y: inner.minY + 0.5),
            CGPoint(x: inner.minX + 0.5, y: inner.maxY - 0.5),
            CGPoint(x: inner.maxX - 0.5, y: inner.maxY - 0.5)
        ]

        for point in points {
            XCTAssertTrue(shape.contains(point))
        }
    }
}

@MainActor
final class NotchIslandWindowTests: XCTestCase {
    func testInteractiveNotchContentWindowCanBecomeKeyWithoutBecomingMain() {
        let window = NotchIslandWindow(
            contentRect: CGRect(x: 0, y: 0, width: 500, height: 700),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        XCTAssertTrue(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertFalse(window.styleMask.contains(.nonactivatingPanel))
    }

    func testNotchChromeWindowCannotBecomeKeyAndAlwaysIgnoresInput() {
        let window = NotchIslandChromeWindow(
            contentRect: CGRect(x: 0, y: 0, width: 500, height: 700),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.ignoresMouseEvents = true

        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertTrue(window.ignoresMouseEvents)
    }

    func testStatusBarPanelAndHostingViewAcceptFirstMouse() {
        let panel = MenuBarPanel(
            contentRect: CGRect(x: 0, y: 0, width: 438, height: 560),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let host = MenuBarPanelHostingView(rootView: Color.clear)

        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(host.acceptsFirstMouse(for: nil))
    }

    func testNoNotchControllerNeverOrdersIslandWindowFront() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let noNotch = NotchScreenGeometry(
            notchWidth: 148,
            notchHeight: 25,
            hasPhysicalNotch: false
        )
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in noNotch },
            notchCenterResolver: { $0.frame.midX }
        )
        defer { controller.invalidate() }

        controller.show()

        XCTAssertFalse(controller.window.isVisible)
        XCTAssertFalse(controller.chromeWindow.isVisible)
        XCTAssertFalse(controller.window.ignoresMouseEvents)
        XCTAssertTrue(controller.chromeWindow.ignoresMouseEvents)
        XCTAssertFalse(controller.revealForLaunch())
        XCTAssertFalse(controller.window.isVisible)
        XCTAssertFalse(controller.chromeWindow.isVisible)
        XCTAssertFalse(controller.window.ignoresMouseEvents)
    }

    func testNoNotchStatusItemMouseDownOpensFallbackPanel() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let noNotch = NotchScreenGeometry.resolve(
            frameWidth: 2_560,
            safeAreaTop: 0,
            leftAuxiliaryWidth: 0,
            rightAuxiliaryWidth: 0,
            visibleMenuBarHeight: 24,
            statusBarThickness: 24
        )
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let notchController = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in noNotch },
            notchCenterResolver: { $0.frame.midX }
        )
        let menuController = MenuBarPanelController(model: model)
        defer {
            menuController.invalidate()
            notchController.invalidate()
        }

        notchController.show()
        XCTAssertFalse(notchController.revealForLaunch())
        XCTAssertFalse(notchController.window.isVisible)
        XCTAssertFalse(notchController.chromeWindow.isVisible)

        let button = try XCTUnwrap(menuController.statusItem.button)
        let configuredRawMask = button.sendAction(on: [.leftMouseDown])
        let configuredMask = NSEvent.EventTypeMask(
            rawValue: UInt64(configuredRawMask)
        )
        defer { button.sendAction(on: configuredMask) }

        XCTAssertTrue(configuredMask.contains(.leftMouseDown))
        button.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(menuController.isPresented)
        XCTAssertTrue(menuController.panel.isVisible)
        XCTAssertTrue(menuController.chromeWindow.isVisible)
        XCTAssertTrue(menuController.panel.canBecomeKey)
        XCTAssertFalse(menuController.panel.ignoresMouseEvents)
        XCTAssertFalse(notchController.window.isVisible)
        XCTAssertFalse(notchController.chromeWindow.isVisible)
    }

    func testIslandWindowServerHitRegionMatchesVisibleShape() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let geometry = NotchScreenGeometry(
            notchWidth: 185,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { $0.frame.midX }
        )
        defer { controller.invalidate() }

        controller.presentation.updateChannelCount(2)
        controller.presentation.expand()
        controller.show()
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.chromeWindow.contentView?.layoutSubtreeIfNeeded()
        controller.window.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.20))

        let frame = controller.chromeWindow.frame
        let opaqueBodyPoint = CGPoint(x: frame.midX, y: frame.midY)
        let transparentCornerPoint = CGPoint(
            x: frame.minX + 1,
            y: frame.minY + 1
        )
        let decorativeMarginPoint = CGPoint(
            x: frame.minX + 5,
            y: frame.midY
        )
        XCTAssertEqual(
            controller.window.frame,
            NotchIslandWindowPlacement.contentFrame(inside: frame)
        )
        XCTAssertEqual(
            frontmostWindowNumber(at: opaqueBodyPoint),
            controller.window.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: transparentCornerPoint),
            controller.window.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: transparentCornerPoint),
            controller.chromeWindow.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: decorativeMarginPoint),
            controller.window.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: decorativeMarginPoint),
            controller.chromeWindow.windowNumber
        )
    }

    func testRepeatedExpandCollapseKeepsCenterAndMouseRegionStable() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = screen.frame.midX
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter }
        )
        defer { controller.invalidate() }

        controller.show()
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.chromeWindow.contentView?.layoutSubtreeIfNeeded()
        controller.window.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        assertStableIslandWindow(
            controller,
            expectedCenter: expectedCenter
        )

        for _ in 0..<3 {
            controller.presentation.expand()
            assertStableIslandWindow(
                controller,
                expectedCenter: expectedCenter
            )

            controller.collapse()
            assertStableIslandWindow(
                controller,
                expectedCenter: expectedCenter
            )
        }
    }

    func testHoverTransitionUsesLivePairedFramesUntilCompletion()
        async throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = screen.frame.midX
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter },
            reduceMotionProvider: { false }
        )
        defer { controller.invalidate() }

        controller.show()
        let compactFrame = controller.chromeWindow.frame
        let peekFrame = NotchIslandWindowPlacement.frame(
            notchCenterX: expectedCenter,
            screenTop: screen.frame.maxY,
            windowSize: controller.presentation.size(for: .peek)
        )
        controller.presentation.hoverChanged(true)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.chromeWindow.frame, compactFrame)
        XCTAssertEqual(
            controller.window.frame,
            NotchIslandWindowPlacement.contentFrame(
                inside: compactFrame
            ),
            "SwiftUI fitting size must not resize the input window ahead of chrome"
        )
        await Task.yield()
        try await Task.sleep(for: .milliseconds(80))

        let intermediateFrame = controller.chromeWindow.frame
        XCTAssertTrue(controller.isFrameTransitionRunning)
        XCTAssertEqual(
            model.visualRefreshCoordinator.activeCompactMonitorCount,
            1,
            "Hover must keep one continuous pixel-wave monitor"
        )
        XCTAssertNotEqual(intermediateFrame, compactFrame)
        XCTAssertNotEqual(intermediateFrame, peekFrame)
        XCTAssertEqual(intermediateFrame.midX, expectedCenter, accuracy: 0.001)
        XCTAssertEqual(
            controller.window.frame,
            NotchIslandWindowPlacement.contentFrame(
                inside: intermediateFrame
            )
        )

        // Cancel a synthetic hover-exit that AppKit may emit because XCTest's
        // real pointer is outside this temporary top-of-screen window.
        controller.presentation.hoverChanged(true)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertFalse(controller.isFrameTransitionRunning)
        XCTAssertEqual(
            model.visualRefreshCoordinator.activeCompactMonitorCount,
            1
        )
        XCTAssertEqual(controller.chromeWindow.frame, peekFrame)
        XCTAssertEqual(
            controller.window.frame,
            NotchIslandWindowPlacement.contentFrame(inside: peekFrame)
        )
    }

    func testPeekAndClickInSameTurnStartOnlyFinalGeometryTransition()
        throws {
        let screen = try XCTUnwrap(
            NSScreen.main ?? NSScreen.screens.first
        )
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = screen.frame.midX
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter },
            reduceMotionProvider: { true }
        )
        defer { controller.invalidate() }
        controller.show()

        controller.presentation.hoverChanged(true)
        controller.presentation.expand()
        RunLoop.main.run(
            until: Date().addingTimeInterval(0.05)
        )

        XCTAssertEqual(
            controller.transitionCoordinator.startedTransitionCount,
            1,
            "Peek and click must coalesce instead of animating through two frames"
        )
        XCTAssertEqual(
            controller.transitionCoordinator.phase,
            .stable(.expanded)
        )
        XCTAssertEqual(
            controller.chromeWindow.frame,
            NotchIslandWindowPlacement.frame(
                notchCenterX: expectedCenter,
                screenTop: screen.frame.maxY,
                windowSize: controller.presentation.size(
                    for: .expanded
                )
            )
        )
        XCTAssertEqual(
            model.visualRefreshCoordinator.suspensionCount(
                for: .surfaceTransition
            ),
            0
        )
    }

    func testStatusBarControllerShowHideLifecycleKeepsPanelInteractive() {
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }

        XCTAssertFalse(controller.isPresented)
        XCTAssertFalse(controller.panel.isVisible)
        XCTAssertFalse(controller.chromeWindow.isVisible)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        XCTAssertTrue(controller.chromeWindow.ignoresMouseEvents)

        controller.show()

        XCTAssertTrue(controller.isPresented)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertTrue(controller.chromeWindow.isVisible)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)

        controller.hide()

        XCTAssertFalse(controller.isPresented)
        XCTAssertFalse(controller.panel.isVisible)
        XCTAssertFalse(controller.chromeWindow.isVisible)

        controller.toggle()

        XCTAssertTrue(controller.isPresented)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertTrue(controller.chromeWindow.isVisible)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
    }

    func testRealStatusItemButtonClickTogglesPanel() throws {
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }
        let button = try XCTUnwrap(controller.statusItem.button)
        var willShowCount = 0
        controller.onWillShow = {
            willShowCount += 1
        }

        button.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(controller.isPresented)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertTrue(controller.chromeWindow.isVisible)
        XCTAssertTrue(controller.panel.canBecomeKey)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        XCTAssertEqual(willShowCount, 1)

        button.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertFalse(controller.isPresented)
        XCTAssertFalse(controller.panel.isVisible)
        XCTAssertFalse(controller.chromeWindow.isVisible)
        XCTAssertEqual(willShowCount, 1)
    }

    func testStatusItemKeepsFirstMouseDownActionMask() throws {
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }
        let button = try XCTUnwrap(controller.statusItem.button)

        let configuredRawMask = button.sendAction(on: [.leftMouseDown])
        let configuredMask = NSEvent.EventTypeMask(
            rawValue: UInt64(configuredRawMask)
        )
        defer { button.sendAction(on: configuredMask) }

        XCTAssertTrue(
            configuredMask.contains(.leftMouseDown),
            "The panel must open on the first status-item mouse-down"
        )
        XCTAssertFalse(
            configuredMask.contains(.leftMouseUp),
            "Waiting for mouse-up makes the first panel interaction unreliable"
        )
    }

    func testStatusPanelWindowServerHitRegionSkipsRoundedCorner() {
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }

        controller.show()
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.panel.display()
        controller.chromeWindow.display()
        controller.chromeWindow.invalidateShadow()
        RunLoop.main.run(until: Date().addingTimeInterval(0.20))
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.panel.display()

        let frame = controller.chromeWindow.frame
        XCTAssertEqual(
            controller.panel.frame,
            frame.insetBy(
                dx: MenuBarPanelShape.hostingInset,
                dy: 0
            )
        )
        XCTAssertEqual(
            controller.panel.contentView?.bounds.size,
            MenuBarPanelController.contentSize(
                forChannelCount: model.visibleChannels.count
            )
        )
        let opaqueBodyPoint = CGPoint(x: frame.midX, y: frame.midY)
        let transparentCornerPoint = CGPoint(
            x: frame.minX + 1,
            y: frame.minY + 1
        )
        let decorativeMarginPoint = CGPoint(
            x: frame.minX + 5,
            y: frame.midY
        )

        XCTAssertEqual(
            frontmostWindowNumber(at: opaqueBodyPoint),
            controller.panel.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: transparentCornerPoint),
            controller.panel.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: transparentCornerPoint),
            controller.chromeWindow.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: decorativeMarginPoint),
            controller.panel.windowNumber
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: decorativeMarginPoint),
            controller.chromeWindow.windowNumber
        )
    }

    private func assertStableIslandWindow(
        _ controller: NotchIslandWindowController,
        expectedCenter: CGFloat,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.30))
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.chromeWindow.contentView?.layoutSubtreeIfNeeded()
        controller.window.display()
        controller.chromeWindow.display()
        // `display()` redraws the visual backing store synchronously, while
        // WindowServer commits the paired window frames and ordering on the
        // next compositor turn.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let frame = controller.chromeWindow.frame
        XCTAssertEqual(
            frame.midX,
            expectedCenter,
            accuracy: 0.001,
            file: file,
            line: line
        )
        XCTAssertEqual(
            controller.window.frame,
            NotchIslandWindowPlacement.contentFrame(inside: frame),
            file: file,
            line: line
        )
        XCTAssertFalse(
            controller.window.ignoresMouseEvents,
            file: file,
            line: line
        )
        XCTAssertTrue(
            controller.chromeWindow.ignoresMouseEvents,
            file: file,
            line: line
        )
        XCTAssertEqual(
            frontmostWindowNumber(
                at: CGPoint(x: frame.midX, y: frame.midY)
            ),
            controller.window.windowNumber,
            file: file,
            line: line
        )
        let transparentCornerPoint = CGPoint(
            x: frame.minX + 1,
            y: frame.minY + 1
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: transparentCornerPoint),
            controller.window.windowNumber,
            file: file,
            line: line
        )
        XCTAssertNotEqual(
            frontmostWindowNumber(at: transparentCornerPoint),
            controller.chromeWindow.windowNumber,
            file: file,
            line: line
        )

        guard let hostingView = controller.window.contentView?.subviews
            .compactMap({ $0 as? NotchIslandHostingView })
            .first else {
            XCTFail(
                "The fixed AppKit container must keep its native hosting view",
                file: file,
                line: line
            )
            return
        }
        XCTAssertEqual(
            hostingView.frame,
            CGRect(origin: .zero, size: controller.window.frame.size),
            file: file,
            line: line
        )
    }

    private func frontmostWindowNumber(at point: CGPoint) -> Int {
        NSWindow.windowNumber(
            at: point,
            belowWindowWithWindowNumber: 0
        )
    }
}

final class MenuBarPanelDismissalPolicyTests: XCTestCase {
    func testOpeningMouseDownCannotImmediatelyDismissPanel() {
        XCTAssertFalse(
            MenuBarPanelDismissalPolicy.shouldDismissAfterResign(
                isMenuTracking: false,
                timeSinceShown: 0.01,
                timeSinceMenuEnded: nil
            )
        )
    }

    func testNativeMenuTrackingCannotDismissPanel() {
        XCTAssertFalse(
            MenuBarPanelDismissalPolicy.shouldDismissAfterResign(
                isMenuTracking: true,
                timeSinceShown: 2,
                timeSinceMenuEnded: nil
            )
        )
        XCTAssertFalse(
            MenuBarPanelDismissalPolicy.shouldDismissAfterResign(
                isMenuTracking: false,
                timeSinceShown: 2,
                timeSinceMenuEnded: 0.01
            )
        )
    }

    func testNormalLaterKeyLossDismissesPanel() {
        XCTAssertTrue(
            MenuBarPanelDismissalPolicy.shouldDismissAfterResign(
                isMenuTracking: false,
                timeSinceShown: 2,
                timeSinceMenuEnded:
                    MenuBarPanelDismissalPolicy.menuDismissalGrace + 0.01
            )
        )
        XCTAssertTrue(
            MenuBarPanelDismissalPolicy.shouldDismissAfterResign(
                isMenuTracking: false,
                timeSinceShown: 2,
                timeSinceMenuEnded: nil
            )
        )
    }

    func testOpeningGraceReportsADeferredRecheck() {
        XCTAssertEqual(
            MenuBarPanelDismissalPolicy.remainingProtectionDuration(
                isMenuTracking: false,
                timeSinceShown: 0.05,
                timeSinceMenuEnded: nil
            ) ?? -1,
            MenuBarPanelDismissalPolicy.openingGrace - 0.05,
            accuracy: 0.000_1
        )
    }

    func testMenuTrackingWaitsForEndNotification() {
        XCTAssertNil(
            MenuBarPanelDismissalPolicy.remainingProtectionDuration(
                isMenuTracking: true,
                timeSinceShown: 3,
                timeSinceMenuEnded: nil
            )
        )
    }

    func testPostMenuGraceReportsADeferredRecheck() {
        XCTAssertEqual(
            MenuBarPanelDismissalPolicy.remainingProtectionDuration(
                isMenuTracking: false,
                timeSinceShown: 3,
                timeSinceMenuEnded: 0.04
            ) ?? -1,
            MenuBarPanelDismissalPolicy.menuDismissalGrace - 0.04,
            accuracy: 0.000_1
        )
    }
}

final class NotchIslandFocusDismissalPolicyTests: XCTestCase {
    func testRealExternalFocusCollapsesExpandedIsland() {
        XCTAssertTrue(
            NotchIslandFocusDismissalPolicy.shouldCollapse(
                isExpanded: true,
                isMenuTracking: false,
                isApplicationActive: false
            )
        )
    }

    func testNativeMenuTrackingProtectsExpandedIsland() {
        XCTAssertFalse(
            NotchIslandFocusDismissalPolicy.shouldCollapse(
                isExpanded: true,
                isMenuTracking: true,
                isApplicationActive: false
            )
        )
    }

    func testActiveApplicationAndCompactIslandNeverCollapseAgain() {
        XCTAssertFalse(
            NotchIslandFocusDismissalPolicy.shouldCollapse(
                isExpanded: true,
                isMenuTracking: false,
                isApplicationActive: true
            )
        )
        XCTAssertFalse(
            NotchIslandFocusDismissalPolicy.shouldCollapse(
                isExpanded: false,
                isMenuTracking: false,
                isApplicationActive: false
            )
        )
    }
}

final class NativeMenuRecoveryPolicyTests: XCTestCase {
    func testVisibleActiveSurfaceRekeysAfterMenu() {
        XCTAssertEqual(
            NativeMenuRecoveryPolicy.action(
                isSurfaceVisible: true,
                acceptsInteraction: true,
                isApplicationActive: true
            ),
            .rekey
        )
    }

    func testExternalApplicationSwitchDismissesAfterMenu() {
        XCTAssertEqual(
            NativeMenuRecoveryPolicy.action(
                isSurfaceVisible: true,
                acceptsInteraction: true,
                isApplicationActive: false
            ),
            .dismiss
        )
    }

    func testHiddenOrCollapsedSurfaceIsIgnored() {
        XCTAssertEqual(
            NativeMenuRecoveryPolicy.action(
                isSurfaceVisible: false,
                acceptsInteraction: true,
                isApplicationActive: true
            ),
            .ignore
        )
        XCTAssertEqual(
            NativeMenuRecoveryPolicy.action(
                isSurfaceVisible: true,
                acceptsInteraction: false,
                isApplicationActive: true
            ),
            .ignore
        )
    }
}

final class MixerSurfaceFocusRecoveryPolicyTests: XCTestCase {
    func testActiveKeySurfaceDoesNotRekeyEveryMouseDown() {
        XCTAssertFalse(
            MixerSurfaceFocusRecoveryPolicy.requiresRecovery(
                isApplicationActive: true,
                isWindowKey: true
            )
        )
    }

    func testInactiveApplicationRecoversBeforeControlMouseDown() {
        XCTAssertTrue(
            MixerSurfaceFocusRecoveryPolicy.requiresRecovery(
                isApplicationActive: false,
                isWindowKey: false
            )
        )
    }

    func testVisibleNonKeySurfaceRecoversBeforeControlMouseDown() {
        XCTAssertTrue(
            MixerSurfaceFocusRecoveryPolicy.requiresRecovery(
                isApplicationActive: true,
                isWindowKey: false
            )
        )
    }
}

final class NotchIslandEscapePolicyTests: XCTestCase {
    func testNormalEscapeCollapsesExpandedIsland() {
        XCTAssertTrue(
            NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: true,
                eventBelongsToIsland: true,
                isMenuTracking: false,
                timeSinceMenuEnded: nil
            )
        )
    }

    func testEscapeUsedToDismissMenuDoesNotAlsoCollapseIsland() {
        XCTAssertFalse(
            NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: true,
                eventBelongsToIsland: true,
                isMenuTracking: false,
                timeSinceMenuEnded: 0.01
            )
        )
    }

    func testLaterEscapeCanCollapseAfterMenuDismissal() {
        XCTAssertTrue(
            NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: true,
                eventBelongsToIsland: true,
                isMenuTracking: false,
                timeSinceMenuEnded: NotchIslandEscapePolicy.menuDismissalGrace + 0.01
            )
        )
    }

    func testMenuTrackingAndForeignWindowEscapesAreIgnored() {
        XCTAssertFalse(
            NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: true,
                eventBelongsToIsland: true,
                isMenuTracking: true,
                timeSinceMenuEnded: nil
            )
        )
        XCTAssertFalse(
            NotchIslandEscapePolicy.shouldCollapse(
                isExpanded: true,
                eventBelongsToIsland: false,
                isMenuTracking: false,
                timeSinceMenuEnded: nil
            )
        )
    }
}

final class AppAccentPaletteTests: XCTestCase {
    func testSameApplicationKeepsTheSameColorAcrossRefreshes() {
        XCTAssertEqual(
            AppAccentPalette.index(for: "com.tencent.QQMusicMac"),
            AppAccentPalette.index(for: "com.tencent.QQMusicMac")
        )
    }

    func testCommonAudioApplicationsReceiveDifferentColors() {
        let identities = [
            "com.tencent.QQMusicMac",
            "company.thebrowser.dia",
            "com.netease.uuremote",
            "com.apple.Safari"
        ]
        let colorSlots = Set(
            identities.map { AppAccentPalette.index(for: $0) }
        )

        XCTAssertEqual(colorSlots.count, identities.count)
    }

    func testWebKitAudioHelperUsesItsHostApplicationsColor() {
        let qqMusic = channel(
            id: "com.tencent.QQMusicMac",
            bundleID: "com.tencent.QQMusicMac",
            displayName: "QQ音乐"
        )
        let qqMusicGraphics = channel(
            id: "com.apple.WebKit.GPU",
            bundleID: "com.apple.WebKit.GPU",
            displayName: "QQ音乐 Graphics and Media"
        )

        XCTAssertEqual(
            AppAccentPalette.index(for: qqMusic),
            AppAccentPalette.index(for: qqMusicGraphics)
        )
    }

    func testDifferentWebKitHostApplicationsUseDifferentColors() {
        let qqMusicGraphics = channel(
            id: "qq-gpu",
            bundleID: "com.apple.WebKit.GPU",
            displayName: "QQ音乐 Graphics and Media"
        )
        let safariGraphics = channel(
            id: "safari-gpu",
            bundleID: "com.apple.WebKit.GPU",
            displayName: "Safari浏览器 Graphics and Media"
        )

        XCTAssertNotEqual(
            AppAccentPalette.index(for: qqMusicGraphics),
            AppAccentPalette.index(for: safariGraphics)
        )
    }

    private func channel(
        id: String,
        bundleID: String?,
        displayName: String
    ) -> AppChannelSnapshot {
        AppChannelSnapshot(
            id: id,
            bundleID: bundleID,
            displayName: displayName,
            processObjectIDs: [],
            processIDs: [],
            isRunningOutput: true
        )
    }
}
