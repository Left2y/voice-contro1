import AppKit

@MainActor
final class NotchIslandChromeNSView: MixerChromeSilhouetteNSView {
    init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect, style: .notch)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
