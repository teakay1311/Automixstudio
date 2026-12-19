import SwiftUI
import StudioDesignSystem
import StudioFixtures

@MainActor
func modelBackendLabel(_ model: [String: String], document: [String: Any], state: StudioUIState) -> String {
    let entry = StudioRegistryStore.shared.modelRegistry[model["modelId"] ?? model["id"] ?? ""]
    let candidate = entry?.backendCandidate(for: model["version"])
    for value in [model["backend"], document["backend"] as? String, candidate] {
        if let label = value?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
    }
    return state.t("Chưa xác minh")
}

public struct SettingsWorkspaceView: View {
    @Environment(\.studioLanguage) private var lang
    public var state: StudioUIState
    public let activeTab: StudioSettingsTab
    public var modelStatusOverrides: [String: String]
    public var sidebarWidth: CGFloat

    @State private var searchText = ""
    @State private var modelStatusFilter = "Tất cả model"
    @State private var autoUnload = true
    @State private var showDiagnosticsLog = false

    private func liveModelMetadata(_ m: [String: String]) -> (size: String, backend: String, statusLabel: String) {
        let doc: [String: Any] = {
            guard let raw = m["document"], let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return obj
        }()
        let mid = m["modelId"] ?? m["id"] ?? ""
        let regEntry = StudioRegistryStore.shared.modelRegistry[mid]
        let backend = modelBackendLabel(m, document: doc, state: state)
        let size: String = {
            if let s = doc["size"] as? String, !s.isEmpty { return s }
            if let mb = doc["sizeMB"] as? Double { return String(format: "%.0f MiB", mb) }
            if let mb = doc["sizeMB"] as? Int { return "\(mb) MiB" }
            if let bytes = doc["bytes"] as? Int64, bytes > 0 {
                return String(format: "%.0f MiB", Double(bytes) / 1_048_576.0)
            }
            if let s = m["size"], !s.isEmpty { return s }
            return "—"
        }()
        let mstate = (m["state"] ?? "notInstalled").lowercased()
        let isExp = (doc["experimental"] as? Bool) == true
            || (doc["tier"] as? String)?.lowercased() == "experimental"
            || regEntry?.tier?.lowercased() == "experimental"
            || mstate == "experimental"
        let statusLabel: String = if isExp {
            "Thử nghiệm"
        } else {
            switch mstate {
            case "verified", "ready": "Sẵn sàng"
            case "corrupted": "Lỗi xác minh"
            case "unverified": "Chưa xác minh"
            case "downloading": "Đang tải"
            default: "Chưa cài"
            }
        }
        return (size: size, backend: backend, statusLabel: statusLabel)
    }

    var emptyModelMessage: String {
        if state.modelListRefreshFailed { return state.t("Không thể cập nhật danh sách model.") }
        return state.t(state.liveModelsList.isEmpty ? "Danh sách model đang trống." : "Không tìm thấy model phù hợp bộ lọc.")
    }

    private var filteredLiveModels: [[String: String]] {
        models(matching: searchText, filter: modelStatusFilter)
    }

    func models(matching searchText: String, filter modelStatusFilter: String) -> [[String: String]] {
        let q = EffectParamCodec.foldVietnamese(searchText)
        return state.currentModelRows.filter { m in
            let mid = m["modelId"] ?? m["id"] ?? "model"
            let mver = m["version"] ?? ""
            let meta = liveModelMetadata(m)
            if !q.isEmpty {
                let fields = "\(mid) \(mver) \(meta.backend) \(meta.size) \(meta.statusLabel)"
                let displayed = state.t(meta.statusLabel)
                guard EffectParamCodec.foldVietnamese(fields).contains(q)
                    || (displayed != meta.statusLabel && EffectParamCodec.foldVietnamese(displayed).contains(q))
                else { return false }
            }
            let matchesFilter: Bool = switch modelStatusFilter {
            case "Tất cả model": true
            case "Chưa cài": meta.statusLabel == "Chưa cài" || meta.statusLabel == "Đang tải"
            case "Chưa xác minh": meta.statusLabel == "Chưa xác minh" || meta.statusLabel == "Lỗi xác minh"
            default: meta.statusLabel == modelStatusFilter
            }
            return matchesFilter
        }
    }

    private var filteredModels: [AIModelRowSpec] {
        if StudioRenderEnvironment.isSnapshotMode {
            return SettingsFixtures.aiModels
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return SettingsFixtures.aiModels.filter { item in
            let st = modelStatusOverrides[item.name] ?? item.status
            let matchesQuery = q.isEmpty || "\(item.name) \(item.role) \(item.backend)"
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .contains(q)
            let matchesFilter = modelStatusFilter == "Tất cả model" || st == modelStatusFilter
            return matchesQuery && matchesFilter
        }
    }

    public init(
        state: StudioUIState,
        activeTab: StudioSettingsTab,
        modelStatusOverrides: [String: String] = [:],
        sidebarWidth: CGFloat = StudioMetrics.sidebarWidth
    ) {
        self.state = state
        self.activeTab = activeTab
        self.modelStatusOverrides = modelStatusOverrides
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        if activeTab == .plugins {
            PluginLibraryView(state: state, sidebarWidth: sidebarWidth)
        } else {
            coreSettingsBody
        }
    }

    private var coreSettingsBody: some View {
        StudioShellView(
            title: "Cài đặt",
            subtitle: "Thiết lập ứng dụng · Lưu tự động",
            headerMode: .settings(activeTab: activeTab),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .settings,
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectSettingsTab: { state.selectSettingsTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(StudioStrings.t(activeTab == .models ? "Thư viện model AI" : activeTab.rawValue, language: lang))
                            .studioFont(21, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text(state.t(SettingsFixtures.tabDescriptions[activeTab] ?? ""))
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    if activeTab == .models {
                        StudioButton(StudioStrings.t("Tải bộ model khuyến nghị", language: lang), kind: .primary, icon: .download, width: 258, height: 38) {
                            state.openModelDialog()
                        }
                    }
                }

                if activeTab == .models {
                    modelsContent
                } else {
                    standardContent
                }
            }
        }
    }

    private var modelsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                StudioIcon(.search, size: 17, color: StudioColors.muted)
                if StudioRenderEnvironment.isSnapshotMode {
                    Text(searchText.isEmpty ? "Tìm model…" : searchText)
                        .studioFont(13)
                        .foregroundStyle(searchText.isEmpty ? StudioColors.muted : StudioColors.ink)
                        .frame(width: 400, alignment: .leading)
                } else {
                    TextField(state.t("Tìm model…"), text: $searchText)
                        .textFieldStyle(.plain)
                        .studioFont(13)
                        .foregroundStyle(StudioColors.ink)
                        .frame(width: 400, alignment: .leading)
                }
                if StudioRenderEnvironment.isSnapshotMode {
                    HStack(spacing: 6) {
                        Text("Tất cả model")
                            .studioFont(13)
                            .foregroundStyle(StudioColors.ink)
                        StudioIcon(.down, size: 16, color: StudioColors.muted)
                    }
                } else {
                    Menu {
                        ForEach(["Tất cả model", "Sẵn sàng", "Chưa cài", "Thử nghiệm", "Chưa xác minh"], id: \.self) { opt in
                            Button(state.t(opt)) { modelStatusFilter = opt }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(state.t(modelStatusFilter))
                                .studioFont(13)
                                .foregroundStyle(StudioColors.ink)
                            StudioIcon(.down, size: 16, color: StudioColors.muted)
                        }
                    }
                    .menuStyle(.borderlessButton)
                }
                Spacer()
                if !StudioRenderEnvironment.isSnapshotMode {
                    Text(state.modelListRefreshFailed ? "—" : "\(filteredLiveModels.count) " + state.t("model"))
                        .studioFont(12)
                        .foregroundStyle(StudioColors.muted)
                } else {
                    Text("\(filteredModels.count) model · trạng thái minh họa")
                        .studioFont(12)
                        .foregroundStyle(StudioColors.muted)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.soft))

            HStack {
                Text(state.t("Model / chức năng")).frame(width: 456, alignment: .leading)
                Text(state.t("Dung lượng")).frame(width: 168, alignment: .leading)
                Text("Backend").frame(width: 130, alignment: .leading)
                Text(state.t("Trạng thái")).frame(width: 172, alignment: .leading)
                Text(state.t("Hành động")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .studioFont(12, weight: .medium)
            .foregroundStyle(StudioColors.muted)
            .padding(.horizontal, 36)

            VStack(spacing: 0) {
                if !StudioRenderEnvironment.isSnapshotMode {
                    if filteredLiveModels.isEmpty {
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                        HStack {
                            Text(emptyModelMessage)
                                .studioFont(13)
                                .foregroundStyle(StudioColors.muted)
                            Spacer()
                        }
                        .frame(height: 60)
                    } else {
                    ForEach(filteredLiveModels, id: \.self) { m in
                        let mid = m["modelId"] ?? m["id"] ?? "model"
                        let mver = m["version"] ?? state.t("Chưa xác minh")
                        let meta = liveModelMetadata(m)
                        let statusLabel = meta.statusLabel
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                        HStack(spacing: 12) {
                            StudioIcon(.audio, size: 21, color: StudioColors.muted)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mid)
                                    .studioFont(15, weight: .medium)
                                    .foregroundStyle(StudioColors.ink)
                                Text(state.t("Phiên bản") + " " + mver)
                                    .studioFont(12)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            .frame(width: 420, alignment: .leading)
                            Text(meta.size)
                                .studioFont(13)
                                .foregroundStyle(StudioColors.ink)
                                .frame(width: 160, alignment: .leading)
                            Text(meta.backend)
                                .studioFont(12)
                                .foregroundStyle(StudioColors.muted)
                                .frame(width: 120, alignment: .leading)
                            HStack(spacing: 6) {
                                if statusLabel == "Sẵn sàng" {
                                    StudioIcon(.check, size: 17, color: StudioColors.green)
                                    Text(state.t(statusLabel)).studioFont(12, weight: .medium).foregroundStyle(StudioColors.green)
                                } else {
                                    Text(state.t(statusLabel))
                                        .studioFont(12)
                                        .foregroundStyle(statusLabel == "Lỗi xác minh" ? StudioColors.red : StudioColors.muted)
                                }
                            }
                            .frame(width: 168, alignment: .leading)
                            let btnLabel = statusLabel == "Sẵn sàng" ? "Gỡ bỏ" : "Tải xuống"
                            StudioButton(state.t(btnLabel), kind: .secondary, width: 144, height: 34) {
                                state.openModelDialog(m, remove: statusLabel == "Sẵn sàng")
                            }
                            Spacer()
                            Menu {
                                Button(state.t("Kiểm tra")) { state.dispatchAction("model.verify",payload:["modelId":mid,"version":mver]) }
                                Button(state.t("Giấy phép code & weights")) { state.openModelLicense(m) }
                                Button(state.t(btnLabel)) { state.openModelDialog(m,remove:statusLabel == "Sẵn sàng") }
                            } label: { StudioIcon(.more,size:17,color:StudioColors.muted) }
                        }
                        .frame(height: 60)
                    }
                    }
                } else {
                ForEach(filteredModels) { model in
                    let st = modelStatusOverrides[model.name] ?? model.status
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                    HStack(spacing: 12) {
                        StudioIcon(.audio, size: 21, color: StudioColors.muted)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.name)
                                .studioFont(15, weight: .medium)
                                .foregroundStyle(StudioColors.ink)
                            Text(model.role)
                                .studioFont(12)
                                .foregroundStyle(StudioColors.muted)
                        }
                        .frame(width: 420, alignment: .leading)

                        Text(model.size)
                            .studioFont(13)
                            .foregroundStyle(StudioColors.ink)
                            .frame(width: 160, alignment: .leading)

                        Text(model.backend)
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                            .frame(width: 120, alignment: .leading)

                        HStack(spacing: 6) {
                            if st == "Sẵn sàng" {
                                StudioIcon(.check, size: 17, color: StudioColors.green)
                                Text(st).studioFont(12, weight: .medium).foregroundStyle(StudioColors.green)
                            } else {
                                Text(st)
                                    .studioFont(12)
                                    .foregroundStyle(st == "Lỗi xác minh" ? StudioColors.red : (st == "Thử nghiệm" || st == "Chưa xác minh" || st == "Không tương thích" || st == "Có bản cập nhật") ? StudioColors.amber : StudioColors.muted)
                            }
                        }
                        .frame(width: 168, alignment: .leading)

                        let btnLabel: String = switch st {
                        case "Sẵn sàng", "Thử nghiệm", "Không tương thích": "Chi tiết"
                        case "Chưa xác minh": "Kiểm tra"
                        case "Đang tải 64%": "Tạm dừng"
                        case "Lỗi xác minh": "Thử lại"
                        case "Có bản cập nhật": "Cập nhật"
                        default: "Tải xuống"
                        }

                        StudioButton(state.t(btnLabel), kind: .secondary, icon: btnLabel == "Tải xuống" ? .download : nil, width: 144, height: 34) {
                            if btnLabel == "Tải xuống" {
                                state.activeDialog = .a39_model_download
                            } else {
                                state.activeDialog = .a43_model_detail
                            }
                        }
                        Spacer()
                        StudioIcon(.more, size: 17, color: StudioColors.muted)
                    }
                    .frame(height: 60)
                }
                }
                Rectangle().fill(StudioColors.line).frame(height: 1)
            }

            HStack {
                if !StudioRenderEnvironment.isSnapshotMode {
                    let installedCount = state.liveModelsList.filter { ["verified", "ready"].contains(($0["state"] ?? "").lowercased()) }.count
                    Text(state.t("Đã cài") + (state.modelListRefreshFailed ? ": —" : ": \(installedCount) / \(state.liveModelsList.count)"))
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(StudioColors.ink)
                } else {
                    Text("Đã cài: 164 MiB · minh họa")
                        .studioFont(13, weight: .medium)
                        .foregroundStyle(StudioColors.ink)
                }
                Spacer()
                Text(state.t("Tương thích / RAM: kiểm tra theo từng model"))
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                Spacer()
                StudioButton(state.t("Kiểm tra môi trường"), kind: .secondary, icon: .refresh, width: 222, height: 36) {
                    state.currentRoute = .settingsSubpage(.a111_runtime_setup)
                }
            }
            .padding(.top, 4)

            HStack {
                Text(state.t("Tự giải phóng model sau xử lý"))
                    .studioFont(13, weight: .medium)
                    .foregroundStyle(StudioColors.ink)
                Spacer()
                StudioToggle(isOn: Binding(
                    get: { StudioRenderEnvironment.isSnapshotMode ? autoUnload : state.settingsToggleValues["Giải phóng model sau khi dùng", default: autoUnload] },
                    set: { newVal in
                        autoUnload = newVal
                        if !StudioRenderEnvironment.isSnapshotMode {
                            state.dispatchAction("settings.update", payload: ["path": "performance.unloadModel", "value": String(newVal)])
                        }
                    }
                ))
            }
        }
    }

    private var standardContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if activeTab == .performance {
                let items = (!StudioRenderEnvironment.isSnapshotMode && !state.livePerformanceMetrics.isEmpty) ? state.livePerformanceMetrics : SettingsFixtures.performanceMetrics
                metricsStrip(items, note: StudioRenderEnvironment.isSnapshotMode ? "Apple M1 · 16 GB · Các chỉ số chỉ minh họa" : "Chỉ số tài nguyên thực tế của hệ thống")
            } else if activeTab == .storage {
                let items = (!StudioRenderEnvironment.isSnapshotMode && !state.liveStorageMetrics.isEmpty) ? state.liveStorageMetrics : SettingsFixtures.storageMetrics
                metricsStrip(items, note: StudioRenderEnvironment.isSnapshotMode ? "Dung lượng minh họa · Dữ liệu gốc không bị xóa khi dọn cache." : "Dữ liệu gốc không bị xóa khi dọn cache.")
            }

            let rows = SettingsFixtures.rowsByTab[activeTab] ?? []
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    HStack {
                        Text(state.t(row.label))
                            .studioFont(14, weight: .medium)
                            .foregroundStyle(StudioColors.ink)
                        Spacer()
                        if row.value == "Bật" {
                            StudioToggle(isOn: Binding(
                                get: { state.settingsToggleValues[row.label, default: true] },
                                set: { newVal in
                                    if StudioRenderEnvironment.isSnapshotMode { state.settingsToggleValues[row.label] = newVal }
                                    else if let path = SettingsFixtures.settingPaths[row.label] { state.dispatchAction("settings.update", payload: ["path": path, "value": String(newVal)]) }
                                }
                            ))
                            .disabled(!StudioRenderEnvironment.isSnapshotMode && SettingsFixtures.settingPaths[row.label] == nil)
                        } else if ["Thay đổi", "Kiểm tra", "Xem chi tiết", "Chạy kiểm tra", "Mở log", "Xuất báo cáo", "Kiểm tra cập nhật", "Xem phím tắt", "Khôi phục"].contains(row.value) {
                            StudioButton(state.t(row.value), kind: .secondary, width: 192, height: 34) {
                                handleSettingsAction(row.label)
                            }
                        } else if ["Luôn bật", "1 · cố định"].contains(row.value) {
                            Text(state.t(row.value))
                                .studioFont(13)
                                .foregroundStyle(StudioColors.muted)
                        } else {
                            let currentVal = row.label == "Ngôn ngữ"
                                ? (StudioRenderEnvironment.isSnapshotMode ? row.value : state.language.rawValue)
                                : state.settingsSelectValues[row.label, default: row.value]
                            let options: [String] = StudioRenderEnvironment.isSnapshotMode
                                ? (row.label == "Ngôn ngữ" ? StudioLanguage.allCases.map(\.rawValue) : [row.value, "Mặc định", "Tùy chỉnh"])
                                : SettingsFixtures.settingChoices[row.label]?.map { $0.0 } ?? []
                            if !StudioRenderEnvironment.isSnapshotMode && options.isEmpty {
                                Text(state.t(currentVal))
                                    .studioFont(13)
                                    .foregroundStyle(StudioColors.muted)
                            } else {
                                StudioControlRow(
                                    label: "",
                                    value: currentVal,
                                    kind: .select,
                                    options: options,
                                    onSelectOption: { chosen in
                                        if !StudioRenderEnvironment.isSnapshotMode {
                                            if let path = SettingsFixtures.settingPaths[row.label], let value = SettingsFixtures.settingChoices[row.label]?.first(where: { $0.0 == chosen })?.1 {
                                                state.dispatchAction("settings.update", payload: ["path": path, "value": value])
                                            }
                                        } else if row.label == "Ngôn ngữ", let lang = StudioLanguage(rawValue: chosen) {
                                            state.language = lang
                                        } else {
                                            state.settingsSelectValues[row.label] = chosen
                                        }
                                    }
                                )
                                .frame(width: 332)
                            }
                        }
                    }
                    .frame(height: 49)
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                }
            }

            if activeTab == .storage {
                HStack(spacing: 14) {
                    StudioButton(state.t("Dọn cache"), kind: .secondary, icon: .trash, width: 158, height: 36) {
                        state.activeDialog = .a57_clear_cache
                    }
                    Text(state.t("Chỉ xóa dữ liệu có thể tái tạo."))
                        .studioFont(12)
                        .foregroundStyle(StudioColors.muted)
                }
                .padding(.top, 6)
            } else if activeTab == .performance {
                StudioNoticeBanner(
                    title: state.t("Bảo vệ tài nguyên luôn hoạt động"),
                    body: state.t("Tự giảm tải theo áp lực bộ nhớ và nhiệt độ; không tự giảm chất lượng đầu ra."),
                    kind: .info
                )
                .padding(.top, 6)
            }

            if !StudioRenderEnvironment.isSnapshotMode && activeTab == .diagnostics && showDiagnosticsLog {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(state.t("Nhật ký chẩn đoán hệ thống"))
                            .studioFont(14, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Spacer()
                        StudioButton(state.t("Đóng"), kind: .secondary, width: 92, height: 28) {
                            showDiagnosticsLog = false
                        }
                    }
                    ScrollView {
                        Text(state.liveDiagnosticsLog.isEmpty ? state.t("Đang tải nhật ký…") : state.liveDiagnosticsLog)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(StudioColors.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 200)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 6).fill(StudioColors.soft))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(StudioColors.line, lineWidth: 1))
                }
                .padding(.top, 8)
            }

            Spacer(minLength: 16)
            Rectangle().fill(StudioColors.line).frame(height: 1)
            HStack(spacing: 8) {
                StudioIcon(.check, size: 17, color: StudioColors.green)
                Text(StudioStrings.t("Thiết lập được lưu tự động", language: lang))
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                Spacer()
            }
        }
    }

    private func metricsStrip(_ items: [(String, String)], note: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                ForEach(items, id: \.0) { label, val in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.t(label))
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                        Text(label == "Thư mục dữ liệu" ? val : state.t(val))
                            .studioFont(21, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(state.t(note))
                .studioFont(12)
                .foregroundStyle(StudioColors.muted)
            Rectangle().fill(StudioColors.line).frame(height: 1)
        }
    }

    private func handleSettingsAction(_ label: String) {
        switch label {
        case "Phím tắt": state.activeDialog = .a116_shortcuts
        case "Thiết lập mặc định": state.activeDialog = .a112_reset_settings
        case "Phiên bản ứng dụng": state.activeDialog = .a113_app_update
        case "Báo cáo tài nguyên": state.onRequestExportDiagnostics?()
        case "Môi trường ARM64", "Python / FFmpeg / DSP", "MLX / Core ML", "Kiểm thử inference":
            state.dispatchAction("runtime.check")
            state.currentRoute = .settingsSubpage(.a111_runtime_setup)
        case "Giấy phép code & weights":
            state.openModelLicense()
        case "Nhật ký xử lý":
            state.dispatchAction("diagnostics.inspect")
            if !StudioRenderEnvironment.isSnapshotMode {
                showDiagnosticsLog = true
            } else {
                state.currentRoute = .tableOrDetail(.a124_notification_center)
            }
        case "Thư mục dự án":
            state.dispatchAction("storage.move", payload: ["kind": "project"])
        case "Thư mục model":
            state.dispatchAction("storage.move", payload: ["kind": "model"])
        case "Thư mục xuất file":
            state.dispatchAction("storage.move", payload: ["kind": "export"])
        default:
            state.toastMessage = "Đã mở \(label)"
        }
    }
}
