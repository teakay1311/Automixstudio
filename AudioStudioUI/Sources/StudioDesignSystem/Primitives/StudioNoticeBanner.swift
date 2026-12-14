import SwiftUI

public enum StudioNoticeKind: String, Sendable {
    case info
    case warn
    case ok
    case error
}

public struct StudioNoticeBanner: View {
    public let title: String
    public let bodyText: String
    public let kind: StudioNoticeKind
    public let actionTitle: String?
    public var onAction: (() -> Void)?

    public init(
        title: String,
        body: String,
        kind: StudioNoticeKind = .info,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.bodyText = body
        self.kind = kind
        self.actionTitle = actionTitle
        self.onAction = onAction
    }

    private var iconName: StudioIconName {
        switch kind {
        case .warn, .error: .warning
        case .ok: .check
        case .info: .info
        }
    }

    private var accentColor: Color {
        switch kind {
        case .info: StudioColors.muted
        case .warn: StudioColors.amber
        case .ok: StudioColors.green
        case .error: StudioColors.red
        }
    }

    private var bgColor: Color {
        switch kind {
        case .info: StudioColors.soft
        case .warn: StudioColors.amberBg
        case .ok: StudioColors.greenBg
        case .error: StudioColors.redBg
        }
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            StudioIcon(iconName, size: 19, color: accentColor)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .studioFont(13, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                    .lineLimit(1)
                Text(bodyText)
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let actionTitle {
                StudioButton(actionTitle, kind: .secondary, width: 122, height: 32) {
                    onAction?()
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 67)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(bgColor)
        )
    }
}
