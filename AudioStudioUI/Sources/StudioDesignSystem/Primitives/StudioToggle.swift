import SwiftUI

public struct StudioToggle: View {
    @Environment(\.studioLanguage) private var lang
    @Binding public var isOn: Bool
    public let compact: Bool
    public let isDisabled: Bool

    public init(isOn: Binding<Bool>, compact: Bool = false, isDisabled: Bool = false) {
        self._isOn = isOn
        self.compact = compact
        self.isDisabled = isDisabled
    }

    public init(isOn: Bool, compact: Bool = false, isDisabled: Bool = false) {
        self._isOn = .constant(isOn)
        self.compact = compact
        self.isDisabled = isDisabled
    }

    public var body: some View {
        let w: CGFloat = compact ? 28 : 36
        let h: CGFloat = compact ? 17 : 20
        let d: CGFloat = compact ? 13 : 14
        let pad: CGFloat = compact ? 2 : 3

        Button {
            guard !isDisabled else { return }
            isOn.toggle()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: h / 2)
                    .fill(isOn ? (compact ? StudioColors.pluginInk : StudioColors.ink) : Color(hex: 0xD6D6D6))
                    .frame(width: w, height: h)
                Circle()
                    .fill(StudioColors.bg)
                    .frame(width: d, height: d)
                    .padding(pad)
            }
            .opacity(isDisabled ? 0.5 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityValue(StudioStrings.t(isOn ? "Bật" : "Tắt", language: lang))
    }
}
