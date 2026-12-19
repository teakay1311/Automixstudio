import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct RefineWorkspaceView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    @State private var promptText = StudioRenderEnvironment.isSnapshotMode ? "Vocal rõ hơn nhưng vẫn tự nhiên." : ""
    @State private var activeChip = "Giữ tự nhiên"

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: StudioRenderEnvironment.isSnapshotMode ? "Beat + Vocal · 2 track · 48 kHz · Đã lưu" : "\(state.liveTracks.count) track · \(state.liveProjectSampleRate) Hz",
            headerMode: .project(activeTab: .results, isLocked: false),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectProjectTab: { state.selectProjectTab($0) },
            onAddFile: { state.requestImportAudio() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.t("Tinh chỉnh bản nhạc"))
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    Text(state.t("Thay đổi theo cảm nhận hoặc mô tả yêu cầu. Nghe thử trước khi lưu phiên bản."))
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                }

                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach([
                            ("vocal","Độ rõ giọng hát",65),
                            ("bass","Âm trầm",50),
                            ("space","Không gian",50),
                            ("punch","Lực & độ động",45)
                        ], id: \.0) { key,label,fixture in
                            let value=StudioRenderEnvironment.isSnapshotMode ? fixture : (state.liveIntentGoals[key] ?? 50)
                            let fixtureValue=key=="vocal" ? "Rõ hơn · 65%" : (key=="punch" ? "Mềm hơn · 45%" : "Cân bằng · 50%")
                            StudioControlRow(label:label,value:StudioRenderEnvironment.isSnapshotMode ? fixtureValue : "\(value)%",kind:.slider,isDisabled:state.liveIntentApplying,sliderProgress:CGFloat(value)/100,onChangeProgress: { progress in
                                state.setIntentGoal(key,value:Int((progress*100).rounded()))
                            })
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            Text(state.t("Bạn muốn điều chỉnh bài nhạc như thế nào?"))
                                .studioFont(13)
                                .foregroundStyle(StudioColors.muted)
                            if StudioRenderEnvironment.isSnapshotMode {
                                Text(promptText)
                                    .studioFont(15)
                                    .foregroundStyle(StudioColors.ink)
                            } else {
                                TextField(state.t("Mô tả yêu cầu…"), text: $promptText)
                                    .textFieldStyle(.plain)
                                    .studioFont(15)
                                    .foregroundStyle(StudioColors.ink)
                            }
                            HStack {
                                Spacer()
                                StudioButton("Phân tích yêu cầu", kind: .secondary, width: 175, height: 30) {
                                    if !StudioRenderEnvironment.isSnapshotMode {
                                        state.dispatchAction("intent.parse", payload: ["text": promptText])
                                    } else {
                                        state.activeDialog = .a58_natural_language
                                    }
                                }
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 9).fill(StudioColors.bg))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(StudioColors.line, lineWidth: 1))

                        StudioPillTabs(labels: ["Bớt chói", "Bass mạnh hơn", "Giữ tự nhiên"], active: activeChip) {
                            activeChip = $0
                            if !StudioRenderEnvironment.isSnapshotMode {
                                promptText = $0 == "Giữ tự nhiên" ? "tự nhiên" : ($0 == "Bass mạnh hơn" ? "bass mạnh hơn" : "giảm chói")
                            }
                        }

                        StudioButton("Đặt lại tinh chỉnh", kind: .secondary, width: 170, height: 36) {
                            promptText=""
                            state.dispatchAction("intent.reset")
                        }
                    }
                    .frame(width: 695)

                    Rectangle().fill(StudioColors.line).frame(width: 1, height: 540)

                    VStack(alignment: .leading, spacing: 16) {
                        Text(state.t("Kế hoạch tinh chỉnh"))
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)

                        let steps=StudioRenderEnvironment.isSnapshotMode ? ["Gain vocal: tăng nhẹ","Masking: giảm có kiểm soát","EQ: ưu tiên độ rõ","Pitch / timing: giữ nguyên"] : [
                            "Vocal: \(state.liveIntentGoals["vocal"] ?? 50)% · Bass: \(state.liveIntentGoals["bass"] ?? 50)%",
                            state.t("Không gian") + ": \(state.liveIntentGoals["space"] ?? 50)% · " + state.t("Lực") + ": \(state.liveIntentGoals["punch"] ?? 50)%",
                            state.liveIntentStatus ?? state.t("Chưa phân tích yêu cầu"),
                            state.t("Pitch / timing: giữ quyền đã xác nhận")
                        ]
                        ForEach(steps,id:\.self) { step in
                            HStack(spacing:10) {
                                if StudioRenderEnvironment.isSnapshotMode { StudioIcon(.check,size:17,color:StudioColors.green) }
                                Text(step).studioFont(13).foregroundStyle(StudioColors.ink)
                            }
                        }

                        Text(state.t("Cả thanh chỉnh cảm nhận và yêu cầu tiếng Việt đều cập nhật cùng một kế hoạch. Không cộng dồn hiệu ứng trùng lặp."))
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                            .padding(.top, 12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Áp dụng & xử lý lại",
                secondaryTitle: "Nghe thử nhanh",
                isPlaying: state.isPlaying,
                showAB: true,
                abSelected: state.abSelection,
                abStatusText: StudioRenderEnvironment.isSnapshotMode ? nil : state.loudnessStatusText,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSelectAB: { side in
                    state.abSelection = side
                    if !StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchAction("playback.selectAB", payload: ["side": side])
                    }
                },
                onSecondary: { state.dispatchMockAction("processing.preview") },
                onPrimary: {
                    if !StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchAction("intent.apply", payload: ["text":promptText,"processAfterApply":"true"])
                    } else {
                        state.currentRoute = .results(stale: false)
                    }
                }
            )
        }
        .onChange(of: state.liveProjectId) { _, _ in
            if !StudioRenderEnvironment.isSnapshotMode {
                promptText = ""
                activeChip = "Giữ tự nhiên"
            }
        }
    }
}
