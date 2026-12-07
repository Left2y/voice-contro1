import SwiftUI

/// A notch silhouette whose top edge flares outward before joining the body.
///
/// The hardware notch does not meet its vertical sides with ordinary convex
/// card corners. Its top edge extends slightly beyond the body, then eases
/// inward through a tangent-continuous shoulder. The view's width includes
/// `topCurl` on each side so this flare never reduces the usable body width.
struct NotchIslandShape: InsettableShape {
    static let topCurl: CGFloat = 7
    private static let continuousExtent: CGFloat = 1.5286649465560913
    private static let continuousC1: CGFloat = 1.0884900093078613
    private static let continuousC2: CGFloat = 0.8684070110321045
    private static let continuousP1Short: CGFloat = 0.07491140067577362
    private static let continuousP1Long: CGFloat = 0.6314939856529236
    private static let continuousMidShort: CGFloat = 0.16906000673770905
    private static let continuousMidLong: CGFloat = 0.3728240132331848

    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: inset, dy: inset)
        guard bounds.width > 0, bounds.height > 0 else { return Path() }

        let topCurl = min(Self.topCurl, bounds.width / 4, bounds.height / 2)
        let leftBodyEdge = bounds.minX + topCurl
        let rightBodyEdge = bounds.maxX - topCurl
        let bodyWidth = max(rightBodyEdge - leftBodyEdge, 0)
        let r = Self.bottomCornerRadius(in: bounds)
        let maxSquircleR = min(
            bodyWidth / (2 * Self.continuousExtent),
            max(bounds.height - topCurl, 0) / Self.continuousExtent
        )
        let sr = min(r, max(maxSquircleR, 0))

        // Trace one continuous closed contour across the outward top bezel flare,
        // vertical sides, and G2-continuous squircle bottom corners with no internal seams.
        var path = Path()
        path.move(to: CGPoint(x: bounds.minX, y: bounds.minY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.minY))
        path.addQuadCurve(
            to: CGPoint(x: rightBodyEdge, y: bounds.minY + topCurl),
            control: CGPoint(x: rightBodyEdge, y: bounds.minY)
        )
        if sr > 0.5 {
            let extent = sr * Self.continuousExtent
            path.addLine(to: CGPoint(x: rightBodyEdge, y: bounds.maxY - extent))
            Self.appendContinuousCorner(
                to: &path,
                corner: CGPoint(x: rightBodyEdge, y: bounds.maxY),
                incoming: CGVector(dx: 0, dy: -1),
                outgoing: CGVector(dx: -1, dy: 0),
                radius: sr
            )
            path.addLine(to: CGPoint(x: leftBodyEdge + extent, y: bounds.maxY))
            Self.appendContinuousCorner(
                to: &path,
                corner: CGPoint(x: leftBodyEdge, y: bounds.maxY),
                incoming: CGVector(dx: 1, dy: 0),
                outgoing: CGVector(dx: 0, dy: -1),
                radius: sr
            )
        } else {
            path.addLine(to: CGPoint(x: rightBodyEdge, y: bounds.maxY))
            path.addLine(to: CGPoint(x: leftBodyEdge, y: bounds.maxY))
        }
        path.addLine(to: CGPoint(x: leftBodyEdge, y: bounds.minY + topCurl))
        path.addQuadCurve(
            to: CGPoint(x: bounds.minX, y: bounds.minY),
            control: CGPoint(x: leftBodyEdge, y: bounds.minY)
        )
        path.closeSubpath()
        return path
    }

    private static func appendContinuousCorner(
        to path: inout Path,
        corner: CGPoint,
        incoming: CGVector,
        outgoing: CGVector,
        radius: CGFloat
    ) {
        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            CGPoint(
                x: corner.x + (incoming.dx * v + outgoing.dx * u) * radius,
                y: corner.y + (incoming.dy * v + outgoing.dy * u) * radius
            )
        }
        path.addCurve(
            to: pt(continuousP1Short, continuousP1Long),
            control1: pt(0, continuousC1),
            control2: pt(0, continuousC2)
        )
        path.addCurve(
            to: pt(continuousP1Long, continuousP1Short),
            control1: pt(continuousMidShort, continuousMidLong),
            control2: pt(continuousMidLong, continuousMidShort)
        )
        path.addCurve(
            to: pt(continuousExtent, 0),
            control1: pt(continuousC2, 0),
            control2: pt(continuousC1, 0)
        )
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

    static func bottomCornerRadius(in bounds: CGRect) -> CGFloat {
        let bodyWidth = max(bounds.width - topCurl * 2, 0)
        let t = min(max((bounds.height - 36) / 58, 0), 1)
        let smoothT = t * t * (3 - 2 * t)
        let cap = 8 + (22 - 8) * smoothT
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
