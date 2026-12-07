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
        let window = makeHostedWindow(for: view, size: CGSize(width: 320, height: 30))
        defer { window.orderOut(nil) }

        let slider = try XCTUnwrap(nativeSliderControl(in: view))
        if let nsSlider = slider as? NSSlider {
            XCTAssertTrue(nsSlider.isContinuous)
            XCTAssertTrue(
                nsSlider.acceptsFirstMouse(for: nil),
                "The system Slider must accept the first real pointer sequence"
            )
        }
        let sliderFrame = view.convert(slider.bounds, from: slider)
        let hit = try XCTUnwrap(hitTest(
            NSPoint(
                x: sliderFrame.midX,
                y: sliderFrame.midY
            ),
            in: view
        ))
        assertSliderHit(hit, matches: slider, in: view)

        driveSliderControl(slider, in: view, to: 0.73)
        XCTAssertEqual(value, 0.73, accuracy: controlAccuracy(for: slider))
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
        let window = makeHostedWindow(for: host, size: CGSize(width: 320, height: 30))
        defer { window.orderOut(nil) }

        let slider = try XCTUnwrap(nativeSliderControl(in: host))
        let sliderFrame = host.convert(slider.bounds, from: slider)
        let thumbX = SegmentedVolumeTrackDrawing.thumbPosition(
            for: CGFloat(value),
            in: sliderFrame.width
        )
        let hit = try XCTUnwrap(
            hitTest(
                CGPoint(
                    x: sliderFrame.minX + thumbX,
                    y: sliderFrame.midY
                ),
                in: host
            )
        )

        assertSliderHit(
            hit,
            matches: slider,
            in: host,
            message: "The visual glass thumb must remain completely inert"
        )
        driveSliderControl(
            slider,
            in: host,
            fromHostX: sliderFrame.minX + thumbX,
            to: 0.82
        )
        XCTAssertGreaterThan(
            value,
            0.68,
            "Dragging directly from the visual glass thumb center must drive the Slider"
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
        let window = makeHostedWindow(for: host, size: CGSize(width: 320, height: 30))
        defer { window.orderOut(nil) }

        let slider = try XCTUnwrap(nativeSliderControl(in: host))
        let sliderFrame = host.convert(slider.bounds, from: slider)
        let hit = try XCTUnwrap(hitTest(
            CGPoint(
                x: sliderFrame.midX,
                y: sliderFrame.midY
            ),
            in: host
        ))
        assertSliderHit(hit, matches: slider, in: host)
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
                    onSelect: { _ in }
                )
                .equatable()
                .fixedSize()
            }
            .frame(width: 320, alignment: .leading)
            .padding(8)
        )
        let window = makeHostedWindow(for: host, size: CGSize(width: 336, height: 126))
        defer { window.orderOut(nil) }

        let originalSliders = nativeSliderControls(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(originalSliders.count, 2)
        guard originalSliders.count == 2 else { return }
        let originalSliderIDs = originalSliders.map(ObjectIdentifier.init)

        // Reproduce the publication pressure that previously caused a live
        // waveform host to replace or cover later controls.
        for _ in 0..<120 {
            firstMonitor.objectWillChange.send()
            secondMonitor.objectWillChange.send()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()

        let refreshedSliders = nativeSliderControls(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(
            refreshedSliders.map(ObjectIdentifier.init),
            originalSliderIDs,
            "Waveform publications must not replace either native Slider"
        )
        guard refreshedSliders.count == 2 else { return }

        driveSliderControl(refreshedSliders[0], in: host, to: 0.31)
        driveSliderControl(refreshedSliders[1], in: host, to: 0.69)
        XCTAssertEqual(firstValue, 0.31, accuracy: controlAccuracy(for: refreshedSliders[0]))
        XCTAssertEqual(secondValue, 0.69, accuracy: controlAccuracy(for: refreshedSliders[1]))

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
            hitTest(
                NSPoint(x: menuFrame.midX, y: menuFrame.midY),
                in: host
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
        let window = makeHostedWindow(for: host, size: CGSize(width: 320, height: 88))
        defer { window.orderOut(nil) }

        let sliders = nativeSliderControls(in: host).sorted {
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
            let hit = try XCTUnwrap(hitTest(
                NSPoint(
                    x: frame.midX,
                    y: frame.midY
                ),
                in: host
            ))
            assertSliderHit(hit, matches: slider, in: host)
        }

        driveSliderControl(firstSlider, in: host, to: 0.18)
        XCTAssertEqual(firstValue, 0.18, accuracy: controlAccuracy(for: firstSlider))
        XCTAssertEqual(secondValue, 0.75, accuracy: 0.001)

        driveSliderControl(secondSlider, in: host, to: 0.62)
        XCTAssertEqual(firstValue, 0.18, accuracy: controlAccuracy(for: firstSlider))
        XCTAssertEqual(secondValue, 0.62, accuracy: controlAccuracy(for: secondSlider))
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
        let sliders = nativeSliderControls(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(sliders.count, 2)
        guard sliders.count == 2 else { return }
        let originalSliderIDs = sliders.map(ObjectIdentifier.init)

        for value in stride(from: 0.72, through: 0.30, by: -0.06) {
            driveSliderControl(sliders[0], in: host, to: value)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertEqual(model.firstValue, 0.30, accuracy: controlAccuracy(for: sliders[0]))
        XCTAssertEqual(model.secondValue, 0.75, accuracy: 0.001)

        driveSliderControl(sliders[1], in: host, to: 0.64)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        let refreshedSliders = nativeSliderControls(in: host).sorted {
            host.convert($0.bounds, from: $0).minY
                < host.convert($1.bounds, from: $1).minY
        }
        XCTAssertEqual(
            refreshedSliders.map(ObjectIdentifier.init),
            originalSliderIDs
        )
        XCTAssertEqual(model.firstValue, 0.30, accuracy: controlAccuracy(for: sliders[0]))
        XCTAssertEqual(model.secondValue, 0.64, accuracy: controlAccuracy(for: sliders[1]))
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
                    onSelect: { selectedDeviceUID = $0 }
                )
                .equatable()
                .fixedSize()
            }
            .frame(width: 320, alignment: .leading)
            .padding(8)
        )
        let window = makeHostedWindow(for: host, size: CGSize(width: 336, height: 126))
        defer { window.orderOut(nil) }

        let sliders = nativeSliderControls(in: host)
        XCTAssertEqual(sliders.count, 2)
        guard sliders.count == 2 else { return }
        for (slider, newValue) in zip(sliders, [0.31, 0.69]) {
            driveSliderControl(slider, in: host, to: newValue)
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

        let hit = try XCTUnwrap(hitTest(
            NSPoint(
                x: menuFrame.midX,
                y: menuFrame.midY
            ),
            in: host
        ))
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
        let window = makeHostedWindow(for: host, size: CGSize(width: 320, height: 30))
        defer { window.orderOut(nil) }

        let originalSlider = try XCTUnwrap(nativeSliderControl(in: host))
        driveSliderControl(originalSlider, in: host, to: 0.5)
        XCTAssertEqual(firstValue, 0.5, accuracy: controlAccuracy(for: originalSlider))

        host.rootView = ReusableSliderHarness(
            value: Binding(
                get: { secondValue },
                set: { secondValue = $0 }
            ),
            label: "第二路",
            onEditingEnded: {}
        )
        host.layoutSubtreeIfNeeded()
        window.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        let reusedSlider = try XCTUnwrap(nativeSliderControl(in: host))
        XCTAssertTrue(originalSlider === reusedSlider)
        driveSliderControl(reusedSlider, in: host, to: 0.25)
        XCTAssertEqual(secondValue, 0.25, accuracy: controlAccuracy(for: reusedSlider))
        XCTAssertEqual(firstValue, 0.5, accuracy: controlAccuracy(for: originalSlider))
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

    func testLuminousPaletteProgressesFromDeepShadowToIncandescentHotCore() {
        let accents: [Color] = [
            Color(red: 0.35, green: 0.86, blue: 0.72), // Mint
            Color(red: 0.55, green: 0.47, blue: 0.95), // Violet
            Color(red: 0.96, green: 0.50, blue: 0.54), // Coral
            Color(red: 0.95, green: 0.68, blue: 0.30)  // Amber
        ]

        for accent in accents {
            let active = WaveformLuminousPalette(accent: accent, isMuted: false)
            let c0 = active.cellColor(forHeat: 0.0)
            let c1 = active.cellColor(forHeat: 0.50)
            let cMidUpper = active.cellColor(forHeat: 0.75)
            let c2 = active.cellColor(forHeat: 0.86)
            let c3 = active.cellColor(forHeat: 1.0)

            XCTAssertLessThan(c0.luminance, c1.luminance)
            XCTAssertLessThan(c1.luminance, c2.luminance)
            XCTAssertLessThan(c2.luminance, c3.luminance)

            // Body dots at mid/upper heat must retain rich chromatic saturation rather than washing white.
            XCTAssertGreaterThan(c1.saturation, 0.40)
            XCTAssertGreaterThan(cMidUpper.saturation, 0.40)

            XCTAssertGreaterThan(min(c3.r, min(c3.g, c3.b)), 0.82)
            let haloPeak = active.haloColor(forHeat: 1.0)
            XCTAssertGreaterThan(haloPeak.saturation, c3.saturation)

            let muted = WaveformLuminousPalette(accent: accent, isMuted: true)
            XCTAssertLessThan(muted.hotCore.luminance, active.hotCore.luminance)
        }
    }

    func testCellHeatHighlightsBeatCrestsAndTrackProgression() {
        let unfilled = SegmentedVolumeTrackDrawing.cellHeat(
            intensity: 0.95,
            columnProgress: 0.8,
            row: 4,
            isFilled: false,
            isMuted: false
        )
        XCTAssertEqual(unfilled, 0)

        let lowEnergy = SegmentedVolumeTrackDrawing.cellHeat(
            intensity: 0.25,
            columnProgress: 0.5,
            row: 2,
            isFilled: true,
            isMuted: false
        )
        let highEnergy = SegmentedVolumeTrackDrawing.cellHeat(
            intensity: 0.85,
            columnProgress: 0.5,
            row: 2,
            isFilled: true,
            isMuted: false
        )
        XCTAssertGreaterThan(highEnergy, lowEnergy)

        let trailing = SegmentedVolumeTrackDrawing.cellHeat(
            intensity: 0.6,
            columnProgress: 0.05,
            row: 2,
            isFilled: true,
            isMuted: false
        )
        let leading = SegmentedVolumeTrackDrawing.cellHeat(
            intensity: 0.6,
            columnProgress: 0.95,
            row: 2,
            isFilled: true,
            isMuted: false
        )
        XCTAssertGreaterThan(leading, trailing)

        let heatsByRow = (0..<5).map { row in
            SegmentedVolumeTrackDrawing.cellHeat(
                intensity: 0.95,
                columnProgress: 0.5,
                row: row,
                isFilled: true,
                isMuted: false
            )
        }
        for row in 0..<4 {
            XCTAssertLessThan(heatsByRow[row], heatsByRow[row + 1])
        }
        // Lower & middle body rows must never trigger white-out hot cores.
        for row in 0...2 {
            XCTAssertEqual(
                WaveformLuminousPalette.hotCoreOpacity(forHeat: heatsByRow[row], isMuted: false),
                0
            )
        }
        XCTAssertGreaterThan(
            WaveformLuminousPalette.hotCoreOpacity(forHeat: heatsByRow[4], isMuted: false),
            0.6
        )

        let mutedPeak = SegmentedVolumeTrackDrawing.cellHeat(
            intensity: 0.95,
            columnProgress: 0.95,
            row: 4,
            isFilled: true,
            isMuted: true
        )
        XCTAssertLessThan(mutedPeak, heatsByRow[4] * 0.7)
    }

    func testOpticalBloomAndHotCoreStayCleanAtSilenceAndIgniteAtPeaks() {
        XCTAssertEqual(WaveformLuminousPalette.bloomOpacity(forHeat: 0.25, isMuted: false), 0)
        XCTAssertEqual(WaveformLuminousPalette.hotCoreOpacity(forHeat: 0.75, isMuted: false), 0)

        let activeBloom = WaveformLuminousPalette.bloomOpacity(forHeat: 0.96, isMuted: false)
        let activeCore = WaveformLuminousPalette.hotCoreOpacity(forHeat: 0.96, isMuted: false)
        XCTAssertGreaterThan(activeBloom, 0.45)
        XCTAssertGreaterThan(activeCore, 0.55)

        let mutedBloom = WaveformLuminousPalette.bloomOpacity(forHeat: 0.96, isMuted: true)
        let mutedCore = WaveformLuminousPalette.hotCoreOpacity(forHeat: 0.96, isMuted: true)
        XCTAssertLessThan(mutedBloom, activeBloom * 0.5)
        XCTAssertLessThan(mutedCore, activeCore * 0.4)
    }

    private func makeHostedWindow(for host: NSView, size: CGSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        return window
    }

    private func nativeSliderControl(in view: NSView) -> NSView? {
        nativeSliderControls(in: view).first
    }

    private func nativeSliderControls(in root: NSView) -> [NSView] {
        let appKitSliders = nativeSliders(in: root)
        if !appKitSliders.isEmpty {
            return appKitSliders
        }
        return allSubviews(in: root).filter { view in
            guard String(describing: type(of: view)).contains("KeyViewProxy") else {
                return false
            }
            let frame = root.convert(view.bounds, from: view)
            return frame.width >= 150 && frame.height <= 30
        }
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for subview in root.subviews {
            result.append(contentsOf: allSubviews(in: subview))
        }
        return result
    }

    private func assertSliderHit(
        _ hit: NSView,
        matches control: NSView,
        in host: NSView,
        message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if control is NSSlider {
            XCTAssertTrue(
                hit === control
                    || hit.isDescendant(of: control)
                    || control.isDescendant(of: hit),
                message,
                file: file,
                line: line
            )
        } else {
            XCTAssertFalse(hit is NSButton, message, file: file, line: line)
            XCTAssertTrue(
                hit === host
                    || hit === control
                    || hit.isDescendant(of: control)
                    || control.isDescendant(of: hit),
                message,
                file: file,
                line: line
            )
        }
    }

    private func controlAccuracy(for control: NSView) -> Float {
        control is NSSlider ? 0.001 : 0.06
    }

    private func driveSliderControl(
        _ control: NSView,
        in host: NSView,
        fromHostX startHostX: CGFloat? = nil,
        to value: Double,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if let slider = control as? NSSlider {
            slider.doubleValue = value
            XCTAssertTrue(
                slider.sendAction(slider.action, to: slider.target),
                file: file,
                line: line
            )
            return
        }

        guard let window = host.window else {
            XCTFail("macOS 27 SwiftUI Slider interaction test requires a backing NSWindow", file: file, line: line)
            return
        }
        let frame = host.convert(control.bounds, from: control)
        let inset = min(10, frame.height * 0.5)
        let trackWidth = max(frame.width - 2 * inset, 1)
        let clamped = min(max(value, 0), 1)
        let targetX = frame.minX + inset + trackWidth * CGFloat(clamped)
        let startX = startHostX ?? (clamped > 0.5 ? targetX - 18 : targetX + 18)

        let startPt = host.convert(NSPoint(x: startX, y: frame.midY), to: nil)
        let endPt = host.convert(NSPoint(x: targetX, y: frame.midY), to: nil)
        let t = ProcessInfo.processInfo.systemUptime

        if let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: startPt,
            modifierFlags: [],
            timestamp: t,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) {
            window.sendEvent(down)
        }
        if let drag = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: endPt,
            modifierFlags: [],
            timestamp: t + 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) {
            window.sendEvent(drag)
        }
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: endPt,
            modifierFlags: [],
            timestamp: t + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0
        ) {
            window.sendEvent(up)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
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

    private func hitTest(
        _ pointInView: NSPoint,
        in view: NSView
    ) -> NSView? {
        let superviewPoint = view.superview.map {
            view.convert(pointInView, to: $0)
        } ?? pointInView
        return view.hitTest(superviewPoint)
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
