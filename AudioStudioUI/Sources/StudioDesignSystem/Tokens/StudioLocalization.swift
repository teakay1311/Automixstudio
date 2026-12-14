import SwiftUI

public enum StudioLanguage: String, CaseIterable, Sendable {
    case vi = "Tiếng Việt"
    case en = "English"
}

private struct StudioLanguageKey: EnvironmentKey {
    static let defaultValue: StudioLanguage = .vi
}

public extension EnvironmentValues {
    var studioLanguage: StudioLanguage {
        get { self[StudioLanguageKey.self] }
        set { self[StudioLanguageKey.self] = newValue }
    }
}

public struct StudioProjectItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}
private struct StudioProjectsKey: EnvironmentKey { static let defaultValue: [StudioProjectItem] = [] }
private struct StudioActiveProjectKey: EnvironmentKey { static let defaultValue: StudioProjectItem? = nil }
private struct StudioProjectMenuActionKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}
public extension EnvironmentValues {
    var studioProjectMenuAction: (@MainActor @Sendable (String) -> Void)? {
        get { self[StudioProjectMenuActionKey.self] }
        set { self[StudioProjectMenuActionKey.self] = newValue }
    }
    var studioProjects: [StudioProjectItem] {
        get { self[StudioProjectsKey.self] }
        set { self[StudioProjectsKey.self] = newValue }
    }
    var studioActiveProject: StudioProjectItem? {
        get { self[StudioActiveProjectKey.self] }
        set { self[StudioActiveProjectKey.self] = newValue }
    }
}

public enum StudioStrings {
    private static let enMap: [String: String] = [
        "sẵn sàng": "ready",
        "model": "models",
        // Settings, accessibility and live project labels
        "Cá nhân hóa giao diện và hành vi mặc định của ứng dụng.": "Customize the interface and default app behavior.",
        "Tải và quản lý model chạy cục bộ. Không cần cài bằng Terminal.": "Download and manage local models without using Terminal.",
        "Quản lý và kiểm thử plugin hiệu ứng VST3 / AUv2 cục bộ.": "Manage and test local VST3 and AUv2 effects.",
        "Tự điều phối tài nguyên để giữ máy Mac hoạt động ổn định.": "Manage resources automatically to keep your Mac responsive.",
        "Thiết bị nghe, chất lượng project và cấu hình xuất mặc định.": "Playback devices, project quality and export defaults.",
        "Quản lý vị trí dữ liệu, dung lượng và bộ nhớ đệm.": "Manage data locations, disk space and cache.",
        "Kiểm tra môi trường, nhật ký, giấy phép và báo cáo kỹ thuật.": "Check the runtime, logs, licenses and technical reports.",
        "Ngôn ngữ": "Language",
        "Tiếng Việt": "Vietnamese",
        "Giao diện": "Appearance",
        "Sáng": "Light",
        "Chế độ mặc định": "Default mode",
        "Giữ đặc trưng âm thanh": "Preserve sound character",
        "Tự lưu dự án": "Auto-save projects",
        "Khi xử lý xong": "After processing",
        "Hướng dẫn ngắn": "Quick tips",
        "Tạo dự án khi kéo thả": "Create project on drop",
        "Phím tắt": "Keyboard shortcuts",
        "Xem phím tắt": "View shortcuts",
        "Thiết lập mặc định": "Default settings",
        "Chế độ hiệu năng": "Performance mode",
        "Ngân sách RAM mục tiêu": "Target RAM budget",
        "Giải phóng model sau khi dùng": "Unload models after use",
        "Tác vụ nặng đồng thời": "Concurrent heavy tasks",
        "Bảo vệ nhiệt & bộ nhớ": "Thermal and memory protection",
        "1 · cố định": "1 · fixed",
        "Luôn bật": "Always on",
        "Thiết bị phát": "Playback device",
        "Sample rate dự án": "Project sample rate",
        "Theo nguồn": "Match source",
        "Buffer phát lại": "Playback buffer",
        "Định dạng mặc định": "Default format",
        "Kênh xuất": "Output channels",
        "Chất lượng MP3": "MP3 quality",
        "Chất lượng AAC": "AAC quality",
        "Kiểm tra sau mã hóa": "Verify after encoding",
        "Xuất nhanh": "Quick export",
        "Dùng thiết lập gần nhất": "Use last settings",
        "Thư mục dự án": "Project folder",
        "Thư mục model": "Model folder",
        "Thư mục xuất file": "Export folder",
        "Thay đổi": "Change",
        "Giới hạn cache": "Cache limit",
        "Dọn cache cũ": "Clear old cache",
        "Môi trường ARM64": "ARM64 runtime",
        "Kiểm tra": "Check",
        "Giấy phép code & weights": "Code and model licenses",
        "Xem chi tiết": "View details",
        "Kiểm thử inference": "Inference test",
        "Chạy kiểm tra": "Run test",
        "Nhật ký xử lý": "Processing log",
        "Mở log": "Open log",
        "Báo cáo tài nguyên": "Resource report",
        "Xuất báo cáo": "Export report",
        "Phiên bản ứng dụng": "App version",
        "Kiểm tra cập nhật": "Check for updates",
        "Mặc định hệ thống": "System default",
        "Bật": "On",
        "Tắt": "Off",
        "Thông minh": "Smart",
        "Chuyên sâu": "Professional",
        "Nhanh": "Fast",
        "Mở kết quả": "Open results",
        "Xóa tác vụ": "Remove job",
        "Giữ màn hình hiện tại": "Stay on current screen",
        "Tiết kiệm": "Eco",
        "Cân bằng": "Balanced",
        "Thu gọn thanh bên": "Collapse sidebar",
        "Mở rộng sidebar": "Expand sidebar",
        "Thông báo chưa đọc": "Unread notifications",
        "Nguồn âm thanh": "Audio sources",
        "Chọn đầu ra tách stem": "Choose stem output",
        "Bạn muốn xuất toàn bộ các stem đã tách hay chỉ 1 stem riêng lẻ?": "Export all separated stems or a single stem?",
        "Tất cả stem": "All stems",
        "Chỉ Vocal": "Vocals only",
        "Chỉ Instrumental": "Instrumental only",
        "Không tìm thấy kết quả QC của phiên bản này.": "No QC results found for this version.",
        "Phiên bản chưa đạt QC. Hãy xem báo cáo trước khi xuất.": "This version failed QC. Review the report before exporting.",
        "Xuất phiên bản có cảnh báo QC?": "Export this version with QC warnings?",
        "Các mục cần xem lại: ": "Review these items: ",
        ". Các số đo và cảnh báo được giữ nguyên trong báo cáo.": ". The report retains all measurements and warnings.",
        "Tiếp tục xuất": "Continue Export",
        "Đã xuất: ": "Exported: ",
        "Dải động loudness": "Loudness range",
        "Độ động": "Crest factor",
        "Tương thích mono": "Mono compatibility",
        "Tương quan stereo": "Stereo correlation",
        "Cân bằng phổ": "Spectral balance",
        "Khoảng lặng": "Silence",
        "Chỉ số QC cần xem lại": "QC metric requiring review",
        "Tùy chọn dự án": "Project options",
        "Khôi phục sao lưu": "Restore Backup",
        "Cấu hình đã lưu": "Saved Presets",
        "Đã lưu thiết lập.": "Settings saved.",
        "Đã lưu thiết lập plugin.": "Plugin settings saved.",
        "Đã lưu dự án.": "Project saved.",
        "Đã lưu": "Saved",
        "Đang xử lý": "Processing",
        "Dự án": "Project",
        "Thử nghiệm": "Experimental",
        "Chưa cài": "Not installed",
        "Đang tải": "Downloading",
        "Lỗi xác minh": "Verification failed",
        "Phiên bản": "Version",
        "Gỡ bỏ": "Remove",
        "Tải xuống": "Download",
        "Model / chức năng": "Model / function",
        "Dung lượng": "Size",
        "Hành động": "Actions",
        "Danh sách model đang trống.": "The model list is empty.",
        "Không tìm thấy model phù hợp bộ lọc.": "No models match the filter.",
        "Đã cài": "Installed",
        "Tương thích / RAM: kiểm tra theo từng model": "Compatibility and RAM vary by model",
        "Chỉ số tài nguyên thực tế của hệ thống": "Current system resources",
        "Dữ liệu gốc không bị xóa khi dọn cache.": "Clearing the cache preserves original files.",
        "Chỉ xóa dữ liệu có thể tái tạo.": "Only regenerable data is removed.",
        "Nhật ký chẩn đoán hệ thống": "System diagnostics log",
        "Đang tải nhật ký…": "Loading log…",
        "RAM hệ thống": "System RAM",
        "Tác vụ nặng": "Heavy tasks",
        "1 · tuần tự": "1 · sequential",
        "Trống trên SSD": "Free SSD space",
        "Thư mục dữ liệu": "Data folder",
        "File nguồn gốc": "Source files",
        "Chỉ đọc": "Read only",
        "Công việc": "Task",
        "Chế độ": "Mode",
        "Phong cách": "Style",
        "Âm lượng": "Loudness",
        "Tùy chỉnh": "Customize",
        "Đa track": "Multitrack",
        "Bài nhạc hoàn chỉnh": "Full song",
        "Mở timeline": "Open timeline",
        "Kéo thả tệp WAV/FLAC/MP3 vào cửa sổ hoặc bấm \"+ Thêm file\" để bắt đầu.": "Drop WAV, FLAC or MP3 files here or click Add File to start.",
        "Phân tích thông minh": "Smart analysis",
        "Chưa có vấn đề được phát hiện từ phân tích.": "Analysis found no issues.",
        "Chưa có tệp": "No file",
        "Thử từ khóa khác hoặc xóa bộ lọc đang áp dụng.": "Try another search or clear the filters.",
        "Tìm plugin mới hoặc chọn thư mục đã cài đặt.": "Scan for plugins or select an installation folder.",
        "Kết quả cần cập nhật": "Results need updating",
        "Kết quả phiên bản": "Version results",
        "Thông số đã thay đổi sau lần render.": "Parameters changed after rendering.",
        "Phiên bản lịch sử": "Previous version",
        "Đang xem phiên bản đã lưu trước đó.": "Viewing a previous version.",
        "Cần xử lý lại": "Reprocessing needed",
        "Phiên bản đã lưu": "Saved version",
        "Chưa có phiên bản": "No version",
        "Chưa đo": "Not measured",
        "Chưa có": "None",
        "Nghe A/B trước khi xuất.": "Compare A/B before exporting.",
        "A — Bản mix ban đầu": "A — Original mix",
        "B — Bản master": "B — Master",
        "A · Ban đầu": "A · Original",
        "B · Đã xử lý": "B · Processed",
        "Cân bằng loudness": "Match loudness",
        "Đồng bộ thời gian": "Sync playback",
        "Thay đổi đã thực hiện": "Changes made",
        "Recipe được lưu cùng snapshot của phiên bản.": "The recipe is saved with the version snapshot.",
        "Bản xuất hiện tại là phiên bản cũ": "The selected export is an older version",
        "Chạy lại xử lý hoặc chọn xuất bản đã lưu một cách rõ ràng.": "Run processing again or explicitly select a saved version to export.",
        "Xem phiên bản": "View versions",
        "Nghe xác nhận trước khi xuất": "Listen before exporting",
        "Chỉ số kỹ thuật không thay thế đánh giá chất lượng bằng tai.": "Listen to the audio as well as checking the measurements.",
        "Xử lý lại": "Reprocess",
        "Theo track": "By track",
        "Theo bus": "By bus",
        "Thêm plugin": "Add plugin",
        "Chưa có track. Nhập âm thanh để bắt đầu.": "No tracks yet. Import audio to start.",
        "Mở Routing": "Open routing",
        "Thêm plugin Master": "Add master plugin",
        "chọn FX để mở thông số của đúng track.": "select FX to edit that track.",
        "Tắt tiếng render": "Mute in render",
        "Solo nguồn": "Solo source",
        "Nghe riêng tệp nguồn; không thay thông số render.": "Solo the source without changing render settings.",
        "0 ngày": "0 days",
        "7 ngày": "7 days",
        "30 ngày": "30 days",
        "90 ngày": "90 days",
        // Shell & Sidebar
        "Audio Studio": "Audio Studio",
        "Dự án mới": "New Project",
        "Tìm kiếm dự án": "Search Projects",
        "Hàng đợi xử lý": "Processing Queue",
        "Hôm nay": "Today",
        "7 ngày trước": "7 Days Ago",
        "Xử lý trên thiết bị": "On-Device Processing",
        "Cài đặt": "Settings",
        // Project Tabs & Actions
        "Tổng quan": "Overview",
        "Mixer": "Mixer",
        "Mastering": "Mastering",
        "Kết quả": "Results",
        "Thêm file": "Add File",
        "Đã khóa": "Locked",
        // Settings Tabs & Chrome
        "Chung": "General",
        "Model AI": "AI Models",
        "Plugin": "Plugins",
        "Hiệu năng": "Performance",
        "Âm thanh & xuất file": "Audio & Export",
        "Âm thanh": "Audio",
        "Lưu trữ": "Storage",
        "Chẩn đoán": "Diagnostics",
        "Thiết lập ứng dụng · Lưu tự động": "App Preferences · Auto-saved",
        "Thiết lập được lưu tự động": "Preferences are saved automatically",
        "Thư viện model AI": "AI Model Library",
        "Tải bộ model khuyến nghị": "Download Recommended Models",
        "Tìm model…": "Search models…",
        "Tất cả model": "All Models",
        "Kiểm tra môi trường": "Check Runtime",
        "Tự giải phóng model sau xử lý": "Auto-unload models after processing",
        "Dọn cache": "Clear Cache",
        // Home & Search & Queue
        "Bạn muốn hoàn thiện bài nhạc nào?": "Which track would you like to finish?",
        "Mixing và mastering tự động ngay trên máy Mac.": "Automatic mixing and mastering locally on your Mac.",
        "Kéo thả âm thanh vào đây": "Drop audio files here",
        "Chọn file": "Choose Files",
        "Tìm kiếm": "Search",
        "Kết quả tìm kiếm": "Search Results",
        "Không có dự án phù hợp": "No matching projects",
        "Hàng đợi": "Queue",
        "Tạm dừng tất cả": "Pause All",
        "Thêm dự án": "Add Project",
        "Một tác vụ nặng tại một thời điểm": "One heavy task at a time",
        // Transport & Common Actions
        "Tự động Mix & Master": "Auto Mix & Master",
        "Nghe thử nhanh": "Quick Preview",
        "Nghe vùng chọn": "Preview Selection",
        "Xuất bài nhạc": "Export Audio",
        "Tinh chỉnh": "Refine",
        "Cùng loudness": "Loudness Matched",
        "Hoàn tác": "Undo",
        "Làm lại": "Redo",
        "Đóng": "Close",
        "Hủy": "Cancel",
        "Lưu": "Save",
        "Áp dụng": "Apply",
        "Khôi phục": "Restore",
        // Plugin Engine V6.0
        "Tự động sử dụng": "Auto Use",
        "Tìm plugin…": "Search plugins…",
        "Thư mục": "Folders",
        "Tìm plugin mới": "Discover Plugins",
        "Quét hàng loạt": "Batch Scan",
        "Quét 1 plugin": "Scan 1 plugin",
        "Quét %ld plugin": "Scan %ld plugins",
        "Không cài thêm model nào.": "No additional models were installed.",
        "Không thể xác minh danh mục model khuyến nghị.": "Could not verify the recommended model catalog.",
        "Kiểm tra & thiết lập môi trường": "Runtime checks and setup",
        "Kiểm tra lại": "Check again",
        "Cài thành phần tương thích": "Install compatible components",
        "Không kích hoạt AI chưa qua kiểm thử; DSP vẫn có thể hoạt động nếu môi trường cơ bản hợp lệ.": "Untested AI models remain disabled. DSP may work if the basic runtime is available.",
        "Môi trường Python & PluginWorker sẵn sàng.": "Python and PluginWorker are ready.",
        "Một số thành phần runtime chưa sẵn sàng.": "Some runtime components are not ready.",
        "Hoàn tất": "Completed",
        "Đã hủy": "Cancelled",
        "Quét Plugin": "Plugin scan",
        "Đổi thứ tự": "Reorder",
        "Không thể kiểm tra bộ model khuyến nghị.": "Could not check recommended models.",
        "Không thể tạm dừng tải model.": "Could not pause the model download.",
        "Không thể cập nhật danh sách model.": "Could not refresh the model list.",
        "Trạng thái": "Status",
        "Thao tác": "Actions",
        "Tạm dừng": "Pause",
        "Tiếp tục": "Resume",
        "Dừng tất cả": "Stop All",
        "Không có plugin phù hợp": "No matching plugins",
        "Xóa bộ lọc": "Clear Filters",
        "Không tìm thấy plugin": "No audio plugins found",
        "Tất cả": "All",
        "Audio": "Audio",
        "Sẵn sàng": "Ready",
        "Bảo vệ tài nguyên luôn hoạt động": "Resource protection is always on",
        "Tự giảm tải theo áp lực bộ nhớ và nhiệt độ; không tự giảm chất lượng đầu ra.": "Processing load adjusts automatically to memory pressure and temperature. Output quality is preserved.",
        "Chưa quét": "Unscanned",
        "Đang chờ": "Queued",
        "Đang quét": "Scanning",
        "Đã tạm dừng": "Paused",
        "Thất bại": "Failed",
        "Chi tiết": "Details",
        "Quét": "Scan",
        "Dừng": "Stop",
        "Thử lại": "Retry",
        "Hỗ trợ một phần": "Partial",
        "Lỗi": "Errors",
        // Menu bar, Project Menu, Dialogs & Filters (BUG-28)
        "Nhập âm thanh…": "Import Audio…",
        "Xuất âm thanh…": "Export Audio…",
        "Cài đặt…": "Settings…",
        "Phát & Xem": "Playback & View",
        "Phát / Tạm dừng": "Play / Pause",
        "Đổi tên dự án": "Rename Project",
        "Sao lưu dự án": "Backup Project",
        "Khôi phục bản sao lưu": "Restore Backup",
        "Cấu hình đã lưu (Presets)": "Saved Presets",
        "Xóa dự án": "Delete Project",
        "Xóa track khỏi dự án": "Remove Track from Project",
        "Mở Track Inspector": "Open Track Inspector",
        "Dự án chưa có tệp âm thanh": "Project has no audio files",
        "Chọn dải EQ cần lưu.": "Select an EQ band to save.",
        "Chưa chọn model": "No model selected",
        "Chưa có số liệu": "Not available",
        "Chưa xác minh": "Unverified",
        "Theo thông tin model đã chọn": "Matches selected model",
        "Dự án đã thay đổi; hãy xác nhận lại.": "Project changed; please confirm again.",
        "Chọn lại model cần xác nhận.": "Please re-select the model to confirm.",
        "Model chưa có phiên bản đã xác minh để cài.": "No verified version available to install.",
        "Tiếp tục tất cả": "Resume All",
        "Lọc thông báo": "Filter Notifications",
        "Chỉ chưa đọc": "Unread Only",
        "Tất cả thông báo": "All Notifications",
        "Đánh dấu đã đọc tất cả": "Mark All Read",
        "Quản lý dự án": "Project Management",
        "Tất cả tác vụ": "All Jobs",
        "Âm thanh (Audio)": "Audio",
        "Chỉ thủ công": "Manual Only",
        "Ưu tiên": "Prefer",
        "Vô hiệu hóa": "Disabled",
        "Tự động": "Auto",
        "Đang xử lý…": "Processing…",
        "Hủy xử lý": "Cancel Processing",
        "Phân tích lại": "Re-analyze",
        "Báo cáo chi tiết": "Detailed Report",
        "Về kết quả": "Back to Results",
        "Phát": "Play",
        "Vị trí phát": "Playback position",
        "Đang xếp lịch xử lý": "Scheduling processing",
        "Đã khóa thay đổi nguồn và thông số của tác vụ hiện tại.": "Source and parameter changes are locked for the current job.",
        "Đã nạp âm thanh phiên bản ": "Loaded audio for version ",
        "Nghe A/B": "Compare A/B",
        "Mỗi lần xử lý tạo phiên bản mới. File nguồn luôn được giữ nguyên.": "Each processing run creates a new version. The source file stays unchanged.",
        "Chưa có phiên bản đã xử lý.": "No processed versions yet.",
        "Lịch sử phiên bản": "Version History",
        "Mở giao diện gốc": "Open Native UI",
        "Kiểm tra sâu": "Deep Diagnose",
        "Xem log": "View Log",
        "Xuất log": "Export Log"
    ]

    private static let errorMapVI: [String: String] = [
        "plugin.fingerprintMismatch": "Lỗi: Không khớp dấu vân tay (SHA-256) của plugin. Hãy quét lại plugin.",
        "plugin.unavailable": "Lỗi: Plugin không khả dụng hoặc đã bị vô hiệu hóa.",
        "plugin.quarantined": "Lỗi: Plugin đang bị cách ly an toàn.",
        "plugin.autoProfileUnavailable": "Lỗi: Plugin chưa có hồ sơ xác minh tự động hợp lệ.",
        "plugin.hostBusy": "Lỗi: Hệ thống đang chạy một tác vụ âm thanh/plugin khác.",
        "export.destinationPermissionRequired": "Lỗi: Cần chọn lại thư mục/tệp đích để cấp quyền ghi.",
        "export.notRetryable": "Lỗi: Bản xuất này không ở trạng thái có thể thử lại.",
        "model.releaseNotVerified": "Model chưa có bản phát hành đã xác minh.",
        "model.noActiveTransfer": "Không có lượt tải model nào đang diễn ra.",
        "model.inUse": "Không thể gỡ vì một tác vụ đang dùng phiên bản này.",
        "model.confirmationRequired": "Hãy chọn và xác nhận lại phiên bản model cần gỡ.",
        "storage.confirmationRequired": "Lỗi: Cần xác nhận trước khi dọn cache.",
        "processing.previewFailed": "Lỗi: Không thể tạo bản nghe thử nhanh.",
        "project.staleRevision": "Dự án đã thay đổi; hãy làm mới trước khi lưu.",
        "project.notFound": "Lỗi: Không tìm thấy dự án.",
        "playback.playFailed": "Lỗi: Không thể phát nguồn âm thanh này.",
        "playback.emptySelection": "Vùng chọn không còn âm thanh để phát.",
        "diagnostics.failed": "Lỗi: Không thể đọc nhật ký chẩn đoán."
    ]

    private static let errorMapEN: [String: String] = [
        "plugin.fingerprintMismatch": "Error: Plugin bundle SHA-256 mismatch. Please rescan the plugin.",
        "plugin.unavailable": "Error: Plugin is unavailable or disabled.",
        "plugin.quarantined": "Error: Plugin is quarantined.",
        "plugin.autoProfileUnavailable": "Error: Plugin has no verified automatic profile.",
        "plugin.hostBusy": "Error: Another audio or plugin task is currently running.",
        "export.destinationPermissionRequired": "Error: Destination write permission is required.",
        "export.notRetryable": "Error: This export cannot be retried.",
        "model.releaseNotVerified": "No verified model release is available.",
        "model.noActiveTransfer": "No model download is in progress.",
        "model.inUse": "A job is using this version. It cannot be removed.",
        "model.confirmationRequired": "Select the model version again and confirm removal.",
        "storage.confirmationRequired": "Error: Confirmation required before clearing cache.",
        "processing.previewFailed": "Error: Could not render quick preview.",
        "project.staleRevision": "Project has changed; please refresh before saving.",
        "project.notFound": "Error: Project not found.",
        "playback.playFailed": "Error: Could not start audio playback.",
        "playback.emptySelection": "The selection has no audio to play.",
        "diagnostics.failed": "Error: Could not load diagnostics log."
    ]

    @MainActor
    public static func modelActionMessage(removing: Bool, modelID: String, version: String,
                                          succeeded: Bool, errorKey: String?, refreshed: Bool,
                                          language: StudioLanguage) -> String {
        let name = "\(modelID) \(version)"
        let english = language == .en
        let result: String
        if succeeded {
            if removing {
                result = english ? "Removed model \(name)." : "Đã gỡ model \(name)."
            } else {
                result = english ? "Installed model \(name)." : "Đã cài đặt model \(name)."
            }
        } else if removing && errorKey == "confirmation.required" {
            result = localizeError("model.confirmationRequired", language: language)
        } else if let key = errorKey, ["model.inUse", "model.confirmationRequired", "model.releaseNotVerified"].contains(key) {
            result = localizeError(key, language: language)
        } else if removing {
            result = english ? "Could not remove model \(name)." : "Không thể gỡ model \(name)."
        } else {
            result = english ? "Could not install model \(name)." : "Không thể cài đặt model \(name)."
        }
        return modelMessage(result, listFailed: !refreshed, language: language) ?? result
    }

    @MainActor
    public static func modelDownloadText(_ text: String, language: StudioLanguage) -> String {
        guard language == .en, !StudioRenderEnvironment.isSnapshotMode else { return text }
        switch text {
        case "Tải model AI": return "Download AI Models"
        case "Model sẽ được xác minh tương thích và kiểm tra tính toàn vẹn sau khi tải.":
            return "Compatibility and integrity will be verified after download."
        case "Dung lượng trọng số": return "Model Weights Size"
        case "Thiết bị": return "Device"
        case "Giấy phép": return "License"
        case "Apple Silicon / DSP an toàn": return "Apple Silicon / Safe DSP"
        default: return t(text, language: language)
        }
    }

    public static func recommendedModelCount(_ registryCount: Int, language: StudioLanguage) -> String {
        if language == .vi { return "\(registryCount) model khuyến nghị" }
        return "\(registryCount) recommended \(registryCount == 1 ? "model" : "models")"
    }

    public static func manualNotice(command: String, status: String?, language: StudioLanguage) -> String? {
        guard status == "offline_manual_required" else { return nil }
        switch command {
        case "appUpdate.check":
            return language == .vi ? "Bạn cần kiểm tra bản cập nhật ứng dụng theo cách thủ công."
                : "Please check for app updates manually."
        case "runtime.install":
            return language == .vi ? "Bạn cần cài đặt các thành phần xử lý theo cách thủ công."
                : "Please install the runtime components manually."
        default: return nil
        }
    }

    public static func jobStatus(_ code: String, language: StudioLanguage) -> String {
        let vi = language == .vi
        switch code {
        case "running", "Đang xử lý…": return vi ? "Đang xử lý" : "Processing"
        case "partial": return vi ? "Hoàn thành một phần" : "Partially completed"
        case "queued": return vi ? "Đang chờ" : "Queued"
        case "preflight": return vi ? "Đang kiểm tra" : "Checking"
        case "pausing": return vi ? "Đang tạm dừng" : "Pausing"
        case "paused": return vi ? "Đã tạm dừng" : "Paused"
        case "cancelling": return vi ? "Đang hủy" : "Cancelling"
        case "cancelled": return vi ? "Đã hủy" : "Cancelled"
        case "completed": return vi ? "Hoàn tất" : "Completed"
        case "failed": return vi ? "Thất bại" : "Failed"
        default: return code
        }
    }

    public static func analysisIssue(_ code: String, language: StudioLanguage) -> String {
        let vi = language == .vi
        switch code {
        case "resonance": return vi ? "Cộng hưởng" : "Resonance"
        case "space_tonal": return vi ? "Dư năng lượng ở dải trung trầm" : "Excess low-mid energy"
        case "dc_offset": return vi ? "Lệch mức DC" : "DC offset"
        case "clip": return vi ? "Vỡ tiếng do quá mức" : "Clipping"
        case "hum": return vi ? "Tiếng ù" : "Hum"
        case "sibilance": return vi ? "Âm gió chói" : "Sibilance"
        case "vocal_uneven": return vi ? "Âm lượng giọng hát không đều" : "Uneven vocal levels"
        case "mono_loss": return vi ? "Suy giảm khi chuyển sang mono" : "Mono compatibility loss"
        case "low_end_rumble": return vi ? "Tiếng ầm ở dải trầm" : "Low-end rumble"
        case "noise": return vi ? "Nhiễu nền" : "Background noise"
        case "click": return vi ? "Tiếng tách" : "Clicks"
        case "pitch_timing": return vi ? "Cao độ và nhịp" : "Pitch and timing"
        default: return code
        }
    }

    public enum ModelTransferAction { case checkRecommended, pause }

    /// Store the operation independently of the latest model.list response.
    public enum ModelResult {
        case catalogUnavailable
        case action(removing: Bool, id: String, version: String, succeeded: Bool, errorKey: String?)
        case transfer(ModelTransferAction, succeeded: Bool, errorKey: String?)

        public var isError: Bool {
            switch self {
            case .catalogUnavailable: return true
            case .action(_, _, _, let succeeded, _), .transfer(_, let succeeded, _): return !succeeded
            }
        }

        @MainActor public func message(language: StudioLanguage) -> String? {
            switch self {
            case .catalogUnavailable:
                return StudioStrings.t("Không thể xác minh danh mục model khuyến nghị.", language: language)
            case let .action(removing, id, version, succeeded, key):
                return StudioStrings.modelActionMessage(removing: removing, modelID: id, version: version,
                    succeeded: succeeded, errorKey: key, refreshed: true, language: language)
            case let .transfer(action, succeeded, key):
                return StudioStrings.modelTransferMessage(action, succeeded: succeeded, errorKey: key,
                    refreshed: true, language: language)
            }
        }
    }

    @MainActor
    public static func modelMessage(_ primary: String?, listFailed: Bool, language: StudioLanguage) -> String? {
        guard listFailed else { return primary }
        let warning = t("Không thể cập nhật danh sách model.", language: language)
        return primary.map { $0 + " " + warning } ?? warning
    }

    @MainActor
    public static func modelTransferMessage(_ action: ModelTransferAction, succeeded: Bool,
                                            errorKey: String?, refreshed: Bool, language: StudioLanguage) -> String? {
        var message: String?
        if succeeded {
            if action == .checkRecommended {
                message = t("Không cài thêm model nào.", language: language)
            }
        } else if let key = errorKey, let translation = (language == .en ? errorMapEN : errorMapVI)[key] {
            message = translation
        } else {
            message = t(action == .pause ? "Không thể tạm dừng tải model." : "Không thể kiểm tra bộ model khuyến nghị.",
                        language: language)
        }
        return modelMessage(message, listFailed: !refreshed, language: language)
    }

    @MainActor
    public static func localizeError(_ key: String, language: StudioLanguage) -> String {
        if language == .en {
            return errorMapEN[key] ?? enMap[key] ?? key
        }
        return errorMapVI[key] ?? key
    }

    @MainActor
    public static func t(_ vi: String, language: StudioLanguage) -> String {
        if StudioRenderEnvironment.isSnapshotMode || language == .vi {
            return vi
        }
        return enMap[vi] ?? vi
    }
}
