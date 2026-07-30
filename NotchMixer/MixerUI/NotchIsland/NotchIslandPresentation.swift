import SwiftUI

@MainActor
final class NotchIslandPresentation: ObservableObject {
    enum Mode: Equatable, Sendable {
        case compact
        case peek
        case expanded
    }

    @Published private(set) var mode: Mode = .compact
    @Published private(set) var geometry: NotchScreenGeometry
    @Published private(set) var channelCount = 0

    var onModeChange: ((Mode) -> Void)?

    private var delayedCollapse: Task<Void, Never>?
    private var expandedLayoutChannelCount: Int?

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
            468,
            geometry.notchWidth + 188,
            geometry.notchWidth + 104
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
                    width: geometry.notchWidth + 104 + topFlareWidth,
                    height: geometry.notchHeight
                )
            }
            return CGSize(
                width: 216 + topFlareWidth,
                height: max(geometry.notchHeight, 28)
            )
        case .peek:
            return CGSize(
                width: max(geometry.notchWidth + 188, 356) + topFlareWidth,
                height: geometry.notchHeight + 62
            )
        case .expanded:
            // Freeze the expanded window envelope for the complete
            // presentation. Audio discovery can add or remove processes while
            // a native Slider or NSMenu is tracking; resizing the AppKit
            // windows underneath that pointer sequence can cancel the drag or
            // move the device picker away from its mouse-down.
            let layoutChannelCount =
                expandedLayoutChannelCount ?? channelCount
            let bodyHeight: CGFloat
            if layoutChannelCount == 0 {
                bodyHeight = 292
            } else {
                bodyHeight = min(
                    660,
                    132 + CGFloat(layoutChannelCount) * 75
                )
            }
            return CGSize(
                width: 468 + topFlareWidth,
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
        expandedLayoutChannelCount = channelCount
        setMode(.expanded)
    }

    func collapse() {
        delayedCollapse?.cancel()
        delayedCollapse = nil
        guard mode != .compact else { return }
        setMode(.compact)
        expandedLayoutChannelCount = nil
    }

    private func setMode(_ newMode: Mode) {
        guard mode != newMode else { return }
        mode = newMode
        onModeChange?(newMode)
    }
}
