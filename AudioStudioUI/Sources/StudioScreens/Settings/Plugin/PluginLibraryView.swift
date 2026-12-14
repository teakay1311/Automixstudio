import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct PluginLibraryView: View {
    @Environment(\.studioLanguage) private var lang
    public var state: StudioUIState
    public var sidebarWidth: CGFloat
    public var forceEmpty: Bool
    public var forcedBatchStatus: PluginBatchStatus?

    public init(
        state: StudioUIState,
        sidebarWidth: CGFloat = StudioMetrics.sidebarWidth,
        forceEmpty: Bool = false,
        forcedBatchStatus: PluginBatchStatus? = nil
    ) {
        self.state = state
        self.sidebarWidth = sidebarWidth
        self.forceEmpty = forceEmpty
        self.forcedBatchStatus = forcedBatchStatus
    }

    private var effectiveBatchStatus: PluginBatchStatus {
        forcedBatchStatus ?? state.pluginBatchStatus
    }

    private var displayedRows: [PluginRowItem] {
        if forceEmpty { return [] }
        if !StudioRenderEnvironment.isSnapshotMode { return state.filteredPlugins }
        switch effectiveBatchStatus {
        case .idle:
            return StudioRenderEnvironment.isSnapshotMode ? PluginFixtures.defaultLibraryRows : state.filteredPlugins
        case .running:
            return PluginFixtures.batchRunningRows
        case .paused:
            return PluginFixtures.batchPausedRows
        }
    }

    private var readyCount: Int {
        let base = StudioRenderEnvironment.isSnapshotMode ? displayedRows : state.pluginItems
        return base.filter { $0.status == .ready }.count
    }

    private var totalInventoryCount: Int {
        if forceEmpty { return 0 }
        return StudioRenderEnvironment.isSnapshotMode ? displayedRows.count : state.pluginItems.count
    }

    private var isSearchEmpty: Bool {
        !forceEmpty && displayedRows.isEmpty && (!state.pluginSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.pluginFilter != .all)
    }

    public var body: some View {
        StudioShellView(
            title: "Cài đặt",
            subtitle: "Thiết lập ứng dụng · Lưu tự động",
            headerMode: .settings(activeTab: .plugins),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .settings,
            pluginStyle: true,
            unreadNotifications: state.unreadNotifications,
            horizontalPadding: StudioMetrics.pluginHorizontalPadding,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectSettingsTab: { state.selectSettingsTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                headerRow
                toolbarRow

                if case .running(let done, let total, let current) = effectiveBatchStatus {
                    batchStrip(title: "Đang quét · \(done)/\(total) đã xử lý", subtitle: "\(current) · Đang xử lý", progress: Double(done) / Double(max(1, total)), isPaused: false)
                } else if case .paused(let done, let total, let current) = effectiveBatchStatus {
                    batchStrip(title: "Đã tạm dừng · \(done)/\(total) đã xử lý", subtitle: "\(current) · Chờ tiếp tục", progress: Double(done) / Double(max(1, total)), isPaused: true)
                }

                tableSection

                if StudioRenderEnvironment.isSnapshotMode {
                    Text("Thiết kế tĩnh · Dữ liệu minh họa, không phải kết quả quét thực tế")
                        .studioFont(11)
                        .foregroundStyle(StudioColors.pluginSub)
                        .padding(.top, 16)
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Plugin")
                    .studioFont(23, weight: .semibold)
                    .foregroundStyle(StudioColors.pluginInk)
                Text(forceEmpty ? "0 plugin" : "\(totalInventoryCount) plugin · \(readyCount) " + state.t("sẵn sàng"))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }
            Spacer()
            HStack(spacing: 10) {
                Text(StudioStrings.t("Tự động sử dụng", language: lang))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.pluginInk)
                StudioToggle(
                    isOn: Binding(
                        get: { state.pluginAutoEnabled },
                        set: { newValue in
                            if StudioRenderEnvironment.isSnapshotMode { state.pluginAutoEnabled = newValue }
                            state.dispatchPluginUIAction("plugin.ui.setAutoEnabled", payload: ["enabled": String(newValue)])
                        }
                    ),
                    compact: true
                )
            }
            .padding(.top, 2)
        }
    }

    var batchScanTitle: String {
        switch state.selectedPluginIDs.count {
        case 0: return state.t("Quét hàng loạt")
        case 1: return state.t("Quét 1 plugin")
        case let count: return String(format: state.t("Quét %ld plugin"), count)
        }
    }

    private var toolbarRow: some View {
        HStack(spacing: 12) {
            HStack {
                if StudioRenderEnvironment.isSnapshotMode {
                    Text("Tìm plugin…")
                        .studioFont(13)
                        .foregroundStyle(StudioColors.pluginSub)
                } else {
                    TextField(state.t("Tìm plugin…"), text: Binding(
                        get: { state.pluginSearchQuery },
                        set: { state.pluginSearchQuery = $0 }
                    ))
                    .textFieldStyle(.plain)
                    .studioFont(13)
                    .foregroundStyle(StudioColors.pluginInk)
                }
                Spacer()
            }
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.pluginBorder, lineWidth: 1))

            if StudioRenderEnvironment.isSnapshotMode {
                StudioButton(state.pluginFilter.rawValue, kind: .secondary, width: 96, height: 32, pluginStyle: true)
            } else {
                Menu {
                    ForEach(PluginFilterOption.allCases, id: \.self) { opt in
                        Button(state.t(opt.rawValue)) { state.pluginFilter = opt }
                    }
                } label: {
                    Text(state.t(state.pluginFilter.rawValue))
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(StudioColors.pluginInk)
                        .frame(width: 96, height: 32)
                        .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.bg))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.pluginBorder, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 96, height: 32)
            }

            if !StudioRenderEnvironment.isSnapshotMode {
                StudioButton(StudioStrings.t("Thư mục", language: lang), kind: .secondary, width: 92, height: 32, pluginStyle: true) {
                    state.activePluginModal = .scanRoots
                }
            }

            StudioButton(StudioStrings.t("Tìm plugin mới", language: lang), kind: .secondary, width: 120, height: 32, pluginStyle: true) {
                if !state.pluginDiscoveryConsent {
                    state.activePluginModal = .discoveryConsent
                } else {
                    state.dispatchPluginUIAction("plugin.ui.discover", message: "Đang quét danh mục plugin VST3 / AUv2…")
                }
            }

            let batchTitle = batchScanTitle
            StudioButton(batchTitle, kind: .primary, width: 164, height: 32, pluginStyle: true) {
                if state.selectedPluginIDs.isEmpty {
                    state.activePluginModal = .batchScope
                } else {
                    state.startMockBatchScan(scope: StudioRenderEnvironment.isSnapshotMode ? "\(state.selectedPluginIDs.count) plugin đã chọn" : "selected")
                }
            }
        }
    }

    private func batchStrip(title: String, subtitle: String, progress: Double, isPaused: Bool) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .studioFont(14, weight: .medium)
                    .foregroundStyle(StudioColors.pluginInk)
                Text(subtitle)
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
            }
            .frame(width: 390, alignment: .leading)

            StudioProgressBar(
                progress: progress,
                height: 4,
                trackColor: StudioColors.pluginProgressTrack,
                fillColor: StudioColors.pluginProgressFill
            )
            .frame(width: 420)

            Spacer()

            StudioButton(state.t(isPaused ? "Tiếp tục" : "Tạm dừng"), kind: .secondary, width: 116, height: 32, pluginStyle: true) {
                if isPaused { state.resumeMockBatchScan() } else { state.pauseMockBatchScan() }
            }
            StudioButton(state.t("Dừng tất cả"), kind: .secondary, width: 124, height: 32, pluginStyle: true) {
                state.cancelMockBatchScan()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 65)
        .background(RoundedRectangle(cornerRadius: 8).fill(StudioColors.pluginSide))
    }

    private var tableSection: some View {
        VStack(spacing: 0) {
            let allSelected = !displayedRows.isEmpty && displayedRows.allSatisfy { state.selectedPluginIDs.contains($0.id) }
            let someSelected = !state.selectedPluginIDs.isEmpty && !allSelected

            HStack(spacing: 0) {
                StudioCheckbox(
                    "",
                    isChecked: Binding(
                        get: { allSelected },
                        set: { checked in
                            if checked {
                                state.selectedPluginIDs = Set(displayedRows.map(\.id))
                            } else {
                                state.selectedPluginIDs.removeAll()
                            }
                            state.dispatchPluginUIAction("plugin.ui.selectRows")
                        }
                    ),
                    isIndeterminate: someSelected,
                    compact: true
                )
                .frame(width: 48, alignment: .center)

                Text("Plugin")
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(StudioStrings.t("Trạng thái", language: lang))
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                    .frame(width: 200, alignment: .leading)

                Text(StudioStrings.t("Thao tác", language: lang))
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                    .frame(width: 116, alignment: .center)
            }
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 4).fill(StudioColors.pluginTableHeaderBg))

            if isSearchEmpty {
                VStack(spacing: 12) {
                    Spacer().frame(height: 68)
                    Text(StudioStrings.t("Không có plugin phù hợp", language: lang))
                        .studioFont(17, weight: .medium)
                        .foregroundStyle(StudioColors.pluginInk)
                    Text(state.t("Thử từ khóa khác hoặc xóa bộ lọc đang áp dụng."))
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                    StudioButton(StudioStrings.t("Xóa bộ lọc", language: lang), kind: .secondary, width: 132, height: 32, pluginStyle: true) {
                        state.clearPluginFilters()
                    }
                    .padding(.top, 6)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 320)
            } else if displayedRows.isEmpty {
                VStack(spacing: 12) {
                    Spacer().frame(height: 68)
                    Text(StudioStrings.t("Không tìm thấy plugin", language: lang))
                        .studioFont(17, weight: .medium)
                        .foregroundStyle(StudioColors.pluginInk)
                    Text(state.t("Tìm plugin mới hoặc chọn thư mục đã cài đặt."))
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                    StudioButton(StudioStrings.t("Tìm plugin mới", language: lang), kind: .secondary, width: 140, height: 32, pluginStyle: true) {
                        if !StudioRenderEnvironment.isSnapshotMode && !state.pluginDiscoveryConsent {
                            state.activePluginModal = .discoveryConsent
                        } else {
                            state.dispatchPluginUIAction("plugin.ui.discover")
                        }
                    }
                    .padding(.top, 6)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 320)
            } else {
                ForEach(displayedRows) { item in
                    pluginRow(item)
                    Rectangle()
                        .fill(StudioColors.pluginRowDivider)
                        .frame(height: 1)
                }
            }
        }
    }

    func rowLabels(for status: PluginRowStatus) -> (status: String, action: String) {
        // The transport uses "Pause" as a verb. A paused scan needs a state label.
        let label = status == .paused && state.language == .en && !StudioRenderEnvironment.isSnapshotMode
            ? state.t("Đã tạm dừng") : state.t(status.rawValue)
        return (label, state.t(status.actionLabel))
    }

    private func pluginRow(_ item: PluginRowItem) -> some View {
        let labels = rowLabels(for: item.status)
        let isScanningOrQueued = item.status == .scanning || item.status == .queued
        let statusColor: Color = switch item.status {
        case .ready: StudioColors.pluginGreen
        case .failed: StudioColors.pluginRed
        default: StudioColors.muted
        }

        return HStack(spacing: 0) {
            StudioCheckbox(
                "",
                isChecked: Binding(
                    get: { state.selectedPluginIDs.contains(item.id) },
                    set: { checked in
                        if checked { state.selectedPluginIDs.insert(item.id) }
                        else { state.selectedPluginIDs.remove(item.id) }
                    }
                ),
                isDisabled: isScanningOrQueued,
                compact: true
            )
            .frame(width: 48, alignment: .center)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .studioFont(14, weight: .medium)
                    .foregroundStyle(StudioColors.pluginInk)
                    .lineLimit(1)
                Text("\(item.category) · \(item.format)")
                    .studioFont(12)
                    .foregroundStyle(StudioColors.pluginSub)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                state.activePluginModal = .detail(pluginID: item.id)
            }

            Text(labels.status)
                .studioFont(13)
                .foregroundStyle(statusColor)
                .frame(width: 200, alignment: .leading)

            StudioButton(labels.action, kind: .secondary, width: 100, height: 32, pluginStyle: true) {
                handleRowAction(item)
            }
            .frame(width: 116, alignment: .center)
        }
        .frame(height: 52)
        .contextMenu {
            Button("Chi tiết kiến thức") {
                state.dispatchPluginUIAction("plugin.ui.detail", payload: ["installationId": item.id])
                state.activePluginModal = .detail(pluginID: item.id)
            }
            Button("Quét lại") {
                state.dispatchPluginUIAction("plugin.ui.scan", payload: ["installationId": item.id], message: "Đang quét \(item.name)…")
            }
            Button("Generic Editor") {
                if !StudioRenderEnvironment.isSnapshotMode {
                    let currentIsExternal = state.liveEffects.contains(where: { $0.id == state.liveSelectedEffectID && $0.type == "external_plugin" })
                    if !currentIsExternal {
                        state.liveSelectedEffectID = state.liveEffects.first(where: { $0.type == "external_plugin" })?.id
                    }
                }
                state.activePluginModal = .genericEditor(pluginName: item.name)
            }
            Button("Xử lý plugin bắt buộc") {
                state.activePluginModal = .resolveRequired(pluginName: item.name)
            }
            Button("Liên kết lại plugin thiếu") {
                if !StudioRenderEnvironment.isSnapshotMode {
                    let currentIsExternal = state.liveEffects.contains(where: { $0.id == state.liveSelectedEffectID && $0.type == "external_plugin" })
                    if !currentIsExternal {
                        state.liveSelectedEffectID = state.liveEffects.first(where: { $0.type == "external_plugin" })?.id
                    }
                }
                state.activePluginModal = .missing(pluginName: item.name)
            }
            Button("Xem nhật ký") {
                state.openPluginLog(item)
            }
        }
    }

    func handleRowAction(_ item: PluginRowItem) {
        switch item.status {
        case .ready, .partial, .manualOnly:
            state.dispatchPluginUIAction("plugin.ui.detail", payload: ["installationId": item.id])
            state.activePluginModal = .detail(pluginID: item.id)
        case .unscanned, .failed:
            state.dispatchPluginUIAction("plugin.ui.scan", payload: ["installationId": item.id], message: "Đang quét \(item.name)…")
        case .scanning, .queued:
            state.dispatchPluginUIAction("plugin.ui.jobCancel", payload: ["jobId": item.id, "installationId": item.id], message: "Đã hủy quét \(item.name)")
        case .paused:
            state.dispatchPluginUIAction("plugin.ui.jobResume", payload: ["jobId": item.id, "installationId": item.id], message: "Tiếp tục quét \(item.name)")
            if StudioRenderEnvironment.isSnapshotMode {
                state.resumeMockBatchScan()
            }
        }
    }
}
