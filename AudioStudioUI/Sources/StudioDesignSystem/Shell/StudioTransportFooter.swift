import SwiftUI

public struct StudioTransportFooter: View {
    @Environment(\.studioLanguage) private var lang
    public let primaryTitle: String
    public let secondaryTitle: String?
    public let isPlaying: Bool
    public let showAB: Bool
    public let abSelected: String
    public let abStatusText: String?
    public let progressText: String?
    public let progressValue: Double
    public let seekProgress: Double
    public let timeLabel: String
    public let showSeekBar: Bool
    public let primaryWidth: CGFloat
    public var onTogglePlay: (() -> Void)?
    public var onSeek: ((Double) -> Void)?
    public var onSelectAB: ((String) -> Void)?
    public var onSecondary: (() -> Void)?
    public var onPrimary: (() -> Void)?

    public init(
        primaryTitle: String = "Tự động Mix & Master",
        secondaryTitle: String? = nil,
        isPlaying: Bool = false,
        showAB: Bool = false,
        abSelected: String = "B",
        abStatusText: String? = nil,
        progressText: String? = nil,
        progressValue: Double = 0.62,
        seekProgress: Double = 0.33,
        timeLabel: String = "01:24 / 04:12",
        showSeekBar: Bool = true,
        primaryWidth: CGFloat = 240,
        onTogglePlay: (() -> Void)? = nil,
        onSeek: ((Double) -> Void)? = nil,
        onSelectAB: ((String) -> Void)? = nil,
        onSecondary: (() -> Void)? = nil,
        onPrimary: (() -> Void)? = nil
    ) {
        self.primaryTitle = primaryTitle
        self.secondaryTitle = secondaryTitle
        self.isPlaying = isPlaying
        self.showAB = showAB
        self.abSelected = abSelected
        self.abStatusText = abStatusText
        self.progressText = progressText
        self.progressValue = progressValue
        self.seekProgress = seekProgress
        self.timeLabel = timeLabel
        self.showSeekBar = showSeekBar
        self.primaryWidth = primaryWidth
        self.onTogglePlay = onTogglePlay
        self.onSeek = onSeek
        self.onSelectAB = onSelectAB
        self.onSecondary = onSecondary
        self.onPrimary = onPrimary
    }

    public var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(StudioColors.line)
                .frame(height: 1)

            HStack(spacing: 14) {
                Button {
                    onTogglePlay?()
                } label: {
                    ZStack {
                        Circle()
                            .fill(StudioColors.soft)
                            .frame(width: 40, height: 40)
                        StudioIcon(isPlaying ? .pause : .play, size: 20, color: StudioColors.ink)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StudioStrings.t(isPlaying ? "Tạm dừng" : "Phát", language: lang))

                Text(timeLabel)
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
                    .frame(minWidth: 88, alignment: .leading)

                if showAB {
                    HStack(spacing: 4) {
                        StudioButton("A", kind: abSelected == "A" ? .primary : .secondary, width: 42, height: 34) {
                            onSelectAB?("A")
                        }
                        StudioButton("B", kind: abSelected == "B" ? .primary : .secondary, width: 42, height: 34) {
                            onSelectAB?("B")
                        }
                        Text(abStatusText ?? StudioStrings.t("Cùng loudness", language: lang))
                            .studioFont(11)
                            .foregroundStyle(StudioColors.muted)
                            .padding(.leading, 6)
                            .lineLimit(2)
                            .frame(maxWidth: abStatusText == nil ? nil : 200, alignment: .leading)
                    }
                }

                if let progressText {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(StudioStrings.t(progressText, language: lang))
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                            .lineLimit(1)
                        StudioProgressBar(progress: progressValue, height: 5)
                    }
                    .frame(maxWidth: .infinity)
                } else if showSeekBar {
                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let clamped = min(max(seekProgress, 0), 1)
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(StudioColors.line)
                                .frame(height: 4)
                            Capsule()
                                .fill(StudioColors.ink)
                                .frame(width: w * clamped, height: 4)
                            Circle()
                                .fill(StudioColors.ink)
                                .frame(width: 10, height: 10)
                                .offset(x: max(0, w * clamped - 5))
                        }
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                            onSeek?(min(1, max(0, value.location.x / w)))
                        })
                    }
                    .frame(height: 24)
                    .accessibilityElement()
                    .accessibilityLabel(StudioStrings.t("Vị trí phát", language: lang))
                    .accessibilityValue("\(Int(min(1, max(0, seekProgress)) * 100))%")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: onSeek?(min(1, seekProgress + 0.01))
                        case .decrement: onSeek?(max(0, seekProgress - 0.01))
                        @unknown default: break
                        }
                    }
                } else {
                    Spacer()
                }

                if let secondaryTitle {
                    StudioButton(StudioStrings.t(secondaryTitle, language: lang), kind: .secondary, width: 174, height: 36) {
                        onSecondary?()
                    }
                }

                let isWaiting = primaryTitle.hasPrefix("Chờ lựa chọn")
                StudioButton(
                    StudioStrings.t(primaryTitle, language: lang),
                    kind: isWaiting ? .quiet : .primary,
                    width: primaryWidth,
                    height: 38
                ) {
                    onPrimary?()
                }
            }
            .padding(.horizontal, StudioMetrics.contentHorizontalPadding)
            .frame(height: StudioMetrics.transportHeight)
            .background(StudioColors.bg)
        }
    }
}
