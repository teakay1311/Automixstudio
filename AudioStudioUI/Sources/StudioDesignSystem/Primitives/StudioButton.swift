import SwiftUI

public enum StudioButtonKind: Sendable {
    case primary
    case secondary
    case danger
    case quiet
}

public struct StudioButton: View {
    @Environment(\.studioLanguage) private var language
    public let title: String
    public let kind: StudioButtonKind
    public let icon: StudioIconName?
    public let width: CGFloat?
    public let height: CGFloat
    public let cornerRadius: CGFloat
    public let isDisabled: Bool
    public let pluginStyle: Bool
    public let action: () -> Void

    public init(
        _ title: String,
        kind: StudioButtonKind = .secondary,
        icon: StudioIconName? = nil,
        width: CGFloat? = nil,
        height: CGFloat = 36,
        cornerRadius: CGFloat? = nil,
        isDisabled: Bool = false,
        pluginStyle: Bool = false,
        action: @escaping () -> Void = {}
    ) {
        self.title = title
        self.kind = kind
        self.icon = icon
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius ?? (pluginStyle ? StudioMetrics.pluginButtonRadius : StudioMetrics.buttonRadius)
        self.isDisabled = isDisabled
        self.pluginStyle = pluginStyle
        self.action = action
    }

    private var fillColor: Color {
        switch kind {
        case .primary: pluginStyle ? StudioColors.pluginInk : StudioColors.ink
        case .danger: StudioColors.red
        case .quiet: StudioColors.soft
        case .secondary: StudioColors.bg
        }
    }

    private var labelColor: Color {
        switch kind {
        case .primary, .danger: StudioColors.bg
        case .secondary, .quiet: pluginStyle ? StudioColors.pluginInk : StudioColors.ink
        }
    }

    private var strokeColor: Color? {
        switch kind {
        case .secondary: pluginStyle ? StudioColors.pluginBorder : StudioColors.line
        case .primary: pluginStyle ? StudioColors.pluginInk : nil
        case .danger, .quiet: nil
        }
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon {
                    StudioIcon(icon, size: 17, color: labelColor)
                }
                Text(StudioStrings.t(title, language: language))
                    .studioFont(13, weight: .medium)
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, width == nil ? 14 : 8)
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(fillColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(strokeColor ?? .clear, lineWidth: strokeColor == nil ? 0 : 1)
            )
            .opacity(isDisabled ? 0.55 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(StudioStrings.t(title, language: language))
    }
}
