import AppKit
import SwiftUI
import XCTest
@testable import NotchMixer

@MainActor
final class SegmentedVolumeSliderTests: XCTestCase {
    func testSystemSliderOwnsHitRegionAndUpdatesBinding() throws {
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

        let slider = try XCTUnwrap(nativeSlider(in: view))
        XCTAssertTrue(slider.isContinuous)
        XCTAssertTrue(
            slider.acceptsFirstMouse(for: nil),
            "The system Slider must accept the first real pointer sequence"
        )
        let sliderFrame = view.convert(slider.bounds, from: slider)
        let hit = try XCTUnwrap(view.hitTest(NSPoint(
            x: sliderFrame.midX,
            y: sliderFrame.midY
        )))
        XCTAssertTrue(
            hit === slider
                || hit.isDescendant(of: slider)
                || slider.isDescendant(of: hit)
        )

        slider.doubleValue = 0.73
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(value, 0.73, accuracy: 0.001)
    }

    func testVisualGlassThumbCannotTakeTheNativeHitRegion() throws {
        var value: Float = 0.5
        let host = NSHostingView(
            rootView: SegmentedVolumeSlider(
                value: Binding(
                    get: { value },
                    set: { value = $0 }
                ),
                waveformSamples: Array(
                    repeating: 0.8,
                    count: 128
                ),
                scrollProgress: 1,
                isMuted: false,
                accent: .cyan,
                accessibilityLabel: "玻璃抓手命中测试"
            )
            .frame(width: 320, height: 30)
        )
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 30)
        host.layoutSubtreeIfNeeded()

        let slider = try XCTUnwrap(nativeSlider(in: host))
        let sliderFrame = host.convert(slider.bounds, from: slider)
        let thumbX = SegmentedVolumeTrackDrawing.thumbPosition(
            for: CGFloat(value),
            in: sliderFrame.width
        )
        let hit = try XCTUnwrap(
            host.hitTest(
                CGPoint(
                    x: sliderFrame.minX + thumbX,
                    y: sliderFrame.midY
                )
            )
        )

        XCTAssertTrue(
            hit === slider
                || hit.isDescendant(of: slider)
                || slider.isDescendant(of: hit),
            "The visual glass thumb must remain completely inert"
        )
    }

    func testGlassThumbUsesSubtleWhiteTreatmentAndHiddenNativeControl() {
        XCTAssertEqual(
            SegmentedVolumeTrackDrawing.thumbDiameter,
            22
        )
        XCTAssertGreaterThan(
            SegmentedVolumeTrackDrawing.thumbWhiteTintOpacity,
            0
        )
        XCTAssertLessThanOrEqual(
            SegmentedVolumeTrackDrawing.thumbWhiteTintOpacity,
            0.2
        )
        XCTAssertGreaterThan(
            SegmentedVolumeTrackDrawing.thumbContentOpacity(isPressed: true),
            SegmentedVolumeTrackDrawing.thumbContentOpacity(isPressed: false)
        )
        XCTAssertLessThanOrEqual(
            SegmentedVolumeTrackDrawing.thumbContentOpacity(isPressed: true),
            0.25
        )
        XCTAssertGreaterThan(
            SegmentedVolumeTrackDrawing.thumbHighlightOpacity,
            SegmentedVolumeTrackDrawing.thumbWhiteTintOpacity
        )
        XCTAssertLessThan(
            SegmentedVolumeTrackDrawing.thumbHighlightOpacity,
            0.5
        )
        XCTAssertGreaterThan(
            SegmentedVolumeTrackDrawing.nativeControlOpacity,
            0
        )
        XCTAssertLessThanOrEqual(
            SegmentedVolumeTrackDrawing.nativeControlOpacity,
            0.001
        )
    }

    func testMatrixColumnsFillBothTrackEdgesWithoutInset() {
        let width: CGFloat = 320
        let layout = SegmentedVolumeTrackDrawing.matrixColumnLayout(
            in: width
        )

        XCTAssertEqual(
            SegmentedVolumeTrackDrawing.matrixHorizontalInset,
            0,
            accuracy: 0.001
        )
        XCTAssertGreaterThan(layout.count, 1)
        let lastCellMaxX = CGFloat(layout.count - 1) * layout.pitch
            + SegmentedVolumeTrackDrawing.squareSize
        XCTAssertEqual(lastCellMaxX, width, accuracy: 0.001)
        XCTAssertEqual(
            layout.pitch,
            SegmentedVolumeTrackDrawing.squareSize
                + SegmentedVolumeTrackDrawing.columnGap,
            accuracy: 0.03
        )
    }

    func testLiveWaveformSubscriptionDoesNotOwnSliderHitRegion() throws {
        var value: Float = 0.52
        let model = AppModel(
            discovery: EmptySliderAudioProcessDiscovery(),
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let channel = AppChannelSnapshot(
            id: "test.live-waveform",
            bundleID: "test.live-waveform",
            displayName: "Live",
            processObjectIDs: [],
            processIDs: [],
            isRunningOutput: false
        )
        let monitor = ChannelLevelMonitor(mixer: model, channel: channel)
        let host = NSHostingView(
            rootView: SegmentedVolumeSlider(
                value: Binding(
                    get: { value },
                    set: { value = $0 }
                ),
                levelMonitor: monitor,
                isMuted: false,
                accent: .green,
                accessibilityLabel: "实时波形音量"
            )
            .frame(width: 320, height: 30)
        )
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 30)
        host.layoutSubtreeIfNeeded()

        let slider = try XCTUnwrap(nativeSlider(in: host))
        let sliderFrame = host.convert(slider.bounds, from: slider)
        let hit = try XCTUnwrap(host.hitTest(CGPoint(
            x: sliderFrame.midX,
            y: sliderFrame.midY
        )))
        XCTAssertTrue(
            hit === slider
                || hit.isDescendant(of: slider)
                || slider.isDescendant(of: hit)
        )
    }

    func testLiveWaveformPublicationsPreserveBothSlidersAndOutputMenu() throws {
        var firstValue: Float = 0.24
        var secondValue: Float = 0.76
        let model = AppModel(
            discovery: EmptySliderAudioProcessDiscovery(),
            startsMonitoring: false,
            restoresStoredChannels: false
        )
        let firstChannel = AppChannelSnapshot(
            id: "test.live-waveform.first",
            bundleID: "test.live-waveform.first",
            displayName: "First",
            processObjectIDs: [],
            processIDs: [],
            isRunningOutput: false
        )
        let secondChannel = AppChannelSnapshot(
            id: "test.live-waveform.second",
            bundleID: "test.live-waveform.second",
            displayName: "Second",
            processObjectIDs: [],
            processIDs: [],
            isRunningOutput: false
        )
        let firstMonitor = ChannelLevelMonitor(
            mixer: model,
            channel: firstChannel
        )
        let secondMonitor = ChannelLevelMonitor(
            mixer: model,
            channel: secondChannel
        )
        let device = HALAudioOutputDevice.Snapshot(
            objectID: 1,
            uid: "test-live-speaker",
            name: "Test Speaker",
            isDefault: true,
            kind: .speaker
        )
        let host = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 12) {
                SegmentedVolumeSlider(
                    value: Binding(
                        get: { firstValue },
                        set: { firstValue = $0 }
                    ),
                    levelMonitor: firstMonitor,
                    isMuted: false,
                    accent: .green,
                    accessibilityLabel: "First volume"
                )
                .frame(height: 30)
                SegmentedVolumeSlider(
                    value: Binding(
                        get: { secondValue },
                        set: { secondValue = $0 }
                    ),
                    levelMonitor: secondMonitor,
                    isMuted: false,
                    accent: .purple,
                    accessibilityLabel: "Second volume"
                )
                .frame(height: 30)
                OutputDeviceMenu(
                    devices: [device],
                    currentUID: device.uid,
                    currentName: device.name,
                    currentKind: device.kind,
                    currentSupport: device.independentControlSupport,
                    onSelect: { _ in }
                )
                .equatable()
                .fixedSize()
            }
            .frame(width: 320, alignment: .leading)
            .padding(8)
        )
        host.frame = NSRect(x: 0, y: 0, width: 336, height: 126)
        host.layoutSubtreeIfNeeded()

        let originalSliders = nativeSliders(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(originalSliders.count, 2)
        let originalSliderIDs = originalSliders.map(ObjectIdentifier.init)

        // Reproduce the publication pressure that previously caused a live
        // waveform host to replace or cover later controls.
        for _ in 0..<120 {
            firstMonitor.objectWillChange.send()
            secondMonitor.objectWillChange.send()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()

        let refreshedSliders = nativeSliders(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(
            refreshedSliders.map(ObjectIdentifier.init),
            originalSliderIDs,
            "Waveform publications must not replace either native Slider"
        )

        refreshedSliders[0].doubleValue = 0.31
        XCTAssertTrue(
            refreshedSliders[0].sendAction(
                refreshedSliders[0].action,
                to: refreshedSliders[0].target
            )
        )
        refreshedSliders[1].doubleValue = 0.69
        XCTAssertTrue(
            refreshedSliders[1].sendAction(
                refreshedSliders[1].action,
                to: refreshedSliders[1].target
            )
        )
        XCTAssertEqual(firstValue, 0.31, accuracy: 0.001)
        XCTAssertEqual(secondValue, 0.69, accuracy: 0.001)

        host.layoutSubtreeIfNeeded()
        let menuButtons = nativeButtons(in: host)
        XCTAssertEqual(
            menuButtons.count,
            1,
            "The harness contains only the real OutputDeviceMenu button"
        )
        let menuButton = try XCTUnwrap(menuButtons.first)
        let menuFrame = host.convert(menuButton.bounds, from: menuButton)
        XCTAssertGreaterThanOrEqual(
            menuFrame.height,
            OutputDeviceMenu.minimumHitHeight
        )
        let menuHit = try XCTUnwrap(
            host.hitTest(
                NSPoint(x: menuFrame.midX, y: menuFrame.midY)
            )
        )
        XCTAssertTrue(
            menuHit === menuButton
                || menuHit.isDescendant(of: menuButton)
                || menuButton.isDescendant(of: menuHit)
        )
        XCTAssertFalse(
            refreshedSliders.contains {
                menuHit === $0 || menuHit.isDescendant(of: $0)
            }
        )
    }

    func testTwoRowsKeepIndependentNativeSliderTargets() throws {
        var firstValue: Float = 0.25
        var secondValue: Float = 0.75
        let host = NSHostingView(
            rootView: VStack(spacing: 12) {
                ReusableSliderHarness(
                    value: Binding(
                        get: { firstValue },
                        set: { firstValue = $0 }
                    ),
                    label: "第一路",
                    onEditingEnded: {}
                )
                ReusableSliderHarness(
                    value: Binding(
                        get: { secondValue },
                        set: { secondValue = $0 }
                    ),
                    label: "第二路",
                    onEditingEnded: {}
                )
            }
            .frame(width: 320)
            .padding(.vertical, 8)
        )
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 88)
        host.layoutSubtreeIfNeeded()

        let sliders = nativeSliders(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(sliders.count, 2)

        let firstSlider = try XCTUnwrap(sliders.first)
        let secondSlider = try XCTUnwrap(sliders.last)
        let firstFrame = host.convert(firstSlider.bounds, from: firstSlider)
        let secondFrame = host.convert(secondSlider.bounds, from: secondSlider)
        XCTAssertFalse(firstFrame.intersects(secondFrame))
        XCTAssertLessThanOrEqual(firstFrame.height, 30)
        XCTAssertLessThanOrEqual(secondFrame.height, 30)
        for (slider, frame) in [
            (firstSlider, firstFrame),
            (secondSlider, secondFrame)
        ] {
            let hit = try XCTUnwrap(host.hitTest(NSPoint(
                x: frame.midX,
                y: frame.midY
            )))
            XCTAssertTrue(
                hit === slider
                    || hit.isDescendant(of: slider)
                    || slider.isDescendant(of: hit)
            )
        }

        firstSlider.doubleValue = 0.18
        XCTAssertTrue(firstSlider.sendAction(
            firstSlider.action,
            to: firstSlider.target
        ))
        XCTAssertEqual(firstValue, 0.18, accuracy: 0.001)
        XCTAssertEqual(secondValue, 0.75, accuracy: 0.001)

        secondSlider.doubleValue = 0.62
        XCTAssertTrue(secondSlider.sendAction(
            secondSlider.action,
            to: secondSlider.target
        ))
        XCTAssertEqual(firstValue, 0.18, accuracy: 0.001)
        XCTAssertEqual(secondValue, 0.62, accuracy: 0.001)
    }

    func testNativeSlidersKeepIdentityAcrossPublishedViewRefreshes() throws {
        let model = SliderDragRefreshModel()
        let window = NotchIslandWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 96),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(
            rootView: SliderDragRefreshHarness(model: model)
                .frame(width: 344, height: 80)
                .padding(8)
        )
        window.contentView = host
        window.orderFront(nil)
        window.makeKey()
        defer { window.orderOut(nil) }

        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let sliders = nativeSliders(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(sliders.count, 2)
        let originalSliderIDs = sliders.map(ObjectIdentifier.init)

        for value in stride(from: 0.72, through: 0.30, by: -0.06) {
            sliders[0].doubleValue = value
            XCTAssertTrue(
                sliders[0].sendAction(
                    sliders[0].action,
                    to: sliders[0].target
                )
            )
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertEqual(model.firstValue, 0.30, accuracy: 0.001)
        XCTAssertEqual(model.secondValue, 0.75, accuracy: 0.001)

        sliders[1].doubleValue = 0.64
        XCTAssertTrue(
            sliders[1].sendAction(
                sliders[1].action,
                to: sliders[1].target
            )
        )
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        let refreshedSliders = nativeSliders(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(
            refreshedSliders.map(ObjectIdentifier.init),
            originalSliderIDs
        )
        XCTAssertEqual(model.firstValue, 0.30, accuracy: 0.001)
        XCTAssertEqual(model.secondValue, 0.64, accuracy: 0.001)
    }

    func testTwoRowsDoNotCaptureOutputDeviceMenuHitRegion() throws {
        var firstValue: Float = 0.25
        var secondValue: Float = 0.75
        let device = HALAudioOutputDevice.Snapshot(
            objectID: 1,
            uid: "test-speaker",
            name: "MacBook Pro 扬声器",
            isDefault: true,
            kind: .laptop
        )
        let headphones = HALAudioOutputDevice.Snapshot(
            objectID: 2,
            uid: "test-headphones",
            name: "测试耳机",
            isDefault: false,
            kind: .headphones
        )
        var selectedDeviceUID: String?
        let host = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 12) {
                ReusableSliderHarness(
                    value: Binding(
                        get: { firstValue },
                        set: { firstValue = $0 }
                    ),
                    label: "第一路",
                    onEditingEnded: {}
                )
                ReusableSliderHarness(
                    value: Binding(
                        get: { secondValue },
                        set: { secondValue = $0 }
                    ),
                    label: "第二路",
                    onEditingEnded: {}
                )
                OutputDeviceMenu(
                    devices: [device, headphones],
                    currentUID: device.uid,
                    currentName: device.name,
                    currentKind: device.kind,
                    currentSupport: device.independentControlSupport,
                    onSelect: { selectedDeviceUID = $0 }
                )
                .equatable()
                .fixedSize()
            }
            .frame(width: 320, alignment: .leading)
            .padding(8)
        )
        host.frame = NSRect(x: 0, y: 0, width: 336, height: 126)
        host.layoutSubtreeIfNeeded()

        let sliders = nativeSliders(in: host)
        XCTAssertEqual(sliders.count, 2)
        for (slider, newValue) in zip(sliders, [0.31, 0.69]) {
            slider.doubleValue = newValue
            XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        }
        host.layoutSubtreeIfNeeded()

        let menuButtons = nativeButtons(in: host)
        XCTAssertEqual(
            menuButtons.count,
            1,
            "The harness contains only the real OutputDeviceMenu button"
        )
        let menuButton = try XCTUnwrap(menuButtons.first)
        let menuFrame = host.convert(menuButton.bounds, from: menuButton)
        XCTAssertGreaterThan(menuFrame.width, 0)
        XCTAssertGreaterThan(menuFrame.height, 0)
        XCTAssertGreaterThanOrEqual(
            menuFrame.height,
            OutputDeviceMenu.minimumHitHeight
        )
        for slider in sliders {
            let sliderFrame = host.convert(slider.bounds, from: slider)
            XCTAssertFalse(sliderFrame.intersects(menuFrame))
        }

        let hit = try XCTUnwrap(host.hitTest(NSPoint(
            x: menuFrame.midX,
            y: menuFrame.midY
        )))
        XCTAssertFalse(sliders.contains { slider in
            hit === slider || hit.isDescendant(of: slider)
        })
        XCTAssertTrue(
            hit === menuButton
                || hit.isDescendant(of: menuButton)
                || menuButton.isDescendant(of: hit)
        )

        let popUpButton = try XCTUnwrap(menuButton as? NSPopUpButton)
        popUpButton.selectItem(
            withTitle: headphones.name
        )
        XCTAssertTrue(
            popUpButton.sendAction(
                popUpButton.action,
                to: popUpButton.target
            ),
            "The device action must remain live after both sliders update"
        )
        XCTAssertEqual(selectedDeviceUID, headphones.uid)
    }

    func testReusedSystemSliderWritesToLatestBinding() throws {
        var firstValue: Float = 0.25
        var secondValue: Float = 0.75
        let host = NSHostingView(
            rootView: ReusableSliderHarness(
                value: Binding(
                    get: { firstValue },
                    set: { firstValue = $0 }
                ),
                label: "第一路",
                onEditingEnded: {}
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 30)
        host.layoutSubtreeIfNeeded()

        let originalSlider = try XCTUnwrap(nativeSlider(in: host))
        originalSlider.doubleValue = 0.5
        XCTAssertTrue(originalSlider.sendAction(
            originalSlider.action,
            to: originalSlider.target
        ))
        XCTAssertEqual(firstValue, 0.5, accuracy: 0.001)

        host.rootView = ReusableSliderHarness(
            value: Binding(
                get: { secondValue },
                set: { secondValue = $0 }
            ),
            label: "第二路",
            onEditingEnded: {}
        )
        host.layoutSubtreeIfNeeded()

        let reusedSlider = try XCTUnwrap(nativeSlider(in: host))
        XCTAssertTrue(originalSlider === reusedSlider)
        reusedSlider.doubleValue = 0.25
        XCTAssertTrue(reusedSlider.sendAction(
            reusedSlider.action,
            to: reusedSlider.target
        ))
        XCTAssertEqual(secondValue, 0.25, accuracy: 0.001)
        XCTAssertEqual(firstValue, 0.5, accuracy: 0.001)
    }

    func testSemanticRowsAlwaysStartAtVisualBottom() {
        XCTAssertEqual(
            SegmentedVolumeTrackDrawing.rowOriginY(
                for: 0,
                originY: 5,
                rowPitch: 4,
                rowCount: 5,
                isFlipped: false
            ),
            5
        )
        XCTAssertEqual(
            SegmentedVolumeTrackDrawing.rowOriginY(
                for: 0,
                originY: 5,
                rowPitch: 4,
                rowCount: 5,
                isFlipped: true
            ),
            21
        )
        XCTAssertEqual(
            SegmentedVolumeTrackDrawing.rowOriginY(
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
            let alpha = SegmentedVolumeTrackDrawing.matrixCellOpacity(
                intensity: 0,
                isFilled: true,
                row: row,
                isMuted: false
            )
            XCTAssertGreaterThanOrEqual(alpha, 0.11)
        }
    }

    func testCellsAfterThumbRemainQuieterThanFilledMatrix() {
        let filled = SegmentedVolumeTrackDrawing.matrixCellOpacity(
            intensity: 0,
            isFilled: true,
            row: 2,
            isMuted: false
        )
        let unfilled = SegmentedVolumeTrackDrawing.matrixCellOpacity(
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
                SegmentedVolumeTrackDrawing.matrixCellIntensity(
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
        let quiet = SegmentedVolumeTrackDrawing.matrixCellIntensity(
            column: 10,
            row: 2,
            samples: quietSamples,
            scrollProgress: 1
        )
        let loud = SegmentedVolumeTrackDrawing.matrixCellIntensity(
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
            SegmentedVolumeTrackDrawing.matrixCellIntensity(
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
        let bottom = SegmentedVolumeTrackDrawing.matrixCellIntensity(
            column: 7,
            row: 0,
            samples: samples,
            scrollProgress: 1
        )
        let top = SegmentedVolumeTrackDrawing.matrixCellIntensity(
            column: 7,
            row: 4,
            samples: samples,
            scrollProgress: 1
        )

        XCTAssertGreaterThan(bottom - top, 0.65)
        XCTAssertGreaterThan(
            SegmentedVolumeTrackDrawing.matrixCellOpacity(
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
        let onsetTop = SegmentedVolumeTrackDrawing.matrixCellIntensity(
            column: 0,
            row: 4,
            samples: onset,
            scrollProgress: 1
        )
        let steadyTop = SegmentedVolumeTrackDrawing.matrixCellIntensity(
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
            SegmentedVolumeTrackDrawing.matrixCellIntensity(
                column: $0,
                row: 3,
                samples: samples,
                scrollProgress: 0
            )
        }
        let second = (0..<32).map {
            SegmentedVolumeTrackDrawing.matrixCellIntensity(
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
            SegmentedVolumeTrackDrawing.blockTone(row: $0)
        }

        XCTAssertEqual(tones.first, 1)
        XCTAssertEqual(tones.last, 0)
        XCTAssertEqual(tones, tones.sorted(by: >))
    }

    func testBlockGradientClampsOutsideTheGrid() {
        XCTAssertEqual(
            SegmentedVolumeTrackDrawing.blockTone(row: -1),
            1
        )
        XCTAssertEqual(
            SegmentedVolumeTrackDrawing.blockTone(row: 8),
            0
        )
    }

    func testMatrixOpacityChangesContinuouslyWithoutThresholds() {
        let first = SegmentedVolumeTrackDrawing.matrixCellOpacity(
            intensity: 0.49,
            isFilled: true,
            row: 2,
            isMuted: false
        )
        let second = SegmentedVolumeTrackDrawing.matrixCellOpacity(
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

    private func nativeSliders(in view: NSView) -> [NSSlider] {
        var result: [NSSlider] = []
        if let slider = view as? NSSlider {
            result.append(slider)
        }
        for subview in view.subviews {
            result.append(contentsOf: nativeSliders(in: subview))
        }
        return result
    }

    private func nativeButtons(in view: NSView) -> [NSButton] {
        var result: [NSButton] = []
        if let button = view as? NSButton {
            result.append(button)
        }
        for subview in view.subviews {
            result.append(contentsOf: nativeButtons(in: subview))
        }
        return result
    }

}

private struct ReusableSliderHarness: View {
    @Binding var value: Float
    let label: String
    let onEditingEnded: () -> Void

    var body: some View {
        SegmentedVolumeSlider(
            value: $value,
            waveformSamples: Array(repeating: 0.5, count: 128),
            scrollProgress: 1,
            isMuted: false,
            accent: .green,
            accessibilityLabel: label,
            onEditingEnded: onEditingEnded
        )
        .frame(width: 320, height: 30)
    }
}

private struct EmptySliderAudioProcessDiscovery: AudioProcessDiscovering {
    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        []
    }
}

@MainActor
private final class SliderDragRefreshModel: ObservableObject {
    @Published var firstValue: Float = 0.75
    @Published var secondValue: Float = 0.75
    @Published var refreshTick = 0

    func setFirst(_ value: Float) {
        firstValue = value
        refreshTick += 1
    }

    func setSecond(_ value: Float) {
        secondValue = value
        refreshTick += 1
    }
}

private struct SliderDragRefreshHarness: View {
    @ObservedObject var model: SliderDragRefreshModel

    var body: some View {
        let samples = Array(
            repeating: CGFloat((model.refreshTick % 7) + 1) / 8,
            count: 128
        )
        VStack(spacing: 12) {
            SegmentedVolumeSlider(
                value: Binding(
                    get: { model.firstValue },
                    set: { model.setFirst($0) }
                ),
                waveformSamples: samples,
                scrollProgress: 1,
                isMuted: false,
                accent: .green,
                accessibilityLabel: "第一路"
            )
            .frame(width: 320, height: 30)

            SegmentedVolumeSlider(
                value: Binding(
                    get: { model.secondValue },
                    set: { model.setSecond($0) }
                ),
                waveformSamples: Array(samples.reversed()),
                scrollProgress: 1,
                isMuted: false,
                accent: .purple,
                accessibilityLabel: "第二路"
            )
            .frame(width: 320, height: 30)
        }
    }
}
