import SwiftUI

public struct StudioConfigItem: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.id = label
        self.label = label
        self.value = value
    }
}

public struct StudioConfigBar: View {
    @Environment(\.studioLanguage) private var lang
    public let items: [StudioConfigItem]
    public let isLocked: Bool
    public var onSelectItem: ((StudioConfigItem) -> Void)?
    public var onCustomize: (() -> Void)?

    public init(
        items: [StudioConfigItem] = [
            StudioConfigItem(label: "Công việc", value: "Mix & Master"),
            StudioConfigItem(label: "Chế độ", value: "Thông minh"),
            StudioConfigItem(label: "Phong cách", value: "Tự động"),
            StudioConfigItem(label: "Âm lượng", value: "Tự động")
        ],
        isLocked: Bool = false,
        onSelectItem: ((StudioConfigItem) -> Void)? = nil,
        onCustomize: (() -> Void)? = nil
    ) {
        self.items = items
        self.isLocked = isLocked
        self.onSelectItem = onSelectItem
        self.onCustomize = onCustomize
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                Button {
                    if !isLocked { onSelectItem?(item) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(StudioStrings.t(item.label, language: lang))
                                .studioFont(11)
                                .foregroundStyle(StudioColors.muted)
                            Text(StudioStrings.t(item.value, language: lang))
                                .studioFont(14, weight: .medium)
                                .foregroundStyle(isLocked ? StudioColors.faint : StudioColors.ink)
                                .lineLimit(1)
                        }
                        Spacer()
                        StudioIcon(isLocked ? .lock : .down, size: 15, color: StudioColors.muted)
                    }
                    .padding(.horizontal, 16)
                }
                .buttonStyle(.plain)
                .disabled(isLocked)

                if idx < items.count - 1 {
                    Rectangle()
                        .fill(StudioColors.line)
                        .frame(width: 1, height: 34)
                }
            }

            Spacer(minLength: 12)

            StudioButton(
                StudioStrings.t("Tùy chỉnh", language: lang),
                kind: isLocked ? .quiet : .secondary,
                icon: isLocked ? .lock : .sliders,
                width: 124,
                height: 34,
                isDisabled: isLocked
            ) {
                onCustomize?()
            }
            .padding(.trailing, 14)
        }
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(StudioColors.soft)
        )
    }
}
