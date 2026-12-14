import SwiftUI

public enum StudioChipKind: Sendable {
    case soft
    case greenBg
    case amberBg
}

public struct StudioChip: View {
    public let title: String
    public let kind: StudioChipKind

    public init(_ title: String, kind: StudioChipKind = .soft) {
        self.title = title
        self.kind = kind
    }

    private var bgColor: Color {
        switch kind {
        case .soft: StudioColors.soft
        case .greenBg: StudioColors.greenBg
        case .amberBg: StudioColors.amberBg
        }
    }

    private var fgColor: Color {
        switch kind {
        case .soft: StudioColors.muted
        case .greenBg: StudioColors.green
        case .amberBg: StudioColors.amber
        }
    }

    public var body: some View {
        let minWidth = max(62, CGFloat(title.count) * 7.1 + 22)
        Text(title)
            .studioFont(11, weight: .medium)
            .foregroundStyle(fgColor)
            .frame(minWidth: minWidth, minHeight: 25, maxHeight: 25)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(bgColor)
            )
    }
}
