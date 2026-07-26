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

    private var delayedCollapse: Task<Void, Never>?

    init(geometry: NotchScreenGeometry) {
        self.geometry = geometry
    }

    /// A stable transparent canvas for every island state.
    ///
    /// Resizing an NSWindow is paced by AppKit's window server while the
    /// SwiftUI tree is paced by the display link. Keeping the window fixed
    /// lets the silhouette and its contents share one display-synchronised
    /// spring instead of visibly chasing one another.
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
            let bodyHeight: CGFloat
            if channelCount == 0 {
                bodyHeight = 292
            } else {
                bodyHeight = min(660, 132 + CGFloat(channelCount) * 75)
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
        channelCount = max(0, count)
    }

    func hoverChanged(_ isInside: Bool) {
        delayedCollapse?.cancel()
        delayedCollapse = nil

        if isInside {
            guard mode == .compact else { return }
            mode = .peek
            return
        }

        guard mode == .peek else { return }
        delayedCollapse = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, self.mode == .peek else { return }
            self.mode = .compact
        }
    }

    func expand() {
        delayedCollapse?.cancel()
        delayedCollapse = nil
        mode = .expanded
    }

    func collapse() {
        delayedCollapse?.cancel()
        delayedCollapse = nil
        mode = .compact
    }
}
