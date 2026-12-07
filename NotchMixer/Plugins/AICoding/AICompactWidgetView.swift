import SwiftUI

struct AICompactLeadingView: View {
    @ObservedObject var store: AICodingStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rings = store.compactQuotaRings
        let shouldPulse = store.hasWaitingApproval && store.isVisible && !store.isSuspended && !reduceMotion

        HStack(spacing: 4) {
            AIConcentricQuotaRingsCanvas(rings: rings)
                .frame(width: 18, height: 18)
                .allowsHitTesting(false)

            if store.hasWaitingApproval {
                if shouldPulse {
                    PulsingApprovalDot()
                } else {
                    Circle()
                        .fill(PluginPalette.amber)
                        .frame(width: 5.5, height: 5.5)
                        .allowsHitTesting(false)
                }
            }

            Text(store.hasWaitingApproval ? "AI" : "今日")
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.66))
                .lineLimit(1)
                .fixedSize()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(rings: rings))
    }

    private func accessibilitySummary(rings: [AIQuotaWindow]) -> String {
        let base = rings.first.map { "AI 配额 \($0.label) \($0.usedPercentageText)" } ?? "AI 配额未连接"
        return store.hasWaitingApproval ? "\(base)，有会话等待确认" : base
    }
}

private struct PulsingApprovalDot: View {
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(PluginPalette.amber)
            .frame(width: 5.5, height: 5.5)
            .opacity(dimmed ? 0.36 : 1.0)
            .scaleEffect(dimmed ? 0.88 : 1.08)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}

struct AICompactWidgetView: View {
    @ObservedObject var store: AICodingStore

    var body: some View {
        let costText = TokenPricingCatalog.formatCompactUSD(store.todayEstimatedCostUSD)
        Text(costText)
            .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(store.todayEstimatedCostUSD != nil ? (store.hasWaitingApproval ? PluginPalette.amber : PluginPalette.mint) : Color.white.opacity(0.55))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .fixedSize()
            .contentTransition(.numericText())
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("今日 AI Token 费用 \(costText)")
    }
}

struct AICompactPeekView: View {
    @ObservedObject var store: AICodingStore

    var body: some View {
        HStack(spacing: 10) {
            AIConcentricQuotaRingsCanvas(rings: store.compactQuotaRings)
                .frame(width: 24, height: 24)
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("今日 Token 费用")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(TokenPricingCatalog.formatCompactUSD(store.todayEstimatedCostUSD))
                        .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(PluginPalette.mint)
                        .contentTransition(.numericText())
                }
                .lineLimit(1)

                Text("\(store.activeSessionCount) 活跃会话 · 今日 \(AITokenBreakdown.formatCompactCount(store.todayTokens.totalTokens)) tokens")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }

            Spacer(minLength: 4)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}

struct AIConcentricQuotaRingsCanvas: View {
    let rings: [AIQuotaWindow]

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
            let side = min(size.width, size.height)
            guard side > 4 else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let palette = [PluginPalette.mint, PluginPalette.sky, Color(red: 0.66, green: 0.52, blue: 0.96)]

            if rings.isEmpty {
                let lw: CGFloat = 2.0
                context.stroke(Path(ellipseIn: CGRect(x: lw / 2, y: lw / 2, width: side - lw, height: side - lw).offsetBy(dx: (size.width - side) / 2, dy: (size.height - side) / 2)), with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: lw, lineCap: .round))
                return
            }

            let visible = Array(rings.prefix(3))
            let lw: CGFloat = visible.count == 3 ? 1.8 : 2.1
            let gap: CGFloat = visible.count == 3 ? 1.4 : 1.8

            for (i, w) in visible.enumerated() {
                let radius = (side / 2) - (lw / 2 + CGFloat(i) * (lw + gap))
                guard radius > 1.2 else { break }
                var track = Path()
                track.addArc(center: center, radius: radius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
                context.stroke(track, with: .color(.white.opacity(0.14)), style: StrokeStyle(lineWidth: lw, lineCap: .round))

                guard let used = w.effectiveUsedFraction, used > 0 else { continue }
                let clamped = min(max(used, 0), 1)
                let ringColor = clamped >= 0.90 ? PluginPalette.coral : (clamped >= 0.70 ? PluginPalette.amber : palette[i % palette.count])
                var arc = Path()
                arc.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * clamped), clockwise: false)
                context.stroke(arc, with: .color(ringColor), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
