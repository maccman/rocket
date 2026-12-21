import SwiftUI

/// Rounds the text bounds and turns the final corner into a short, curved tail.
struct BubbleShape: Shape {
    static let padding = EdgeInsets(top: 7, leading: 13, bottom: 7, trailing: 13)

    let mine: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        let r = min(18, rect.height / 2, rect.width / 2)
        guard tail else { return Path(roundedRect: rect, cornerRadius: r, style: .circular) }
        let left = rect.minX
        let right = rect.maxX
        let top = rect.minY
        let bottom = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: left + r, y: top))
        path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom), radius: r)
        path.addLine(to: CGPoint(x: right, y: bottom - r))
        path.addCurve(
            to: CGPoint(x: right + 6, y: bottom),
            control1: CGPoint(x: right, y: bottom - 8), control2: CGPoint(x: right, y: bottom - 4))
        path.addCurve(
            to: CGPoint(x: right - 6, y: bottom - 3.7),
            control1: CGPoint(x: right + 1, y: bottom), control2: CGPoint(x: right - 3, y: bottom - 1))
        path.addQuadCurve(to: CGPoint(x: right - r, y: bottom), control: CGPoint(x: right - 10, y: bottom))
        path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: top), radius: r)
        path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: right, y: top), radius: r)
        path.closeSubpath()
        return mine ? path : path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * rect.midX, ty: 0))
    }
}

extension Color {
    static func outgoingBubble(_ contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? .paired(0x004faf, 0x0054bb) : .paired(0x0872e6, 0x0971e1)
    }
}
