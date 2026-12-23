import SwiftUI

/// В виджетах iPhone и Mac предварительная занятость узнаваема и без цвета.
struct EventStripe: View {
    let color: Color
    let tentative: Bool

    var body: some View {
        Capsule()
            .fill(color)
            .mask {
                if tentative { DiagonalBands() }
                else { Rectangle() }
            }
            .frame(width: tentative ? 5 : 3)
            .padding(.vertical, 3)
            .padding(.leading, 3)
            .accessibilityHidden(true)
    }
}

private struct DiagonalBands: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for y in stride(from: CGFloat(0), through: rect.height + rect.width, by: 6) {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: rect.width, y: y - rect.width))
        }
        return path.strokedPath(StrokeStyle(lineWidth: 2.5))
    }
}
