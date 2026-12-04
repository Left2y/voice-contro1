import AppKit
import SwiftUI

final class NotchIslandHostingView: MixerSurfaceHostingView<NotchIslandView> {
    @MainActor init(
        rootView: NotchIslandView,
        presentation _: NotchIslandPresentation
    ) {
        super.init(rootView: rootView)
    }

    @MainActor required dynamic init(rootView: NotchIslandView) {
        fatalError("Use init(rootView:presentation:)")
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
