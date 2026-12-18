import SwiftUI

public struct StudioTrackItem: Identifiable, Sendable {
    public let id: String
    public let trackID: String?
    public let name: String
    public let role: String
    public let seed: Int
    public let isSparse: Bool
    public let gainLabel: String
    public let panLabel: String
    public let peaks: [Double]?

    public init(
        name: String,
        role: String,
        seed: Int,
        isSparse: Bool = false,
        gainLabel: String = "0.0 dB",
        panLabel: String = "C",
        trackID: String? = nil,
        peaks: [Double]? = nil
    ) {
        self.id = trackID ?? name
        self.trackID = trackID
        self.name = name
        self.role = role
        self.seed = seed
        self.isSparse = isSparse
        self.gainLabel = gainLabel
        self.panLabel = panLabel
        self.peaks = peaks
    }
}

public struct StudioTrackListView: View {
    @Environment(\.studioLanguage) private var language
    public let items: [StudioTrackItem]
    public let rowHeight: CGFloat
    public var mutedIDs: Set<String>
    public var soloIDs: Set<String>
    public var onToggleMute: ((StudioTrackItem) -> Void)?
    public var onToggleSolo: ((StudioTrackItem) -> Void)?
    public var onSelectTrack: ((StudioTrackItem) -> Void)?
    public var onRemoveTrack: ((StudioTrackItem) -> Void)?

    public init(
        items: [StudioTrackItem],
        rowHeight: CGFloat = 66,
        mutedIDs: Set<String> = [],
        soloIDs: Set<String> = [],
        onToggleMute: ((StudioTrackItem) -> Void)? = nil,
        onToggleSolo: ((StudioTrackItem) -> Void)? = nil,
        onSelectTrack: ((StudioTrackItem) -> Void)? = nil,
        onRemoveTrack: ((StudioTrackItem) -> Void)? = nil
    ) {
        self.items = items
        self.rowHeight = rowHeight
        self.mutedIDs = mutedIDs
        self.soloIDs = soloIDs
        self.onToggleMute = onToggleMute
        self.onToggleSolo = onToggleSolo
        self.onSelectTrack = onSelectTrack
        self.onRemoveTrack = onRemoveTrack
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Track / vai trò")
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                Spacer()
                Text("Gain · Pan")
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                    .padding(.trailing, 32)
            }
            .padding(.bottom, 8)

            ForEach(items) { item in
                Rectangle()
                    .fill(StudioColors.line)
                    .frame(height: 1)

                HStack(spacing: 12) {
                    Button {
                        onSelectTrack?(item)
                    } label: {
                        HStack(spacing: 12) {
                            StudioIcon(
                                (item.name.contains("Vocal") || item.name.contains("Giọng")) ? .mic : .audio,
                                size: 19,
                                color: StudioColors.muted
                            )
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                    .studioFont(14, weight: .medium)
                                    .foregroundStyle(StudioColors.ink)
                                Text(item.role)
                                    .studioFont(11)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            .frame(width: 210, alignment: .leading)

                            StudioWaveformView(seed: item.seed, color: StudioColors.waveDefault, isSparse: item.isSparse, peaks: item.peaks)
                                .frame(height: max(24, rowHeight - 18))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if StudioRenderEnvironment.isSnapshotMode {
                        Text("M   S")
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                            .frame(width: 48)
                    } else {
                        HStack(spacing: 8) {
                            Button { onToggleMute?(item) } label: {
                                Text("M")
                                    .studioFont(12, weight: mutedIDs.contains(item.id) ? .bold : .regular)
                                    .foregroundStyle(mutedIDs.contains(item.id) ? StudioColors.red : StudioColors.muted)
                            }.buttonStyle(.plain)
                            Button { onToggleSolo?(item) } label: {
                                Text("S")
                                    .studioFont(12, weight: soloIDs.contains(item.id) ? .bold : .regular)
                                    .foregroundStyle(soloIDs.contains(item.id) ? StudioColors.amber : StudioColors.muted)
                            }.buttonStyle(.plain)
                        }
                        .frame(width: 48)
                    }

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(item.gainLabel)
                            .studioFont(12)
                            .foregroundStyle(StudioColors.ink)
                        Text(item.panLabel)
                            .studioFont(10)
                            .foregroundStyle(StudioColors.muted)
                    }
                    .frame(width: 56, alignment: .trailing)

                    if StudioRenderEnvironment.isSnapshotMode {
                        StudioIcon(.more, size: 17, color: StudioColors.muted)
                    } else {
                        Menu {
                            Button(StudioStrings.t("Mở Track Inspector", language: language)) { onSelectTrack?(item) }
                            if let onRemoveTrack {
                                Divider()
                                Button(StudioStrings.t("Xóa track khỏi dự án", language: language), role: .destructive) { onRemoveTrack(item) }
                            }
                        } label: {
                            StudioIcon(.more, size: 17, color: StudioColors.muted)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 22)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: rowHeight)
            }

            Rectangle()
                .fill(StudioColors.line)
                .frame(height: 1)
        }
    }
}
