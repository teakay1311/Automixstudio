import SwiftUI

public struct StudioCheckbox: View {
    public let label: String
    @Binding public var isChecked: Bool
    public let isIndeterminate: Bool
    public let isDisabled: Bool
    public let compact: Bool

    public init(
        _ label: String = "",
        isChecked: Binding<Bool>,
        isIndeterminate: Bool = false,
        isDisabled: Bool = false,
        compact: Bool = false
    ) {
        self.label = label
        self._isChecked = isChecked
        self.isIndeterminate = isIndeterminate
        self.isDisabled = isDisabled
        self.compact = compact
    }

    public init(
        _ label: String = "",
        isChecked: Bool,
        isIndeterminate: Bool = false,
        isDisabled: Bool = false,
        compact: Bool = false
    ) {
        self.label = label
        self._isChecked = .constant(isChecked)
        self.isIndeterminate = isIndeterminate
        self.isDisabled = isDisabled
        self.compact = compact
    }

    public var body: some View {
        let boxSize: CGFloat = compact ? 14 : 17
        let rx: CGFloat = compact ? 3 : 4
        let strokeCol = compact ? StudioColors.pluginCheckboxStroke : StudioColors.line

        Button {
            guard !isDisabled else { return }
            isChecked.toggle()
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: rx)
                        .fill((isChecked || isIndeterminate) && !isDisabled ? (compact ? StudioColors.pluginInk : StudioColors.ink) : StudioColors.bg)
                        .frame(width: boxSize, height: boxSize)
                    RoundedRectangle(cornerRadius: rx)
                        .stroke(strokeCol, lineWidth: 1)
                        .frame(width: boxSize, height: boxSize)
                    if isIndeterminate {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(StudioColors.bg)
                            .frame(width: boxSize - 6, height: 2)
                    } else if isChecked {
                        StudioIcon(.check, size: boxSize - 2, color: isDisabled ? StudioColors.muted : StudioColors.bg)
                    }
                }
                if !label.isEmpty {
                    Text(label)
                        .studioFont(13)
                        .foregroundStyle(isDisabled ? StudioColors.faint : StudioColors.ink)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
