import SwiftUI

struct QuickSwitchesCompactLeadingView: View {
    @ObservedObject var store: QuickSwitchesStore

    var body: some View {
        let symbol = store.keepAwake.isActive ? "cup.and.saucer.fill" : (store.microphoneMute.isMuted ? "mic.slash.fill" : "switch.2")
        let tint: Color = store.keepAwake.isActive ? PluginPalette.mint : (store.microphoneMute.isMuted ? .orange : .white.opacity(0.68))
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint).contentTransition(.symbolEffect(.replace))
            Text("快捷").font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.68)).lineLimit(1).fixedSize()
        }
        .allowsHitTesting(false)
    }
}

struct QuickSwitchesCompactTrailingView: View {
    @ObservedObject var store: QuickSwitchesStore

    var body: some View {
        let count = store.activeSwitchCount
        let text = store.keepAwake.isActive ? "防休眠" : (store.microphoneMute.isMuted ? "麦静音" : (count > 0 ? "\(count) 开启" : "待命"))
        let tint: Color = store.keepAwake.isActive ? PluginPalette.mint : (store.microphoneMute.isMuted ? .orange : .white.opacity(count > 0 ? 0.86 : 0.52))
        Text(text).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(tint).lineLimit(1).fixedSize().contentTransition(.numericText()).allowsHitTesting(false)
    }
}

struct QuickSwitchesCompactPeekView: View {
    @ObservedObject var store: QuickSwitchesStore

    var body: some View {
        var parts: [String] = []
        if store.keepAwake.isActive { parts.append("防休眠已开启") }
        if store.microphoneMute.isMuted { parts.append("麦克风已静音") }
        if parts.isEmpty, store.trackpadRatchet.isEnabled { parts.append("棘轮触感已开启") }
        let headline = parts.isEmpty ? "快捷系统开关" : parts.joined(separator: " · ")
        let subtitle = "\(store.isDarkModeEnabled ? "深色模式" : "浅色模式") · \(store.isDesktopIconsVisible ? "桌面显示" : "桌面隐藏")"

        return HStack(spacing: 10) {
            Image(systemName: "switch.2").font(.system(size: 13, weight: .semibold)).foregroundStyle(PluginPalette.mint)
                .frame(width: 26, height: 26).background(PluginPalette.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(.white).lineLimit(1)
                Text(subtitle).font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.48)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.4))
        }
    }
}
