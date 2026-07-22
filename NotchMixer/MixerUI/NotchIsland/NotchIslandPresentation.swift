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

    var visibleSize: CGSize {
        switch mode {
        case .compact:
            if geometry.hasPhysicalNotch {
                return CGSize(width: geometry.notchWidth + 104, height: geometry.notchHeight)
            }
            return CGSize(width: 216, height: max(geometry.notchHeight, 28))
        case .peek:
            return CGSize(
                width: max(geometry.notchWidth + 188, 356),
                height: geometry.notchHeight + 62
            )
        case .expanded:
            let bodyHeight: CGFloat
            if channelCount == 0 {
                bodyHeight = 292
            } else {
                bodyHeight = min(454, 138 + CGFloat(channelCount) * 82)
            }
            return CGSize(width: 468, height: geometry.notchHeight + bodyHeight)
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
