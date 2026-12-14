import SwiftUI

public enum StudioGraphKind: String, Sendable, CaseIterable {
    case eq, dynamic, mask, spectrum
    case compress, gate, limit, saturation
    case pitch, automation, multiband, restoration, reverb, delay, timing, transient
    case stereo
}

public struct StudioGraphView: View {
    public let kind: StudioGraphKind

    public init(kind: StudioGraphKind) {
        self.kind = kind
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(StudioColors.bg)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(StudioColors.line, lineWidth: 1)
                )

            Canvas { context, size in
                let px: CGFloat = 54
                let py: CGFloat = 35
                let pw = max(20, size.width - 78)
                let ph = max(20, size.height - 78)

                switch kind {
                case .eq, .dynamic, .mask, .spectrum:
                    drawFrequencyGraph(context: context, size: size, px: px, py: py, pw: pw, ph: ph)
                case .compress, .gate, .limit, .saturation:
                    drawTransferGraph(context: context, size: size, px: px, py: py, pw: pw, ph: ph)
                case .pitch, .automation, .multiband, .restoration, .reverb, .delay, .timing, .transient:
                    drawTimeGraph(context: context, size: size, px: px, py: py, pw: pw, ph: ph)
                case .stereo:
                    drawStereoGraph(context: context, size: size, px: px, py: py, pw: pw, ph: ph)
                }
            }
        }
    }

    private func drawFrequencyGraph(context: GraphicsContext, size: CGSize, px: CGFloat, py: CGFloat, pw: CGFloat, ph: CGFloat) {
        let yLabels = ["12", "6", "0", "-6", "-12"]
        for (j, lbl) in yLabels.enumerated() {
            let yy = py + ph * CGFloat(j) / 4.0
            var hLine = Path()
            hLine.move(to: CGPoint(x: px, y: yy))
            hLine.addLine(to: CGPoint(x: px + pw, y: yy))
            context.stroke(hLine, with: .color(StudioColors.line), lineWidth: 1)
            context.draw(Text(lbl).font(.system(size: 11)).foregroundStyle(StudioColors.muted), at: CGPoint(x: px - 14, y: yy), anchor: .trailing)
        }

        let xLabels = ["20", "60", "200", "1k", "4k", "10k", "20k"]
        for (j, lbl) in xLabels.enumerated() {
            let xx = px + pw * CGFloat(j) / 6.0
            var vLine = Path()
            vLine.move(to: CGPoint(x: xx, y: py))
            vLine.addLine(to: CGPoint(x: xx, y: py + ph))
            context.stroke(vLine, with: .color(StudioColors.line), lineWidth: 1)
            context.draw(Text(lbl).font(.system(size: 11)).foregroundStyle(StudioColors.muted), at: CGPoint(x: xx, y: py + ph + 14), anchor: .center)
        }

        if kind == .mask || kind == .spectrum {
            let cols = [StudioColors.blue, StudioColors.faint]
            for k in 0..<2 {
                var path = Path()
                for i in 0...100 {
                    let z = CGFloat(i) / 100.0
                    let v = 0.45 + 0.17 * sin(Double(i) * 0.08 + Double(k) * 1.6) + 0.08 * cos(Double(i) * 0.27 + Double(k))
                    let pt = CGPoint(x: px + pw * z, y: py + ph * CGFloat(v))
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                context.stroke(path, with: .color(cols[k]), lineWidth: 2)
            }
        } else {
            var path = Path()
            for i in 0...100 {
                let z = Double(i) / 100.0
                let v = 0.5 + 0.43 * exp(-z * 25.0) + 0.12 * exp(-pow((z - 0.34) / 0.09, 2)) - 0.10 * exp(-pow((z - 0.68) / 0.12, 2))
                let pt = CGPoint(x: px + pw * CGFloat(z), y: py + ph * CGFloat(v))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            context.stroke(path, with: .color(Color(hex: 0x242424)), lineWidth: 2.5)
            for (zu, vu) in [(0.12, 0.52), (0.34, 0.62), (0.68, 0.40), (0.90, 0.50)] {
                let center = CGPoint(x: px + pw * CGFloat(zu), y: py + ph * CGFloat(vu))
                let rect = CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
                context.fill(Path(ellipseIn: rect), with: .color(StudioColors.bg))
                context.stroke(Path(ellipseIn: rect), with: .color(StudioColors.ink), lineWidth: 1.5)
            }
        }

        context.draw(Text("dB").font(.system(size: 11)).foregroundStyle(StudioColors.muted), at: CGPoint(x: 18, y: 18), anchor: .leading)
        context.draw(Text("Hz").font(.system(size: 11)).foregroundStyle(StudioColors.muted), at: CGPoint(x: size.width - 14, y: size.height - 12), anchor: .trailing)
    }

    private func drawTransferGraph(context: GraphicsContext, size: CGSize, px: CGFloat, py: CGFloat, pw: CGFloat, ph: CGFloat) {
        for j in 0..<5 {
            let xx = px + pw * CGFloat(j) / 4.0
            let yy = py + ph * CGFloat(j) / 4.0
            var v = Path(); v.move(to: CGPoint(x: xx, y: py)); v.addLine(to: CGPoint(x: xx, y: py + ph))
            var h = Path(); h.move(to: CGPoint(x: px, y: yy)); h.addLine(to: CGPoint(x: px + pw, y: yy))
            context.stroke(v, with: .color(StudioColors.line), lineWidth: 1)
            context.stroke(h, with: .color(StudioColors.line), lineWidth: 1)
            context.draw(Text("\(-60 + j * 15)").font(.system(size: 10)).foregroundStyle(StudioColors.muted), at: CGPoint(x: xx, y: py + ph + 14), anchor: .center)
            context.draw(Text("\(-j * 15)").font(.system(size: 10)).foregroundStyle(StudioColors.muted), at: CGPoint(x: px - 12, y: yy), anchor: .trailing)
        }

        var diag = Path()
        diag.move(to: CGPoint(x: px, y: py + ph))
        diag.addLine(to: CGPoint(x: px + pw, y: py))
        context.stroke(diag, with: .color(StudioColors.faint), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))

        var curve = Path()
        curve.move(to: CGPoint(x: px, y: py + ph))
        if kind == .saturation {
            curve.addCurve(
                to: CGPoint(x: px + pw, y: py + ph * 0.08),
                control1: CGPoint(x: px + pw * 0.4, y: py + ph * 0.8),
                control2: CGPoint(x: px + pw * 0.6, y: py + ph * 0.12)
            )
        } else if kind == .gate {
            curve.addLine(to: CGPoint(x: px + pw * 0.4, y: py + ph))
            curve.addLine(to: CGPoint(x: px + pw * 0.55, y: py + ph * 0.45))
            curve.addLine(to: CGPoint(x: px + pw, y: py))
        } else {
            curve.addLine(to: CGPoint(x: px + pw * 0.7, y: py + ph * 0.3))
            curve.addLine(to: CGPoint(x: px + pw, y: py + ph * (kind == .compress ? 0.2 : 0.28)))
        }
        context.stroke(curve, with: .color(Color(hex: 0x222222)), lineWidth: 2.5)
        context.draw(Text("Đầu ra (dB)").font(.system(size: 11)).foregroundStyle(StudioColors.muted), at: CGPoint(x: 16, y: 18), anchor: .leading)
        context.draw(Text("Đầu vào (dB)").font(.system(size: 11)).foregroundStyle(StudioColors.muted), at: CGPoint(x: size.width / 2, y: size.height - 12), anchor: .center)
    }

    private func drawTimeGraph(context: GraphicsContext, size: CGSize, px: CGFloat, py: CGFloat, pw: CGFloat, ph: CGFloat) {
        for j in 0..<5 {
            let yy = py + ph * CGFloat(j) / 4.0
            var h = Path(); h.move(to: CGPoint(x: px, y: yy)); h.addLine(to: CGPoint(x: px + pw, y: yy))
            context.stroke(h, with: .color(StudioColors.line), lineWidth: 1)

            let xx = px + pw * CGFloat(j) / 4.0
            var v = Path(); v.move(to: CGPoint(x: xx, y: py)); v.addLine(to: CGPoint(x: xx, y: py + ph))
            context.stroke(v, with: .color(StudioColors.line), lineWidth: 1)
            context.draw(Text("\(j * 2) s").font(.system(size: 11)).foregroundStyle(StudioColors.muted), at: CGPoint(x: xx, y: py + ph + 14), anchor: .center)
        }

        if kind == .pitch || kind == .automation {
            var path = Path()
            for i in 0...100 {
                let z = CGFloat(i) / 100.0
                let v = 0.65 - 0.12 * CGFloat(i / 25) + 0.025 * sin(CGFloat(i) * 0.9)
                let pt = CGPoint(x: px + pw * z, y: py + ph * v)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            context.stroke(path, with: .color(Color(hex: 0x222222)), lineWidth: 2.5)
            for i in 0..<5 {
                let cx = px + pw * CGFloat(i) / 4.0
                let cy = py + ph * (0.65 - 0.12 * CGFloat(min(i, 4)))
                let rect = CGRect(x: cx - 4, y: cy - 4, width: 8, height: 8)
                context.fill(Path(ellipseIn: rect), with: .color(StudioColors.bg))
                context.stroke(Path(ellipseIn: rect), with: .color(StudioColors.ink), lineWidth: 1.5)
            }
        } else if kind == .multiband {
            let bands = ["Low", "Low-mid", "High-mid", "High"]
            let fills = [Color(hex: 0xE9ECEF), Color(hex: 0xF0F0F0), Color(hex: 0xE5E9E7), Color(hex: 0xF1F1F1)]
            for i in 0..<4 {
                let rx = px + pw * CGFloat(i) / 4.0 + 2
                let rw = pw / 4.0 - 4
                let rect = CGRect(x: rx, y: py + 15, width: rw, height: ph - 30)
                context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(fills[i]))
                context.draw(Text(bands[i]).font(.system(size: 12, weight: .medium)).foregroundStyle(StudioColors.ink), at: CGPoint(x: rx + rw / 2, y: py + ph / 2), anchor: .center)
            }
        } else {
            drawInlineWave(context: context, rect: CGRect(x: px, y: py + 10, width: pw, height: ph * 0.35), seed: 8, color: StudioColors.faint)
            drawInlineWave(context: context, rect: CGRect(x: px, y: py + ph * 0.55, width: pw, height: ph * 0.32), seed: 8, color: Color(hex: 0x333333))
            context.draw(Text("Trước").font(.system(size: 10)).foregroundStyle(StudioColors.muted), at: CGPoint(x: px + 8, y: py + 14), anchor: .leading)
            context.draw(Text("Sau").font(.system(size: 10)).foregroundStyle(StudioColors.muted), at: CGPoint(x: px + 8, y: py + ph * 0.55 + 4), anchor: .leading)
        }
    }

    private func drawStereoGraph(context: GraphicsContext, size: CGSize, px: CGFloat, py: CGFloat, pw: CGFloat, ph: CGFloat) {
        let cx = px + pw / 2.0
        let cy = py + ph / 2.0
        let r = min(pw, ph) * 0.45

        for z in [0.33, 0.66, 1.0] {
            let rr = r * CGFloat(z)
            let rect = CGRect(x: cx - rr, y: cy - rr, width: 2 * rr, height: 2 * rr)
            context.stroke(Path(ellipseIn: rect), with: .color(StudioColors.line), lineWidth: 1)
        }

        var hAxis = Path(); hAxis.move(to: CGPoint(x: cx - r, y: cy)); hAxis.addLine(to: CGPoint(x: cx + r, y: cy))
        var vAxis = Path(); vAxis.move(to: CGPoint(x: cx, y: cy - r)); vAxis.addLine(to: CGPoint(x: cx, y: cy + r))
        context.stroke(hAxis, with: .color(StudioColors.line), lineWidth: 1)
        context.stroke(vAxis, with: .color(StudioColors.line), lineWidth: 1)

        context.draw(Text("L").font(.system(size: 12)).foregroundStyle(StudioColors.muted), at: CGPoint(x: cx - r - 12, y: cy), anchor: .center)
        context.draw(Text("R").font(.system(size: 12)).foregroundStyle(StudioColors.muted), at: CGPoint(x: cx + r + 12, y: cy), anchor: .center)

        for i in 0..<90 {
            let t = Double(i) * 0.43
            let dx = sin(t) * Double(r) * 0.55 * sin(t * 0.73)
            let dy = cos(t) * Double(r) * 0.85
            let dot = CGRect(x: cx + CGFloat(dx) - 1.5, y: cy + CGFloat(dy) - 1.5, width: 3, height: 3)
            context.fill(Path(ellipseIn: dot), with: .color(StudioColors.faint))
        }

        context.draw(Text("Tương quan: +0,82 · minh họa").font(.system(size: 12)).foregroundStyle(StudioColors.muted), at: CGPoint(x: size.width / 2, y: size.height - 14), anchor: .center)
    }

    private func drawInlineWave(context: GraphicsContext, rect: CGRect, seed: Int, color: Color) {
        let n = max(16, Int(rect.width / 3.0))
        let mid = rect.midY
        var state: UInt64 = UInt64(bitPattern: Int64(seed &* 1103515245 &+ 12345))
        for i in 0..<n {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let randUnit = Double((state >> 32) & 0xFFFF) / 65535.0
            let env = 0.25 + 0.75 * abs(sin(Double(i) * 0.047 + Double(seed)) * cos(Double(i) * 0.019 + Double(seed)))
            let v = max(2.0, Double(rect.height) * (0.12 + 0.88 * randUnit) * env)
            let x = rect.minX + CGFloat(i) * rect.width / CGFloat(n)
            var p = Path()
            p.move(to: CGPoint(x: x, y: mid - CGFloat(v / 2.0)))
            p.addLine(to: CGPoint(x: x, y: mid + CGFloat(v / 2.0)))
            context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.55, lineCap: .round))
        }
    }
}
