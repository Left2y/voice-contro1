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
    func testHostingViewHitTestUsesVisibleTopSurface() {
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
        host.frame = CGRect(x: 0, y: 0, width: 500, height: 700)

        XCTAssertTrue(host.isFlipped)
        XCTAssertNotNil(host.hitTest(CGPoint(x: 250, y: 16)))
        XCTAssertNil(host.hitTest(CGPoint(x: 250, y: 684)))
        XCTAssertNil(host.hitTest(CGPoint(x: 91, y: 31)))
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

final class NotchIslandWindowInteractionPolicyTests: XCTestCase {
    func testExpandedPanelUsesItsRealInteractiveWindow() {
        XCTAssertFalse(
            NotchIslandWindowInteractionPolicy.mainWindowIgnoresMouseEvents(
                mode: .expanded
            )
        )
        XCTAssertFalse(
            NotchIslandWindowInteractionPolicy.usesHitWindow(mode: .expanded)
        )
    }

    func testCompactAndPeekUseExactSizeHitWindow() {
        XCTAssertTrue(
            NotchIslandWindowInteractionPolicy.mainWindowIgnoresMouseEvents(
                mode: .compact
            )
        )
        XCTAssertTrue(
            NotchIslandWindowInteractionPolicy.mainWindowIgnoresMouseEvents(
                mode: .peek
            )
        )
        XCTAssertTrue(
            NotchIslandWindowInteractionPolicy.usesHitWindow(mode: .compact)
        )
        XCTAssertTrue(
            NotchIslandWindowInteractionPolicy.usesHitWindow(mode: .peek)
        )
    }

    func testCollapseKeepsOldPanelInteractiveUntilSpringSettles() {
        XCTAssertFalse(
            NotchIslandWindowInteractionPolicy.mainWindowIgnoresMouseEvents(
                mode: .compact,
                isCollapseSettling: true
            )
        )
    }
}

@MainActor
final class NotchIslandHitViewTests: XCTestCase {
    func testHitWindowCanReceiveTheFirstClickWithoutBecomingMain() {
        let window = NotchIslandHitWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        XCTAssertTrue(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
    }

    func testHitViewRoutesHoverAndFirstPressWithoutActivation() throws {
        let view = NotchIslandHitView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 32)
        )
        var entered = 0
        var exited = 0
        var pressed = 0
        view.onPointerEntered = { entered += 1 }
        view.onPointerExited = { exited += 1 }
        view.onPointerPressed = { pressed += 1 }
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: CGPoint(x: 160, y: 16),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )

        view.mouseEntered(with: event)
        view.mouseDown(with: event)
        view.mouseExited(with: event)
        XCTAssertTrue(view.accessibilityPerformPress())

        XCTAssertEqual(entered, 1)
        XCTAssertEqual(pressed, 2)
        XCTAssertEqual(exited, 1)
        XCTAssertFalse(view.acceptsFirstResponder)
        XCTAssertTrue(view.acceptsFirstMouse(for: event))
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
