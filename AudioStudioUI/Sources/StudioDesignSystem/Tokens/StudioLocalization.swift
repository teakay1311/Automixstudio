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
        "Không có": "None",
        "Chưa xác minh nguồn": "Source not verified",
        "Tác vụ đang được giữ an toàn. Tiếp tục sẽ chạy lại từ đầu bằng DSP hiện tại.": "This job is safely held. Resume will restart it with the current DSP.",
        "Chưa có thông tin giấy phép.": "No license information yet.",
        "Sắp xếp": "Reorder",
        "Thông số track": "Track parameters",
        "Vai trò: %@ · Gain: %@ · Vấn đề: %@": "Role: %@ · Gain: %@ · Issues: %@",
        "Chọn nhóm hiệu ứng để mở bảng điều khiển riêng.": "Select an effect group to open its controls.",
        "Kiểm tra an toàn đầu ra luôn bật": "Output safety checks always enabled",
        "Bù loudness khi nghe A/B": "Match loudness during A/B playback",
        "Đồng bộ vị trí track": "Align track positions",
        "Giữ khoảng lặng đầu file; chỉ chỉnh offset nếu có căn cứ.": "Keep leading silence; adjust the offset only when justified.",
        "Giữ nguyên": "Keep unchanged",
        "Nguồn thời gian": "Timing source",
        "Không thể xuất file": "Unable to export",
        "Kiểm tra quyền ghi và dung lượng trống. Project và file nguồn vẫn an toàn.": "Check write permissions and free space. The project and source files are safe.",
        "Chọn thư mục khác": "Choose another folder",
        "Bản master": "Master",
        "Tải model AI": "Download AI model",
        "Model sẽ được xác minh tương thích và kiểm tra tính toàn vẹn sau khi tải.": "The model will be checked for compatibility and integrity after download.",
        "Dung lượng trọng số": "Weight size",
        "Thiết bị": "Device",
        "Giấy phép": "License",
        "Model chưa tương thích": "Model is incompatible",
        "Phiên bản macOS hoặc runtime hiện tại chưa đáp ứng yêu cầu model.": "The current macOS or runtime version does not meet the model requirements.",
        "Dùng phương án nhẹ": "Use a lighter alternative",
        "Phương án thay thế": "Alternative",
        "Tải hoặc xác minh thất bại": "Download or verification failed",
        "Không kích hoạt model chưa kiểm tra checksum hoặc inference thành công.": "Do not activate a model until checksum verification and inference succeed.",
        "Dữ liệu tạm": "Temporary data",
        "Thông tin model": "Model information",
        "Chỉ cài đặt checkpoint và runtime đã kiểm tra tương thích.": "Install only checkpoints and runtimes verified for compatibility.",
        "Kiểm tra model": "Check model",
        "Nguồn & checksum": "Source & checksum",
        "Cập nhật model": "Update model",
        "Phiên bản cũ vẫn được giữ nếu bản mới không vượt kiểm tra inference.": "The previous version is retained if the new version fails inference validation.",
        "Cập nhật": "Update",
        "Để sau": "Later",
        "Phiên bản mới": "New version",
        "Dự án cũ": "Existing projects",
        "Gỡ cài đặt model?": "Uninstall model?",
        "Không xóa dự án hay file đã xuất. Có thể tải lại khi cần.": "Projects and exported files are preserved. You can download the model again.",
        "Gỡ model": "Uninstall model",
        "Dung lượng giải phóng": "Space to free",
        "Không đủ dung lượng trống": "Not enough free space",
        "Cần thêm dung lượng cho cache và kết quả trung gian. Không tự xóa file nguồn.": "More space is needed for cache and intermediate results. Source files will not be deleted automatically.",
        "Quản lý lưu trữ": "Manage storage",
        "Dung lượng cần": "Space needed",
        "Giải pháp": "Solution",
        "Kết quả chưa đạt kiểm tra": "Result failed validation",
        "Phát hiện True Peak vượt mục tiêu. Bản hợp lệ trước đó được bảo toàn.": "True Peak exceeds the target. The previous valid version is preserved.",
        "Dùng bản hợp lệ": "Use valid version",
        "Không có cải thiện rõ ràng": "No clear improvement",
        "Bản xử lý chưa cho thấy lợi ích đáng tin cậy. Ưu tiên giữ bản gốc hoặc bản mix nhẹ hơn.": "Processing has not shown a reliable improvement. Keep the original or a lighter mix.",
        "Giữ bản gốc": "Keep original",
        "Đánh giá": "Assessment",
        "Nguồn": "Source",
        "Khôi phục dự án": "Recover project",
        "Tìm thấy checkpoint hợp lệ từ phiên làm việc trước.": "A valid checkpoint from the previous session was found.",
        "Mở bản đã lưu": "Open saved version",
        "File nguồn": "Source file",
        "Không tìm thấy file nguồn": "Source file not found",
        "Chọn lại vị trí file hoặc mở project ở chế độ chỉ xem.": "Locate the file again or open the project as read-only.",
        "Định vị file": "Locate file",
        "Chỉ xem": "Read-only",
        "File thiếu": "Missing file",
        "Vị trí cũ": "Previous location",
        "File không thể đọc": "Cannot read file",
        "File bị lỗi hoặc định dạng không được hỗ trợ. Các file hợp lệ khác vẫn được giữ.": "The file is damaged or unsupported. Other valid files are preserved.",
        "Chọn file khác": "Choose another file",
        "Xóa dự án?": "Delete project?",
        "Chỉ xóa dữ liệu project đã chọn. File âm thanh gốc nằm ngoài project không bị xóa.": "Only the selected project data is deleted. Original audio files outside the project are preserved.",
        "File gốc": "Original files",
        "Tên mới được cập nhật trong lịch sử và thư mục quản lý.": "The new name is updated in the history and managed folder.",
        "Lưu tên": "Save name",
        "Tên dự án": "Project name",
        "Dọn bộ nhớ đệm": "Clear cache",
        "Chỉ xóa dữ liệu trung gian có thể tạo lại. Không xóa model, nguồn hoặc bản master.": "Only recreatable intermediate data is removed. Models, sources and masters are preserved.",
        "Dữ liệu đang dùng": "Data in use",
        "Xác nhận yêu cầu tinh chỉnh": "Confirm refinement request",
        "Hệ thống chỉ thực hiện những mục tiêu đã nhận diện được.": "Only recognized goals will be applied.",
        "Áp dụng & nghe thử": "Apply & preview",
        "Yêu cầu": "Request",
        "Kế hoạch": "Plan",
        "Chưa hiểu yêu cầu": "Request not understood",
        "Hãy mô tả độ rõ, bass, âm lượng, độ chói, stereo hoặc độ động.": "Describe clarity, bass, loudness, brightness, stereo or dynamics.",
        "Sửa yêu cầu": "Edit request",
        "Không thay đổi": "No changes",
        "Thêm vào hàng đợi": "Add to queue",
        "Các project được xử lý tuần tự theo cấu hình đã chọn.": "Projects are processed sequentially with the selected settings.",
        "Thêm hàng đợi": "Add to queue",
        "Xuất tự động": "Automatic export",
        "Không thể đạt loudness an toàn": "Cannot reach loudness safely",
        "Mục tiêu hiện tại cần limiting quá mạnh. Nên giảm mức âm lượng mục tiêu.": "The current target requires excessive limiting. Reduce the target loudness.",
        "Dùng mức an toàn": "Use safe level",
        "Tự chỉnh": "Adjust manually",
        "Mục tiêu": "Target",
        "Đề xuất": "Suggestion",
        "Giấy phép model": "Model licenses",
        "Kiểm tra giấy phép mã nguồn và checkpoint riêng. Model chưa xác minh không được phân phối tự động.": "Check source-code and checkpoint licenses separately. Unverified models are not distributed automatically.",
        "Đã hiểu": "Understood",
        "Mã nguồn": "Source code",
        "Thiết lập lần đầu": "Initial setup",
        "Ứng dụng chạy local. Có thể bắt đầu bằng DSP và tải model khi cần.": "The app runs locally. Start with DSP and download models when needed.",
        "Tải bộ khuyến nghị": "Download recommended pack",
        "Bắt đầu với DSP": "Start with DSP",
        "Không thể nghe thử": "Unable to preview",
        "Kiểm tra thiết bị âm thanh. Kết quả xử lý vẫn được lưu.": "Check the audio device. Processing results remain saved.",
        "Chọn thiết bị": "Choose device",
        "Tình trạng": "Status",
        "Không có kết nối mạng": "No network connection",
        "Mixing và mastering local vẫn hoạt động. Tải model cần mạng.": "Local mixing and mastering still work. Model downloads require a connection.",
        "Tiếp tục offline": "Continue offline",
        "Model thiếu": "Missing model",
        "Thử lại tác vụ": "Retry job",
        "Chọn cấu hình nhẹ hơn hoặc tiếp tục từ checkpoint hợp lệ.": "Choose lighter settings or resume from a valid checkpoint.",
        "Khôi phục thông số hiệu ứng?": "Reset effect parameters?",
        "Các thay đổi thủ công của hiệu ứng này sẽ được bỏ. Có thể hoàn tác.": "Manual changes to this effect will be discarded. You can undo this.",
        "Hiệu ứng": "Effect",
        "Thông số đang được khóa": "Parameters are locked",
        "Tự động mixing không ghi đè các tham số đã khóa.": "Automatic mixing does not overwrite locked parameters.",
        "Giữ khóa": "Keep locked",
        "Mở khóa": "Unlock",
        "Thông số": "Parameters",
        "Giá trị": "Value",
        "Không đọc được thiết lập ứng dụng; dữ liệu dự án được giữ nguyên.": "Could not read application settings; project data was preserved.",
        "Đã đổi tên dự án.": "Project renamed.",
        "Đã xóa dự án.": "Project deleted.",
        "Đã thêm dự án vào hàng đợi.": "Project added to the queue.",
        "Đã tạo bản sao lưu.": "Backup created.",
        "Khôi phục bản nháp từ backup?": "Restore the draft from backup?",
        "File nguồn, phiên bản render và lịch sử hiện có được giữ nguyên.": "Source files, rendered versions and existing history are preserved.",
        "Đã khôi phục bản nháp; cần xử lý lại trước khi xuất bản mới.": "Draft restored; process again before exporting a new version.",
        "Dự án đã thay đổi; hãy chọn lại track cần xóa.": "The project changed; select the track again.",
        "Đã xóa track khỏi bản nháp; file nguồn và lịch sử được giữ nguyên.": "Track removed from the draft; source files and history were preserved.",
        "Có thể thoát ứng dụng an toàn.": "It is safe to quit.",
        "Đang có tác vụ xử lý chạy nền.": "Processing tasks are running in the background.",
        "Đã xác minh model.": "Model verified.",
        "Model chưa vượt qua kiểm tra toàn vẹn.": "The model did not pass the integrity check.",
        "Đã đặt mục tiêu về 50%; áp dụng để lưu thay đổi.": "Goals reset to 50%; apply to save changes.",
        "Đã cập nhật thư mục quét plugin.": "Plugin scan folders updated.",
        "Hãy chọn plugin trong thư viện trước khi quét.": "Select a plugin in the library before scanning.",
        "Đã cập nhật chính sách plugin.": "Plugin policy updated.",
        "Đã xóa hồ sơ auto của plugin.": "Plugin automatic profile removed.",
        "Đã xếp hàng kiểm tra sâu plugin; kết quả sẽ có trong nhật ký.": "Deep plugin validation queued; results will appear in the log.",
        "Đã cập nhật chính sách plugin dự án.": "Project plugin policy updated.",
        "Đã gắn plugin vào dự án.": "Plugin added to the project.",
        "Đã liên kết lại plugin.": "Plugin relinked.",
        "Chưa có dải EQ hợp lệ để xóa.": "No valid EQ band to remove.",
        "Đã khôi phục thông số mặc định.": "Default parameters restored.",
        "Đã lưu thay đổi hiệu ứng.": "Effect changes saved.",
        "Chưa có hiệu ứng mục tiêu cho automation.": "No target effect for automation.",
        "Đã cập nhật automation.": "Automation updated.",
        "Đã cập nhật công việc hàng đợi.": "Queue job updated.",
        "Nhập tên cấu hình và chọn dự án.": "Enter a preset name and select a project.",
        "Chọn cấu hình cần đổi tên.": "Select a preset to rename.",
        "Đổi tên cấu hình": "Rename preset",
        "Chọn cấu hình cần thay đổi.": "Select a preset to change.",
        "Xóa cấu hình?": "Delete preset?",
        "Thay thế cấu hình?": "Replace preset?",
        "Cấu hình đã tồn tại": "Preset already exists",
        "Đã cập nhật cấu hình.": "Preset updated.",
        "Đã lưu tinh chỉnh.": "Refinements saved.",
        "Khôi phục recipe phiên bản?": "Restore the version recipe?",
        "Thay thế các thiết lập của bản nháp hiện tại. File nguồn và lịch sử render/QC được giữ nguyên. Bản nháp cần xử lý lại.": "Replace current draft settings. Source files and render/QC history are preserved. Process the draft again.",
        "Đã khôi phục recipe; bản nháp cần xử lý lại.": "Recipe restored; process the draft again.",
        "Đã làm lại thay đổi.": "Change redone.",
        "Đã hoàn tác thay đổi.": "Change undone.",
        "Không thể hoàn tác/làm lại vì tuyến âm thanh sẽ tạo vòng lặp.": "Cannot undo/redo because it would create an audio routing cycle.",
        "Thiết lập đã thay đổi; hãy xác nhận lại.": "Settings changed; confirm again.",
        "Vùng chọn": "Selection",
        "Chiều cao": "Height",
        "Track · vị trí bắt đầu": "Track · start position",
        "Đặt điểm bắt đầu": "Set selection start",
        "Xóa vùng chọn": "Clear selection",
        "Hoàn thiện bản master": "Finish the master",
        "Chỉ số master · minh họa": "Master metrics · illustration",
        "Chỉ số master thực tế": "Measured master metrics",
        "Chuỗi xử lý": "Processing chain",
        "EQ tổng thể": "Overall EQ",
        "Loudness mục tiêu": "Target loudness",
        "Nhạc tham chiếu (tùy chọn)": "Reference audio (optional)",
        "Có thể mastering độc lập, không cần bài mẫu.": "Master independently without a reference track.",
        "Mastering tự động": "Automatic mastering",
        "Tinh chỉnh bản nhạc": "Refine the mix",
        "Thay đổi theo cảm nhận hoặc mô tả yêu cầu. Nghe thử trước khi lưu phiên bản.": "Adjust by feel or describe your request. Preview before saving a version.",
        "Bạn muốn điều chỉnh bài nhạc như thế nào?": "How would you like to adjust the mix?",
        "Mô tả yêu cầu…": "Describe your request…",
        "Phân tích yêu cầu": "Analyze request",
        "Đặt lại tinh chỉnh": "Reset refinements",
        "Kế hoạch tinh chỉnh": "Refinement plan",
        "Cả thanh chỉnh cảm nhận và yêu cầu tiếng Việt đều cập nhật cùng một kế hoạch. Không cộng dồn hiệu ứng trùng lặp.": "The controls and Vietnamese requests update the same plan. Duplicate effects are not stacked.",
        "Bớt chói": "Less harshness",
        "Bass mạnh hơn": "More bass",
        "Giữ tự nhiên": "Keep natural",
        "Độ rõ giọng hát": "Vocal clarity",
        "Âm trầm": "Bass",
        "Lực & độ động": "Punch & dynamics",
        "Chưa phân tích yêu cầu": "Request not analyzed",
        "Pitch / timing: giữ quyền đã xác nhận": "Pitch / timing: keep confirmed permissions",
        "Chọn phạm vi plugin để kiểm tra tuần tự (1 worker tại một thời điểm).": "Choose plugins for sequential validation (one worker at a time).",
        "Đường dẫn cá nhân đã được ẩn (redacted)": "Personal paths are redacted",
        "Sao chép nhật ký": "Copy log",
        "Xóa kiến thức đã lưu": "Forget saved profile",
        "Native DSP luôn sẵn sàng; plugin ngoài lọc theo mức tương thích.": "Native DSP is always available; external plugins are filtered by compatibility.",
        "Cho phép tìm plugin bên thứ ba?": "Allow third-party plugin discovery?",
        "Quá trình kiểm tra chạy trên worker tách biệt cho plugin VST3 / AUv2. Bạn vẫn có thể bỏ qua và dùng toàn bộ Native DSP.": "VST3 / AUv2 validation runs in an isolated worker. You can skip this and use all native DSP effects.",
        "Bỏ qua · Dùng DSP": "Skip · Use DSP",
        "Cho phép tìm plugin": "Allow plugin discovery",
        "Cần quét lại": "Needs rescan",
        "Dải": "Band",
        "Vùng chưa xác định": "Unresolved region",
        "Chưa có dải EQ nào được lưu để xóa.": "No saved EQ band to remove.",
        "Chưa chọn dải EQ hợp lệ": "No valid EQ band selected",
        "Tên dự án không được để trống.": "Project name cannot be empty.",
        "Thời gian hoặc giá trị automation không hợp lệ.": "Invalid automation time or value.",
        "Hàng đợi trống": "Queue is empty",
        "Chưa có tác vụ trong hàng đợi.": "No jobs in the queue.",
        "Không có model đã cài.": "No installed models.",
        "Đã dọn %@ mục · %@": "Removed %@ entries · %@",
        "Đã cập nhật thư mục %@: %@": "Updated %@ folder: %@",
        "Chưa có track hợp lệ để cấp quyền %@.": "No valid track to grant %@ permission.",
        "Đã cấp quyền %@ cho %@.": "Granted %@ permission to %@.",
        "Đã quét plugin: %@": "Plugin scanned: %@",
        "Đã bắt đầu quét hàng loạt (%@ plugin).": "Batch scan started (%@ plugins).",
        "Đã xuất nhật ký: %@": "Log exported: %@",
        "Thay thế cấu hình “%@” bằng mục tiêu và thông số đang lưu?": "Replace preset “%@” with the saved goals and parameters?",
        "Yêu cầu cần làm rõ: %@": "Request needs clarification: %@",
        "Đã phân tích yêu cầu: %@": "Request analyzed: %@",
        "Vùng chọn: %@ – %@ · %@ giây": "Selection: %@ – %@ · %@ seconds",
        "%@ sẽ quét · %@ bỏ qua": "%@ to scan · %@ skipped",
        "Nhật ký chẩn đoán · %@": "Diagnostic log · %@",
        "Thêm bộ xử lý · %@": "Add processor · %@",
        "Không gian": "Space",
        "Lực": "Punch",

        "Đã tắt cân độ to": "Loudness matching off",
        "Đã cân độ to hai bản": "Both versions are loudness matched",
        "Đang đo độ to hai bản…": "Measuring both versions…",
        "Đang kiểm tra A/B · Phát ở mức gốc": "Checking A/B · Playing at original level",
        "Chênh lệch quá lớn để cân độ to an toàn.": "The loudness difference exceeds the safe matching range.",
        "Chưa đủ dữ liệu để cân độ to hai bản.": "Loudness matching is unavailable for this pair.",
        "Vai trò": "Role",
        "Chưa tải lại được vai trò. Các lựa chọn chưa lưu được giữ lại; hãy tải lại.": "Could not refresh roles. Unsaved choices were retained; reload to continue.",
        "Khóa": "Locked",
        "Xác nhận": "Confirm",
        "Tải lại": "Reload",
        "Xác nhận vai trò track": "Confirm track roles",
        "Chỉ cần xác nhận những track có kết quả phân loại chưa chắc chắn.": "Confirm the roles of tracks that have not been confirmed yet.",
        "Dùng trung tính": "Use neutral",
        "Đang lưu…": "Saving…",
        "Dự án hoặc vai trò đã thay đổi. Các lựa chọn còn hợp lệ được giữ lại; hãy kiểm tra và xác nhận lại.": "The project or roles changed. Valid choices were retained; review and confirm again.",
        "Đã lưu vai trò, nhưng chưa tải lại dự án. Hãy tải lại.": "Roles were saved, but the project could not be refreshed. Reload to continue.",
        "Đã lưu vai trò. Ý đồ xử lý đã thay đổi; hãy đóng hộp thoại và thực hiện lại thao tác.": "Roles were saved. Processing intent changed; close this dialog and start the action again.",
        "Không thể lưu vai trò. Các lựa chọn chưa lưu được giữ lại.": "Could not save roles. Unsaved choices were retained.",
        "Plugin không còn trong danh sách.": "Plugin is no longer in the list.",
        "Không có thao tác để hoàn tác": "No action to undo",
        "Không có thao tác để làm lại": "No action to redo",
        "Chưa chọn vùng thời gian": "No time region selected",
        "Dự án chưa có tuyến âm thanh.": "The project has no audio routes.",
        "Đánh dấu đã đọc": "Mark as read",
        "Quay lại Model AI": "Back to AI Models",
        "Lưu thông số": "Save parameters",
        "Lưu Routing": "Save Routing",
        "Kiểm tra routing": "Validate routing",
        "Sao lưu ngay": "Back up now",
        "Lưu cấu hình mới": "Save new preset",
        "Nhập cấu hình": "Import preset",
        "Xử lý theo kế hoạch": "Process according to plan",
        "Quay lại kết quả": "Back to results",
        "Đóng hướng dẫn": "Close guide",
        "Áp dụng ngôn ngữ": "Apply language",
        "Đã hoàn tất phân tích âm thanh.": "Audio analysis completed.",
        "Đã nhập %@ tệp.": "Files imported: %@.",
        "Lỗi:": "Errors:",
        "Chọn thư mục xuất stem": "Choose stem export folder",
        "Đã nhập cấu hình.": "Preset imported.",
        "Đã xuất báo cáo: %@": "Report exported: %@",
        "Đã xuất báo cáo QC của phiên bản đã chọn.": "QC report for the selected version exported.",
        "Xử lý": "Processing",
        "Chưa có bus master trong dự án.": "This project has no master bus.",
        "Chưa mở dự án": "No project open",
        "Chưa chọn track": "No track selected",
        "Đang đo…": "Measuring…",
        "Chưa chọn hiệu ứng": "No effect selected",
        "Chưa chọn đích": "No destination selected",
        "Chưa chọn model hoặc chưa có thông tin giấy phép": "No model selected or license information unavailable",
        "Vị trí bắt đầu không hợp lệ.": "Invalid start position.",
        "Chưa có nguồn âm thanh để phát.": "No audio source to play.",
        "Hãy nhập ít nhất 1 tệp âm thanh trước khi Mix & Master.": "Import at least one audio file before Mix & Master.",
        "Vùng chọn không hợp lệ.": "Invalid selection.",
        "Đang phát bản nghe thử nhanh.": "Playing the quick preview.",
        "Chọn file tham chiếu": "Choose reference file",
        "Đã chọn tham chiếu": "Reference selected",
        "Chưa chọn file tham chiếu": "No reference file selected",
        "Chưa có file âm thanh để phân tích.": "No audio file to analyze.",
        "Chưa chọn dự án để lưu.": "No project selected to save.",
        "Đã tải nhật ký chẩn đoán hệ thống.": "System diagnostic log loaded.",
        "Cần cấp quyền tìm kiếm plugin trước khi quét thư mục.": "Grant plugin search permission before scanning folders.",
        "Chọn tệp âm thanh (WAV, FLAC, AIFF, MP3, M4A)": "Choose audio files (WAV, FLAC, AIFF, MP3, M4A)",
        "Chưa có phiên bản âm thanh để xuất.": "No audio version to export.",
        "Không thể lưu thông báo.": "Could not save the notification.",
        "Chỉ Mixing": "Mixing only",
        "Chỉ Mastering": "Mastering only",
        "Chỉ phục hồi": "Restoration only",
        "Chỉ tách nhạc": "Separation only",
        "Chuyên nghiệp": "Professional",
        "Thủ công": "Manual",
        "Chưa thêm": "Not added",
        "Đang xuất file": "Exporting files",
        "Di chuyển lên": "Move up",
        "Di chuyển xuống": "Move down",
        "Chỉnh công việc": "Edit job",
        "Bảo vệ tài nguyên": "Resource protection",
        "Tác vụ nặng chạy tuần tự; tự giảm tải theo bộ nhớ và nhiệt độ.": "Heavy tasks run sequentially; load adjusts to memory and temperature.",
        "Beat + Vocal": "Beat + Vocal",
        "Hòa trộn giọng hát": "Mix vocals",
        "Mixing nhiều nhạc cụ": "Mix multiple instruments",
        "Mastering & phục hồi": "Mastering & restoration",
        "Tự nhận diện đầu vào · Không cần thiết lập trước": "Automatic input detection · No setup required",
        "Tuyến âm thanh hợp lệ.": "Audio routing is valid.",
        "Cần model tách nhạc": "Separation model required",
        "Tải model tách nhạc đã xác minh để tiếp tục công việc này.": "Download a verified separation model to continue this task.",
        "Tắt · nghe kiểm tra trước": "Off · review audio first",
        "Tải model": "Download model",
        "Đã bỏ các chỉnh sửa trỏ tới track, bus hoặc đường nối không còn tồn tại. Các chỉnh sửa còn hợp lệ được giữ lại.": "Changes targeting tracks, buses or edges that no longer exist were removed. Other valid changes were retained.",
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
        "audio.unsupportedTargetRate": "Tần số lấy mẫu đích không được hỗ trợ.",
        "audio.trackTooLong": "Tệp âm thanh vượt giới hạn 30 phút.",
        "model.verificationFailed": "Chưa xác minh được model; trạng thái đã lưu được giữ nguyên.",
        "model.verificationContextChanged": "Model đã thay đổi; hãy kiểm tra lại.",
        "plugin.discoveryContextChanged": "Thiết lập tìm plugin đã thay đổi; hãy quét lại.",
        "plugin.discoveryBusy": "Hãy chờ tác vụ kiểm tra plugin hiện tại hoàn tất.",
        "plugin.relink.pinMismatch": "Plugin không khớp bản đã lưu. Hãy dùng Thay thế plugin.",
        "plugin.relink.profileMismatch": "Hồ sơ kiểm chứng không khớp bản plugin này.",
        "plugin.relink.pinChanged": "Liên kết plugin không đồng nhất; hãy tải lại dự án.",
        "plugin.list.invalidCursor": "Không tải được trang plugin tiếp theo; hãy tải lại thư viện.",
        "storage.operationChanged": "Thao tác lưu trữ đã thay đổi; dữ liệu hiện có được giữ nguyên.",
        "storage.invalidRecovery": "Không thể xác minh thao tác di chuyển bị gián đoạn.",
        "storage.copySyncFailed": "Không thể đồng bộ bản sao xuống ổ đĩa.",
        "effect.sourceInUse": "Track đang làm nguồn DSP cho hiệu ứng khác; hãy bỏ liên kết nguồn trước khi xóa.",
        "effect.sourceUnavailable": "Nguồn DSP không hợp lệ hoặc không còn trong dự án.",
        "effect.alignmentUncertain": "Chưa đủ tín hiệu tương quan để tự căn pha an toàn.",
        "processing.pitchBackendUnavailable": "Thiếu bộ xử lý cao độ và thời gian trong ứng dụng.",
        "processing.pitchBackendMismatch": "Bộ xử lý cao độ và thời gian không khớp bản đã xác minh.",
        "processing.pitchBackendFailed": "Bộ xử lý cao độ và thời gian không hoàn tất.",
        "processing.invalidPitchTimeInput": "Dữ liệu cao độ hoặc thời gian không hợp lệ.",
        "processing.invalidPitchTimeOutput": "Kết quả cao độ hoặc thời gian không qua kiểm tra toàn vẹn.",
        "processing.invalidPitchMap": "Đường điều khiển cao độ không hợp lệ.",
        "processing.backendReviewRequired": "Tác vụ cần chạy lại từ đầu bằng DSP mới; hãy chọn Tiếp tục hoặc Thử lại.",

        "analysis.projectRequired": "Chọn dự án trước khi phân tích âm thanh.",
        "analysis.sourceMissing": "Thiếu đường dẫn tệp âm thanh nguồn.",
        "analysis.noTracks": "Dự án chưa có track để phân tích.",
        "analysis.sourceChanged": "Tệp âm thanh nguồn đã thay đổi; hãy kiểm tra lại tệp.",
        "analysis.alreadyRunning": "Lượt phân tích này đang chạy.",
        "analysis.cancelled": "Đã hủy phân tích âm thanh.",
        "asset.import.failed": "Không thể nhập tệp âm thanh.",
        "asset.permissionRequired": "Không thể đọc tệp âm thanh. Hãy kiểm tra tệp còn tồn tại và quyền truy cập.",
        "plugin.scanFailed": "Không thể quét plugin.",
        "diagnostics.exportFailed": "Không thể xuất báo cáo chẩn đoán.",
        "analysis.failed": "Không thể phân tích âm thanh.",
        "asset.invalidImportReport": "Kết quả nhập âm thanh không hợp lệ.",
        "automation.editFailed": "Không thể cập nhật tự động hóa.",
        "consent.failed": "Không thể lưu quyền xử lý.",
        "effect.targetAndRevisionRequired": "Chọn hiệu ứng hợp lệ và tải lại dữ liệu dự án.",
        "intent.applyFailed": "Không thể áp dụng yêu cầu xử lý.",
        "intent.parseFailed": "Không thể phân tích yêu cầu xử lý.",
        "plugin.addEffectFailed": "Không thể thêm hiệu ứng plugin.",
        "plugin.batchStartFailed": "Không thể bắt đầu kiểm tra plugin.",
        "plugin.diagnoseFailed": "Không thể chẩn đoán plugin.",
        "plugin.forgetProfileFailed": "Không thể xóa hồ sơ plugin.",
        "plugin.invalidNativeParam": "Thông số plugin không hợp lệ.",
        "plugin.logExportFailed": "Không thể xuất nhật ký plugin.",
        "plugin.setPolicyFailed": "Không thể cập nhật chính sách plugin.",
        "plugin.setProjectPolicyFailed": "Không thể cập nhật chính sách plugin của dự án.",
        "plugin.settingsFailed": "Không thể lưu thiết lập plugin.",
        "preset.failed": "Không thể cập nhật cấu hình.",
        "preset.listFailed": "Không thể tải danh sách cấu hình.",
        "processing.failed": "Không thể xử lý âm thanh.",
        "processing.intentUnavailable": "Chưa tải được yêu cầu xử lý của dự án.",
        "processing.noOutput": "Chưa có kết quả âm thanh sau xử lý.",
        "project.createFailed": "Không thể tạo dự án.",
        "project.deleteFailed": "Không thể xóa dự án.",
        "project.open.failed": "Không thể mở dự án.",
        "project.renameFailed": "Không thể đổi tên dự án.",
        "project.saveFailed": "Không thể lưu dự án.",
        "queue.addFailed": "Không thể thêm công việc vào hàng đợi.",
        "queue.editFailed": "Không thể cập nhật công việc trong hàng đợi.",
        "storage.clearCacheFailed": "Không thể dọn bộ nhớ đệm.",
        "storage.moveFailed": "Không thể di chuyển dữ liệu.",
        "version.invalidHistory": "Lịch sử phiên bản không hợp lệ.",
        "version.listFailed": "Không thể tải danh sách phiên bản.",
        "version.restoreFailed": "Không thể khôi phục phiên bản.",
        "version.resultMissing": "Không tìm thấy kết quả của phiên bản.",
        "routing.invalidDraft": "Dữ liệu Routing không hợp lệ. Phần chưa lưu được giữ lại.",
        "routing.targetMissing": "Track, bus hoặc đường nối không còn tồn tại. Hãy kiểm tra lại nháp Routing.",
        "routing.locked": "Đường nối đã bị khóa. Chưa lưu thay đổi này.",
        "routing.refreshFailed": "Chưa tải lại được Routing đã lưu. Hãy mở lại dự án trước khi lưu tiếp.",
        "routing.contextChanged": "Ngữ cảnh dự án đã thay đổi. Các lệnh Routing còn lại chưa được gửi.",
        "operation.failed": "Không thể hoàn tất thao tác. Hãy xem Chẩn đoán để biết chi tiết.",
        "routing.cycle": "Tuyến âm thanh tạo vòng lặp hoặc có đích không hợp lệ. Chưa lưu thay đổi.",
        "preset.importTooLarge": "Tệp preset vượt giới hạn 1 MiB.",
        "export.cancelled": "Đã hủy xuất file.",
        "export.interrupted": "Lần xuất trước bị gián đoạn. Hãy thử lại bằng một tác vụ mới.",
        "export.alreadyRunning": "Tác vụ xuất này đang chạy.",
        "export.idConflict": "ID xuất đã được sử dụng.",
        "export.failed": "Không xuất được file.",
        "export.idempotencyConflict": "Yêu cầu xuất trùng ID nhưng khác nội dung.",
        "effect.invalidParameters": "Không thể đọc đầy đủ thông số hiệu ứng. Chưa lưu thay đổi; dữ liệu gốc được giữ lại.",
        "effect.invalidRegion": "Vùng âm thanh phải có điểm bắt đầu trước điểm kết thúc.",
        "effect.regionOutsideTrack": "Vùng âm thanh nằm ngoài track.",
        "effect.regionSelectionRequired": "Hãy chọn lại vùng âm thanh trước khi xử lý.",
        "effect.regionRequiresTrack": "Hãy chọn track cho vùng xử lý.",
        "storage.busy": "Dữ liệu đang được sử dụng. Hãy thử lại sau.",
        "preview.busy": "Bản nghe thử đang được sử dụng.",
        "plugin.jobs.invalidCursor": "Danh sách tác vụ đã thay đổi. Hãy tải lại từ đầu.",
        "plugin.jobsFailed": "Không đọc được danh sách tác vụ plugin.",
        "queue.onlyPendingEdit": "Chỉ chỉnh sửa tác vụ đang chờ.",
        "queue.scopeChangeRequiresNewJob": "Thay đổi phạm vi cần tạo tác vụ mới.",
        "preset.importFailed": "Không nhập được preset JSON.",
        "preset.invalidTargets": "Preset thiếu đích hiệu ứng hợp lệ.",
        "preset.nameConflict": "Tên cấu hình đã tồn tại.",
        "processing.fallbackScopeUnavailable": "Tác vụ này không hỗ trợ chuyển sang mastering stereo.",
        "processing.verifiedSeparationModelRequired": "Cần model tách stem đã xác minh.",
        "plugin.bundleChangedDuringHash": "Plugin thay đổi trong lúc kiểm tra. Hãy thử lại.",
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
        "audio.unsupportedTargetRate": "The target sample rate is not supported.",
        "audio.trackTooLong": "The audio file exceeds the 30-minute limit.",
        "model.verificationFailed": "Could not verify the model; its saved state was preserved.",
        "model.verificationContextChanged": "The model changed; verify it again.",
        "plugin.discoveryContextChanged": "Plugin discovery settings changed; scan again.",
        "plugin.discoveryBusy": "Wait for the current plugin validation to finish.",
        "plugin.relink.pinMismatch": "The plugin does not match the saved pin. Use Replace plugin.",
        "plugin.relink.profileMismatch": "The verified profile does not match this plugin installation.",
        "plugin.relink.pinChanged": "Plugin links are inconsistent; reload the project.",
        "plugin.list.invalidCursor": "Could not load the next plugin page; reload the library.",
        "storage.operationChanged": "The storage operation changed; existing data was preserved.",
        "storage.invalidRecovery": "Could not verify the interrupted storage move.",
        "storage.copySyncFailed": "Could not sync the copied file to disk.",
        "effect.sourceInUse": "This track is a DSP source for another effect; clear that source link before deleting it.",
        "effect.sourceUnavailable": "The DSP source is invalid or no longer belongs to this project.",
        "effect.alignmentUncertain": "There is insufficient correlated audio for safe automatic phase alignment.",
        "processing.pitchBackendUnavailable": "The application pitch/time backend is missing.",
        "processing.pitchBackendMismatch": "The pitch/time backend does not match the verified build.",
        "processing.pitchBackendFailed": "Pitch/time processing did not complete.",
        "processing.invalidPitchTimeInput": "Invalid pitch/time input.",
        "processing.invalidPitchTimeOutput": "Pitch/time output failed integrity validation.",
        "processing.invalidPitchMap": "The pitch control map is invalid.",
        "processing.backendReviewRequired": "This job must restart with the new DSP; choose Resume or Retry.",

        "analysis.projectRequired": "Select a project before analyzing audio.",
        "analysis.sourceMissing": "The source audio file path is missing.",
        "analysis.noTracks": "The project has no tracks to analyze.",
        "analysis.sourceChanged": "The source audio file changed. Check the file and try again.",
        "analysis.alreadyRunning": "This analysis request is already running.",
        "analysis.cancelled": "Audio analysis cancelled.",
        "asset.import.failed": "Could not import the audio file.",
        "asset.permissionRequired": "Could not read the audio file. Check that it still exists and that access is allowed.",
        "plugin.scanFailed": "Could not scan the plugin.",
        "diagnostics.exportFailed": "Could not export the diagnostic report.",
        "analysis.failed": "Audio analysis failed.",
        "asset.invalidImportReport": "The audio import report is invalid.",
        "automation.editFailed": "Could not update automation.",
        "consent.failed": "Could not save processing consent.",
        "effect.targetAndRevisionRequired": "Select a valid effect and refresh the project.",
        "intent.applyFailed": "Could not apply processing instructions.",
        "intent.parseFailed": "Could not parse processing instructions.",
        "plugin.addEffectFailed": "Could not add the plugin effect.",
        "plugin.batchStartFailed": "Could not start plugin checks.",
        "plugin.diagnoseFailed": "Could not diagnose the plugin.",
        "plugin.forgetProfileFailed": "Could not remove the plugin profile.",
        "plugin.invalidNativeParam": "The plugin parameter is invalid.",
        "plugin.logExportFailed": "Could not export the plugin log.",
        "plugin.setPolicyFailed": "Could not update the plugin policy.",
        "plugin.setProjectPolicyFailed": "Could not update the project plugin policy.",
        "plugin.settingsFailed": "Could not save plugin settings.",
        "preset.failed": "Could not update the preset.",
        "preset.listFailed": "Could not load presets.",
        "processing.failed": "Audio processing failed.",
        "processing.intentUnavailable": "The project processing instructions are unavailable.",
        "processing.noOutput": "No processed audio output is available.",
        "project.createFailed": "Could not create the project.",
        "project.deleteFailed": "Could not delete the project.",
        "project.open.failed": "Could not open the project.",
        "project.renameFailed": "Could not rename the project.",
        "project.saveFailed": "Could not save the project.",
        "queue.addFailed": "Could not add the queue job.",
        "queue.editFailed": "Could not update the queue job.",
        "storage.clearCacheFailed": "Could not clear the cache.",
        "storage.moveFailed": "Could not move the data.",
        "version.invalidHistory": "Version history is invalid.",
        "version.listFailed": "Could not load versions.",
        "version.restoreFailed": "Could not restore the version.",
        "version.resultMissing": "The version output is missing.",
        "routing.invalidDraft": "Invalid routing data. Unsaved changes were retained.",
        "routing.targetMissing": "A track, bus or edge no longer exists. Review the routing draft.",
        "routing.locked": "The edge is locked. This change was not saved.",
        "routing.refreshFailed": "Could not reload the saved routing. Reopen the project before saving again.",
        "routing.contextChanged": "The project context changed. Remaining routing commands were not sent.",
        "operation.failed": "Could not complete the operation. See Diagnostics for details.",
        "routing.cycle": "The routing has a cycle or an invalid destination. Changes were not saved.",
        "preset.importTooLarge": "The preset exceeds the 1 MiB limit.",
        "export.cancelled": "Export cancelled.",
        "export.interrupted": "The previous export was interrupted. Retry with a new attempt.",
        "export.alreadyRunning": "This export is already running.",
        "export.idConflict": "This export ID is already used.",
        "export.failed": "Could not export the file.",
        "export.idempotencyConflict": "The export request ID was reused with different content.",
        "effect.invalidParameters": "Could not read all effect parameters. Changes were not saved; original data was retained.",
        "effect.invalidRegion": "The audio region must start before it ends.",
        "effect.regionOutsideTrack": "The audio region is outside the track.",
        "effect.regionSelectionRequired": "Select the audio region again before processing.",
        "effect.regionRequiresTrack": "Select a track for the processing region.",
        "storage.busy": "Storage is in use. Try again shortly.",
        "preview.busy": "The preview is in use.",
        "plugin.jobs.invalidCursor": "The job list changed. Reload it from the start.",
        "plugin.jobsFailed": "Could not load plugin jobs.",
        "queue.onlyPendingEdit": "Only queued jobs can be edited.",
        "queue.scopeChangeRequiresNewJob": "Changing the scope requires a new job.",
        "preset.importFailed": "Could not import the JSON preset.",
        "preset.invalidTargets": "The preset has no valid effect targets.",
        "preset.nameConflict": "A preset with this name already exists.",
        "processing.fallbackScopeUnavailable": "This job cannot switch to stereo mastering.",
        "processing.verifiedSeparationModelRequired": "A verified separation model is required.",
        "plugin.bundleChangedDuringHash": "The plugin changed during verification. Try again.",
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
        if code.contains(" · ") { return code.components(separatedBy: " · ").map { jobStatus($0, language: language) }.joined(separator: " · ") }
        switch code {
        case "export.completed": return vi ? "Đã xuất tự động" : "Automatically exported"
        case "export.queued": return vi ? "Đang xuất tự động" : "Automatically exporting"
        case "export.failed": return vi ? "Xuất tự động thất bại; bản render được giữ lại" : "Automatic export failed; render preserved"
        case "export.cancelled": return vi ? "Đã hủy xuất tự động" : "Automatic export cancelled"
        case "waitingForModel": return vi ? "Đang chờ model" : "Waiting for model"
        case "waitingForConsent": return vi ? "Đang chờ đồng ý" : "Waiting for consent"
        case "succeeded": return vi ? "Hoàn tất" : "Completed"
        case "pause_requested": return vi ? "Đang tạm dừng" : "Pausing"
        case "cancel_requested": return vi ? "Đang hủy" : "Cancelling"
        case "skipped": return vi ? "Đã bỏ qua" : "Skipped"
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
        if key.hasPrefix("routing.partial|") {
            let parts = key.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
            if parts.count == 4, let saved = Int(parts[1]), let total = Int(parts[2]), saved >= 0, total >= saved {
                let detail = localizeError(String(parts[3]), language: language)
                return language == .vi
                    ? "Đã lưu \(saved)/\(total) thay đổi Routing; phần chưa lưu được giữ lại. \(detail)"
                    : "Saved \(saved)/\(total) routing changes; unsaved changes were retained. \(detail)"
            }
        }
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
