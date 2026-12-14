import SwiftUI

/// Deterministic Mersenne Twister (MT19937) matching Python `random.Random(seed)`
/// so waveform bars render identically to `UI_Kit/generate.py`.
private struct PythonMT19937 {
    private var mt = [UInt32](repeating: 0, count: 624)
    private var index = 624

    init(seed: Int) {
        let uSeed = UInt32(truncatingIfNeeded: abs(seed))
        initByArray([uSeed])
    }

    private mutating func initGenrand(_ s: UInt32) {
        mt[0] = s
        for i in 1..<624 {
            mt[i] = 1812433253 &* (mt[i - 1] ^ (mt[i - 1] >> 30)) &+ UInt32(i)
        }
        index = 624
    }

    private mutating func initByArray(_ key: [UInt32]) {
        initGenrand(19650218)
        var i = 1
        var j = 0
        var k = max(624, key.count)
        while k > 0 {
            mt[i] = (mt[i] ^ ((mt[i - 1] ^ (mt[i - 1] >> 30)) &* 1664525)) &+ key[j] &+ UInt32(j)
            i += 1
            j += 1
            if i >= 624 {
                mt[0] = mt[623]
                i = 1
            }
            if j >= key.count {
                j = 0
            }
            k -= 1
        }
        for _ in 0..<623 {
            mt[i] = (mt[i] ^ ((mt[i - 1] ^ (mt[i - 1] >> 30)) &* 1566083941)) &- UInt32(i)
            i += 1
            if i >= 624 {
                mt[0] = mt[623]
                i = 1
            }
        }
        mt[0] = 0x80000000
    }

    private mutating func twist() {
        for i in 0..<624 {
            let y = (mt[i] & 0x80000000) | (mt[(i + 1) % 624] & 0x7fffffff)
            mt[i] = mt[(i + 397) % 624] ^ (y >> 1)
            if y % 2 != 0 {
                mt[i] ^= 0x9908b0df
            }
        }
        index = 0
    }

    mutating func nextUInt32() -> UInt32 {
        if index >= 624 { twist() }
        var y = mt[index]
        index += 1
        y ^= (y >> 11)
        y ^= (y << 7) & 0x9d2c5680
        y ^= (y << 15) & 0xefc60000
        y ^= (y >> 18)
        return y
    }

    mutating func nextDouble() -> Double {
        let a = UInt64(nextUInt32() >> 5)
        let b = UInt64(nextUInt32() >> 6)
        return Double(a * 67108864 + b) / 9007199254740992.0
    }
}

public struct StudioWaveformView: View {
    public let seed: Int
    public let color: Color
    public let isSparse: Bool
    public let peaks: [Double]?

    public init(seed: Int = 1, color: Color = StudioColors.waveDefault, isSparse: Bool = false, peaks: [Double]? = nil) {
        self.seed = seed
        self.color = color
        self.isSparse = isSparse
        self.peaks = peaks
    }

    public var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            guard w > 4, h > 4 else { return }

            let n = max(16, Int(w / 3.0))
            let mid = h / 2.0
            if !StudioRenderEnvironment.isSnapshotMode, let peaks, !peaks.isEmpty {
                let maxPeak = max(peaks.map { abs($0) }.max() ?? 1.0, 1e-4)
                for i in 0..<n {
                    let start = i * peaks.count / n
                    let end = max(start + 1, (i + 1) * peaks.count / n)
                    let sliceMax = peaks[start..<min(end, peaks.count)].map { abs($0) }.max() ?? 0.0
                    let norm = min(1.0, sliceMax / maxPeak)
                    let v = max(2.0, Double(h) * (0.08 + 0.88 * norm))
                    let x = CGFloat(i) * w / CGFloat(n)
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: mid - CGFloat(v / 2.0)))
                    path.addLine(to: CGPoint(x: x, y: mid + CGFloat(v / 2.0)))
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.55, lineCap: .round))
                }
                return
            }
            var rng = PythonMT19937(seed: seed)

            for i in 0..<n {
                let randUnit = rng.nextDouble()
                let di = Double(i)
                let ds = Double(seed)
                var env = 0.25 + 0.75 * abs(sin(di * 0.047 + ds) * cos(di * 0.019 + ds))
                if isSparse && sin(di * 0.072 + ds) < -0.35 {
                    env *= 0.22
                }
                let v = max(2.0, Double(h) * (0.12 + 0.88 * randUnit) * env)
                let x = CGFloat(i) * w / CGFloat(n)
                var path = Path()
                path.move(to: CGPoint(x: x, y: mid - CGFloat(v / 2.0)))
                path.addLine(to: CGPoint(x: x, y: mid + CGFloat(v / 2.0)))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.55, lineCap: .round))
            }
        }
    }
}
