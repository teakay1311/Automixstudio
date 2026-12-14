import StudioDesignSystem

public enum DialogBackdropKind: Sendable {
    case overview
    case processing
    case multi
    case result
    case models
    case general
    case storage
    case diagnostics
}

public struct DialogFieldItem: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: String
    public let hasDropdown: Bool
    public let hasFolderIcon: Bool

    public init(_ label: String, _ value: String, hasDropdown: Bool = false, hasFolderIcon: Bool = false) {
        self.id = label
        self.label = label
        self.value = value
        self.hasDropdown = hasDropdown
        self.hasFolderIcon = hasFolderIcon
    }
}

public struct StructuredDialogSpec: Identifiable, Sendable {
    public let id: ArtboardID
    public let title: String
    public let body: String
    public let primary: String
    public let secondary: String
    public let kind: String
    public let backdrop: DialogBackdropKind
    public let modelStatusOverrides: [String: String]
    public let fields: [DialogFieldItem]

    public init(
        id: ArtboardID,
        title: String,
        body: String,
        primary: String,
        secondary: String,
        kind: String,
        backdrop: DialogBackdropKind = .overview,
        modelStatusOverrides: [String: String] = [:],
        fields: [DialogFieldItem]
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.primary = primary
        self.secondary = secondary
        self.kind = kind
        self.backdrop = backdrop
        self.modelStatusOverrides = modelStatusOverrides
        self.fields = fields
    }
}

public enum DialogFixtures {
    public static let structured: [StructuredDialogSpec] = [
        StructuredDialogSpec(id: .a32_timeline_offset, title: "Đồng bộ vị trí track", body: "Giữ khoảng lặng đầu file; chỉ chỉnh offset nếu có căn cứ.", primary: "Áp dụng", secondary: "Giữ nguyên", kind: "info", fields: [
            .init("Track", "Lead Vocal.wav"),
            .init("Offset", "0 ms"),
            .init("Nguồn thời gian", "Theo timeline project", hasDropdown: true)
        ]),
        StructuredDialogSpec(id: .a38_export_error, title: "Không thể xuất file", body: "Kiểm tra quyền ghi và dung lượng trống. Project và file nguồn vẫn an toàn.", primary: "Chọn thư mục khác", secondary: "Đóng", kind: "error", backdrop: .result, fields: [
            .init("Lỗi", "Không thể ghi vào thư mục đích"),
            .init("Bản master", "Đã lưu trong project")
        ]),
        StructuredDialogSpec(id: .a39_model_download, title: "Tải model AI", body: "Model sẽ được xác minh tương thích và kiểm tra tính toàn vẹn sau khi tải.", primary: "Tải xuống", secondary: "Hủy", kind: "info", backdrop: .models, modelStatusOverrides: ["HTDemucs MLX": "Chưa cài"], fields: [
            .init("Model", "HTDemucs MLX"),
            .init("Dung lượng trọng số", "160 MiB · minh họa"),
            .init("Thiết bị", "Apple M1 · kiểm tra macOS"),
            .init("Giấy phép", "Xem điều khoản trước khi cài")
        ]),
        StructuredDialogSpec(id: .a41_model_incompatible, title: "Model chưa tương thích", body: "Phiên bản macOS hoặc runtime hiện tại chưa đáp ứng yêu cầu model.", primary: "Dùng phương án nhẹ", secondary: "Đóng", kind: "warn", backdrop: .models, modelStatusOverrides: ["BS-RoFormer-SW": "Không tương thích"], fields: [
            .init("Model", "BS-RoFormer-SW"),
            .init("Trạng thái", "Chưa tương thích"),
            .init("Phương án thay thế", "Model tương thích hoặc DSP")
        ]),
        StructuredDialogSpec(id: .a42_model_failed, title: "Tải hoặc xác minh thất bại", body: "Không kích hoạt model chưa kiểm tra checksum hoặc inference thành công.", primary: "Thử lại", secondary: "Đóng", kind: "error", backdrop: .models, modelStatusOverrides: ["HTDemucs MLX": "Lỗi xác minh"], fields: [
            .init("Model", "HTDemucs MLX"),
            .init("Lỗi", "Checksum không khớp"),
            .init("Dữ liệu tạm", "Đã cách ly")
        ]),
        StructuredDialogSpec(id: .a43_model_detail, title: "Thông tin model", body: "Chỉ cài đặt checkpoint và runtime đã kiểm tra tương thích.", primary: "Kiểm tra model", secondary: "Đóng", kind: "info", backdrop: .models, fields: [
            .init("Model", "HTDemucs MLX"),
            .init("Backend", "MLX / Metal"),
            .init("Phiên bản", "Theo Model Registry"),
            .init("Nguồn & checksum", "Xem metadata đã xác minh"),
            .init("Giấy phép", "Mã nguồn và trọng số kiểm tra riêng")
        ]),
        StructuredDialogSpec(id: .a44_model_update, title: "Cập nhật model", body: "Phiên bản cũ vẫn được giữ nếu bản mới không vượt kiểm tra inference.", primary: "Cập nhật", secondary: "Để sau", kind: "info", backdrop: .models, modelStatusOverrides: ["HTDemucs MLX": "Có bản cập nhật"], fields: [
            .init("Model", "HTDemucs MLX"),
            .init("Phiên bản mới", "Theo registry đã xác minh"),
            .init("Dự án cũ", "Giữ phiên bản đã sử dụng")
        ]),
        StructuredDialogSpec(id: .a45_model_remove, title: "Gỡ cài đặt model?", body: "Không xóa dự án hay file đã xuất. Có thể tải lại khi cần.", primary: "Gỡ model", secondary: "Hủy", kind: "danger", backdrop: .models, modelStatusOverrides: ["BS-RoFormer-SW": "Sẵn sàng"], fields: [
            .init("Model", "BS-RoFormer-SW"),
            .init("Dung lượng giải phóng", "Khoảng 667 MiB · minh họa")
        ]),
        StructuredDialogSpec(id: .a49_disk_space, title: "Không đủ dung lượng trống", body: "Cần thêm dung lượng cho cache và kết quả trung gian. Không tự xóa file nguồn.", primary: "Quản lý lưu trữ", secondary: "Đóng", kind: "warn", fields: [
            .init("Dung lượng cần", "Ước tính theo project"),
            .init("Giải pháp", "Dọn cache hoặc đổi thư mục")
        ]),
        StructuredDialogSpec(id: .a50_qc_fail, title: "Kết quả chưa đạt kiểm tra", body: "Phát hiện True Peak vượt mục tiêu. Bản hợp lệ trước đó được bảo toàn.", primary: "Dùng bản hợp lệ", secondary: "Xem chi tiết", kind: "warn", backdrop: .result, fields: [
            .init("True Peak", "−0.3 dBTP · mục tiêu −1.0"),
            .init("Hành động", "Giảm loudness hoặc điều chỉnh limiter"),
            .init("Phiên bản", "Có thể hoàn tác")
        ]),
        StructuredDialogSpec(id: .a51_qc_no_improve, title: "Không có cải thiện rõ ràng", body: "Bản xử lý chưa cho thấy lợi ích đáng tin cậy. Ưu tiên giữ bản gốc hoặc bản mix nhẹ hơn.", primary: "Giữ bản gốc", secondary: "Nghe A/B", kind: "info", backdrop: .result, fields: [
            .init("Đánh giá", "Chênh lệch nhỏ / chưa chắc chắn"),
            .init("Nguồn", "Không bị thay đổi")
        ]),
        StructuredDialogSpec(id: .a52_recovery, title: "Khôi phục dự án", body: "Tìm thấy checkpoint hợp lệ từ phiên làm việc trước.", primary: "Khôi phục", secondary: "Mở bản đã lưu", kind: "info", fields: [
            .init("Dự án", "Summer Night"),
            .init("Checkpoint", "14:42 · sau phân tích"),
            .init("File nguồn", "Đã kiểm tra")
        ]),
        StructuredDialogSpec(id: .a53_source_missing, title: "Không tìm thấy file nguồn", body: "Chọn lại vị trí file hoặc mở project ở chế độ chỉ xem.", primary: "Định vị file", secondary: "Chỉ xem", kind: "error", fields: [
            .init("File thiếu", "Lead Vocal.wav"),
            .init("Vị trí cũ", "~/Music/Recording/")
        ]),
        StructuredDialogSpec(id: .a54_file_invalid, title: "File không thể đọc", body: "File bị lỗi hoặc định dạng không được hỗ trợ. Các file hợp lệ khác vẫn được giữ.", primary: "Chọn file khác", secondary: "Đóng", kind: "error", fields: [
            .init("File", "Take_04.wav"),
            .init("Lỗi", "Không giải mã được")
        ]),
        StructuredDialogSpec(id: .a55_delete_project, title: "Xóa dự án?", body: "Chỉ xóa dữ liệu project đã chọn. File âm thanh gốc nằm ngoài project không bị xóa.", primary: "Xóa dự án", secondary: "Hủy", kind: "danger", fields: [
            .init("Dự án", "Summer Night"),
            .init("File gốc", "Giữ nguyên")
        ]),
        StructuredDialogSpec(id: .a56_rename_project, title: "Đổi tên dự án", body: "Tên mới được cập nhật trong lịch sử và thư mục quản lý.", primary: "Lưu tên", secondary: "Hủy", kind: "info", fields: [
            .init("Tên dự án", "Summer Night - Final")
        ]),
        StructuredDialogSpec(id: .a57_clear_cache, title: "Dọn bộ nhớ đệm", body: "Chỉ xóa dữ liệu trung gian có thể tạo lại. Không xóa model, nguồn hoặc bản master.", primary: "Dọn cache", secondary: "Hủy", kind: "danger", backdrop: .storage, fields: [
            .init("Dung lượng", "2.4 GB · minh họa"),
            .init("Dữ liệu đang dùng", "Không xóa")
        ]),
        StructuredDialogSpec(id: .a58_natural_language, title: "Xác nhận yêu cầu tinh chỉnh", body: "Hệ thống chỉ thực hiện những mục tiêu đã nhận diện được.", primary: "Áp dụng & nghe thử", secondary: "Hủy", kind: "info", fields: [
            .init("Yêu cầu", "Vocal rõ hơn nhưng vẫn tự nhiên"),
            .init("Kế hoạch", "Gain nhẹ · EQ động · giảm masking"),
            .init("Pitch / timing", "Giữ nguyên")
        ]),
        StructuredDialogSpec(id: .a59_unsupported_intent, title: "Chưa hiểu yêu cầu", body: "Hãy mô tả độ rõ, bass, âm lượng, độ chói, stereo hoặc độ động.", primary: "Sửa yêu cầu", secondary: "Đóng", kind: "warn", fields: [
            .init("Yêu cầu", "Một yêu cầu ngoài phạm vi xử lý"),
            .init("Không thay đổi", "Chưa áp dụng hiệu ứng nào")
        ]),
        StructuredDialogSpec(id: .a61_batch_add, title: "Thêm vào hàng đợi", body: "Các project được xử lý tuần tự theo cấu hình đã chọn.", primary: "Thêm hàng đợi", secondary: "Hủy", kind: "info", fields: [
            .init("Nguồn", "3 project"),
            .init("Chế độ", "Thông minh", hasDropdown: true),
            .init("Xuất tự động", "Tắt · nghe kiểm tra trước", hasDropdown: true)
        ]),
        StructuredDialogSpec(id: .a62_loudness_limit, title: "Không thể đạt loudness an toàn", body: "Mục tiêu hiện tại cần limiting quá mạnh. Nên giảm mức âm lượng mục tiêu.", primary: "Dùng mức an toàn", secondary: "Tự chỉnh", kind: "warn", backdrop: .result, fields: [
            .init("Mục tiêu", "−8 LUFS"),
            .init("Đề xuất", "−11 LUFS · minh họa"),
            .init("True Peak", "Giữ −1 dBTP")
        ]),
        StructuredDialogSpec(id: .a63_license, title: "Giấy phép model", body: "Kiểm tra giấy phép mã nguồn và checkpoint riêng. Model chưa xác minh không được phân phối tự động.", primary: "Đã hiểu", secondary: "Đóng", kind: "info", backdrop: .models, fields: [
            .init("Model", "FxNorm-Automix"),
            .init("Mã nguồn", "MIT · cần xác minh bản cụ thể"),
            .init("Checkpoint / IR", "Chưa xác minh đầy đủ")
        ]),
        StructuredDialogSpec(id: .a64_first_run, title: "Thiết lập lần đầu", body: "Ứng dụng chạy local. Có thể bắt đầu bằng DSP và tải model khi cần.", primary: "Tải bộ khuyến nghị", secondary: "Bắt đầu với DSP", kind: "info", backdrop: .models, modelStatusOverrides: ["HTDemucs MLX": "Chưa cài", "YAMNet Lite": "Chưa cài"], fields: [
            .init("Ngôn ngữ", "Tiếng Việt"),
            .init("Thiết bị", "Apple M1 · 16 GB"),
            .init("Model", "Tự chọn theo macOS và giấy phép")
        ]),
        StructuredDialogSpec(id: .a65_preview_failure, title: "Không thể nghe thử", body: "Kiểm tra thiết bị âm thanh. Kết quả xử lý vẫn được lưu.", primary: "Chọn thiết bị", secondary: "Đóng", kind: "error", fields: [
            .init("Thiết bị", "Đầu ra mặc định"),
            .init("Tình trạng", "Không khả dụng")
        ]),
        StructuredDialogSpec(id: .a66_offline, title: "Không có kết nối mạng", body: "Mixing và mastering local vẫn hoạt động. Tải model cần mạng.", primary: "Tiếp tục offline", secondary: "Đóng", kind: "warn", fields: [
            .init("Model thiếu", "Có thể bỏ qua nếu DSP phù hợp")
        ]),
        StructuredDialogSpec(id: .a67_retry_job, title: "Thử lại tác vụ", body: "Chọn cấu hình nhẹ hơn hoặc tiếp tục từ checkpoint hợp lệ.", primary: "Thử lại", secondary: "Hủy", kind: "info", fields: [
            .init("Dự án", "Summer Night"),
            .init("Chế độ", "Thông minh · giảm tải"),
            .init("Checkpoint", "Sau phân tích")
        ]),
        StructuredDialogSpec(id: .a69_reset_effect, title: "Khôi phục thông số hiệu ứng?", body: "Các thay đổi thủ công của hiệu ứng này sẽ được bỏ. Có thể hoàn tác.", primary: "Khôi phục", secondary: "Hủy", kind: "warn", fields: [
            .init("Hiệu ứng", "Compressor"),
            .init("Chế độ", "Tự động")
        ]),
        StructuredDialogSpec(id: .a70_undo_lock, title: "Thông số đang được khóa", body: "Tự động mixing không ghi đè các tham số đã khóa.", primary: "Giữ khóa", secondary: "Mở khóa", kind: "info", fields: [
            .init("Thông số", "Lead Vocal · Gain"),
            .init("Giá trị", "−2.4 dB")
        ])
    ]

    public static let structuredByID: [ArtboardID: StructuredDialogSpec] = Dictionary(uniqueKeysWithValues: structured.map { ($0.id, $0) })
}
