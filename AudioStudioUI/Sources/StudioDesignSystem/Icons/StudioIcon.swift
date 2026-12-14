import SwiftUI

public enum StudioIconName: String, CaseIterable, Sendable {
    case plus, search, queue, settings, close, chev, down, check
    case download, upload, audio, play, pause, undo, redo, panel
    case sliders, folder, info, warning, more, mic, lock, refresh
    case file, headphones, trash, eye, arrow
}

public struct StudioIcon: View {
    public let name: StudioIconName
    public let size: CGFloat
    public let color: Color

    public init(_ name: StudioIconName, size: CGFloat = 18, color: Color = StudioColors.muted) {
        self.name = name
        self.size = size
        self.color = color
    }

    public var body: some View {
        StudioVectorIconShape(name: name)
            .stroke(
                color,
                style: StrokeStyle(
                    lineWidth: max(1.0, 1.65 * size / 24.0),
                    lineCap: .round,
                    lineJoin: .round
                )
            )
            .frame(width: size, height: size)
    }
}

private struct StudioVectorIconShape: Shape {
    let name: StudioIconName

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24.0
        let sy = rect.height / 24.0
        var p = Path()

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        func move(_ x: CGFloat, _ y: CGFloat) { p.move(to: pt(x, y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: pt(x, y)) }
        func seg(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            move(x1, y1); line(x2, y2)
        }
        func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
            p.addEllipse(in: CGRect(x: rect.minX + (cx - r) * sx, y: rect.minY + (cy - r) * sy, width: 2 * r * sx, height: 2 * r * sy))
        }
        func addRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            p.addRect(CGRect(x: rect.minX + x * sx, y: rect.minY + y * sy, width: w * sx, height: h * sy))
        }

        switch name {
        case .plus:
            seg(12, 5, 12, 19)
            seg(5, 12, 19, 12)
        case .search:
            circle(10, 10, 7)
            seg(15, 15, 20, 20)
        case .queue:
            seg(4, 6, 20, 6)
            seg(4, 12, 20, 12)
            seg(4, 18, 14, 18)
        case .settings:
            circle(12, 12, 4)
            seg(12, 2, 12, 5); seg(12, 19, 12, 22)
            seg(2, 12, 5, 12); seg(19, 12, 22, 12)
            seg(5, 5, 7, 7); seg(17, 17, 19, 19)
            seg(5, 19, 7, 17); seg(17, 7, 19, 5)
        case .close:
            seg(6, 6, 18, 18)
            seg(18, 6, 6, 18)
        case .chev:
            move(9, 6); line(15, 12); line(9, 18)
        case .down:
            move(6, 9); line(12, 15); line(18, 9)
        case .check:
            move(5, 12); line(9, 16); line(19, 6)
        case .download:
            seg(12, 3, 12, 15)
            move(7, 10); line(12, 15); line(17, 10)
            move(4, 16); line(4, 20); line(20, 20); line(20, 16)
        case .upload:
            seg(12, 16, 12, 4)
            move(7, 9); line(12, 4); line(17, 9)
            move(4, 16); line(4, 20); line(20, 20); line(20, 16)
        case .audio:
            seg(3, 10, 3, 14)
            seg(7, 6, 7, 18)
            seg(12, 3, 12, 21)
            seg(17, 7, 17, 17)
            seg(21, 10, 21, 14)
        case .play:
            move(8, 5); line(20, 12); line(8, 19); p.closeSubpath()
        case .pause:
            seg(9, 5, 9, 19)
            seg(15, 5, 15, 19)
        case .undo:
            move(9, 5); line(4, 10); line(9, 15)
            move(4, 10); line(14, 10)
            p.addArc(center: pt(14, 15), radius: 5 * sx, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        case .redo:
            move(15, 5); line(20, 10); line(15, 15)
            move(20, 10); line(10, 10)
            p.addArc(center: pt(10, 15), radius: 5 * sx, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
        case .panel:
            addRect(3, 4, 18, 16)
            seg(9, 4, 9, 20)
        case .sliders:
            seg(4, 6, 20, 6); seg(4, 12, 20, 12); seg(4, 18, 20, 18)
            seg(8, 3, 8, 9); seg(15, 9, 15, 15); seg(10, 15, 10, 21)
        case .folder:
            move(3, 6); line(10, 6); line(12, 9); line(21, 9); line(21, 20); line(3, 20); p.closeSubpath()
        case .info:
            seg(12, 11, 12, 18)
            seg(12, 7, 12.01, 7)
            circle(12, 12, 10)
        case .warning:
            move(12, 3); line(22, 21); line(2, 21); p.closeSubpath()
            seg(12, 9, 12, 14)
            seg(12, 17, 12.01, 17)
        case .more:
            seg(5, 12, 5.01, 12)
            seg(12, 12, 12.01, 12)
            seg(19, 12, 19.01, 12)
        case .mic:
            p.addRoundedRect(in: CGRect(x: rect.minX + 9 * sx, y: rect.minY + 2 * sy, width: 6 * sx, height: 13 * sy), cornerSize: CGSize(width: 3 * sx, height: 3 * sy))
            p.addArc(center: pt(12, 12), radius: 7 * sx, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            seg(12, 19, 12, 22)
        case .lock:
            addRect(6, 10, 12, 11)
            move(8, 10); line(8, 7)
            p.addArc(center: pt(12, 7), radius: 4 * sx, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            line(16, 10)
        case .refresh:
            p.addArc(center: pt(12, 12), radius: 8 * sx, startAngle: .degrees(-30), endAngle: .degrees(30), clockwise: true)
            move(20, 3); line(20, 8); line(15, 8)
        case .file:
            move(5, 3); line(14, 3); line(19, 8); line(19, 21); line(5, 21); p.closeSubpath()
            move(14, 3); line(14, 9); line(19, 9)
        case .headphones:
            p.addArc(center: pt(12, 12), radius: 9 * sx, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            seg(3, 12, 3, 14); seg(21, 12, 21, 14)
            addRect(3, 13, 5, 7)
            addRect(16, 13, 5, 7)
        case .trash:
            seg(4, 6, 20, 6)
            move(9, 6); line(9, 3); line(15, 3); line(15, 6)
            move(6, 6); line(7, 21); line(17, 21); line(18, 6)
        case .eye:
            move(2, 12)
            p.addQuadCurve(to: pt(22, 12), control: pt(12, 2))
            p.addQuadCurve(to: pt(2, 12), control: pt(12, 22))
            circle(12, 12, 3)
        case .arrow:
            seg(4, 12, 19, 12)
            move(13, 6); line(19, 12); line(13, 18)
        }
        return p
    }
}
