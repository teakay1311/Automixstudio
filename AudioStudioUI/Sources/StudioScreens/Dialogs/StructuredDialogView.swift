import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct StructuredDialogView: View {
    public var state: StudioUIState
    public let spec: StructuredDialogSpec
    public var sidebarWidth: CGFloat
    @State private var renameText: String = ""
    @State private var offsetMsText: String = "0"
    @State private var offsetTrackID: String?
    private let reviewedModel: [String: String]?
    private let reviewedProject: (id: String?, name: String, revision: Int)
    private let reviewedQueueMode: String

    public init(state: StudioUIState, spec: StructuredDialogSpec, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.spec = spec
        self.sidebarWidth = sidebarWidth
        self.reviewedModel = state.selectedModelRow
        self.reviewedProject = (state.liveProjectId, state.selectedProjectName, state.liveProjectRevision)
        let graph = state.liveProjectGraphJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: [[String: Any]]] }
        let document = graph?["projects"]?.first?["document"] as? String
        let project = document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        self.reviewedQueueMode = (project?["intent"] as? [String: Any])?["mode"] as? String ?? state.liveMode
    }

    private var isModelConfirmation: Bool { spec.id == .a39_model_download || spec.id == .a45_model_remove }
    private var isRecommendedPackDownload: Bool { spec.id == .a39_model_download && reviewedModel == nil }

    private func parsedModelMeta(_ model: [String: String]) -> (name: String, size: String, backend: String, version: String) {
        let mid = model["modelId"] ?? model["id"] ?? ""
        let doc: [String: Any] = {
            guard let raw = model["document"], let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return obj
        }()
        let name = model["name"] ?? (doc["name"] as? String) ?? mid
        let backend = modelBackendLabel(model, document: doc, state: state)
        let size: String = {
            if let s = model["size"], !s.isEmpty { return s }
            if let s = model["sizeBytes"], !s.isEmpty { return s }
            if let s = doc["size"] as? String, !s.isEmpty { return s }
            if let mb = doc["sizeMB"] as? Double { return String(format: "%.0f MiB", mb) }
            if let mb = doc["sizeMB"] as? Int { return "\(mb) MiB" }
            if let bytes = doc["bytes"] as? Int64, bytes > 0 {
                return String(format: "%.0f MiB", Double(bytes) / 1_048_576.0)
            }
            return state.t("Chưa có số liệu")
        }()
        let version = model["version"] ?? (doc["version"] as? String) ?? state.t("Chưa xác minh")
        return (name, size, backend, version)
    }

    func displayText(_ text: String) -> String {
        guard spec.id == .a39_model_download else { return state.t(text) }
        if isRecommendedPackDownload && !StudioRenderEnvironment.isSnapshotMode {
            let vi = state.language == .vi
            switch text {
            case spec.title: return vi ? "Bộ model khuyến nghị" : "Recommended models"
            case spec.body:
                guard StudioRegistryStore.shared.recommendedModels != nil else {
                    return state.t("Không thể xác minh danh mục model khuyến nghị.")
                }
                return vi ? "Để kiểm tra AudioEngine, vào Cài đặt → Chẩn đoán."
                : "To check AudioEngine, go to Settings → Diagnostics."
            case spec.primary: return state.t("Kiểm tra")
            case "Dung lượng trọng số": return vi ? "Khả năng tải" : "Download availability"
            default: break
            }
        }
        return StudioStrings.modelDownloadText(text, language: state.language)
    }

    static func downloadAvailability(_ models: [ModelRegistryEntry]?, language: StudioLanguage) -> String {
        // A registry flag alone never proves that the runtime has verified a release.
        guard let models, models.allSatisfy({ $0.downloadEnabled == false || $0.status == "unverified_release" }) else {
            return language == .vi ? "Chưa xác định khả năng tải" : "Download availability unknown"
        }
        return language == .vi ? "Chưa có model đủ điều kiện tải" : "No models eligible for download"
    }

    func fieldValue(_ field: DialogFieldItem) -> String {
        if !StudioRenderEnvironment.isSnapshotMode, spec.id == .a55_delete_project, field.label == "Dự án" {
            return reviewedProject.name
        }
        if !StudioRenderEnvironment.isSnapshotMode, spec.id == .a61_batch_add, ["Nguồn", "Dự án"].contains(field.label) {
            return reviewedProject.id == nil ? state.t("Chưa mở dự án") : "1 · " + reviewedProject.name
        }
        if !StudioRenderEnvironment.isSnapshotMode, spec.id == .a61_batch_add {
            if field.label == "Chế độ" { return state.t(["fast":"Nhanh", "smart":"Thông minh", "professional":"Chuyên nghiệp"][reviewedQueueMode] ?? reviewedQueueMode) }
            if field.label == "Xuất tự động" { return state.t("Tắt · nghe kiểm tra trước") }
        }
        if !StudioRenderEnvironment.isSnapshotMode, spec.id == .a32_timeline_offset {
            if field.label == "Track" {
                let tr = state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first
                return tr?.name ?? state.t("Chưa chọn track")
            }
            if field.label == "Offset" {
                return "\(offsetMsText) ms"
            }
        }
        if !StudioRenderEnvironment.isSnapshotMode {
            if spec.id == .a57_clear_cache, field.label == "Dung lượng" { return state.liveCacheBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? state.t("Đang đo…") }
            if spec.id == .a69_reset_effect {
                let context = state.pendingResetEffectGroups.first ?? state.pendingResetEffectContext
                if field.label == "Hiệu ứng" { return context?.effectType ?? state.t("Chưa chọn hiệu ứng") }
                if field.label == "Track" { return state.liveTracks.first(where: { $0.id == context?.targetId })?.name ?? state.liveRoutingNodes.first(where: { $0.id == context?.targetId })?.name ?? state.t("Chưa chọn đích") }
                if field.label == "Chế độ" {
                    guard let effect = state.liveEffects.first(where: { $0.id == context?.effectId }) else { return state.t("Chưa chọn hiệu ứng") }
                    return state.t(["auto":"Tự động", "manual":"Thủ công", "off":"Tắt"][effect.mode] ?? effect.mode)
                }
            }
            if spec.id == .a63_license {
                if reviewedModel == nil {
                    if state.currentModelRows.isEmpty && field.label != "Mã nguồn" { return state.t("Không có model đã cài.") }
                    if field.label == "Model" { return state.currentModelRows.map { $0["name"] ?? $0["modelId"] ?? "" }.joined(separator:", ") }
                    if field.label == "Mã nguồn" { return state.liveCodeLicenseSummary.isEmpty ? state.t("Chưa xác minh"):"THIRD_PARTY_NOTICES" }
                    return state.currentModelRows.map { row in
                        let doc=row["document"].flatMap { try? JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any] }
                        return (row["modelId"] ?? "") + ": " + ((doc?["weightsLicense"] as? String) ?? (doc?["license"] as? String) ?? state.t("Chưa xác minh"))
                    }.joined(separator:"; ")
                }
                guard let model = reviewedModel, let raw = model["document"], let doc = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return state.t("Chưa chọn model hoặc chưa có thông tin giấy phép") }
                if field.label == "Model" { return model["name"] ?? model["modelId"] ?? state.t("Chưa chọn model") }
                return (doc[field.label == "Mã nguồn" ? "codeLicense" : "weightsLicense"] as? String) ?? (doc["license"] as? String) ?? state.t("Chưa xác minh")
            }
        }
        guard !StudioRenderEnvironment.isSnapshotMode, isModelConfirmation else { return field.value }
        if isRecommendedPackDownload {
            let models = StudioRegistryStore.shared.recommendedModels
            let vi = state.language == .vi
            switch field.label {
            case "Model":
                guard let models else { return vi ? "Chưa xác định số model" : "Model count unavailable" }
                return StudioStrings.recommendedModelCount(models.count, language: state.language)
            case "Dung lượng trọng số":
                return Self.downloadAvailability(models, language: state.language)
            case "Thiết bị": return "Apple Silicon"
            default: return vi ? "Theo từng model" : "Varies by model"
            }
        }
        guard let reviewedModel else { return state.t("Chưa chọn model") }
        let meta = parsedModelMeta(reviewedModel)
        switch field.label {
        case "Model": return meta.name + (reviewedModel["version"].map { " · " + $0 } ?? "")
        case "Dung lượng", "Dung lượng trọng số", "Dung lượng giải phóng": return meta.size
        case "Backend", "Thiết bị": return meta.backend
        case "Phiên bản": return meta.version
        default: return state.t("Theo thông tin model đã chọn")
        }
    }

    private var iconName: StudioIconName {
        switch spec.kind {
        case "warn", "error", "danger": .warning
        case "ok": .check
        default: .info
        }
    }

    private var iconColor: Color {
        switch spec.kind {
        case "error", "danger": StudioColors.red
        case "warn": StudioColors.amber
        case "ok": StudioColors.green
        default: StudioColors.muted
        }
    }

    public var body: some View {
        ModalBackdropContainer(
            state: state,
            backdrop: spec.backdrop,
            modelStatusOverrides: spec.modelStatusOverrides,
            width: 650,
            sidebarWidth: sidebarWidth
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    StudioIcon(iconName, size: 24, color: iconColor)
                    Text(displayText(spec.title))
                        .studioFont(21, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    Spacer()
                    Button { state.activeDialog = nil } label: {
                        StudioIcon(.close, size: 22, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                Text(displayText(spec.body))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                VStack(spacing: 12) {
                    ForEach(Array(spec.fields.enumerated()), id: \.element.id) { idx, f in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(displayText(f.label))
                                .studioFont(12, weight: .medium)
                                .foregroundStyle(StudioColors.muted)
                            HStack {
                                if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a56_rename_project && idx == 0 {
                                    TextField("Tên dự án", text: $renameText)
                                        .textFieldStyle(.plain)
                                        .studioFont(13)
                                        .foregroundStyle(StudioColors.ink)
                                } else if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a32_timeline_offset && f.label == "Offset" {
                                    TextField("0", text: $offsetMsText)
                                        .textFieldStyle(.plain)
                                        .studioFont(13)
                                        .foregroundStyle(StudioColors.ink)
                                    Text("ms")
                                        .studioFont(12)
                                        .foregroundStyle(StudioColors.muted)
                                } else {
                                    Text(fieldValue(f))
                                        .studioFont(13)
                                        .foregroundStyle(StudioColors.ink)
                                }
                                Spacer()
                                if f.hasFolderIcon {
                                    StudioIcon(.folder, size: 16, color: StudioColors.muted)
                                } else if f.hasDropdown && (StudioRenderEnvironment.isSnapshotMode || spec.id != .a61_batch_add) {
                                    StudioIcon(.down, size: 16, color: StudioColors.muted)
                                }
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 31)
                            .background(RoundedRectangle(cornerRadius: 6).fill(StudioColors.soft))
                        }
                    }
                }
                .padding(.top, 4)

                if !StudioRenderEnvironment.isSnapshotMode, spec.id == .a63_license, reviewedModel == nil {
                    ScrollView { Text(state.liveCodeLicenseSummary.isEmpty ? state.t("Chưa có thông tin giấy phép."):state.liveCodeLicenseSummary).textSelection(.enabled).studioFont(12) }.frame(maxHeight:180)
                }

                Rectangle().fill(StudioColors.line).frame(height: 1)
                    .padding(.top, 4)

                HStack(spacing: 12) {
                    Spacer()
                    StudioButton(displayText(spec.secondary), kind: .secondary, width: 175, height: 36) {
                        state.activeDialog = nil
                    }
                    StudioButton(displayText(spec.primary), kind: spec.kind == "danger" ? .danger : .primary, width: 185, height: 36, isDisabled: !StudioRenderEnvironment.isSnapshotMode && isModelConfirmation && !canConfirmModel) {
                        confirmPrimary()
                    }
                }
            }
            .padding(24)
            .onAppear {
                if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a57_clear_cache { state.dispatchAction("storage.measureCache") }
                if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a56_rename_project {
                    renameText = state.selectedProjectName
                } else if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a32_timeline_offset {
                    let track = state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first
                    offsetTrackID = track?.id
                    offsetMsText = track?.offsetText(rate: state.liveProjectSampleRate) ?? ""
                }
            }
        }
    }

    private var hasModelIdentity: Bool {
        ["modelId", "version"].allSatisfy {
            reviewedModel?[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    var canConfirmModel: Bool {
        if isRecommendedPackDownload { return StudioRegistryStore.shared.recommendedModels != nil }
        guard let reviewedModel else { return false }
        return hasModelIdentity && state.currentModelRows.contains(reviewedModel)
    }

    func confirmModel() {
        guard isModelConfirmation, state.activeDialog == spec.id, state.selectedModelRow == reviewedModel else { return }
        defer { state.activeDialog = nil }
        if isRecommendedPackDownload {
            guard canConfirmModel else {
                state.showModelResult(.catalogUnavailable, owner: state.beginModelNotice())
                return
            }
            state.dispatchAction("model.installRecommended")
            return
        }
        guard canConfirmModel, let row = reviewedModel,
              let mid = row["modelId"], let version = row["version"] else {
            state.toastMessage = state.t("Chọn lại model cần xác nhận.")
            return
        }
        state.dispatchAction(spec.id == .a45_model_remove ? "model.remove" : "model.install",
                             payload: ["modelId": mid, "version": version])
    }

    func confirmPrimary() {
        if isModelConfirmation && !StudioRenderEnvironment.isSnapshotMode {
            confirmModel()
            return
        }
        if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a32_timeline_offset {
            dispatchLiveDialogConfirm()
            return
        }
        if !StudioRenderEnvironment.isSnapshotMode, spec.id == .a56_rename_project {
            guard reviewedProject.id == state.liveProjectId, reviewedProject.revision == state.liveProjectRevision else { state.showError("Dự án đã thay đổi; hãy xác nhận lại."); return }
            guard !renameText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { state.showError("Tên dự án không được để trống.");return }
        }
        if !StudioRenderEnvironment.isSnapshotMode, spec.id == .a61_batch_add {
            guard let pid = reviewedProject.id, !pid.isEmpty, pid == state.liveProjectId,
                  reviewedProject.revision == state.liveProjectRevision else {
                state.showError("Dự án đã thay đổi; hãy xác nhận lại."); return
            }
        }
        state.activeDialog = nil
        if StudioRenderEnvironment.isSnapshotMode {
            state.dispatchMockAction("dialog.confirm", message: spec.primary)
        } else {
            dispatchLiveDialogConfirm()
        }
    }

    private func dispatchLiveDialogConfirm() {
        switch spec.id {
        case .a32_timeline_offset:
            guard let tid = offsetTrackID, state.liveTracks.contains(where: { $0.id == tid }),
                  let frames = LiveTrackItem.projectFrames(milliseconds: offsetMsText, rate: state.liveProjectSampleRate) else {
                state.toastMessage = state.t("Vị trí bắt đầu không hợp lệ.")
                return
            }
            state.activeDialog = nil
            state.dispatchAction("track.setOffset", payload: ["trackId": tid, "offsetFrames": String(frames)])
        case .a69_reset_effect:
            let groups = state.pendingResetEffectGroups
            state.pendingResetEffectGroups = []
            if !groups.isEmpty {
                for ctx in groups {
                    state.dispatchAction("effect.reset", payload: [
                        "effectId": ctx.effectId,
                        "trackId": ctx.targetId,
                        "effectType": ctx.effectType,
                    ])
                }
            } else {
                let ctx = state.pendingResetEffectContext
                state.dispatchAction("effect.reset", payload: [
                    "effectId": ctx?.effectId ?? state.liveSelectedEffectID ?? "",
                    "trackId": ctx?.targetId ?? state.liveSelectedTrackID ?? "",
                    "effectType": ctx?.effectType ?? "",
                ])
            }
        case .a57_clear_cache:
            state.dispatchAction("storage.clearCache")
        case .a55_delete_project:
            guard let pid = reviewedProject.id, pid == state.liveProjectId, reviewedProject.revision == state.liveProjectRevision else { state.toastMessage = state.t("Dự án đã thay đổi; hãy xác nhận lại."); return }
            state.dispatchAction("project.delete", payload: ["projectId": pid, "revision": String(reviewedProject.revision)])
        case .a56_rename_project:
            guard reviewedProject.id == state.liveProjectId, reviewedProject.revision == state.liveProjectRevision else { state.toastMessage = state.t("Dự án đã thay đổi; hãy xác nhận lại."); return }
            let cleaned = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                state.dispatchAction("project.rename", payload: ["name": cleaned, "revision": String(reviewedProject.revision)])
            }
        case .a61_batch_add:
            if let pid = reviewedProject.id, pid == state.liveProjectId, reviewedProject.revision == state.liveProjectRevision {
                state.dispatchAction("queue.add", payload: ["projectId": pid, "revision": String(reviewedProject.revision)])
            }
        case .a67_retry_job:
            let jid = state.queueJobs.first(where: { $0.runtimeState == "failed" || $0.runtimeState == "cancelled" })?.id ?? state.liveActiveJobID ?? ""
            if !jid.isEmpty {
                state.dispatchAction("processing.retry", payload: ["jobId": jid])
            }
        default:
            state.dispatchMockAction("dialog.confirm", message: spec.primary)
        }
    }
}
