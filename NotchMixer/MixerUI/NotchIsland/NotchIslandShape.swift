import SwiftUI

/// A notch silhouette whose top edge flares outward before joining the body.
///
/// The hardware notch does not meet its vertical sides with ordinary convex
/// card corners. Its top edge extends slightly beyond the body, then eases
/// inward through a tangent-continuous shoulder. The view's width includes
/// `topCurl` on each side so this flare never reduces the usable body width.
struct NotchIslandShape: InsettableShape {
    static let topCurl: CGFloat = 7

    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: inset, dy: inset)
        guard bounds.width > 0, bounds.height > 0 else { return Path() }

        let topCurl = min(Self.topCurl, bounds.width / 4, bounds.height / 2)
        let leftBodyEdge = bounds.minX + topCurl
        let rightBodyEdge = bounds.maxX - topCurl
        let bottomCornerRadius = Self.bottomCornerRadius(in: bounds)
        let bodyRect = CGRect(
            x: leftBodyEdge,
            y: bounds.minY,
            width: rightBodyEdge - leftBodyEdge,
            height: bounds.height
        )
        let bodyCorners = RectangleCornerRadii(
            topLeading: 0,
            bottomLeading: bottomCornerRadius,
            bottomTrailing: bottomCornerRadius,
            topTrailing: 0
        )

        // Let SwiftUI generate Apple's native continuous bottom corners. Each
        // corner uses a multi-segment curvature ramp instead of a circular arc.
        var path = UnevenRoundedRectangle(
            cornerRadii: bodyCorners,
            style: .continuous
        )
        .path(in: bodyRect)

        // Add the hardware-style top flare as an overlapping cap. Keeping it
        // separate preserves the native continuous-corner path at the bottom.
        var topFlare = Path()
        topFlare.move(to: CGPoint(x: bounds.minX, y: bounds.minY))
        topFlare.addLine(to: CGPoint(x: bounds.maxX, y: bounds.minY))
        topFlare.addQuadCurve(
            to: CGPoint(x: rightBodyEdge, y: bounds.minY + topCurl),
            control: CGPoint(x: rightBodyEdge, y: bounds.minY)
        )
        topFlare.addLine(to: CGPoint(x: leftBodyEdge, y: bounds.minY + topCurl))
        topFlare.addQuadCurve(
            to: CGPoint(x: bounds.minX, y: bounds.minY),
            control: CGPoint(x: leftBodyEdge, y: bounds.minY)
        )
        topFlare.closeSubpath()
        path.addPath(topFlare)
        return path
    }

    func inset(by amount: CGFloat) -> NotchIslandShape {
        var shape = self
        shape.inset += amount
        return shape
    }

    static func hostingHorizontalInset(for size: CGSize) -> CGFloat {
        let bounds = CGRect(origin: .zero, size: size)
        let desired = topCurl + bottomCornerRadius(in: bounds) + 1
        return min(desired, max((size.width - 1) / 2, 0))
    }

    private static func bottomCornerRadius(in bounds: CGRect) -> CGFloat {
        let bodyWidth = max(bounds.width - topCurl * 2, 0)
        // The collapsed bar mimics the hardware notch's own ~8 pt bottom
        // corners (measured via NSScreen on real hardware). The tall expanded
        // panel reads as a surface, not a notch replica, so it gets a larger
        // panel-style radius in line with other notch panels.
        let cap: CGFloat = bounds.height > 60 ? 20 : 8
        return min(cap, bounds.height / 3, bodyWidth / 2)
    }
}

enum NotchIslandHitRegion {
    static func contains(_ point: CGPoint, size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let rect = CGRect(origin: .zero, size: size)
        guard rect.contains(point) else { return false }
        return NotchIslandShape().path(in: rect).contains(point)
    }

    /// Tests a top-left-origin point against a top-centred island inside a
    /// larger transparent window.
    static func contains(
        _ point: CGPoint,
        containerSize: CGSize,
        surfaceSize: CGSize
    ) -> Bool {
        guard containerSize.width > 0, containerSize.height > 0,
              surfaceSize.width > 0, surfaceSize.height > 0,
              surfaceSize.width <= containerSize.width,
              surfaceSize.height <= containerSize.height else {
            return false
        }

        let surfaceOrigin = CGPoint(
            x: (containerSize.width - surfaceSize.width) / 2,
            y: 0
        )
        return contains(
            CGPoint(
                x: point.x - surfaceOrigin.x,
                y: point.y - surfaceOrigin.y
            ),
            size: surfaceSize
        )
    }
}
