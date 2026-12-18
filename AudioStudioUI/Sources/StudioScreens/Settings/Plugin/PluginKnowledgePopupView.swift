import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct PluginKnowledgePopupView: View {
    public var state: StudioUIState
    public let plugin: PluginRowItem
    public var sidebarWidth: CGFloat

    @State private var selectedPolicy: String
    @State private var selectedFormat: String

    public init(
        state: StudioUIState,
        plugin: PluginRowItem = PluginFixtures.defaultLibraryRows[1],
        sidebarWidth: CGFloat = StudioMetrics.sidebarWidth
    ) {
        self.state = state
        self.plugin = plugin
        self.sidebarWidth = sidebarWidth
        self._selectedPolicy = State(initialValue: plugin.policy)
        self._selectedFormat = State(initialValue: plugin.format)
    }

    private var livePlugin: PluginRowItem {
        if StudioRenderEnvironment.isSnapshotMode { return plugin }
        return state.pluginItems.first(where: { $0.id == plugin.id }) ?? plugin
    }

    public var body: some View {
        let current = livePlugin
        ZStack {
            if StudioRenderEnvironment.isSnapshotMode || state.pinnedArtboard != nil {
                PluginLibraryView(state: state, sidebarWidth: sidebarWidth)
            }

            StudioColors.pluginScrim
                .ignoresSafeArea()
                .onTapGesture {
                    state.activePluginModal = nil
                }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(plugin.name)
                            .studioFont(20, weight: .semibold)
                            .foregroundStyle(StudioColors.pluginInk)
                            .lineLimit(1)
                        Text("\(plugin.vendor) · \(selectedFormat)")
                            .studioFont(12)
                            .foregroundStyle(StudioColors.pluginSub)
                    }
                    Spacer()
                    if !StudioRenderEnvironment.isSnapshotMode && !plugin.alternateFormats.isEmpty {
                        Menu {
                            ForEach([plugin.format] + plugin.alternateFormats, id: \.self) { fmt in
                                Button(fmt) { selectedFormat = fmt }
                            }
                        } label: {
                            Text(selectedFormat)
                                .studioFont(11, weight: .medium)
                                .foregroundStyle(StudioColors.pluginInk)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .background(RoundedRectangle(cornerRadius: 6).fill(StudioColors.pluginSide))
                        }
                        .menuStyle(.borderlessButton)
                        .padding(.trailing, 8)
                    }
                    Button {
                        state.dispatchPluginUIAction("plugin.ui.closeDetail")
                        state.activePluginModal = nil
                    } label: {
                        Text("×")
                            .studioFont(20)
                            .foregroundStyle(StudioColors.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Đóng")
                }
                .padding(.bottom, 12)

                let statusColor: Color = current.status == .ready ? StudioColors.pluginGreen : (current.status == .failed ? StudioColors.pluginRed : StudioColors.muted)
                let statusLine = current.status == .ready ? "Sẵn sàng sử dụng tự động" : current.status.rawValue
                Text(statusLine)
                    .studioFont(14, weight: .medium)
                    .foregroundStyle(statusColor)
                    .padding(.bottom, 12)

                Rectangle().fill(StudioColors.pluginRowDivider).frame(height: 1)
                    .padding(.bottom, 12)

                Text("Chức năng đã xác minh")
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                    .padding(.bottom, 4)
                Text(current.verifiedCapabilities)
                    .studioFont(14)
                    .foregroundStyle(StudioColors.pluginInk)
                    .padding(.bottom, 12)

                if !StudioRenderEnvironment.isSnapshotMode && current.status == .failed {
                    HStack(spacing: 8) {
                        Text("Quét thất bại hoặc thiếu tệp plugin.")
                            .studioFont(12)
                            .foregroundStyle(StudioColors.pluginRed)
                        Spacer()
                        Button("Liên kết lại") {
                            state.activePluginModal = .missing(pluginName: current.name)
                        }
                        .buttonStyle(.plain)
                        .studioFont(12, weight: .semibold)
                        .foregroundStyle(StudioColors.pluginInk)
                    }
                    .padding(.bottom, 10)
                }

                HStack {
                    Text("Kiến thức")
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                    Spacer()
                    Text(current.knowledgeStatus)
                        .studioFont(13)
                        .foregroundStyle(StudioColors.pluginInk)
                }
                .padding(.bottom, 12)

                HStack {
                    Text("Chính sách sử dụng")
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                    Spacer()
                    if StudioRenderEnvironment.isSnapshotMode {
                        HStack {
                            Spacer()
                            Text(selectedPolicy)
                                .studioFont(13, weight: .medium)
                                .foregroundStyle(StudioColors.pluginInk)
                            Spacer()
                            StudioIcon(.down, size: 12, color: StudioColors.muted)
                        }
                        .padding(.horizontal, 10)
                        .frame(width: 134, height: 32)
                        .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.bg))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.pluginBorder, lineWidth: 1))
                    } else {
                        Menu {
                            ForEach(["Tự động", "Ưu tiên", "Chỉ thủ công", "Vô hiệu hóa"], id: \.self) { pol in
                                Button(pol) {
                                    selectedPolicy = pol
                                    let mappedPol = switch pol {
                                    case "Tự động": "auto"
                                    case "Ưu tiên": "prefer"
                                    case "Chỉ thủ công": "manual_only"
                                    default: "disabled"
                                    }
                                    state.dispatchPluginUIAction("plugin.ui.setPolicy", payload: ["installationId": plugin.id, "policy": mappedPol], message: "Đã lưu chính sách: \(pol)")
                                }
                            }
                        } label: {
                            HStack {
                                Text(selectedPolicy)
                                    .studioFont(13, weight: .medium)
                                    .foregroundStyle(StudioColors.pluginInk)
                                Spacer()
                                StudioIcon(.down, size: 12, color: StudioColors.muted)
                            }
                            .padding(.horizontal, 10)
                            .frame(width: 134, height: 32)
                            .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.bg))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.pluginBorder, lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 134, height: 32)
                    }
                }
                .padding(.bottom, 14)

                Rectangle().fill(StudioColors.pluginRowDivider).frame(height: 1)
                    .padding(.bottom, 12)

                HStack(spacing: 8) {
                    Button {
                        state.openPluginLog(plugin)
                    } label: {
                        Text("Xem nhật ký")
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    StudioButton("Quét lại", kind: .secondary, width: 82, height: 32, pluginStyle: true) {
                        state.activePluginModal = nil
                        state.dispatchPluginUIAction("plugin.ui.scan", payload: ["installationId": plugin.id], message: "Đã đưa \(plugin.name) vào hàng đợi quét lại")
                    }
                    StudioButton("Đóng", kind: .primary, width: 82, height: 32, pluginStyle: true) {
                        state.dispatchPluginUIAction("plugin.ui.closeDetail")
                        state.activePluginModal = nil
                    }
                }
            }
            .padding(24)
            .frame(width: 440)
            .frame(height: StudioRenderEnvironment.isSnapshotMode ? 282 : nil)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
        .onAppear { if !StudioRenderEnvironment.isSnapshotMode { state.dispatchPluginUIAction("plugin.ui.detail", payload: ["installationId": plugin.id]) } }
        .onChange(of: livePlugin.policy) { _, policy in selectedPolicy = policy }
    }
}
