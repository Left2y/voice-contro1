import SwiftUI

struct NotchIslandShape: Shape {
    func path(in rect: CGRect) -> Path {
        let shoulder: CGFloat = min(14, rect.width / 8)
        let bottomRadius: CGFloat = min(26, rect.height / 3)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + shoulder, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - shoulder, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + shoulder),
            control1: CGPoint(x: rect.maxX - 5, y: rect.minY),
            control2: CGPoint(x: rect.maxX, y: rect.minY + 5)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRadius))
        path.addCurve(
            to: CGPoint(x: rect.maxX - bottomRadius, y: rect.maxY),
            control1: CGPoint(x: rect.maxX, y: rect.maxY - 8),
            control2: CGPoint(x: rect.maxX - 8, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + bottomRadius, y: rect.maxY))
        path.addCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - bottomRadius),
            control1: CGPoint(x: rect.minX + 8, y: rect.maxY),
            control2: CGPoint(x: rect.minX, y: rect.maxY - 8)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + shoulder))
        path.addCurve(
            to: CGPoint(x: rect.minX + shoulder, y: rect.minY),
            control1: CGPoint(x: rect.minX, y: rect.minY + 5),
            control2: CGPoint(x: rect.minX + 5, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

enum NotchIslandHitRegion {
    static func contains(_ point: CGPoint, size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let rect = CGRect(origin: .zero, size: size)
        guard rect.contains(point) else { return false }
        return NotchIslandShape().path(in: rect).contains(point)
    }
}
