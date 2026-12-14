import SwiftUI

public struct StudioProgressBar: View {
    public let progress: Double
    public let height: CGFloat
    public let trackColor: Color
    public let fillColor: Color

    public init(
        progress: Double,
        height: CGFloat = 5,
        trackColor: Color = StudioColors.line,
        fillColor: Color = StudioColors.ink
    ) {
        self.progress = min(max(progress, 0), 1)
        self.height = height
        self.trackColor = trackColor
        self.fillColor = fillColor
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(0, geo.size.width)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2)
                    .fill(trackColor)
                    .frame(height: height)
                RoundedRectangle(cornerRadius: height / 2)
                    .fill(fillColor)
                    .frame(width: w * progress, height: height)
            }
        }
        .frame(height: height)
    }
}
