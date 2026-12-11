import XCTest
import SwiftUI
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
        for kind in [
            NotchIslandMotionPolicy.TransitionKind.expand,
            .peek,
            .collapse,
            .tabMorph
        ] {
            var p1: [Float] = [0, 0]
            var p2: [Float] = [0, 0]
            let fn = NotchIslandMotionPolicy.timingFunction(for: kind)
            fn.getControlPoint(at: 1, values: &p1)
            fn.getControlPoint(at: 2, values: &p2)
            XCTAssertGreaterThan(p1[1], 0.9)
            XCTAssertEqual(p2[1], 1.0, accuracy: 0.001)
        }
    }

    func testHostingViewOwnsItsClippedSafeRectangle() throws {
        let suiteName = "NotchIslandPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults
        )
        let host = NotchIslandHostingView(
            rootView: NotchIslandView(
                mixer: model,
                presentation: presentation
            ),
            presentation: presentation
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: presentation.visibleSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.frame = CGRect(origin: .zero, size: presentation.visibleSize)
        host.layoutSubtreeIfNeeded()
        window.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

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

    func testPeekSurfaceAcceptsClicksAcrossTheWholeVisiblePanel() throws {
        let suiteName = "NotchIslandPresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults
        )
        let host = NotchIslandHostingView(
            rootView: NotchIslandView(
                mixer: model,
                presentation: presentation
            ),
            presentation: presentation
        )
        presentation.hoverChanged(true)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: presentation.visibleSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.frame = CGRect(origin: .zero, size: presentation.visibleSize)
        host.layoutSubtreeIfNeeded()
        window.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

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
        XCTAssertEqual(
            presentation.visibleSize.height,
            25 + AudioMixerPlugin.notchBodyHeight(channelCount: 0)
        )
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
    func testAllInterpolatedFramesFromCompactToPeekAndExpandedKeepContentStrictlyInsideNotchShape() {
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 185,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        presentation.updateChannelCount(2)
        let compact = presentation.size(for: .compact)
        let peek = presentation.size(for: .peek)
        let expanded = presentation.size(for: .expanded)
        let pairs: [(CGSize, CGSize)] = [
            (compact, peek),
            (compact, expanded),
            (peek, expanded),
            (expanded, compact)
        ]

        var previousRadius: CGFloat?
        for (index, pair) in pairs.enumerated() {
            previousRadius = nil
            for step in 0...20 {
                let u = CGFloat(step) / 20.0
                let size = CGSize(
                    width: pair.0.width + (pair.1.width - pair.0.width) * u,
                    height: pair.0.height + (pair.1.height - pair.0.height) * u
                )
                let chromeFrame = NotchIslandWindowPlacement.frame(
                    notchCenterX: 756.5,
                    screenTop: 982,
                    windowSize: size
                )
                let contentFrame = NotchIslandWindowPlacement.contentFrame(inside: chromeFrame)
                let radius = NotchIslandShape.bottomCornerRadius(in: chromeFrame)
                if index == 0, let prev = previousRadius {
                    XCTAssertGreaterThanOrEqual(radius + 0.001, prev)
                    XCTAssertLessThan(radius - prev, 4.0)
                }
                previousRadius = radius

                XCTAssertEqual(contentFrame.midX, chromeFrame.midX, accuracy: 0.001)
                let localContent = CGRect(
                    x: contentFrame.minX - chromeFrame.minX,
                    y: chromeFrame.maxY - contentFrame.maxY,
                    width: contentFrame.width,
                    height: contentFrame.height
                )
                let shape = NotchIslandShape().path(in: CGRect(origin: .zero, size: chromeFrame.size))
                for pt in [
                    CGPoint(x: localContent.minX + 0.5, y: localContent.minY + 0.5),
                    CGPoint(x: localContent.maxX - 0.5, y: localContent.minY + 0.5),
                    CGPoint(x: localContent.minX + 0.5, y: localContent.maxY - 0.5),
                    CGPoint(x: localContent.maxX - 0.5, y: localContent.maxY - 0.5)
                ] {
                    XCTAssertTrue(shape.contains(pt), "Interpolated content corner \(pt) escaped chrome \(chromeFrame.size)")
                }
            }
        }
    }

    func testMotionPolicyCurveEndpointsAndMonotonicity() {
        let kinds: [NotchIslandMotionPolicy.TransitionKind] = [.expand, .peek, .collapse, .tabMorph]
        for kind in kinds {
            XCTAssertEqual(NotchIslandMotionPolicy.evaluate(progress: 0, kind: kind), 0, accuracy: 0.0001)
            XCTAssertEqual(NotchIslandMotionPolicy.evaluate(progress: 1, kind: kind), 1, accuracy: 0.0001)
            var previous: CGFloat = 0
            for step in 0...20 {
                let value = NotchIslandMotionPolicy.evaluate(progress: CGFloat(step) / 20.0, kind: kind)
                XCTAssertGreaterThanOrEqual(value, 0)
                XCTAssertLessThanOrEqual(value, 1)
                XCTAssertGreaterThanOrEqual(value + 0.0001, previous)
                previous = value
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

    @MainActor
    func testNotchShapeConsistsOfSingleClosedSubpathAndFitsTwoToThreeChannels() {
        let path = NotchIslandShape().path(in: CGRect(x: 0, y: 0, width: 482, height: 372))
        var moveCount = 0
        var closeCount = 0
        path.cgPath.applyWithBlock { elementPtr in
            switch elementPtr.pointee.type {
            case .moveToPoint: moveCount += 1
            case .closeSubpath: closeCount += 1
            default: break
            }
        }
        XCTAssertEqual(moveCount, 1, "Notch silhouette must be one continuous closed path without spliced subpaths")
        XCTAssertEqual(closeCount, 1, "Notch silhouette must close once cleanly")

        XCTAssertGreaterThanOrEqual(AudioMixerPlugin.notchBodyHeight(channelCount: 1), 292)
        XCTAssertGreaterThanOrEqual(AudioMixerPlugin.notchBodyHeight(channelCount: 2), 372)
        XCTAssertGreaterThanOrEqual(AudioMixerPlugin.notchBodyHeight(channelCount: 3), 452)
        XCTAssertEqual(AudioMixerPlugin.notchBodyHeight(channelCount: 20), 660)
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
            CGSize(width: 438, height: 426)
        )
        XCTAssertEqual(
            MenuBarPanelController.contentSize(forChannelCount: 3),
            CGSize(width: 438, height: 524)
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

        guard let hostingView = controller.window.contentView
            as? NotchIslandHostingView else {
            XCTFail(
                "The interactive window must keep its native hosting view",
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

    @MainActor
    func testSurfaceHostingViewsDisableAutomaticWindowSizing() {
        let model = AppModel(startsMonitoring: false, restoresStoredChannels: false)
        let presentation = NotchIslandPresentation(
            geometry: NotchScreenGeometry(
                notchWidth: 200,
                notchHeight: 32,
                hasPhysicalNotch: true
            )
        )
        let notchHost = NotchIslandHostingView(
            rootView: NotchIslandView(mixer: model, presentation: presentation),
            presentation: presentation
        )
        let menuBarHost = MenuBarPanelHostingView(
            rootView: MenuBarContentView(model: model, panelState: MenuBarPanelViewState())
        )
        XCTAssertEqual(notchHost.sizingOptions, [])
        XCTAssertEqual(menuBarHost.sizingOptions, [])
    }

    @MainActor
    func testAnimatedNotchPeekExpandCollapseCompletesWithoutLayoutLoop() throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("No NSScreen available")
        }
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = screen.frame.midX
        let model = AppModel(startsMonitoring: false, restoresStoredChannels: false)
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter },
            reduceMotionProvider: { false }
        )
        defer { controller.invalidate() }

        controller.show()
        controller.presentation.hoverChanged(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))

        controller.presentation.expand()
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))

        controller.presentation.collapse()
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))

        XCTAssertEqual(controller.transitionCoordinator.phase, .stable(.compact))
        XCTAssertEqual(
            controller.window.frame,
            NotchIslandWindowPlacement.contentFrame(inside: controller.chromeWindow.frame)
        )
        XCTAssertEqual(controller.chromeWindow.frame.midX, expectedCenter, accuracy: 0.001)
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

@MainActor
final class MotionEngineOptimizationTests: XCTestCase {
    func testCriticallyDampedSpringConvergesMonotonicallyAndPreservesMomentumOnReversal() {
        let omega = NotchIslandMotionPolicy.springOmega(for: .expand, duration: NotchIslandMotionPolicy.duration)
        let dt: TimeInterval = 1.0 / 120.0

        // 1. From rest (0 -> 400): monotonic, zero overshoot, settles within 0.28s.
        var state = CriticallyDampedSpring.State(value: 0, velocity: 0)
        var previousValue: CGFloat = -1
        for _ in 0..<34 {
            state = CriticallyDampedSpring.step(
                current: state.value,
                target: 400,
                velocity: state.velocity,
                omega: omega,
                dt: dt
            )
            XCTAssertGreaterThanOrEqual(state.value, previousValue)
            XCTAssertLessThanOrEqual(state.value, 400.001)
            previousValue = state.value
        }
        XCTAssertEqual(state.value, 400, accuracy: 0.35)

        // 2. Interruption reversal: build positive outward velocity (0 -> 200), then reverse target to 0.
        var moving = CriticallyDampedSpring.State(value: 0, velocity: 0)
        for _ in 0..<6 {
            moving = CriticallyDampedSpring.step(
                current: moving.value,
                target: 200,
                velocity: moving.velocity,
                omega: omega,
                dt: dt
            )
        }
        XCTAssertGreaterThan(moving.velocity, 500)
        let valueAtInterruption = moving.value

        // First step after reversal must carry outward momentum smoothly rather than snapping backward.
        let nextAfterReversal = CriticallyDampedSpring.step(
            current: moving.value,
            target: 0,
            velocity: moving.velocity,
            omega: omega,
            dt: dt
        )
        XCTAssertGreaterThan(nextAfterReversal.value, valueAtInterruption)
        XCTAssertLessThan(nextAfterReversal.velocity, moving.velocity)

        var settled = nextAfterReversal
        for _ in 0..<45 {
            settled = CriticallyDampedSpring.step(
                current: settled.value,
                target: 0,
                velocity: settled.velocity,
                omega: omega,
                dt: dt
            )
        }
        XCTAssertEqual(settled.value, 0, accuracy: 0.25)
    }

    func testDualWindowFrameAnimatorAdvancesOnFirstTickAndPreservesVelocityAcrossInterruption() {
        let hostWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 240, height: 32),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { hostWindow.orderOut(nil) }

        let animator = DualWindowFrameAnimator()
        var firstSteps: [CGSize] = []
        var firstCompleted: Bool?

        animator.start(
            hostWindow: hostWindow,
            from: CGSize(width: 240, height: 32),
            to: CGSize(width: 482, height: 420),
            duration: 0.24,
            kind: .expand,
            onStep: { firstSteps.append($0) },
            completion: { firstCompleted = $0 }
        )
        animator.stepForTesting(dt: 1.0 / 120.0)
        animator.stepForTesting(dt: 1.0 / 120.0)
        animator.stepForTesting(dt: 1.0 / 120.0)
        animator.stepForTesting(dt: 1.0 / 120.0)

        XCTAssertGreaterThanOrEqual(firstSteps.count, 5)
        XCTAssertGreaterThan(firstSteps[1].width, 240)
        XCTAssertGreaterThan(firstSteps[1].height, 32)
        let velocityBeforeInterruption = animator.currentVelocity
        XCTAssertGreaterThan(velocityBeforeInterruption.width, 100)
        XCTAssertGreaterThan(velocityBeforeInterruption.height, 100)

        var secondSteps: [CGSize] = []
        var secondCompleted: Bool?
        let currentSize = firstSteps.last ?? CGSize(width: 240, height: 32)
        animator.start(
            hostWindow: hostWindow,
            from: currentSize,
            to: CGSize(width: 614, height: 480),
            duration: 0.24,
            kind: .tabMorph,
            onStep: { secondSteps.append($0) },
            completion: { secondCompleted = $0 }
        )

        XCTAssertEqual(firstCompleted, false)
        XCTAssertEqual(animator.currentVelocity.width, velocityBeforeInterruption.width, accuracy: 0.001)
        XCTAssertEqual(animator.currentVelocity.height, velocityBeforeInterruption.height, accuracy: 0.001)

        for _ in 0..<45 where animator.isAnimating {
            animator.stepForTesting(dt: 1.0 / 120.0)
        }
        XCTAssertFalse(animator.isAnimating)
        XCTAssertEqual(secondCompleted, true)
        XCTAssertEqual(secondSteps.last, CGSize(width: 614, height: 480))
    }

    func testChromeOverlayUsesZeroCPUBackingStoreAndPreservesTransparentCorners() throws {
        let notchSize = CGSize(width: 482, height: 420)
        let notchChrome = NotchIslandChromeNSView(frame: CGRect(origin: .zero, size: notchSize))
        notchChrome.notchHeight = 38
        XCTAssertEqual(MixerChromeSilhouetteNSView.notchGlassAlpha(forHeight: 38, notchHeight: 38), 0, accuracy: 0.0001)
        let notchWindow = NSWindow(
            contentRect: CGRect(origin: .zero, size: notchSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        notchWindow.isOpaque = false
        notchWindow.backgroundColor = .clear
        notchWindow.contentView = notchChrome
        notchWindow.orderFront(nil)
        defer { notchWindow.orderOut(nil) }
        notchChrome.layoutSubtreeIfNeeded()
        notchWindow.display()

        let overlay = try XCTUnwrap(notchChrome.subviews.compactMap { $0 as? ChromeOverlayNSView }.first)
        XCTAssertTrue(notchChrome.wantsUpdateLayer)
        XCTAssertTrue(overlay.wantsUpdateLayer)
        XCTAssertNil(overlay.layer?.contents, "GPU layer pipeline must not allocate a software CGContext bitmap")
        XCTAssertGreaterThanOrEqual(overlay.layer?.sublayers?.count ?? 0, 2)

        let notchRep = try XCTUnwrap(notchChrome.bitmapImageRepForCachingDisplay(in: notchChrome.bounds))
        notchChrome.cacheDisplay(in: notchChrome.bounds, to: notchRep)
        let topCenterAlpha = pixelAlpha(in: notchRep, point: CGPoint(x: notchSize.width / 2, y: 2), viewSize: notchSize)
        let topFlareAlpha = pixelAlpha(in: notchRep, point: CGPoint(x: 6, y: 1), viewSize: notchSize)
        let leftMarginAlpha = pixelAlpha(in: notchRep, point: CGPoint(x: 1, y: 24), viewSize: notchSize)
        let bottomCornerAlpha = pixelAlpha(in: notchRep, point: CGPoint(x: 6, y: notchSize.height - 1), viewSize: notchSize)
        XCTAssertGreaterThan(topCenterAlpha, 0.85)
        XCTAssertGreaterThan(topFlareAlpha, 0.80)
        XCTAssertEqual(leftMarginAlpha, 0, accuracy: 0.02)
        XCTAssertEqual(bottomCornerAlpha, 0, accuracy: 0.02)

        let overlayRep = try XCTUnwrap(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
        overlay.cacheDisplay(in: overlay.bounds, to: overlayRep)
        let overlayBezelAlpha = pixelAlpha(in: overlayRep, point: CGPoint(x: notchSize.width / 2, y: 2), viewSize: notchSize)
        let overlayNotchBottomAlpha = pixelAlpha(in: overlayRep, point: CGPoint(x: notchSize.width / 2, y: 38), viewSize: notchSize)
        let overlayTabBarBlackAlpha = pixelAlpha(in: overlayRep, point: CGPoint(x: notchSize.width / 2, y: 54), viewSize: notchSize)
        let overlayMeltAlpha = pixelAlpha(in: overlayRep, point: CGPoint(x: notchSize.width / 2, y: 108), viewSize: notchSize)
        let overlayLowerMidAlpha = pixelAlpha(in: overlayRep, point: CGPoint(x: notchSize.width / 2, y: 240), viewSize: notchSize)
        let overlayBottomAlpha = pixelAlpha(in: overlayRep, point: CGPoint(x: notchSize.width / 2, y: 380), viewSize: notchSize)
        XCTAssertGreaterThan(overlayBezelAlpha, 0.95)
        XCTAssertGreaterThan(overlayNotchBottomAlpha, 0.95, "38pt physical notch must remain 100% hidden in pure black")
        XCTAssertGreaterThan(overlayTabBarBlackAlpha, 0.95, "Upper black zone covering tab bar must remain pure black")
        XCTAssertGreaterThan(overlayMeltAlpha, 0.20)
        XCTAssertLessThan(overlayMeltAlpha, 0.85)
        XCTAssertGreaterThanOrEqual(overlayLowerMidAlpha, 0.06)
        XCTAssertLessThanOrEqual(overlayLowerMidAlpha, 0.16, "Lower-mid notch overlay should clear down to subtle dark tint")
        XCTAssertGreaterThanOrEqual(overlayBottomAlpha, 0.06)
        XCTAssertLessThanOrEqual(overlayBottomAlpha, 0.16, "Bottom notch overlay should preserve subtle dark tint over clear Liquid Glass")

        let menuSize = CGSize(width: 490, height: 406)
        let menuChrome = MenuBarPanelChromeNSView(frame: CGRect(origin: .zero, size: menuSize))
        let menuWindow = NSWindow(
            contentRect: CGRect(origin: .zero, size: menuSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        menuWindow.isOpaque = false
        menuWindow.backgroundColor = .clear
        menuWindow.contentView = menuChrome
        menuWindow.orderFront(nil)
        defer { menuWindow.orderOut(nil) }
        menuChrome.layoutSubtreeIfNeeded()
        menuWindow.display()

        let menuRep = try XCTUnwrap(menuChrome.bitmapImageRepForCachingDisplay(in: menuChrome.bounds))
        menuChrome.cacheDisplay(in: menuChrome.bounds, to: menuRep)
        let menuCenterAlpha = pixelAlpha(in: menuRep, point: CGPoint(x: menuSize.width / 2, y: menuSize.height / 2), viewSize: menuSize)
        let menuTopCornerAlpha = pixelAlpha(in: menuRep, point: CGPoint(x: 1, y: 1), viewSize: menuSize)
        let menuBottomCornerAlpha = pixelAlpha(in: menuRep, point: CGPoint(x: 1, y: menuSize.height - 2), viewSize: menuSize)
        XCTAssertGreaterThan(menuCenterAlpha, 0.25)
        XCTAssertEqual(menuTopCornerAlpha, 0, accuracy: 0.02)
        XCTAssertEqual(menuBottomCornerAlpha, 0, accuracy: 0.02)

        if #available(macOS 26.0, *) {
            let menuOverlay = try XCTUnwrap(menuChrome.subviews.compactMap { $0 as? ChromeOverlayNSView }.first)
            let menuOverlayRep = try XCTUnwrap(menuOverlay.bitmapImageRepForCachingDisplay(in: menuOverlay.bounds))
            menuOverlay.cacheDisplay(in: menuOverlay.bounds, to: menuOverlayRep)
            let menuOverlayTopAlpha = pixelAlpha(in: menuOverlayRep, point: CGPoint(x: menuSize.width / 2, y: 8), viewSize: menuSize)
            let menuOverlayBottomAlpha = pixelAlpha(in: menuOverlayRep, point: CGPoint(x: menuSize.width / 2, y: 240), viewSize: menuSize)
            XCTAssertGreaterThan(menuOverlayTopAlpha, 0.08)
            XCTAssertLessThan(menuOverlayTopAlpha, 0.24)
            XCTAssertLessThanOrEqual(menuOverlayBottomAlpha, 0.16, "Menu Bar lower overlay should settle to subtle dark tint")

            #if compiler(>=6.2)
            let notchGlass = try XCTUnwrap(notchChrome.subviews.compactMap { $0 as? NSGlassEffectView }.first)
            XCTAssertEqual(notchGlass.style, .clear)
            XCTAssertNil(notchGlass.tintColor)
            XCTAssertEqual(notchGlass.appearance?.name, .darkAqua)
            XCTAssertLessThan(notchGlass.frame.minY, 0, "Notch NSGlassEffectView must overshoot top bezel to hide top corner curvature")
            XCTAssertFalse(notchGlass.isHidden)
            XCTAssertTrue(notchGlass.clipsToBounds)
            XCTAssertEqual(notchGlass.layer?.masksToBounds, true)
            XCTAssertEqual(notchGlass.layer?.cornerCurve, .continuous)
            XCTAssertEqual(notchGlass.layer?.cornerRadius ?? -1, notchGlass.cornerRadius, accuracy: 0.01)

            let menuGlass = try XCTUnwrap(menuChrome.subviews.compactMap { $0 as? NSGlassEffectView }.first)
            XCTAssertEqual(menuGlass.style, .clear)
            XCTAssertNil(menuGlass.tintColor)
            XCTAssertEqual(menuGlass.appearance?.name, .darkAqua)
            XCTAssertFalse(menuGlass.isHidden)
            XCTAssertTrue(menuGlass.clipsToBounds)
            XCTAssertEqual(menuGlass.layer?.masksToBounds, true)
            XCTAssertEqual(menuGlass.layer?.cornerCurve, .continuous)
            XCTAssertEqual(menuGlass.layer?.cornerRadius ?? -1, menuGlass.cornerRadius, accuracy: 0.01)

            if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                XCTAssertTrue(
                    notchChrome.isDecorativeRimHiddenForTesting,
                    "Native macOS 26+ Liquid Glass shell must not draw a painted white border over system refraction"
                )
                XCTAssertTrue(
                    menuChrome.isDecorativeRimHiddenForTesting,
                    "Native macOS 26+ rounded glass shell must not draw a painted white border over system refraction"
                )
            }

            notchChrome.glassConfig = MixerGlassAppearanceConfig(
                usesLiquidGlass: true,
                nativeStyle: .clear,
                appearanceMode: .dark,
                tintPreset: .none,
                blurAmount: 0.40,
                clarity: 0.62,
                darkTint: 0.10
            )
            notchChrome.layoutSubtreeIfNeeded()
            notchWindow.display()
            XCTAssertGreaterThan(notchChrome.regularBlendGlassAlphaForTesting, 0.50)
            XCTAssertEqual(notchChrome.frostBackdropAlphaForTesting, 0, accuracy: 0.001)
            let glassViews = notchChrome.subviews.compactMap { $0 as? NSGlassEffectView }
            XCTAssertEqual(glassViews.count, 2)
            let blendGlass = try XCTUnwrap(glassViews.last)
            XCTAssertTrue(blendGlass.clipsToBounds)
            XCTAssertEqual(blendGlass.layer?.masksToBounds, true)
            XCTAssertEqual(blendGlass.layer?.cornerCurve, .continuous)
            XCTAssertEqual(blendGlass.layer?.cornerRadius ?? -1, blendGlass.cornerRadius, accuracy: 0.01)

            notchChrome.glassConfig = MixerGlassAppearanceConfig(
                usesLiquidGlass: true,
                nativeStyle: .clear,
                appearanceMode: .dark,
                tintPreset: .none,
                blurAmount: 0.90,
                clarity: 0.62,
                darkTint: 0.10
            )
            notchChrome.layoutSubtreeIfNeeded()
            notchWindow.display()
            XCTAssertEqual(notchChrome.regularBlendGlassAlphaForTesting, 1.0, accuracy: 0.001)
            XCTAssertGreaterThan(notchChrome.frostBackdropAlphaForTesting, 0.50)
            let highBlurRep = try XCTUnwrap(notchChrome.bitmapImageRepForCachingDisplay(in: notchChrome.bounds))
            notchChrome.cacheDisplay(in: notchChrome.bounds, to: highBlurRep)
            XCTAssertEqual(pixelAlpha(in: highBlurRep, point: CGPoint(x: 1, y: 24), viewSize: notchSize), 0, accuracy: 0.02)
            XCTAssertEqual(pixelAlpha(in: highBlurRep, point: CGPoint(x: 6, y: notchSize.height - 1), viewSize: notchSize), 0, accuracy: 0.02)

            notchChrome.glassConfig = MixerGlassAppearanceConfig(
                usesLiquidGlass: true,
                nativeStyle: .regular,
                appearanceMode: .light,
                tintPreset: .mint,
                blurAmount: 0.50,
                clarity: 0.62,
                darkTint: 0.10
            )
            notchChrome.layoutSubtreeIfNeeded()
            notchWindow.display()
            XCTAssertTrue(notchChrome.primaryGlassStyleIsRegularForTesting)
            XCTAssertEqual(notchChrome.activeTintColorForTesting, MixerGlassTintPreset.mint.nsTintColor)
            XCTAssertEqual(notchWindow.appearance?.name, .aqua)
            XCTAssertEqual(notchGlass.appearance?.name, .aqua)
            XCTAssertEqual(notchChrome.regularBlendGlassAlphaForTesting, 0, accuracy: 0.001)
            XCTAssertGreaterThan(notchChrome.frostBackdropAlphaForTesting, 0.30)
            let lightRegularRep = try XCTUnwrap(notchChrome.bitmapImageRepForCachingDisplay(in: notchChrome.bounds))
            notchChrome.cacheDisplay(in: notchChrome.bounds, to: lightRegularRep)
            XCTAssertEqual(pixelAlpha(in: lightRegularRep, point: CGPoint(x: 1, y: 24), viewSize: notchSize), 0, accuracy: 0.02)
            XCTAssertEqual(pixelAlpha(in: lightRegularRep, point: CGPoint(x: 6, y: notchSize.height - 1), viewSize: notchSize), 0, accuracy: 0.02)

            notchChrome.glassConfig = MixerGlassAppearanceConfig(usesLiquidGlass: false, clarity: 0.62, darkTint: 0.10)
            notchChrome.layoutSubtreeIfNeeded()
            notchWindow.display()
            XCTAssertTrue(notchGlass.isHidden, "Classic solid mode must hide NSGlassEffectView backdrop")
            XCTAssertFalse(notchChrome.isDecorativeRimHiddenForTesting, "Classic solid mode should show 0.5pt hairline rim")
            XCTAssertEqual(notchChrome.decorativeRimLineWidthForTesting, 0.5, accuracy: 0.01)
            XCTAssertEqual(notchWindow.appearance?.name, .darkAqua)
            let classicOverlayRep = try XCTUnwrap(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
            overlay.cacheDisplay(in: overlay.bounds, to: classicOverlayRep)
            let classicBottomAlpha = pixelAlpha(in: classicOverlayRep, point: CGPoint(x: notchSize.width / 2, y: 380), viewSize: notchSize)
            XCTAssertGreaterThan(classicBottomAlpha, 0.90, "Classic solid mode must render opaque obsidian shell")
            #endif
        }

        let pairContentWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let pairChromeWindow = MixerChromeWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        MixerSurfaceWindowKit.configureWindowPair(
            contentWindow: pairContentWindow,
            chromeWindow: pairChromeWindow,
            contentBackground: MixerSurfaceWindowKit.interactiveBackingColor,
            collectionBehavior: [.canJoinAllSpaces],
            chromeHasShadow: false
        )
        XCTAssertEqual(pairContentWindow.appearance?.name, .darkAqua)
        XCTAssertEqual(pairChromeWindow.appearance?.name, .darkAqua)
        XCTAssertFalse(pairChromeWindow.canBecomeKey)
        XCTAssertFalse(pairChromeWindow.canBecomeMain)
        let hasKeySelector = NSSelectorFromString("hasKeyAppearance")
        XCTAssertTrue((pairChromeWindow as NSObject).responds(to: hasKeySelector))
        if let imp = class_getMethodImplementation(MixerChromeWindow.self, hasKeySelector) {
            let fn = unsafeBitCast(imp, to: (@convention(c) (AnyObject, Selector) -> ObjCBool).self)
            XCTAssertTrue(fn(pairChromeWindow, hasKeySelector).boolValue)
        }
    }

    private func pixelAlpha(in rep: NSBitmapImageRep, point: CGPoint, viewSize: CGSize) -> CGFloat {
        let scaleX = CGFloat(rep.pixelsWide) / max(viewSize.width, 1)
        let scaleY = CGFloat(rep.pixelsHigh) / max(viewSize.height, 1)
        let px = min(max(Int((point.x * scaleX).rounded()), 0), max(rep.pixelsWide - 1, 0))
        let py = min(max(Int((point.y * scaleY).rounded()), 0), max(rep.pixelsHigh - 1, 0))
        return rep.colorAt(x: px, y: py)?.alphaComponent ?? 0
    }

    func testHostingViewSkipsScrollerSubtreeWalksDuringWindowMorphAndRunsOnceOnSettle() {
        let host = MixerSurfaceHostingView(
            rootView: ScrollView {
                VStack {
                    ForEach(0..<10, id: \.self) { Text("Row \($0)").frame(height: 30) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: CGSize(width: 300, height: 120)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.frame = CGRect(origin: .zero, size: CGSize(width: 300, height: 120))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))

        let baselineCount = host.scrollerSuppressionRunCount
        host.isWindowMorphing = true
        for step in 1...24 {
            host.frame = CGRect(
                origin: .zero,
                size: CGSize(width: 300 + CGFloat(step * 6), height: 120 + CGFloat(step * 12))
            )
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        XCTAssertEqual(
            host.scrollerSuppressionRunCount,
            baselineCount,
            "Active 120Hz window morphs must not walk the NSView subtree per frame"
        )

        host.isWindowMorphing = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertEqual(
            host.scrollerSuppressionRunCount,
            baselineCount + 1,
            "Exactly one deferred scroller suppression pass should run after settle"
        )
    }

    func testNotchPrimaryMouseDownStartsMorphSynchronouslyWithStableTargetContentSize() throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("No NSScreen available")
        }
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let expectedCenter = screen.frame.midX
        let model = AppModel(startsMonitoring: false, restoresStoredChannels: false)
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { _ in expectedCenter },
            reduceMotionProvider: { false }
        )
        defer { controller.invalidate() }

        controller.show()
        let expectedTargetChrome = NotchIslandWindowPlacement.frame(
            notchCenterX: expectedCenter,
            screenTop: screen.frame.maxY,
            windowSize: controller.presentation.size(for: .expanded)
        )
        let expectedTargetContentSize = NotchIslandWindowPlacement.contentFrame(inside: expectedTargetChrome).size

        controller.window.onPrimaryMouseDown?()

        XCTAssertEqual(controller.presentation.mode, .expanded)
        XCTAssertTrue(controller.transitionCoordinator.phase.isTransitioning)
        XCTAssertTrue(controller.presentation.isMorphing)
        XCTAssertEqual(controller.presentation.targetContentSize, expectedTargetContentSize)

        RunLoop.main.run(until: Date().addingTimeInterval(0.40))

        XCTAssertEqual(controller.transitionCoordinator.phase, .stable(.expanded))
        XCTAssertFalse(controller.presentation.isMorphing)
        XCTAssertNil(controller.presentation.targetContentSize)
        XCTAssertEqual(controller.window.frame.size, expectedTargetContentSize)
    }

    func testMenuBarTabMorphLocksTargetContentSizeUntilSettle() throws {
        let suiteName = "MotionEngineOptimizationTests.MenuBar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: defaults,
            registersDefaultPlugins: false
        )
        for plugin in NotchMixerAppDelegate.makeBuiltInPlugins(for: model, userDefaults: defaults) {
            model.pluginRegistry.register(plugin)
        }
        defer { model.pluginRegistry.disableAllForTermination() }

        let controller = MenuBarPanelController(model: model, reduceMotionProvider: { false })
        defer { controller.invalidate() }

        controller.show()
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        XCTAssertFalse(controller.isMorphing)
        XCTAssertNil(controller.targetContentSizeForTesting)

        model.pluginRegistry.selectTab(SystemMonitorPlugin.pluginID)
        XCTAssertTrue(controller.isMorphing)
        XCTAssertEqual(controller.targetContentSizeForTesting?.width, PluginPanelLayoutSpec.wideWidth)

        RunLoop.main.run(until: Date().addingTimeInterval(0.40))
        XCTAssertFalse(controller.isMorphing)
        XCTAssertNil(controller.targetContentSizeForTesting)
        XCTAssertEqual(controller.panel.frame.width, PluginPanelLayoutSpec.wideWidth)
    }

    func testLiquidGlassFeatherStopsAreMonotonicAndBounded() {
        for clarity in [0.20, 0.45, 0.62, 0.80] {
            for darkTint in [0.0, 0.18, 0.45] {
                let result = MixerLiquidGlassFeather.notchStops(
                    height: 420,
                    notchHeight: 38,
                    clarity: clarity,
                    darkTint: darkTint
                )
                XCTAssertLessThan(result.blackHoldLoc, result.clearStartLoc)
                XCTAssertEqual(result.stops.count, 27)
                XCTAssertEqual(result.stops.first?.location ?? -1, 0.0, accuracy: 0.0001)
                XCTAssertEqual(result.stops.first?.alpha ?? -1, 1.0, accuracy: 0.0001)
                XCTAssertEqual(result.stops.last?.location ?? -1, 1.0, accuracy: 0.0001)
                XCTAssertEqual(result.stops.last?.alpha ?? -1, darkTint, accuracy: 0.0001)

                var previousLocation = -0.01
                var previousAlpha = 1.01
                for stop in result.stops {
                    XCTAssertTrue(stop.location.isFinite)
                    XCTAssertTrue(stop.alpha.isFinite)
                    XCTAssertGreaterThanOrEqual(stop.location, previousLocation - 0.00001)
                    XCTAssertLessThanOrEqual(stop.alpha, previousAlpha + 0.00001)
                    previousLocation = stop.location
                    previousAlpha = stop.alpha
                }
            }
        }
    }
}
