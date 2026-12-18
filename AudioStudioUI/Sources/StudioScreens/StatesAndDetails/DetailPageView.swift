import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct DetailPageView: View {
    public var state: StudioUIState
    public let spec: DetailPageSpec
    public var sidebarWidth: CGFloat
    @State private var unreadOnly = false

    public init(state: StudioUIState, spec: DetailPageSpec, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.spec = spec
        self.sidebarWidth = sidebarWidth
    }

    private var displayedNotifications: [(id: String, message: String, read: Bool)] {
        unreadOnly ? state.liveNotifications.filter { !$0.read } : state.liveNotifications
    }

    var primaryActionTitle: String {
        state.t(!StudioRenderEnvironment.isSnapshotMode && spec.id == .a129_routing_editor ? "Lưu Routing" : spec.primaryAction)
    }

    var secondaryActionTitle: String? { spec.secondaryAction.map { state.t($0) } }

    public var body: some View {
        let projectSubtitle: String = {
            if StudioRenderEnvironment.isSnapshotMode {
                return "Beat + Vocal · 2 track · 48 kHz · Đã lưu"
            }
            return "\(state.liveTracks.count) track · \(state.liveProjectSampleRate / 1000) kHz · Đã lưu"
        }()
        StudioShellView(
            title: spec.isNotificationCenter ? "Thông báo" : state.selectedProjectName,
            subtitle: spec.isNotificationCenter ? "Thông báo hệ thống và dự án" : projectSubtitle,
            headerMode: spec.isNotificationCenter ? .standalone : .project(activeTab: spec.tab, isLocked: false),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onSelectProjectTab: { state.selectProjectTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text(spec.title)
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text(spec.subtitle)
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
                Rectangle().fill(StudioColors.line).frame(height: 1)

                VStack(spacing: 0) {
                    if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a129_routing_editor {
                        LiveRoutingRows(state: state)
                    } else if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a133_presets {
                        LivePresetRows(state:state)
                    } else if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a127_effect_locks {
                        if state.liveEffects.isEmpty {
                            HStack {
                                Text("Chưa có hiệu ứng nào trên dự án để khóa thông số.")
                                    .studioFont(13)
                                    .foregroundStyle(StudioColors.muted)
                                Spacer()
                            }
                            .frame(height: 67)
                            Rectangle().fill(StudioColors.line).frame(height: 1)
                        } else {
                            ForEach(state.liveEffects) { eff in
                                let paramKeys = eff.type == "external_plugin" ? eff.params.keys.sorted() : (StudioRegistryStore.shared.dsp?.effects.first { $0.id == eff.type }?.parameters.map(\.id).sorted() ?? eff.params.keys.sorted())
                                let displayKeys = paramKeys
                                ForEach(displayKeys, id: \.self) { pKey in
                                    let isLocked = eff.nativeParamLocks.contains(pKey) || eff.pluginLocked
                                    let pVal = eff.params[pKey] ?? StudioRegistryStore.shared.dsp?.effects.first(where: { $0.id == eff.type })?.parameters.first(where: { $0.id == pKey })?.defaultText ?? "—"
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("\(eff.type) · \(pKey)")
                                                .studioFont(14, weight: .medium)
                                                .foregroundStyle(StudioColors.ink)
                                            Text("\(pVal) · \(isLocked ? "Đã khóa" : "Không khóa")")
                                                .studioFont(12)
                                                .foregroundStyle(StudioColors.muted)
                                        }
                                        Spacer()
                                        StudioButton(isLocked ? "Mở khóa" : "Khóa", kind: .secondary, width: 140, height: 34) {
                                            if eff.type == "external_plugin" {
                                                state.dispatchPluginUIAction("plugin.ui.setLocks", payload: [
                                                    "effectId": eff.id,
                                                    "parameterPath": pKey,
                                                    "locked": isLocked ? "false" : "true"
                                                ])
                                            } else {
                                                state.dispatchAction("effect.lock", payload: [
                                                    "effectId": eff.id,
                                                    "parameterPath": pKey,
                                                    "locked": isLocked ? "false" : "true"
                                                ])
                                            }
                                        }.disabled(eff.pluginLocked || eff.nativeReadOnlyParameters.contains(pKey))
                                    }
                                    .frame(height: 67)
                                    Rectangle().fill(StudioColors.line).frame(height: 1)
                                }
                            }
                        }
                    } else if !StudioRenderEnvironment.isSnapshotMode && spec.isNotificationCenter {
                        if displayedNotifications.isEmpty {
                            HStack {
                                Text(unreadOnly ? "Không có thông báo chưa đọc." : "Chưa có thông báo mới.")
                                    .studioFont(13)
                                    .foregroundStyle(StudioColors.muted)
                                Spacer()
                            }
                            .frame(height: 67)
                            Rectangle().fill(StudioColors.line).frame(height: 1)
                        } else {
                            ForEach(displayedNotifications, id: \.id) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.message)
                                            .studioFont(14, weight: item.read ? .regular : .semibold)
                                            .foregroundStyle(StudioColors.ink)
                                        Text(item.read ? "Đã đọc" : "Chưa đọc")
                                            .studioFont(12)
                                            .foregroundStyle(StudioColors.muted)
                                    }
                                    Spacer()
                                    if !item.read {
                                        StudioButton("Đã đọc", kind: .secondary, width: 100, height: 32) {
                                            state.dispatchAction("notification.read", payload: ["notificationId": item.id])
                                        }
                                    }
                                    StudioButton("Bỏ qua", kind: .secondary, width: 92, height: 32) {
                                        state.dispatchAction("notification.dismiss", payload: ["notificationId": item.id])
                                    }
                                }
                                .frame(height: 67)
                                Rectangle().fill(StudioColors.line).frame(height: 1)
                            }
                        }
                    } else {
                    ForEach(spec.rows) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.label)
                                    .studioFont(14, weight: .medium)
                                    .foregroundStyle(StudioColors.ink)
                                Text(row.detail)
                                    .studioFont(12)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            Spacer()
                            if !row.action.isEmpty {
                                StudioButton(row.action, kind: .secondary, width: 222, height: 35) {
                                    if spec.id == .a138_localization {
                                        state.language = row.label.contains("English") ? .en : .vi
                                    }
                                    state.dispatchMockAction("detail.rowAction", message: "\(row.label): \(row.action)")
                                }
                            }
                        }
                        .frame(height: 67)
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                    }
                    }
                }

                if spec.isNotificationCenter {
                    if !StudioRenderEnvironment.isSnapshotMode,
                       let events = StudioRegistryStore.shared.notifications?.events {
                        Text("Danh mục sự kiện hệ thống: \(events.count) mã thông báo đã nạp từ registry")
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer(minLength: 24)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 12) {
                        Spacer()
                        if let sec = spec.secondaryAction {
                            let filterTitle = (!StudioRenderEnvironment.isSnapshotMode && unreadOnly) ? "Hiện tất cả" : sec
                            StudioButton(filterTitle, kind: .secondary, width: 174, height: 38) {
                                if StudioRenderEnvironment.isSnapshotMode {
                                    state.dispatchMockAction("notification.refresh", message: sec)
                                } else {
                                    unreadOnly.toggle()
                                }
                            }
                        }
                        StudioButton(primaryActionTitle, kind: .primary, width: 240, height: 38) {
                            state.unreadNotifications = 0
                            state.dispatchAction("notification.readAll")
                        }
                    }
                }
            }
        } footer: {
            if !spec.isNotificationCenter {
                StudioTransportFooter(
                    primaryTitle: primaryActionTitle,
                    secondaryTitle: secondaryActionTitle,
                    isPlaying: state.isPlaying,
                    seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                    timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                    onTogglePlay: { state.togglePlayback() },
                    onSeek: { state.seekPlayback(to: $0) },
                    onSecondary: { Self.performSecondary(spec.id, state: state) },
                    onPrimary: { Self.performPrimary(spec.id, state: state) }
                )
            }
        }
    }
    @MainActor static func performPrimary(_ id: ArtboardID, state: StudioUIState) {
        guard !StudioRenderEnvironment.isSnapshotMode else { return }
        switch id {
        case .a133_presets: state.activeDialog = .a115_save_preset
        case .a129_routing_editor: LiveRoutingRows.save(state)
        case .a127_effect_locks: state.dispatchAction("project.save")
        default: break
        }
    }

    @MainActor static func performSecondary(_ id: ArtboardID, state: StudioUIState) {
        guard !StudioRenderEnvironment.isSnapshotMode else { return }
        switch id {
        case .a133_presets: state.dispatchAction("preset.import")
        case .a127_effect_locks: state.undo()
        case .a129_routing_editor:
            if let error = LiveRoutingRows.validationError(state) { state.showError(error) }
            else { state.toastMessage = state.t("Tuyến âm thanh hợp lệ.") }
        default: break
        }
    }

}
