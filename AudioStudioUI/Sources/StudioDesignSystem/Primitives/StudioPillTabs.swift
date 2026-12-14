import SwiftUI

public struct StudioPillTabs: View {
    @Environment(\.studioLanguage) private var lang
    public let labels: [String]
    public let active: String
    public var onSelect: ((String) -> Void)?

    public init(labels: [String], active: String, onSelect: ((String) -> Void)? = nil) {
        self.labels = labels
        self.active = active
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 8) {
            ForEach(labels, id: \.self) { label in
                let isSelected = label == active
                StudioButton(
                    StudioStrings.t(label, language: lang),
                    kind: isSelected ? .quiet : .secondary,
                    height: 32
                ) {
                    onSelect?(label)
                }
            }
        }
    }
}
