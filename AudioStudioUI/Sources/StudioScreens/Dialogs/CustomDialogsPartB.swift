import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct CustomDialogsPartB: View {
    public var state: StudioUIState
    public let artboard: ArtboardID
    public var sidebarWidth: CGFloat
    @State private var presetName = ""
    @State private var autoTimeText = "01:12.000"
    @State private var autoValueText = "+0,8 dB"
    @State private var batchModeLabel = ""
    @State private var batchStyleSelection: String? = nil
    @State private var batchAutoExport: Bool? = nil

    private func parseAutomationFrame(_ raw: String, sampleRate: Int) -> Int64 {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let sr = Double(max(8000, sampleRate))
        let parts = trimmed.split(separator: ":")
        if parts.count == 2, let mins = Double(parts[0]), let secs = Double(parts[1]) {
            return Int64(max(0.0, (mins * 60.0 + secs) * sr).rounded())
        }
        if let secs = Double(trimmed) {
            return Int64(max(0.0, secs * sr).rounded())
        }
        return 0
    }

    public init(state: StudioUIState, artboard: ArtboardID, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.artboard = artboard
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        switch artboard {
        case .a112_reset_settings:
            simpleFieldDialog("Khôi phục cài đặt?", "Chỉ đặt lại cấu hình ứng dụng; không xóa dự án, model hoặc kết quả.", .general, [
                ("Phạm vi", "Cài đặt ứng dụng"), ("Dữ liệu âm thanh", "Giữ nguyên")
            ], secondary: ("Hủy", 100), primary: ("Khôi phục", .danger, 140))

        case .a113_app_update:
            simpleFieldDialog("Cập nhật ứng dụng", "Kiểm tra tương thích và chữ ký trước khi cài đặt.", .diagnostics, [
                ("Phiên bản", "Theo bản phát hành đã xác minh"), ("Dự án", "Lưu trước khi cập nhật")
            ], secondary: ("Để sau", 100), primary: ("Kiểm tra cập nhật", .primary, 175))

        case .a114_permission:
            simpleFieldDialog("Cần quyền truy cập thư mục", "Chọn lại thư mục bằng hộp thoại macOS để cấp quyền.", .overview, [
                ("Thư mục", "~/Music/Audio Studio"), ("Trạng thái", "Chưa có quyền ghi")
            ], secondary: ("Chỉ xem", 100), primary: ("Chọn thư mục", .primary, 160))

        case .a115_save_preset:
            if StudioRenderEnvironment.isSnapshotMode {
                simpleFieldDialog("Lưu cấu hình xử lý", "Cấu hình lưu mục tiêu và chính sách, không ghi đè bản nhạc.", .overview, [
                    ("Tên cấu hình", "Vocal tự nhiên"), ("Phạm vi", "Mục tiêu và chính sách xử lý")
                ], secondary: ("Hủy", 100), primary: ("Lưu cấu hình", .primary, 155))
            } else {
                ModalBackdropContainer(state:state,backdrop:.overview,width:800,height:340,sidebarWidth:sidebarWidth) {
                    VStack(alignment:.leading,spacing:16) {
                        header("Lưu cấu hình xử lý","Lưu mục tiêu và thông số hiện tại; không kế thừa quyền pitch/timing hoặc đường dẫn nguồn.")
                        TextField("Tên cấu hình",text:$presetName).textFieldStyle(.roundedBorder)
                        Spacer()
                        HStack {
                            Spacer()
                            StudioButton("Hủy",kind:.secondary,width:100,height:36) { state.activeDialog=nil }
                            StudioButton("Lưu cấu hình",kind:.primary,width:155,height:36,isDisabled:state.livePresetBusy || presetName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) {
                                state.dispatchAction("preset.save",payload:["name":presetName])
                            }
                        }
                    }.padding(24).frame(height:340)
                }
            }

        case .a116_shortcuts:
            ModalBackdropContainer(state: state, backdrop: .general, width: 760, height: 550, sidebarWidth: sidebarWidth) {
                VStack(alignment: .leading, spacing: 14) {
                    header("Phím tắt", "Các phím tắt theo macOS; Space không chặn nhập văn bản.")
                    ForEach([
                        ("Dự án mới", "⌘ N"),
                        ("Nhập âm thanh", "⌘ O"),
                        ("Lưu", "⌘ S"),
                        ("Hoàn tác / Làm lại", "⌘ Z / ⇧ ⌘ Z"),
                        ("Phát / dừng", "Space"),
                        ("Cài đặt", "⌘ ,"),
                        ("Đóng hộp thoại", "Esc")
                    ], id: \.0) { label, key in
                        HStack {
                            Text(label).studioFont(14).foregroundStyle(StudioColors.ink)
                            Spacer()
                            Text(key).studioFont(14, weight: .medium).foregroundStyle(StudioColors.muted)
                        }
                        .frame(height: 36)
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                    }
                    Spacer(minLength: 0)
                    HStack {
                        Spacer()
                        StudioButton("Đóng", kind: .primary, width: 100, height: 36) { state.activeDialog = nil }
                    }
                }
                .padding(24)
                .frame(height: 550)
            }

        case .a123_timing_permission:
            let liveTrack = StudioRenderEnvironment.isSnapshotMode
                ? nil
                : (state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first)
            let liveRangeText: String = {
                guard let tr = liveTrack else { return "01:12–01:18" }
                let secs = max(1, Int(tr.durationSec.rounded()))
                return String(format: "00:00–%02d:%02d", secs / 60, secs % 60)
            }()
            ModalBackdropContainer(state: state, backdrop: .overview, width: 800, height: 420, sidebarWidth: sidebarWidth) {
                VStack(alignment: .leading, spacing: 14) {
                    header("Cho phép chỉnh nhịp biểu diễn?", "Chỉ áp dụng cho vùng đã chọn; không cấp quyền chỉnh pitch.")
                    StudioControlRow(label: "Track", value: StudioRenderEnvironment.isSnapshotMode ? "Lead Vocal" : (liveTrack?.name ?? "Lead Vocal"))
                    StudioControlRow(label: "Vùng", value: StudioRenderEnvironment.isSnapshotMode ? "01:12–01:18" : liveRangeText)
                    StudioCheckbox("Giữ đặc trưng giọng", isChecked: Binding(
                        get: { state.dialogCheckboxValues["timing.preserveVocal", default: true] },
                        set: { state.dialogCheckboxValues["timing.preserveVocal"] = $0 }
                    ))
                    Spacer(minLength: 0)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Spacer()
                        StudioButton("Giữ nguyên", kind: .secondary, width: 120, height: 36) { state.activeDialog = nil }
                        StudioButton("Cho phép chỉnh timing", kind: .primary, width: 210, height: 36) {
                            state.activeDialog = nil
                            if StudioRenderEnvironment.isSnapshotMode {
                                state.dispatchMockAction("timing.allow", message: "Đã cho phép chỉnh timing")
                            } else {
                                let tr = state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first
                                let endFrame = Int(max(1.0, (tr?.durationSec ?? 1.0) * Double(tr?.sampleRate ?? 48000)))
                                state.dispatchAction("timing.allow", payload: [
                                    "trackId": tr?.id ?? "",
                                    "sourceHash": tr?.sha256 ?? "",
                                    "startFrame": "0",
                                    "endFrame": String(endFrame),
                                ])
                            }
                        }
                    }
                }.padding(24).frame(height: 420)
            }

        case .a128_automation_point:
            ModalBackdropContainer(state: state, backdrop: .overview, width: 800, height: 510, sidebarWidth: sidebarWidth) {
                VStack(alignment: .leading, spacing: 14) {
                    header("Điểm automation", "Chỉnh theo frame; kiểm tra bounds và nội suy trước khi lưu.")
                    StudioControlRow(label: "Tham số", value: "Gain vocal")
                    StudioControlRow(
                        label: "Thời điểm",
                        value: StudioRenderEnvironment.isSnapshotMode ? "01:12.000" : autoTimeText,
                        kind: .input,
                        onChangeText: { autoTimeText = $0 }
                    )
                    StudioControlRow(
                        label: "Giá trị",
                        value: StudioRenderEnvironment.isSnapshotMode ? "+0,8 dB" : autoValueText,
                        kind: .input,
                        onChangeText: { autoValueText = $0 }
                    )
                    StudioControlRow(label: "Nội suy", value: "Linear")
                    StudioControlRow(label: "Khóa điểm", value: state.dialogCheckboxValues["automation.lockPoint", default: true] ? "Bật" : "Tắt", kind: .toggle) {
                        state.dialogCheckboxValues["automation.lockPoint"] = $0
                    }
                    Spacer(minLength: 0)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Spacer()
                        StudioButton("Hủy", kind: .secondary, width: 100, height: 36) { state.activeDialog = nil }
                        StudioButton("Lưu điểm", kind: .primary, width: 140, height: 36) {
                            state.activeDialog = nil
                            if StudioRenderEnvironment.isSnapshotMode {
                                state.dispatchMockAction("automation.savePoint", message: "Đã lưu điểm automation")
                            } else {
                                let frame = parseAutomationFrame(autoTimeText, sampleRate: state.liveProjectSampleRate)
                                let dbVal = EffectParamCodec.parsePhysicalNumber(autoValueText) ?? 0.8
                                let locked = state.dialogCheckboxValues["automation.lockPoint", default: true]
                                state.dispatchAction("automation.savePoint", payload: [
                                    "effectId": state.liveSelectedEffectID ?? "",
                                    "operation": "upsert",
                                    "frame": String(frame),
                                    "value": String(dbVal),
                                    "locked": locked ? "true" : "false",
                                ])
                            }
                        }
                    }
                }.padding(24).frame(height: 510)
            }

        case .a130_export_codec:
            ModalBackdropContainer(state: state, backdrop: .result, width: 800, height: 460, sidebarWidth: sidebarWidth) {
                VStack(alignment: .leading, spacing: 14) {
                    header("Thông số codec", "Chỉ hiển thị tùy chọn hợp lệ của encoder đã kiểm tra.")
                    StudioControlRow(label: "Định dạng", value: "MP3")
                    StudioControlRow(label: "Bitrate", value: "320 kbps · CBR")
                    StudioControlRow(label: "Sample rate", value: "48 kHz")
                    StudioControlRow(label: "Kênh", value: "Stereo")
                    StudioCheckbox("Giải mã và kiểm tra True Peak sau mã hóa", isChecked: Binding(
                        get: { state.dialogCheckboxValues["export.verifyTruePeak", default: true] },
                        set: { state.dialogCheckboxValues["export.verifyTruePeak"] = $0 }
                    ))
                    Spacer(minLength: 0)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Spacer()
                        StudioButton("Hủy", kind: .secondary, width: 100, height: 36) { state.activeDialog = nil }
                        StudioButton("Lưu cấu hình", kind: .primary, width: 145, height: 36) {
                            state.activeDialog = nil
                            state.dispatchMockAction("export.saveCodec", message: "Đã lưu cấu hình codec")
                        }
                    }
                }.padding(24).frame(height: 460)
            }

        case .a131_device_error:
            ModalBackdropContainer(state: state, backdrop: .result, width: 740, height: 365, sidebarWidth: sidebarWidth) {
                VStack(alignment: .leading, spacing: 14) {
                    header("Thiết bị phát không khả dụng", "Chọn thiết bị khác. Kết quả xử lý không bị thay đổi.")
                    StudioControlRow(label: "Thiết bị", value: "Mặc định hệ thống")
                    Spacer(minLength: 0)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Spacer()
                        StudioButton("Đóng", kind: .secondary, width: 100, height: 36) { state.activeDialog = nil }
                        StudioButton("Thử phát lại", kind: .primary, width: 150, height: 36) {
                            state.activeDialog = nil
                            state.dispatchMockAction("audio.retryPlayback", message: "Đang thử kết nối lại thiết bị phát")
                        }
                    }
                }.padding(24).frame(height: 365)
            }

        case .a136_batch_job:
            let editingJob = StudioRenderEnvironment.isSnapshotMode
                ? nil
                : (state.queueJobs.first(where: { $0.id == state.liveEditingQueueJobID }) ?? state.queueJobs.first(where: { $0.kind == .audio && $0.runtimeState == "queued" }))
            let frozen = state.liveQueuedIntentJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            let frozenMode = ["fast":"Nhanh", "smart":"Thông minh", "professional":"Chuyên nghiệp"][frozen["mode"] as? String ?? "smart"] ?? "Thông minh"
            let activeStyle = batchStyleSelection ?? (frozen["styleTarget"] as? String ?? "balanced")
            ModalBackdropContainer(state: state, backdrop: .overview, width: 800, height: 490, sidebarWidth: sidebarWidth) {
                VStack(alignment: .leading, spacing: 14) {
                    header("Chỉnh công việc hàng đợi", "Chỉ thay snapshot của tác vụ đang chờ; tác vụ đang chạy không đổi.")
                    StudioControlRow(label: "Dự án", value: StudioRenderEnvironment.isSnapshotMode ? "Acoustic Session" : (editingJob?.title ?? state.selectedProjectName))
                    StudioControlRow(label: "Công việc", value: StudioRenderEnvironment.isSnapshotMode ? "Mix & Master" : (["mix_master":"Mix & Master", "mix_only":"Chỉ Mixing", "master_only":"Chỉ Mastering", "restore_only":"Chỉ phục hồi", "separate_only":"Chỉ tách nhạc"][frozen["task"] as? String ?? "mix_master"] ?? "Mix & Master"))
                    StudioControlRow(
                        label: "Chế độ",
                        value: StudioRenderEnvironment.isSnapshotMode ? "Thông minh" : (batchModeLabel.isEmpty ? frozenMode : batchModeLabel),
                        kind: .select,
                        options: StudioRenderEnvironment.isSnapshotMode ? [] : ["Nhanh", "Thông minh", "Chuyên nghiệp"],
                        onSelectOption: { batchModeLabel = $0 }
                    )
                    StudioControlRow(
                        label: "Phong cách",
                        value: StudioRenderEnvironment.isSnapshotMode ? "Tự động" : activeStyle,
                        kind: .select,
                        options: StudioRenderEnvironment.isSnapshotMode ? [] : ["balanced", "warm", "bright", "punchy", "wide", "vocal_focus", "natural", "reference_match", "custom"],
                        onSelectOption: { batchStyleSelection = $0 }
                    )
                    let autoExportOn = batchAutoExport ?? state.liveQueuedAutoExport
                    StudioControlRow(label: "Xuất tự động", value: autoExportOn ? "Bật" : "Tắt", kind: .toggle) { on in
                        batchAutoExport = on
                    }
                    Spacer(minLength: 0)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Spacer()
                        StudioButton("Hủy", kind: .secondary, width: 100, height: 36) {
                            batchAutoExport = nil; batchModeLabel = ""; batchStyleSelection = nil
                            state.liveEditingQueueJobID = nil
                            state.activeDialog = nil
                        }
                        StudioButton("Lưu tác vụ", kind: .primary, width: 140, height: 36) {
                            state.activeDialog = nil
                            if StudioRenderEnvironment.isSnapshotMode {
                                state.dispatchMockAction("queue.saveJob", message: "Đã lưu tác vụ hàng đợi")
                            } else {
                                let jid = editingJob?.id ?? state.liveEditingQueueJobID ?? state.liveActiveJobID ?? ""
                                state.liveEditingQueueJobID = nil
                                let canonicalMode: String = switch (batchModeLabel.isEmpty ? frozenMode : batchModeLabel) {
                                case "Nhanh": "fast"
                                case "Chuyên nghiệp": "professional"
                                default: "smart"
                                }
                                state.dispatchAction("queue.saveJob", payload: [
                                    "jobId": jid,
                                    "mode": canonicalMode,
                                    "styleTarget": activeStyle,
                                    "autoExport": autoExportOn ? "true" : "false",
                                ])
                                batchAutoExport = nil; batchModeLabel = ""; batchStyleSelection = nil
                            }
                        }
                    }
                }.padding(24).frame(height: 490)
                .onAppear { batchAutoExport = nil; batchModeLabel = ""; batchStyleSelection = nil }
            }

        case .a139_export_restored:
            ModalBackdropContainer(state: state, backdrop: .result, width: 800, height: 460, sidebarWidth: sidebarWidth) {
                VStack(alignment: .leading, spacing: 14) {
                    header("Xuất bản phục hồi", "Công việc chỉ phục hồi: không tự mixing/mastering; giữ kênh nguồn.")
                    StudioControlRow(label: "Đầu ra", value: "Bản phục hồi")
                    StudioControlRow(label: "Định dạng", value: "WAV 24-bit")
                    StudioControlRow(label: "Sample rate", value: "Theo nguồn")
                    StudioControlRow(label: "Kênh", value: "Theo nguồn")
                    Spacer(minLength: 0)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Spacer()
                        StudioButton("Hủy", kind: .secondary, width: 100, height: 36) { state.activeDialog = nil }
                        StudioButton("Xuất bản phục hồi", kind: .primary, width: 195, height: 36) {
                            state.activeDialog = nil
                            state.dispatchMockAction("export.restored", message: "Đã xuất bản phục hồi WAV 24-bit")
                        }
                    }
                }.padding(24).frame(height: 460)
            }

        default:
            EmptyView()
        }
    }

    private func header(_ title: String, _ bodyText: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).studioFont(21, weight: .semibold).foregroundStyle(StudioColors.ink)
                Spacer()
                Button { state.activeDialog = nil } label: {
                    StudioIcon(.close, size: 20, color: StudioColors.muted)
                }.buttonStyle(.plain)
            }
            Text(bodyText).studioFont(13).foregroundStyle(StudioColors.muted)
        }
    }

    private func simpleFieldDialog(
        _ title: String,
        _ bodyText: String,
        _ backdrop: DialogBackdropKind,
        _ fields: [(String, String)],
        secondary: (String, CGFloat),
        primary: (String, StudioButtonKind, CGFloat)
    ) -> some View {
        ModalBackdropContainer(state: state, backdrop: backdrop, width: 760, height: 390, sidebarWidth: sidebarWidth) {
            VStack(alignment: .leading, spacing: 14) {
                header(title, bodyText)
                ForEach(fields, id: \.0) { k, v in
                    StudioField(label: k, value: v, isDropdown: false)
                }
                Spacer(minLength: 0)
                Rectangle().fill(StudioColors.line).frame(height: 1)
                HStack(spacing: 10) {
                    Spacer()
                    StudioButton(secondary.0, kind: .secondary, width: secondary.1, height: 36) { state.activeDialog = nil }
                    StudioButton(primary.0, kind: primary.1, width: primary.2, height: 36) {
                        state.activeDialog = nil
                        if !StudioRenderEnvironment.isSnapshotMode {
                            if artboard == .a112_reset_settings {
                                state.dispatchAction("settings.reset", payload: ["revision": String(state.liveSettingsRevision)])
                            } else if artboard == .a113_app_update {
                                state.dispatchAction("appUpdate.check")
                            } else if artboard == .a114_permission {
                                state.dispatchAction("storage.move", payload: ["kind": "project"])
                            }
                        }
                    }
                }
            }.padding(24).frame(height: 390)
        }
    }
}
