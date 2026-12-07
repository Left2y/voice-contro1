import AppKit
import CoreAudio
import SwiftUI
import XCTest
@testable import NotchMixer

@MainActor
final class MenuBarPanelContentTests: XCTestCase {
    func testTwoStatusPanelSlidersAndOutputMenuKeepIndependentHitRegions() throws {
        let model = makeModel()
        let panelState = MenuBarPanelViewState()
        panelState.isPresented = true
        let host = MenuBarPanelHostingView(
            rootView: MenuBarContentView(
                model: model,
                panelState: panelState
            )
            .environment(\.colorScheme, .dark)
        )
        let window = NSWindow(
            contentRect: CGRect(
                origin: .zero,
                size: MenuBarPanelController.preferredContentSize
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.frame = CGRect(
            origin: .zero,
            size: MenuBarPanelController.preferredContentSize
        )
        host.layoutSubtreeIfNeeded()
        window.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        try assertTwoSlidersAndOutputMenu(in: host)

        panelState.isPresented = false
    }

    func testActualStatusControllerReopenKeepsNativeControls() throws {
        let model = makeModel()
        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }

        controller.show()
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let firstHost = try XCTUnwrap(controller.panel.contentView)
        let firstSliders = nativeSliderControls(in: firstHost)
        XCTAssertEqual(firstSliders.count, 2)
        let firstSliderIDs = Set(firstSliders.map(ObjectIdentifier.init))
        try assertTwoSlidersAndOutputMenu(in: firstHost)
        XCTAssertEqual(
            controller.panel.frame.midX,
            controller.chromeWindow.frame.midX,
            accuracy: 0.001
        )
        XCTAssertEqual(
            controller.panel.frame.size,
            MenuBarPanelController.contentSize(
                forChannelCount: model.visibleChannels.count
            )
        )
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        XCTAssertTrue(controller.chromeWindow.ignoresMouseEvents)
        try captureAuditSurfaceIfRequested(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.panel,
            fileName: "01-status-bar-panel.png"
        )

        controller.hide()
        controller.show()
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let reopenedHost = try XCTUnwrap(controller.panel.contentView)
        let reopenedSliders = nativeSliderControls(in: reopenedHost)
        XCTAssertEqual(
            Set(reopenedSliders.map(ObjectIdentifier.init)),
            firstSliderIDs
        )
        XCTAssertEqual(
            controller.panel.frame.size,
            MenuBarPanelController.contentSize(
                forChannelCount: model.visibleChannels.count
            )
        )
        try assertTwoSlidersAndOutputMenu(in: reopenedHost)
    }

    func testStatusPanelFreezesGeometryUntilTheNextPresentation() throws {
        let model = makeModel()
        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }

        controller.show()
        let openFrame = controller.panel.frame
        XCTAssertEqual(model.visibleChannels.count, 2)
        XCTAssertEqual(
            openFrame.size,
            MenuBarPanelController.contentSize(forChannelCount: 2)
        )

        let channelToHide = try XCTUnwrap(model.visibleChannels.first)
        model.ignore(channelToHide)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(model.visibleChannels.count, 1)
        XCTAssertEqual(
            controller.panel.frame,
            openFrame,
            "Live model refreshes must not move a window under active controls"
        )

        controller.hide()
        controller.show()
        XCTAssertEqual(
            controller.panel.frame.size,
            MenuBarPanelController.contentSize(forChannelCount: 1)
        )
    }

    func testActualNotchControllerReopenKeepsNativeControls() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let model = makeModel()
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { $0.frame.midX },
            isApplicationActiveProvider: { true }
        )
        defer { controller.invalidate() }

        controller.presentation.updateChannelCount(2)
        controller.show()
        XCTAssertTrue(controller.revealForLaunch())
        settle(controller)

        let firstHost = try XCTUnwrap(controller.window.contentView)
        try assertTwoSlidersAndOutputMenu(in: firstHost)
        XCTAssertFalse(controller.window.ignoresMouseEvents)
        XCTAssertTrue(controller.chromeWindow.ignoresMouseEvents)
        XCTAssertEqual(
            controller.window.frame.midX,
            controller.chromeWindow.frame.midX,
            accuracy: 0.001
        )
        try captureAuditSurfaceIfRequested(
            chromeWindow: controller.chromeWindow,
            contentWindow: controller.window,
            fileName: "02-notch-panel.png"
        )

        controller.collapse()
        settle(controller)
        controller.presentation.expand()
        settle(controller)

        let reopenedHost = try XCTUnwrap(controller.window.contentView)
        try assertTwoSlidersAndOutputMenu(in: reopenedHost)
    }

    func testActualNotchControllerShowsThreeChannelsCompletelyWithoutClipping() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let model = makeModel(channelCount: 3)
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { $0.frame.midX },
            isApplicationActiveProvider: { true }
        )
        defer { controller.invalidate() }

        controller.presentation.updateChannelCount(3)
        controller.show()
        XCTAssertTrue(controller.revealForLaunch())
        settle(controller)

        let host = try XCTUnwrap(controller.window.contentView)
        try assertSlidersAndOutputMenu(in: host, expectedSliderCount: 3)
    }

    func testActualNotchControllerFreezesFramesAcrossChannelRefresh() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let model = makeModel()
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let controller = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { $0.frame.midX },
            isApplicationActiveProvider: { true }
        )
        defer { controller.invalidate() }

        controller.presentation.updateChannelCount(2)
        controller.show()
        XCTAssertTrue(controller.revealForLaunch())
        settle(controller)

        let expandedContentFrame = controller.window.frame
        let expandedChromeFrame = controller.chromeWindow.frame
        XCTAssertEqual(model.visibleChannels.count, 2)

        let channelToHide = try XCTUnwrap(model.visibleChannels.first)
        model.ignore(channelToHide)
        settle(controller)

        XCTAssertEqual(model.visibleChannels.count, 1)
        XCTAssertEqual(controller.presentation.channelCount, 1)
        XCTAssertEqual(
            controller.window.frame,
            expandedContentFrame,
            "Live discovery must not move the native-control window"
        )
        XCTAssertEqual(
            controller.chromeWindow.frame,
            expandedChromeFrame,
            "Live discovery must not move the passive chrome window"
        )

        controller.collapse()
        settle(controller)
        controller.presentation.expand()
        settle(controller)

        XCTAssertLessThan(
            controller.window.frame.height,
            expandedContentFrame.height,
            "The next presentation should adopt the latest channel count"
        )
        XCTAssertLessThan(
            controller.chromeWindow.frame.height,
            expandedChromeFrame.height
        )
        XCTAssertEqual(
            controller.window.frame.midX,
            controller.chromeWindow.frame.midX,
            accuracy: 0.001
        )
    }

    func testDualSurfaceControllersExplicitlyDismissEachOther() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let model = makeModel()
        let geometry = NotchScreenGeometry(
            notchWidth: 200,
            notchHeight: 32,
            hasPhysicalNotch: true
        )
        let notchController = NotchIslandWindowController(
            mixer: model,
            targetScreenProvider: { screen },
            geometryResolver: { _ in geometry },
            notchCenterResolver: { $0.frame.midX },
            isApplicationActiveProvider: { true }
        )
        let menuController = MenuBarPanelController(model: model)
        defer {
            menuController.invalidate()
            notchController.invalidate()
        }

        notchController.onWillExpand = { [weak menuController] in
            menuController?.hide()
        }
        menuController.onWillShow = { [weak notchController] in
            notchController?.collapse()
        }

        notchController.presentation.updateChannelCount(2)
        notchController.show()
        menuController.show()
        XCTAssertTrue(menuController.isPresented)
        XCTAssertEqual(notchController.presentation.mode, .compact)

        notchController.window.onPrimaryMouseDown?()
        settle(notchController)

        XCTAssertFalse(
            menuController.isPresented,
            "Direct notch expansion must synchronously dismiss the other input surface"
        )
        XCTAssertEqual(notchController.presentation.mode, .expanded)

        menuController.show()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(menuController.isPresented)
        XCTAssertEqual(
            notchController.presentation.mode,
            .compact,
            "Opening the status panel must collapse the notch surface"
        )
    }

    private func makeModel(channelCount: Int = 2) -> AppModel {
        let device = HALAudioOutputDevice.Snapshot(
            objectID: 501,
            uid: "test-built-in",
            name: "MacBook Pro 扬声器",
            isDefault: true,
            kind: .laptop
        )
        var allProcesses = [
            AudioProcessSnapshot(
                objectID: 601,
                processID: 6_001,
                bundleID: "com.example.dia",
                displayName: "Dia",
                isRunningOutput: true
            ),
            AudioProcessSnapshot(
                objectID: 602,
                processID: 6_002,
                bundleID: "com.example.music",
                displayName: "QQ 音乐",
                isRunningOutput: true
            ),
            AudioProcessSnapshot(
                objectID: 603,
                processID: 6_003,
                bundleID: "com.example.alma",
                displayName: "Alma",
                isRunningOutput: true
            )
        ]
        allProcesses = Array(allProcesses.prefix(max(1, channelCount)))
        let discovery = MenuBarTestDiscovery(processes: allProcesses)
        let settings = MenuBarTestSettingsStore(settings: [
            "com.example.dia": StoredMixerSetting(
                volume: 0.42,
                isMuted: false,
                isEnabled: true
            ),
            "com.example.music": StoredMixerSetting(
                volume: 0.78,
                isMuted: false,
                isEnabled: true
            ),
            "com.example.alma": StoredMixerSetting(
                volume: 0.64,
                isMuted: false,
                isEnabled: true
            )
        ])
        let suiteName = "MenuBarPanelContentTests.Isolated"
        let pluginDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        pluginDefaults.removePersistentDomain(forName: suiteName)
        let model = AppModel(
            discovery: discovery,
            outputDevices: MenuBarTestOutputDevices(device: device),
            settingsStore: settings,
            sceneStore: MenuBarTestSceneStore(),
            startsMonitoring: false,
            restoresStoredChannels: false,
            pluginDefaults: pluginDefaults
        )
        return model
    }

    private func assertTwoSlidersAndOutputMenu(
        in host: NSView
    ) throws {
        try assertSlidersAndOutputMenu(in: host, expectedSliderCount: 2)
    }

    private func assertSlidersAndOutputMenu(
        in host: NSView,
        expectedSliderCount: Int
    ) throws {
        let sliders = nativeSliderControls(in: host)
        XCTAssertEqual(sliders.count, expectedSliderCount)
        guard sliders.count == expectedSliderCount else { return }

        let sliderFrames = sliders.map {
            host.convert($0.bounds, from: $0)
        }
        for i in 0..<sliderFrames.count {
            for j in (i + 1)..<sliderFrames.count {
                XCTAssertFalse(sliderFrames[i].intersects(sliderFrames[j]))
            }
        }

        let buttons = descendants(of: host, as: NSButton.self)
        let outputMenu = try XCTUnwrap(
            buttons.first {
                ($0.accessibilityLabel() ?? "").contains("选择播放设备")
            } ?? buttons.first {
                $0.menu != nil
            },
            "The status panel must expose a real native output-device menu"
        )
        let outputMenuFrame = host.convert(
            outputMenu.bounds,
            from: outputMenu
        )
        XCTAssertGreaterThan(outputMenuFrame.width, 0)
        XCTAssertGreaterThan(outputMenuFrame.height, 0)
        XCTAssertGreaterThanOrEqual(
            outputMenuFrame.height,
            OutputDeviceMenu.minimumHitHeight
        )

        for (slider, sliderFrame) in zip(sliders, sliderFrames) {
            XCTAssertGreaterThanOrEqual(sliderFrame.minY, 0)
            XCTAssertLessThanOrEqual(sliderFrame.maxY, host.bounds.maxY)
            XCTAssertLessThanOrEqual(
                sliderFrame.maxY,
                outputMenuFrame.minY - 4,
                "Slider must stay completely visible above footer output menu without clipping"
            )
            if let clipView = slider.enclosingScrollView?.contentView {
                let clipFrame = host.convert(clipView.bounds, from: clipView)
                XCTAssertGreaterThanOrEqual(sliderFrame.minY, clipFrame.minY - 1.0)
                XCTAssertLessThanOrEqual(sliderFrame.maxY, clipFrame.maxY + 1.0)
            }
            let hit = try XCTUnwrap(
                hitTest(
                    CGPoint(x: sliderFrame.midX, y: sliderFrame.midY),
                    in: host
                )
            )
            XCTAssertTrue(sliderMatchesHit(hit, control: slider, in: host))
            XCTAssertFalse(isRelated(hit, to: outputMenu))
            XCTAssertFalse(sliderFrame.intersects(outputMenuFrame))
        }

        let menuHit = try XCTUnwrap(
            hitTest(
                CGPoint(
                    x: outputMenuFrame.midX,
                    y: outputMenuFrame.midY
                ),
                in: host
            )
        )
        XCTAssertTrue(isRelated(menuHit, to: outputMenu))
        XCTAssertFalse(
            sliders.contains {
                menuHit === $0 || menuHit.isDescendant(of: $0)
            }
        )
    }

    func testTabSwitchAwayFromAudioMixerAndBackPreservesTwoSlidersAndOutputMenuHitTesting() throws {
        let model = makeModel()
        let secondaryTab = SecondaryMenuBarTabSpyPlugin()
        model.pluginRegistry.register(secondaryTab)
        model.pluginRegistry.selectTab(AudioMixerPlugin.pluginID)

        let controller = MenuBarPanelController(model: model)
        defer { controller.invalidate() }

        controller.show()
        controller.panel.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let host = try XCTUnwrap(controller.panel.contentView)
        try assertTwoSlidersAndOutputMenu(in: host)

        model.pluginRegistry.selectTab(secondaryTab.id)
        XCTAssertEqual(model.pluginRegistry.selectedTabID, secondaryTab.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(nativeSliderControls(in: host).isEmpty, "Inactive AudioMixer sliders must not linger in NSHostingView on other tabs")

        model.pluginRegistry.selectTab(AudioMixerPlugin.pluginID)
        XCTAssertEqual(model.pluginRegistry.selectedTabID, AudioMixerPlugin.pluginID)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        try assertTwoSlidersAndOutputMenu(in: host)
    }

    private func settle(_ controller: NotchIslandWindowController) {
        let deadline = Date().addingTimeInterval(2.50)
        while (controller.transitionCoordinator.phase != .stable(controller.presentation.mode)
            || controller.presentation.isMorphing)
            && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.chromeWindow.contentView?.layoutSubtreeIfNeeded()
        controller.window.display()
        controller.chromeWindow.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        controller.window.contentView?.layoutSubtreeIfNeeded()
    }

    private func captureAuditSurfaceIfRequested(
        chromeWindow: NSWindow,
        contentWindow: NSWindow,
        fileName: String
    ) throws {
        let directory = ProcessInfo.processInfo.environment[
            "NOTCHMIXER_AUDIT_DIR"
        ] ?? UserDefaults.standard.string(
            forKey: "NotchMixerAuditDirectory"
        )
        guard let directory, !directory.isEmpty else {
            return
        }
        let outputDirectory = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )
        let chromeView = try XCTUnwrap(chromeWindow.contentView)
        let contentView = try XCTUnwrap(contentWindow.contentView)
        chromeView.layoutSubtreeIfNeeded()
        contentView.layoutSubtreeIfNeeded()

        let chromeImage = try snapshot(of: chromeView)
        let contentImage = try snapshot(of: contentView)
        let padding: CGFloat = 24
        let canvasSize = CGSize(
            width: chromeView.bounds.width + padding * 2,
            height: chromeView.bounds.height + padding * 2
        )
        let canvas = NSImage(size: canvasSize)
        canvas.lockFocus()
        NSColor(
            calibratedRed: 0.91,
            green: 0.92,
            blue: 0.94,
            alpha: 1
        ).setFill()
        NSBezierPath(
            rect: CGRect(origin: .zero, size: canvasSize)
        ).fill()
        chromeImage.draw(
            in: CGRect(
                origin: CGPoint(x: padding, y: padding),
                size: chromeView.bounds.size
            )
        )
        contentImage.draw(
            in: CGRect(
                origin: CGPoint(
                    x: padding
                        + contentWindow.frame.minX
                        - chromeWindow.frame.minX,
                    y: padding
                        + contentWindow.frame.minY
                        - chromeWindow.frame.minY
                ),
                size: contentView.bounds.size
            )
        )
        canvas.unlockFocus()

        let imageRepresentation = try XCTUnwrap(canvas.tiffRepresentation)
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(data: imageRepresentation)
        )
        let png = try XCTUnwrap(
            bitmap.representation(using: .png, properties: [:])
        )
        try png.write(
            to: outputDirectory.appendingPathComponent(fileName),
            options: .atomic
        )
    }

    private func snapshot(of view: NSView) throws -> NSImage {
        let representation = try XCTUnwrap(
            view.bitmapImageRepForCachingDisplay(in: view.bounds)
        )
        view.cacheDisplay(in: view.bounds, to: representation)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(representation)
        return image
    }

    private func descendants<T: NSView>(
        of root: NSView,
        as type: T.Type
    ) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for subview in root.subviews {
            result.append(contentsOf: descendants(of: subview, as: type))
        }
        return result
    }

    private func hitTest(_ pointInHost: CGPoint, in host: NSView) -> NSView? {
        let pointInSuperview = host.superview.map {
            host.convert(pointInHost, to: $0)
        } ?? pointInHost
        return host.hitTest(pointInSuperview)
    }

    private func nativeSliderControls(in root: NSView) -> [NSView] {
        let appKitSliders = descendants(of: root, as: NSSlider.self)
        if !appKitSliders.isEmpty {
            return appKitSliders
        }
        let wideProxies = descendants(of: root, as: NSView.self).filter { view in
            guard view.className.contains("KeyViewProxy") else {
                return false
            }
            let frame = root.convert(view.bounds, from: view)
            return frame.width >= 150 && frame.height <= 30
        }
        if !wideProxies.isEmpty {
            return wideProxies
        }
        return descendants(of: root, as: NSView.self).filter { view in
            guard view.className.contains("_FocusRingView") else {
                return false
            }
            let frame = root.convert(view.bounds, from: view)
            return frame.width >= 150 && frame.height <= 30
        }
    }

    private func sliderMatchesHit(
        _ hit: NSView,
        control: NSView,
        in host: NSView
    ) -> Bool {
        if control is NSSlider {
            return isRelated(hit, to: control)
        }
        return !(hit is NSButton) && (hit.isDescendant(of: host) || isRelated(hit, to: control))
    }

    private func isRelated(_ hit: NSView, to control: NSView) -> Bool {
        hit === control
            || hit.isDescendant(of: control)
            || control.isDescendant(of: hit)
    }
}

private struct MenuBarTestDiscovery: AudioProcessDiscovering {
    let processes: [AudioProcessSnapshot]

    func discoverProcesses() throws -> [AudioProcessSnapshot] {
        processes
    }
}

private struct MenuBarTestSettingsStore: MixerSettingsStoring {
    let settings: [String: StoredMixerSetting]

    func load() -> [String: StoredMixerSetting] {
        settings
    }

    func save(_ settings: [String: StoredMixerSetting]) {}
}

private struct MenuBarTestSceneStore: MixerSceneStoring {
    func load() -> [MixerScene] {
        []
    }

    func save(_ scenes: [MixerScene]) {}
}

private final class MenuBarTestOutputDevices: AudioOutputDeviceManaging {
    private let device: HALAudioOutputDevice.Snapshot

    init(device: HALAudioOutputDevice.Snapshot) {
        self.device = device
    }

    func current() -> HALAudioOutputDevice.Snapshot? {
        device
    }

    func available() -> [HALAudioOutputDevice.Snapshot] {
        [device]
    }

    func select(uid: String) -> OSStatus {
        uid == device.uid ? noErr : kAudioHardwareBadObjectError
    }
}

@MainActor
private final class SecondaryMenuBarTabSpyPlugin: IslandPlugin {
    let id = "test.secondary-tab"
    let metadata = PluginMetadata(
        name: "Secondary",
        symbolName: "sparkles",
        summary: "Test tab",
        defaultEnabled: true,
        defaultOrder: 1
    )
    let panelLayoutSpec: PluginPanelLayoutSpec? = PluginPanelLayoutSpec(
        preferredWidth: PluginPanelLayoutSpec.wideWidth
    ) { 456 }
    let hasCompactLeadingView = false
    let hasCompactTrailingView = false
    let hasSettingsView = false

    func onEnable(context _: PluginContext) {}
    func onDisable() {}
    func makePanelTabView() -> AnyView? {
        AnyView(VStack { Text("Secondary Tab") }.frame(maxWidth: .infinity, maxHeight: .infinity))
    }
}
