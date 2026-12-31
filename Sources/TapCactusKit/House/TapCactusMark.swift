#if os(iOS)
import SwiftUI

/// The two-color TapCactus mark. It stays crisp at text and display sizes.
public struct TapCactusMark: View {
    public init() {}
    public var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 48, y: size.height / 52)
            let green = Color(red: 25/255, green: 149/255, blue: 100/255)
            var p = Path()
            p.move(to: CGPoint(x: 17, y: 51))
            p.addLine(to: .init(x: 17, y: 32))
            p.addLine(to: .init(x: 8, y: 32))
            p.addQuadCurve(to: .init(x: 0, y: 24), control: .init(x: 0, y: 32))
            p.addLine(to: .init(x: 0, y: 15))
            p.addArc(center: .init(x: 4.9, y: 15), radius: 4.9, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            p.addLine(to: .init(x: 9.8, y: 20))
            p.addQuadCurve(to: .init(x: 12.8, y: 23), control: .init(x: 9.8, y: 23))
            p.addLine(to: .init(x: 17, y: 23))
            p.addLine(to: .init(x: 17, y: 7))
            p.addArc(center: .init(x: 23.9, y: 7), radius: 6.9, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            p.addLine(to: .init(x: 30.8, y: 29))
            p.addLine(to: .init(x: 35.2, y: 29))
            p.addQuadCurve(to: .init(x: 38.2, y: 26), control: .init(x: 38.2, y: 29))
            p.addLine(to: .init(x: 38.2, y: 21))
            p.addArc(center: .init(x: 43.1, y: 21), radius: 4.9, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            p.addLine(to: .init(x: 48, y: 30))
            p.addQuadCurve(to: .init(x: 40, y: 38), control: .init(x: 48, y: 38))
            p.addLine(to: .init(x: 30.8, y: 38))
            p.addLine(to: .init(x: 30.8, y: 51))
            p.closeSubpath()
            context.fill(p, with: .color(green))
            context.stroke(Path { path in
                path.move(to: .init(x: 22, y: 10))
                path.addLine(to: .init(x: 22, y: 45))
            }, with: .color(Color(red: 130/255, green: 223/255, blue: 180/255)), style: .init(lineWidth: 2.4, lineCap: .round))
        }.aspectRatio(48/52, contentMode: .fit).accessibilityHidden(true)
    }
}
#endif
