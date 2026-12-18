import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct ModalBackdropContainer<DialogContent: View>: View {
    public var state: StudioUIState
    public let backdrop: DialogBackdropKind
    public let modelStatusOverrides: [String: String]
    public let width: CGFloat
    public let height: CGFloat?
    public let sidebarWidth: CGFloat
    @ViewBuilder public let dialogContent: () -> DialogContent

    public init(
        state: StudioUIState,
        backdrop: DialogBackdropKind = .overview,
        modelStatusOverrides: [String: String] = [:],
        width: CGFloat = 650,
        height: CGFloat? = nil,
        sidebarWidth: CGFloat = StudioMetrics.sidebarWidth,
        @ViewBuilder dialogContent: @escaping () -> DialogContent
    ) {
        self.state = state
        self.backdrop = backdrop
        self.modelStatusOverrides = modelStatusOverrides
        self.width = width
        self.height = height
        self.sidebarWidth = sidebarWidth
        self.dialogContent = dialogContent
    }

    public var body: some View {
        ZStack {
            if StudioRenderEnvironment.isSnapshotMode || state.pinnedArtboard != nil {
                backdropView
                    .allowsHitTesting(false)
            }

            StudioColors.scrim
                .ignoresSafeArea()
                .onTapGesture {
                    if state.activeDialog == .a31_track_classify && !StudioRenderEnvironment.isSnapshotMode { state.cancelRoleDraft() }
                    else { state.activeDialog = nil }
                }

            dialogContent()
                .frame(width: width)
                .frame(minHeight: height)
                .background(RoundedRectangle(cornerRadius: 13).fill(StudioColors.bg))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(StudioColors.dialogBorder, lineWidth: 1))
        }
    }

    @ViewBuilder
    private var backdropView: some View {
        switch backdrop {
        case .overview:
            OverviewWorkspaceView(state: state, variant: .a02_beat_vocal, sidebarWidth: sidebarWidth)
        case .processing:
            OverviewWorkspaceView(state: state, variant: .a06_processing, sidebarWidth: sidebarWidth)
        case .multi:
            OverviewWorkspaceView(state: state, variant: .a03_multitrack, sidebarWidth: sidebarWidth)
        case .result:
            ResultsWorkspaceView(state: state, stale: false, sidebarWidth: sidebarWidth)
        case .models:
            SettingsWorkspaceView(state: state, activeTab: .models, modelStatusOverrides: modelStatusOverrides, sidebarWidth: sidebarWidth)
        case .general:
            SettingsWorkspaceView(state: state, activeTab: .general, sidebarWidth: sidebarWidth)
        case .storage:
            SettingsWorkspaceView(state: state, activeTab: .storage, sidebarWidth: sidebarWidth)
        case .diagnostics:
            SettingsWorkspaceView(state: state, activeTab: .diagnostics, sidebarWidth: sidebarWidth)
        }
    }
}
