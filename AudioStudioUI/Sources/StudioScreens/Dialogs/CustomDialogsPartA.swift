import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct CustomDialogsPartA: View {
    public var state: StudioUIState
    public let artboard: ArtboardID
    public var sidebarWidth: CGFloat
    @State private var activeStemTab = "Vocal"
    @State private var advPluginPolicy = "inherit"
    @State private var advIntensity: CGFloat = 0.5
    @State private var refMatchStrength: CGFloat = 0.5
    @State private var preserveDynamics = true
    @State private var dialogRevision = 0
    @State private var dialogProjectID = ""
    @State private var modeDraft: [String: String] = [:]

    // These are persisted instances, not project-wide DSP defaults. Never apply
    // a group choice to an unrelated effect or grant pitch/timing consent.
    private func instances(_ group: String) -> [LiveEffectItem] {
        let types: Set<String>
        switch group {
        case "Phục hồi": types = Set(StudioRegistryStore.shared.effectGroups(forArtboardNumber: 12).map(\.id))
        case "EQ": types = ["parametric_eq", "dynamic_eq"]
        case "Dynamics": types = ["compressor", "multiband", "gate", "expander", "transient", "parallel_compression", "deesser"]
        case "Spectral Masking": types = ["spectral_masking"]
        case "Stereo": types = ["stereo"]
        case "Pitch correction": types = ["pitch"]
        case "Timing nghệ thuật": types = ["timing"]
        case "Reference Mastering": types = ["reference"]
        case "Saturation": types = ["saturation"]
        default: types = []
        }
        return state.liveEffects.filter { types.contains($0.type) }
    }

    private func advancedRow(_ name: String) -> some View {
        let snapshot = StudioRenderEnvironment.isSnapshotMode
        let rows = instances(name)
        let labels = ["auto": "Tự động", "manual": "Thủ công", "off": "Tắt"]
        let off = ["Pitch correction", "Timing nghệ thuật", "Reference Mastering", "Saturation"].contains(name)
        let modes = Set(rows.map { modeDraft[$0.id] ?? $0.mode })
        // Registry screen.033.effect.setMode takes one concrete effectId.
        // Multiple instances must never turn one selection into a bulk edit.
        var choices: [(title: String, id: String, mode: String)] = []
        for (index, row) in rows.enumerated() {
            guard !row.pluginLocked, row.nativeParamLocks.isEmpty, !row.bands.contains(where: \.locked) else { continue }
            let target = row.targetId == state.liveMasterBusID ? "Master" :
                state.liveTracks.first(where: { $0.id == row.targetId })?.name ?? row.targetId
            let prefix = rows.count == 1 ? "" : "\(index + 1). \(target) · \(row.type) · "
            for mode in ["auto", "manual", "off"] {
                choices.append((prefix + (labels[mode] ?? mode), row.id, mode))
            }
        }
        let status = rows.isEmpty ? (name == "Tách stem" ? "Chọn công việc" : (name == "Automation" ? "Chỉnh trên timeline" : "Chưa có hiệu ứng"))
            : (modes.count > 1 ? "Nhiều chế độ" : labels[modes.first ?? ""] ?? "—")
        let locked = !rows.isEmpty && choices.isEmpty
        return StudioControlRow(
            label: rows.count > 1 && !snapshot ? "\(name) (\(rows.count))" : name,
            value: snapshot ? (off ? "Tắt" : "Tự động") : (locked ? status + " · Khóa" : status),
            kind: .select, isDisabled: !snapshot && choices.isEmpty,
            options: snapshot ? [] : choices.map(\.title),
            onSelectOption: { selected in
                guard let choice = choices.first(where: { $0.title == selected }),
                      let row = rows.first(where: { $0.id == choice.id }) else { return }
                modeDraft[row.id] = row.mode == choice.mode ? nil : choice.mode
            })
    }

    public init(state: StudioUIState, artboard: ArtboardID, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.artboard = artboard
        self.sidebarWidth = sidebarWidth
        if !StudioRenderEnvironment.isSnapshotMode {
            _advIntensity = State(initialValue: CGFloat(state.savedProcessingIntensity) / 100)
            _refMatchStrength = State(initialValue: CGFloat(state.savedReferenceStrength) / 100)
        }
    }

    private func submitRoleDraft(neutral: Bool) {
        guard let context = state.liveRoleContext, let attempt = state.liveRoleAttempt else { return }
        state.dispatchAction("track.setRoles", payload: ["roleConfirmation": context.uuidString,
            "roleConfirmationAttempt": attempt.uuidString, "neutral": String(neutral)])
    }

    public var body: some View {
        switch artboard {
        case .a30_import:
            dialogFrame(title: "Nhập âm thanh", bodyText: "Thêm hoặc bỏ file, kiểm tra định dạng và nhận diện vai trò.", width: 820, height: 505, backdrop: .overview) {
                StudioField(label: "Dạng đầu vào", value: "Tự nhận diện")
                ForEach([
                    ("Lead Vocal.wav", "Mono · 48 kHz", "Hợp lệ", true),
                    ("Instrumental.wav", "Stereo · 48 kHz", "Hợp lệ", true),
                    ("Take_04.wav", "Không giải mã được", "Bỏ qua", false)
                ], id: \.0) { name, desc, st, ok in
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).studioFont(14, weight: .medium).foregroundStyle(StudioColors.ink)
                            Text(desc).studioFont(12).foregroundStyle(StudioColors.muted)
                        }
                        Spacer()
                        Text(st).studioFont(12).foregroundStyle(ok ? StudioColors.green : StudioColors.red)
                        StudioIcon(.trash, size: 18, color: StudioColors.muted).padding(.leading, 12)
                    }.frame(height: 54)
                }
                StudioButton("Thêm file", kind: .secondary, icon: .plus, width: 140, height: 36) {
                    state.dispatchMockAction("import.addFile", message: "Mở hộp thoại chọn file âm thanh")
                }
            } actions: {
                StudioButton("Hủy", kind: .secondary, width: 100, height: 36) { state.activeDialog = nil }
                StudioButton("Nhập 2 file hợp lệ", kind: .primary, width: 180, height: 36) {
                    state.activeDialog = nil
                    state.dispatchMockAction("import.confirm", message: "Đã nhập 2 file hợp lệ")
                }
            }

        case .a31_track_classify:
            dialogFrame(title: "Xác nhận vai trò track", bodyText: "Chỉ cần xác nhận những track có kết quả phân loại chưa chắc chắn.", width: 820, height: 450, backdrop: .multi) {
                if StudioRenderEnvironment.isSnapshotMode {
                    StudioControlRow(label: "Take_03.wav", value: "Giọng bè")
                    StudioControlRow(label: "Take_04.wav", value: "Nhạc cụ khác")
                    StudioControlRow(label: "Room.wav", value: "Ambience")
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(state.liveRoleChoices) { row in
                                HStack {
                                    Text(row.name).studioFont(14).foregroundStyle(StudioColors.ink)
                                    Spacer()
                                    Picker(state.t("Vai trò"), selection: Binding(
                                        get: { row.locked ? row.role : state.liveRoleDraft[row.id] ?? row.role },
                                        set: { state.liveRoleDraft[row.id] = $0; state.liveRoleEdited.insert(row.id) }
                                    )) {
                                        ForEach(state.liveRoleOptions, id: \.self) { role in Text(state.roleTitle(role)).tag(role) }
                                    }
                                    .labelsHidden().frame(width: 230)
                                    .accessibilityLabel(state.t("Vai trò") + ": " + row.name)
                                    .disabled(row.locked || state.liveRoleApplying || state.liveRoleCommitted)
                                    if row.locked { Text(state.t("Khóa")).studioFont(12).foregroundStyle(StudioColors.muted) }
                                }
                            }
                        }
                    }
                    if let message = state.liveRoleMessage {
                        Text(state.t(message)).studioFont(12).foregroundStyle(StudioColors.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } actions: {
                if StudioRenderEnvironment.isSnapshotMode {
                    StudioButton("Dùng trung tính", kind: .secondary, width: 148, height: 36) { state.activeDialog = nil }
                    StudioButton("Xác nhận", kind: .primary, width: 125, height: 36) {
                        state.activeDialog = nil
                        state.dispatchMockAction("import.confirmRoles", message: "Đã xác nhận vai trò track")
                    }
                } else {
                    StudioButton(state.t("Hủy"), kind: .secondary, width: 95, height: 36, isDisabled: state.liveRoleApplying) { state.cancelRoleDraft() }
                        .keyboardShortcut(.cancelAction)
                    StudioButton(state.t("Dùng trung tính"), kind: .secondary, width: 148, height: 36,
                                 isDisabled: state.liveRoleApplying || state.liveRoleCommitted || state.liveRoleNeedsReload || state.liveRoleAttempt == nil) {
                        submitRoleDraft(neutral: true)
                    }
                    StudioButton(state.t(state.liveRoleCommitted || state.liveRoleNeedsReload ? "Tải lại" : (state.liveRoleApplying ? "Đang lưu…" : "Xác nhận")),
                                 kind: .primary, width: 125, height: 36,
                                 isDisabled: state.liveRoleApplying || state.liveRoleAttempt == nil) {
                        submitRoleDraft(neutral: false)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }

        case .a33_advanced_processing:
            dialogFrame(title: "Cài đặt xử lý nâng cao", bodyText: "Mỗi nhóm xử lý có chính sách riêng. Thông số khóa luôn được bảo toàn.", width: 900, height: 720, backdrop: .overview) {
                let items = ["Phục hồi", "Tách stem", "EQ", "Dynamics", "Spectral Masking", "Automation", "Stereo", "Pitch correction", "Timing nghệ thuật", "Reference Mastering", "Saturation"]
                let policyLabels: [(String, String)] = [
                    ("Kế thừa cài đặt", "inherit"),
                    ("Tự động", "auto"),
                    ("Kết hợp", "hybrid"),
                    ("Chỉ thủ công", "manual")
                ]
                let currentPolicyLabel = policyLabels.first(where: { $0.1 == advPluginPolicy })?.0 ?? "Kế thừa cài đặt"
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 20), GridItem(.flexible(), spacing: 20)], spacing: 14) {
                    ForEach(items, id: \.self) { name in advancedRow(name) }
                    if !StudioRenderEnvironment.isSnapshotMode {
                        StudioControlRow(
                            label: "Chính sách Plugin",
                            value: currentPolicyLabel,
                            kind: .select,
                            options: policyLabels.map(\.0),
                            onSelectOption: { chosen in
                                if let found = policyLabels.first(where: { $0.0 == chosen }) {
                                    advPluginPolicy = found.1
                                }
                            }
                        )
                    }
                }
                StudioControlRow(
                    label: "Cường độ xử lý",
                    value: StudioRenderEnvironment.isSnapshotMode ? "50%" : "\(Int((advIntensity * 100).rounded()))%",
                    kind: .slider,
                    sliderProgress: StudioRenderEnvironment.isSnapshotMode ? 0.5 : advIntensity,
                    onChangeProgress: { advIntensity = $0 }
                )
                StudioCheckbox("Giữ thông số thủ công đã khóa", isChecked: true,
                               isDisabled: !StudioRenderEnvironment.isSnapshotMode)
            } actions: {
                StudioButton("Đóng", kind: .secondary, width: 105, height: 36, isDisabled: state.liveIntentApplying) { state.activeDialog = nil }
                StudioButton("Lưu thiết lập", kind: .primary, width: 146, height: 36, isDisabled: state.liveIntentApplying) {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.activeDialog = nil
                        state.dispatchPluginUIAction("plugin.ui.setProjectPolicy", payload: ["policy": "hybrid"], message: "Đã lưu thiết lập xử lý nâng cao")
                    } else if let modes = try? JSONEncoder().encode(modeDraft) {
                        state.dispatchAction("intent.apply", payload: [
                            "advanced": "true", "projectId": dialogProjectID, "revision": String(dialogRevision),
                            "policy": advPluginPolicy, "intensity": String(Int((advIntensity * 100).rounded())),
                            "modes": String(decoding: modes, as: UTF8.self)
                        ])
                    }
                }
            }
            .onAppear {
                if !StudioRenderEnvironment.isSnapshotMode {
                    dialogRevision = state.liveProjectRevision
                    dialogProjectID = state.liveProjectId ?? ""
                    modeDraft = [:]
                    advPluginPolicy = state.liveProjectPluginPolicy
                    advIntensity = CGFloat(state.savedProcessingIntensity) / 100
                }
            }
            .onChange(of: state.liveProjectPluginPolicy) { _, policy in advPluginPolicy = policy }

        case .a34_reference:
            dialogFrame(title: "Nhạc tham chiếu", bodyText: "So sánh ở cùng loudness; không sao chép giai điệu hay thay đổi cấu trúc.", width: 800, height: 550, backdrop: .result) {
                StudioButton("Chọn file tham chiếu", kind: .secondary, icon: .folder, height: 36) {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchMockAction("reference.pick", message: "Chọn file tham chiếu")
                    } else {
                        state.dispatchAction("reference.pick")
                    }
                }
                let refLabel: String = {
                    if StudioRenderEnvironment.isSnapshotMode { return "Reference.wav · 03:45" }
                    guard let p = state.liveReferencePath, !p.isEmpty else { return state.t("Chưa chọn file tham chiếu") }
                    return URL(fileURLWithPath: p).lastPathComponent
                }()
                Text(refLabel).studioFont(13, weight: .medium).foregroundStyle(StudioColors.ink)
                StudioWaveformView(seed: 9, color: StudioColors.waveDefault).frame(height: 80)
                StudioButton("Nghe thử", kind: .secondary, icon: .play, width: 115, height: 36) {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.isPlaying.toggle()
                        state.dispatchMockAction("reference.preview", message: state.isPlaying ? "Đang phát file tham chiếu" : "Đã tạm dừng")
                    } else {
                        state.dispatchAction("reference.preview")
                    }
                }
                StudioControlRow(
                    label: "Cường độ matching",
                    value: StudioRenderEnvironment.isSnapshotMode ? "50%" : "\(Int((refMatchStrength * 100).rounded()))%",
                    kind: .slider,
                    sliderProgress: StudioRenderEnvironment.isSnapshotMode ? 0.5 : refMatchStrength,
                    onChangeProgress: { refMatchStrength = $0 }
                )
                StudioCheckbox("Giữ độ động và đặc trưng nguồn", isChecked: $preserveDynamics)
            } actions: {
                StudioButton("Hủy", kind: .secondary, width: 105, height: 36, isDisabled: state.liveIntentApplying) { state.activeDialog = nil }
                StudioButton("Dùng tham chiếu", kind: .primary, width: 165, height: 36, isDisabled: state.liveIntentApplying) {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.activeDialog = nil
                        state.dispatchMockAction("reference.apply", message: "Đã áp dụng nhạc tham chiếu")
                    } else {
                        state.dispatchAction("reference.apply", payload: [
                            "projectId": dialogProjectID, "revision": String(dialogRevision),
                            "path": state.liveReferencePath ?? "",
                            "strength": String(Int((refMatchStrength * 100).rounded())),
                            "preserveDynamics": String(preserveDynamics),
                        ])
                    }
                }
            }
            .onAppear {
                guard !StudioRenderEnvironment.isSnapshotMode else { return }
                dialogRevision = state.liveProjectRevision
                dialogProjectID = state.liveProjectId ?? ""
                state.liveReferencePath = state.savedReferencePath
                refMatchStrength = CGFloat(state.savedReferenceStrength) / 100
                preserveDynamics = state.savedReferencePreserveDynamics
            }
            .onDisappear { state.liveReferencePath = state.savedReferencePath }

        case .a35_export, .a73_export_stems:
            let isStems = artboard == .a73_export_stems
            let exportOptions = ["Bản master", "Pre-master", "Stem đã xử lý", "Instrumental", "Vocal riêng", "Bản phục hồi"]
            dialogFrame(title: isStems ? "Xuất stem và bản trung gian" : "Xuất bài nhạc", bodyText: "Chỉ chọn nội dung có dữ liệu thực tế. File nguồn luôn được giữ nguyên.", width: 820, height: 680, backdrop: .result) {
                StudioField(label: "Tên file", value: "Summer Night - Final Master", isDropdown: false)
                StudioControlRow(label: "Định dạng", value: "WAV · 24-bit")
                StudioControlRow(label: "Sample rate", value: "Theo dự án")
                StudioControlRow(label: "Kênh", value: "Stereo")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                    ForEach(exportOptions, id: \.self) { lbl in
                        let idx = exportOptions.firstIndex(of: lbl) ?? 0
                        let defaultOn = idx == 0 || (isStems && (idx == 1 || idx == 2))
                        StudioCheckbox(lbl, isChecked: Binding(
                            get: { state.dialogCheckboxValues["export.\(lbl)", default: defaultOn] },
                            set: { state.dialogCheckboxValues["export.\(lbl)"] = $0 }
                        ), isDisabled: idx >= 3)
                    }
                }
                HStack {
                    Text("Thư mục: ~/Music/Audio Studio/Exports").studioFont(13).foregroundStyle(StudioColors.muted)
                    Spacer()
                    StudioButton("Thay đổi", kind: .secondary, icon: .folder, width: 125, height: 34) {
                        state.dispatchMockAction("export.chooseFolder", message: "Chọn thư mục xuất file")
                    }
                }
                StudioCheckbox("Ghi nhớ thiết lập xuất nhanh", isChecked: Binding(
                    get: { state.dialogCheckboxValues["export.rememberQuick", default: true] },
                    set: { state.dialogCheckboxValues["export.rememberQuick"] = $0 }
                ))
            } actions: {
                StudioButton("Hủy", kind: .secondary, width: 105, height: 36) { state.activeDialog = nil }
                StudioButton("Xuất đã chọn", kind: .primary, width: 160, height: 36) {
                    state.activeDialog = nil
                    state.dispatchMockAction("export.start", message: "Đang xuất bài nhạc…")
                }
            }

        case .a36_export_conflict:
            dialogFrame(title: "File đã tồn tại", bodyText: "Chọn tên mới hoặc thay thế bản xuất cũ. File âm thanh nguồn không bị ghi đè.", width: 800, height: 400, backdrop: .result) {
                StudioField(label: "Tên file mới", value: "Summer Night - Final Master 02.wav", isDropdown: false)
                Text("File hiện có: Summer Night - Final Master.wav").studioFont(13).foregroundStyle(StudioColors.muted)
            } actions: {
                StudioButton("Hủy", kind: .secondary, width: 95, height: 36) { state.activeDialog = nil }
                StudioButton("Thay thế bản xuất", kind: .danger, width: 180, height: 36) {
                    state.activeDialog = nil
                    state.dispatchMockAction("export.overwrite", message: "Đã thay thế bản xuất cũ")
                }
                StudioButton("Lưu tên mới", kind: .primary, width: 150, height: 36) {
                    state.activeDialog = nil
                    state.dispatchMockAction("export.saveNewName", message: "Đã lưu bản xuất với tên mới")
                }
            }

        case .a40_model_progress:
            dialogFrame(title: "Đang tải model", bodyText: "Không nạp model vào RAM trong quá trình tải. Có thể tạm dừng hoặc hủy.", width: 760, height: 400, backdrop: .models) {
                Text("BS-RoFormer-SW").studioFont(17, weight: .semibold).foregroundStyle(StudioColors.ink)
                Text("427 / 667 MiB · 64% · 8 MiB/s (minh họa)").studioFont(13).foregroundStyle(StudioColors.muted)
                StudioProgressBar(progress: 0.64, height: 9)
                Text("Tiếp theo: xác minh checksum → cài → kiểm thử inference").studioFont(13).foregroundStyle(StudioColors.muted)
            } actions: {
                StudioButton("Hủy tải", kind: .secondary, width: 110, height: 36) { state.activeDialog = nil }
                StudioButton("Tạm dừng", kind: .primary, width: 130, height: 36,
                             isDisabled: !StudioRenderEnvironment.isSnapshotMode && state.modelListRefreshFailed) {
                    state.activeDialog = nil
                    state.dispatchAction("model.pauseDownload", payload: ["modelId": state.liveModelsList.first?["modelId"] ?? "bs-roformer-sw"])
                }
            }

        case .a46_cancel_job, .a68_remove_track:
            let isCancel = artboard == .a46_cancel_job
            dialogFrame(
                title: isCancel ? "Dừng xử lý bài nhạc?" : "Xóa track khỏi dự án?",
                bodyText: isCancel ? "Lưu checkpoint hợp lệ; không thay thế kết quả trước đó." : "File âm thanh gốc không bị xóa. Routing liên quan sẽ được cập nhật.",
                width: 720,
                height: 360,
                backdrop: isCancel ? .processing : .multi
            ) {
                let trackName = StudioRenderEnvironment.isSnapshotMode ? "Backing Vocal" : state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID })?.name ?? "Chưa chọn track"
                let cancelProj = StudioRenderEnvironment.isSnapshotMode ? "Summer Night" : (state.selectedProjectName.isEmpty ? "Dự án hiện tại" : state.selectedProjectName)
                let cancelStage = StudioRenderEnvironment.isSnapshotMode ? "Adaptive Mixing · 62%" : StudioStrings.jobStatus(state.liveJobStageLabel, language: state.language)
                let items = isCancel ? [("Dự án", cancelProj), ("Giai đoạn", cancelStage)] : [("Track", trackName), ("File nguồn", "Giữ nguyên")]
                ForEach(items, id: \.0) { k, v in
                    HStack(spacing: 40) {
                        Text(k).studioFont(12).foregroundStyle(StudioColors.muted).frame(width: 130, alignment: .leading)
                        Text(v).studioFont(13, weight: .medium).foregroundStyle(StudioColors.ink)
                    }
                }
            } actions: {
                StudioButton(isCancel ? "Tiếp tục" : "Hủy", kind: .secondary, width: 115, height: 36) { state.activeDialog = nil }
                StudioButton(isCancel ? "Dừng xử lý" : "Xóa track", kind: .danger, width: 145, height: 36) {
                    state.activeDialog = nil
                    if !StudioRenderEnvironment.isSnapshotMode {
                        if isCancel {
                            guard let jid = state.liveActiveJobID, !jid.isEmpty else { return }
                            state.dispatchAction("processing.cancel", payload: ["jobId": jid])
                            return
                        }
                        guard let id = state.liveSelectedTrackID, let project = state.liveProjectId else { return }
                        state.dispatchAction("track.remove", payload: ["trackId": id, "projectId": project, "revision": String(state.liveProjectRevision)])
                        return
                    }
                    state.dispatchMockAction(isCancel ? "job.cancel" : "track.remove", message: isCancel ? "Đã dừng xử lý bài nhạc" : "Đã xóa track khỏi dự án")
                }
            }

        case .a60_pitch_permission:
            dialogFrame(title: "Cho phép chỉnh cao độ?", bodyText: "Chỉ cấp quyền chỉnh cao độ cho track và vùng được chọn. Timing nghệ thuật không được cấp quyền.", width: 800, height: 420, backdrop: .overview) {
                StudioControlRow(label: "Track", value: "Lead Vocal")
                StudioControlRow(label: "Vùng", value: "Toàn track")
                StudioCheckbox("Giữ formant và vibrato", isChecked: Binding(
                    get: { state.dialogCheckboxValues["pitch.preserveFormant", default: true] },
                    set: { state.dialogCheckboxValues["pitch.preserveFormant"] = $0 }
                ))
            } actions: {
                StudioButton("Giữ nguyên", kind: .secondary, width: 120, height: 36) { state.activeDialog = nil }
                StudioButton("Cho phép chỉnh cao độ", kind: .primary, width: 210, height: 36) {
                    state.activeDialog = nil
                    let tr = state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first
                    let endFrame = Int(max(1.0, (tr?.durationSec ?? 1.0) * Double(tr?.sampleRate ?? 48000)))
                    state.dispatchAction("pitch.allow", payload: [
                        "trackId": tr?.id ?? "",
                        "sourceHash": tr?.sha256 ?? "",
                        "startFrame": "0",
                        "endFrame": String(endFrame),
                    ])
                }
            }

        case .a71_stem_preview:
            dialogFrame(title: "Nghe thử stem", bodyText: "Ví dụ model 2 stem. Danh sách lấy từ nhãn thực tế của model đã chạy.", width: 820, height: 560, backdrop: .result) {
                StudioPillTabs(labels: ["Vocal", "Instrumental", "Stereo gốc"], active: activeStemTab) {
                    activeStemTab = $0
                }
                StudioWaveformView(seed: activeStemTab == "Vocal" ? 6 : 7, color: StudioColors.waveDefault).frame(height: 115)
                HStack(spacing: 18) {
                    StudioButton("Phát / dừng", kind: .secondary, icon: .play, width: 120, height: 36) {
                        state.isPlaying.toggle()
                    }
                    Text("01:24 / 04:12").studioFont(13).foregroundStyle(StudioColors.muted)
                }
                StudioCheckbox("Cân bằng loudness", isChecked: Binding(
                    get: { state.dialogCheckboxValues["stem.loudnessMatch", default: true] },
                    set: { state.dialogCheckboxValues["stem.loudnessMatch"] = $0 }
                ))
                Text("Chỉ số rò rỉ và sai lệch tái tổ hợp cần nghe xác nhận. Không tự động thay thế bản stereo nếu chất lượng chưa rõ.")
                    .studioFont(13).foregroundStyle(StudioColors.muted)
            } actions: {
                StudioButton("Giữ stereo gốc", kind: .secondary, width: 145, height: 36) { state.activeDialog = nil }
                StudioButton("Thử model khác", kind: .secondary, width: 155, height: 36) { state.activeDialog = nil }
                StudioButton("Chấp nhận stem", kind: .primary, width: 155, height: 36) {
                    state.activeDialog = nil
                    state.dispatchAction("stem.accept", payload: ["jobId": state.liveActiveJobID ?? ""])
                }
            }

        default:
            EmptyView()
        }
    }

    private func dialogFrame<Body: View, Actions: View>(
        title: String,
        bodyText: String,
        width: CGFloat,
        height: CGFloat,
        backdrop: DialogBackdropKind,
        @ViewBuilder content: @escaping () -> Body,
        @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        ModalBackdropContainer(state: state, backdrop: backdrop, width: width, height: height, sidebarWidth: sidebarWidth) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(artboard == .a31_track_classify ? state.t(title) : title).studioFont(21, weight: .semibold).foregroundStyle(StudioColors.ink)
                    Spacer()
                    Button {
                        if artboard == .a31_track_classify && !StudioRenderEnvironment.isSnapshotMode { state.cancelRoleDraft() }
                        else { state.activeDialog = nil }
                    } label: {
                        StudioIcon(.close, size: 20, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                        .disabled(state.liveIntentApplying && (artboard == .a33_advanced_processing || artboard == .a34_reference))
                        .disabled(artboard == .a31_track_classify && state.liveRoleApplying)
                        .accessibilityLabel(state.t("Đóng"))
                }
                Text(artboard == .a31_track_classify ? state.t(bodyText) : bodyText).studioFont(13).foregroundStyle(StudioColors.muted)
                content()
                Spacer(minLength: 0)
                Rectangle().fill(StudioColors.line).frame(height: 1)
                HStack(spacing: 10) {
                    Spacer()
                    actions()
                }
            }
            .padding(24)
            .frame(height: height)
        }
    }
}
