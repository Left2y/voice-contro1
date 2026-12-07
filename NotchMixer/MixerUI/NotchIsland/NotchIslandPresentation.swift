import SwiftUI

@MainActor
final class NotchIslandPresentation: ObservableObject {
    enum Mode: Equatable, Sendable {
        case compact
        case peek
        case expanded
    }

    struct ExpandedTabLayout: Equatable, Sendable {
        let tabID: String
        let bodyWidth: CGFloat
        let bodyHeight: CGFloat
    }

    @Published private(set) var mode: Mode = .compact
    @Published private(set) var geometry: NotchScreenGeometry
    @Published private(set) var channelCount = 0
    @Published private(set) var expandedTabID: String = AudioMixerPlugin.pluginID
    @Published private(set) var isMorphing = false
    @Published private(set) var targetContentSize: CGSize?

    var onModeChange: ((Mode) -> Void)?
    var onExpandedTabLayoutChange: (() -> Void)?
    var expandedTabLayoutProvider: (@MainActor () -> ExpandedTabLayout)?

    private var delayedCollapse: Task<Void, Never>?
    private var expandedLayoutChannelCount: Int?
    private var frozenExpandedTabSize: CGSize?

    init(geometry: NotchScreenGeometry) {
        self.geometry = geometry
    }

    /// Maximum layout envelope used by geometry regression tests.
    ///
    /// The real window follows `visibleSize`; this envelope is never installed
    /// as a transparent click-through canvas.
    var windowSize: CGSize {
        let topFlareWidth = NotchIslandShape.topCurl * 2
        let maximumWidth = max(
            PluginPanelLayoutSpec.wideWidth,
            PluginPanelLayoutSpec.compactWidth,
            geometry.notchWidth + 188,
            geometry.notchWidth + 136
        )
        return CGSize(
            width: maximumWidth + topFlareWidth,
            height: geometry.notchHeight + 660
        )
    }

    var visibleSize: CGSize {
        size(for: mode)
    }

    func size(for mode: Mode) -> CGSize {
        let topFlareWidth = NotchIslandShape.topCurl * 2

        switch mode {
        case .compact:
            if geometry.hasPhysicalNotch {
                return CGSize(
                    width: geometry.notchWidth + 136 + topFlareWidth,
                    height: geometry.notchHeight
                )
            }
            return CGSize(
                width: 248 + topFlareWidth,
                height: max(geometry.notchHeight, 28)
            )
        case .peek:
            return CGSize(
                width: max(geometry.notchWidth + 188, 356) + topFlareWidth,
                height: geometry.notchHeight + 62
            )
        case .expanded:
            // Freeze the expanded window envelope for the complete
            // presentation on any single tab. Audio discovery or plugin polling
            // can add or remove rows while a native Slider or NSMenu is
            // tracking; resizing the AppKit windows underneath that pointer
            // sequence can cancel the drag or move controls away from mouse-down.
            if let frozenExpandedTabSize,
               expandedTabID != AudioMixerPlugin.pluginID {
                return CGSize(
                    width: frozenExpandedTabSize.width + topFlareWidth,
                    height: geometry.notchHeight + frozenExpandedTabSize.height
                )
            }
            let layoutChannelCount =
                expandedLayoutChannelCount ?? channelCount
            let bodyHeight = AudioMixerPlugin.notchBodyHeight(
                channelCount: layoutChannelCount
            )
            return CGSize(
                width: PluginPanelLayoutSpec.compactWidth + topFlareWidth,
                height: geometry.notchHeight + bodyHeight
            )
        }
    }

    func updateGeometry(_ geometry: NotchScreenGeometry) {
        guard self.geometry != geometry else { return }
        self.geometry = geometry
    }

    func updateChannelCount(_ count: Int) {
        let normalizedCount = max(0, count)
        guard normalizedCount != channelCount else { return }
        channelCount = normalizedCount
    }

    func hoverChanged(_ isInside: Bool) {
        delayedCollapse?.cancel()
        delayedCollapse = nil

        if isInside {
            guard mode == .compact else { return }
            setMode(.peek)
            return
        }

        guard mode == .peek else { return }
        delayedCollapse = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, self.mode == .peek else { return }
            self.setMode(.compact)
        }
    }

    func expand() {
        delayedCollapse?.cancel()
        delayedCollapse = nil
        guard mode != .expanded else { return }
        captureExpandedLayout()
        setMode(.expanded)
    }

    func selectExpandedTab(
        tabID: String,
        preferredWidth: CGFloat,
        preferredHeight: CGFloat
    ) {
        let normalizedWidth = Self.normalizedExpandedWidth(preferredWidth)
        let normalizedHeight = Self.normalizedExpandedBodyHeight(preferredHeight)
        let tabChanged = expandedTabID != tabID
        expandedTabID = tabID

        guard mode == .expanded else {
            frozenExpandedTabSize = tabID == AudioMixerPlugin.pluginID
                ? nil
                : CGSize(width: normalizedWidth, height: normalizedHeight)
            return
        }

        guard tabChanged else { return }

        if tabID == AudioMixerPlugin.pluginID {
            expandedLayoutChannelCount = channelCount
            frozenExpandedTabSize = nil
        } else {
            frozenExpandedTabSize = CGSize(
                width: normalizedWidth,
                height: normalizedHeight
            )
        }
        onExpandedTabLayoutChange?()
    }

    func collapse() {
        delayedCollapse?.cancel()
        delayedCollapse = nil
        guard mode != .compact else { return }
        setMode(.compact)
        expandedLayoutChannelCount = nil
        if expandedTabID == AudioMixerPlugin.pluginID {
            frozenExpandedTabSize = nil
        }
    }

    private func captureExpandedLayout() {
        expandedLayoutChannelCount = channelCount
        guard let layout = expandedTabLayoutProvider?() else {
            if expandedTabID == AudioMixerPlugin.pluginID {
                frozenExpandedTabSize = nil
            }
            return
        }
        expandedTabID = layout.tabID
        if layout.tabID == AudioMixerPlugin.pluginID {
            frozenExpandedTabSize = nil
        } else {
            frozenExpandedTabSize = CGSize(
                width: Self.normalizedExpandedWidth(layout.bodyWidth),
                height: Self.normalizedExpandedBodyHeight(layout.bodyHeight)
            )
        }
    }

    private static func normalizedExpandedWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return PluginPanelLayoutSpec.compactWidth }
        if width >= (PluginPanelLayoutSpec.compactWidth + PluginPanelLayoutSpec.wideWidth) / 2 {
            return PluginPanelLayoutSpec.wideWidth
        }
        return PluginPanelLayoutSpec.compactWidth
    }

    private static func normalizedExpandedBodyHeight(_ height: CGFloat) -> CGFloat {
        guard height.isFinite else { return 340 }
        return min(max(ceil(height), 240), 660)
    }

    func beginMorph(targetContentSize: CGSize) {
        let sanitized = CGSize(
            width: targetContentSize.width.isFinite ? max(targetContentSize.width, 0) : 0,
            height: targetContentSize.height.isFinite ? max(targetContentSize.height, 0) : 0
        )
        if self.targetContentSize != sanitized {
            self.targetContentSize = sanitized
        }
        if !isMorphing {
            isMorphing = true
        }
    }

    func endMorph() {
        if targetContentSize != nil {
            targetContentSize = nil
        }
        if isMorphing {
            isMorphing = false
        }
    }

    private func setMode(_ newMode: Mode) {
        guard mode != newMode else { return }
        mode = newMode
        onModeChange?(newMode)
    }
}
