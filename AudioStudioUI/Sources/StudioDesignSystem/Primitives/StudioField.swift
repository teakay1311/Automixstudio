import SwiftUI

public struct StudioField: View {
    public let label: String
    @Binding public var value: String
    public let placeholder: String
    public let isDropdown: Bool
    public let height: CGFloat

    public init(
        label: String,
        value: Binding<String>,
        placeholder: String = "",
        isDropdown: Bool = true,
        height: CGFloat = 38
    ) {
        self.label = label
        self._value = value
        self.placeholder = placeholder
        self.isDropdown = isDropdown
        self.height = height
    }

    public init(
        label: String,
        value: String,
        isDropdown: Bool = true,
        height: CGFloat = 38
    ) {
        self.label = label
        self._value = .constant(value)
        self.placeholder = ""
        self.isDropdown = isDropdown
        self.height = height
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !label.isEmpty {
                Text(label)
                    .studioFont(12, weight: .medium)
                    .foregroundStyle(StudioColors.muted)
            }
            HStack {
                if StudioRenderEnvironment.isSnapshotMode || isDropdown {
                    Text(value.isEmpty ? placeholder : value)
                        .studioFont(13)
                        .foregroundStyle(value.isEmpty ? StudioColors.muted : StudioColors.ink)
                        .lineLimit(1)
                } else {
                    TextField(placeholder, text: $value)
                        .textFieldStyle(.plain)
                        .studioFont(13)
                        .foregroundStyle(StudioColors.ink)
                }
                Spacer(minLength: 8)
                if isDropdown {
                    StudioIcon(.down, size: 16, color: StudioColors.muted)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(StudioColors.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(StudioColors.line, lineWidth: 1)
            )
        }
    }
}
