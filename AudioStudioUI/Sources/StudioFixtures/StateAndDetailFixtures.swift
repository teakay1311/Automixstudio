import StudioDesignSystem

public struct InlineStatePageSpec: Identifiable, Sendable {
    public let id: ArtboardID
    public let title: String
    public let body: String
    public let action: String
    public let noticeKind: StudioNoticeKind
    public let showProgress: Bool
    public let tab: StudioProjectTab

    public init(
        _ id: ArtboardID,
        _ title: String,
        _ body: String,
        _ action: String,
        _ noticeKind: StudioNoticeKind,
        showProgress: Bool = false,
        _ tab: StudioProjectTab
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.action = action
        self.noticeKind = noticeKind
        self.showProgress = showProgress
        self.tab = tab
    }
}

public struct TablePageRow: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let detail: String
    public let action: String

    public init(_ label: String, _ detail: String, _ action: String) {
        self.id = label
        self.label = label
        self.detail = detail
        self.action = action
    }
}

public struct TablePageSpec: Identifiable, Sendable {
    public let id: ArtboardID
    public let title: String
    public let subtitle: String
    public let rows: [TablePageRow]
    public let primaryAction: String
}

public struct DetailPageSpec: Identifiable, Sendable {
    public let id: ArtboardID
    public let title: String
    public let subtitle: String
    public let rows: [TablePageRow]
    public let primaryAction: String
    public let secondaryAction: String?
    public let tab: StudioProjectTab
    public let isSettingsGroup: Bool
    public let isNotificationCenter: Bool
}

public enum StateAndDetailFixtures {
    public static let statePages: [ArtboardID: InlineStatePageSpec] = Dictionary(uniqueKeysWithValues: [
        InlineStatePageSpec(.a95_analyzing, "Đang phân tích", "Đọc phổ tần, loudness, vai trò track và tương tác.", "Hủy phân tích", .info, showProgress: true, .overview),
        InlineStatePageSpec(.a96_analysis_failed, "Không thể hoàn tất phân tích", "Dữ liệu nguồn còn nguyên. Kiểm tra file hoặc tạo lại cache.", "Phân tích lại", .error, .overview),
        InlineStatePageSpec(.a97_analysis_stale, "Cần phân tích lại", "Nguồn đã thay đổi; thông số và kết quả cũ không còn đại diện.", "Phân tích lại", .warn, .overview),
        InlineStatePageSpec(.a98_preview_running, "Đang tạo bản nghe thử", "Chỉ render vùng chọn; không ghi đè bản master.", "Hủy nghe thử", .info, showProgress: true, .mixer),
        InlineStatePageSpec(.a99_preview_cancelled, "Đã hủy bản nghe thử", "Thông số được lưu, bản kết quả cũ không thay đổi.", "Nghe thử lại", .info, .mixer),
        InlineStatePageSpec(.a100_processing_partial, "Hoàn thành một phần", "Model tách nhạc không khả dụng; chỉ hoàn thành mastering stereo.", "Nghe bản stereo", .warn, .results),
        InlineStatePageSpec(.a101_project_readonly, "Dự án chỉ đọc", "Chưa có quyền ghi vào thư mục. Có thể nghe và lưu bản sao.", "Lưu bản sao", .warn, .overview),
        InlineStatePageSpec(.a102_save_failed, "Chưa lưu được dự án", "Thay đổi hiện tại chưa được ghi vào ổ đĩa.", "Thử lưu lại", .error, .overview),
        InlineStatePageSpec(.a103_no_result, "Chưa có kết quả", "Chạy công việc đã chọn để tạo bản kết quả đầu tiên.", "Xử lý tự động", .info, .results),
        InlineStatePageSpec(.a104_export_rendering, "Đang xuất file", "Render → mã hóa → kiểm tra file đã xuất.", "Hủy xuất", .info, showProgress: true, .results),
        InlineStatePageSpec(.a105_export_cancelled, "Đã hủy xuất file", "Bản master đã lưu không thay đổi; file tạm được dọn.", "Xuất lại", .info, .results),
        InlineStatePageSpec(.a106_import_partial, "Đã nhập một phần", "2 file hợp lệ đã nhập, 1 file không thể đọc.", "Xem file lỗi", .warn, .overview),
        InlineStatePageSpec(.a107_job_paused, "Đã tạm dừng xử lý", "Checkpoint hợp lệ được lưu, có thể tiếp tục.", "Tiếp tục", .warn, .overview),
        InlineStatePageSpec(.a108_model_fallback, "Đang dùng phương án nhẹ", "Model không khả dụng. Phạm vi xử lý được giảm; không giả báo thành công.", "Xem phương án", .warn, .overview),
        InlineStatePageSpec(.a109_duplicate_source, "File nguồn đã có trong dự án", "Không tự thêm trùng track. Có thể thêm bản sao nếu cần.", "Thêm bản sao", .warn, .overview)
    ].map { ($0.id, $0) })

    public static let tablePages: [ArtboardID: TablePageSpec] = [
        .a92_processing_modes: TablePageSpec(
            id: .a92_processing_modes,
            title: "Chọn công việc",
            subtitle: "Một workspace, nhiều công việc độc lập; không chạy thêm hiệu ứng ngoài phạm vi đã chọn.",
            rows: [
                .init("Mix & Master", "Hòa trộn track rồi hoàn thiện master.", "Chọn"),
                .init("Chỉ Mixing", "Tạo pre-master, không giới hạn loudness cuối.", "Chọn"),
                .init("Chỉ Mastering", "Hoàn thiện bản stereo đã có.", "Chọn"),
                .init("Chỉ phục hồi", "Khử lỗi có thể xử lý, giữ nguyên bản chất nguồn.", "Chọn"),
                .init("Chỉ tách nhạc", "Xuất stem riêng, không tự remix hoặc mastering.", "Chọn")
            ],
            primaryAction: "Áp dụng công việc"
        ),
        .a93_presets: TablePageSpec(
            id: .a93_presets,
            title: "Cấu hình xử lý cá nhân",
            subtitle: "Lưu mục tiêu và chính sách xử lý, không dùng thông số tuyệt đối của bài khác làm mặc định.",
            rows: [
                .init("Thông minh · mặc định", "Tự phân tích, bảo toàn đặc trưng nguồn.", "Dùng"),
                .init("Vocal tự nhiên", "Ưu tiên rõ giọng, hạn chế saturation.", "Dùng"),
                .init("Master nhẹ", "Giữ độ động và stereo.", "Dùng"),
                .init("Cấu hình hiện tại", "Lưu chính sách và các thông số được phép tái sử dụng.", "Lưu cấu hình")
            ],
            primaryAction: "Xử lý tự động"
        )
    ]

    public static let detailPages: [ArtboardID: DetailPageSpec] = [
        .a124_notification_center: DetailPageSpec(
            id: .a124_notification_center,
            title: "Thông báo",
            subtitle: "Tất cả · Chưa đọc · Lỗi / Cảnh báo · Dự án hiện tại",
            rows: [
                .init("Model tải thất bại", "Mel-Band RoFormer · Kiểm tra kết nối và checksum.", "Thử lại"),
                .init("Bộ nhớ đang chịu áp lực", "Tác vụ tạm dừng · Không thay đổi chất lượng đầu ra.", "Xem tiến trình"),
                .init("Đã xuất âm thanh", "Summer Night · WAV 24-bit · Đã xác minh.", "Mở thư mục"),
                .init("Kết quả đã lỗi thời", "Thông số thay đổi sau render.", "Xử lý lại")
            ],
            primaryAction: "Đánh dấu đã đọc",
            secondaryAction: "Lọc thông báo",
            tab: .overview,
            isSettingsGroup: false,
            isNotificationCenter: true
        ),
        .a125_model_dependencies: DetailPageSpec(
            id: .a125_model_dependencies,
            title: "Chi tiết model & dependency",
            subtitle: "Chỉ cho phép cài khi release đã được xác minh.",
            rows: [
                .init("Checkpoint", "Phiên bản và hash lấy từ manifest release.", "Xem nguồn"),
                .init("Runtime", "MLX / Python ARM64 · phiên bản theo model.", "Kiểm tra"),
                .init("macOS", "Điều kiện theo checkpoint, chưa xác minh trên máy này.", "Kiểm tra"),
                .init("Giấy phép", "Code, trọng số và dependency kiểm tra riêng.", "Xem giấy phép"),
                .init("Kiểm thử", "Chưa có số đo · chạy smoke test trên máy.", "Chạy kiểm thử")
            ],
            primaryAction: "Quay lại Model AI",
            secondaryAction: nil,
            tab: .overview,
            isSettingsGroup: true,
            isNotificationCenter: false
        ),
        .a126_download_history: DetailPageSpec(
            id: .a126_download_history,
            title: "Lịch sử tải model",
            subtitle: "Theo dõi phiên bản, dung lượng, retry và tình trạng xác minh.",
            rows: [
                .init("Mel-Band RoFormer", "Đang tải · 64% (minh họa).", "Tạm dừng"),
                .init("HTDemucs", "Đã xác minh · Sẵn sàng (minh họa).", "Chi tiết"),
                .init("BS-RoFormer", "Lỗi kết nối · File .part có thể tiếp tục nếu hash khớp.", "Thử lại")
            ],
            primaryAction: "Quay lại Model AI",
            secondaryAction: nil,
            tab: .overview,
            isSettingsGroup: true,
            isNotificationCenter: false
        ),
        .a127_effect_locks: DetailPageSpec(
            id: .a127_effect_locks,
            title: "Khóa từng thông số",
            subtitle: "Auto chỉ điều chỉnh các thông số không khóa.",
            rows: [
                .init("compressor.threshold", "−18 dBFS · Đã khóa.", "Mở khóa"),
                .init("compressor.ratio", "3:1 · Không khóa.", "Khóa"),
                .init("compressor.attack", "20 ms · Không khóa.", "Khóa"),
                .init("compressor.dryWet", "100% · Không khóa.", "Khóa")
            ],
            primaryAction: "Lưu thông số",
            secondaryAction: "Hoàn tác",
            tab: .mixer,
            isSettingsGroup: false,
            isNotificationCenter: false
        ),
        .a129_routing_editor: DetailPageSpec(
            id: .a129_routing_editor,
            title: "Routing · bus / send / detector",
            subtitle: "Chọn nguồn và đích. Không cho tạo vòng lặp.",
            rows: [
                .init("Lead Vocal → Vocal Bus", "Audio · Post fader · 0 dB", "Chỉnh kết nối"),
                .init("Vocal Bus → FX Bus", "Send · Post fader · −18 dB", "Chỉnh send"),
                .init("Kick → Bass", "Detector · 60–150 Hz · Không cộng vào mix", "Chỉnh detector"),
                .init("FX Bus → Mix Bus", "Return · Wet only", "Chỉnh return")
            ],
            primaryAction: "Thêm kết nối",
            secondaryAction: "Kiểm tra routing",
            tab: .mixer,
            isSettingsGroup: false,
            isNotificationCenter: false
        ),
        .a132_backup_restore: DetailPageSpec(
            id: .a132_backup_restore,
            title: "Sao lưu & khôi phục dự án",
            subtitle: "Sao lưu metadata và recipe; không xóa file nguồn hay bản xuất.",
            rows: [
                .init("Tự sao lưu", "Hằng ngày khi có thay đổi · giữ 7 bản ngày + 4 bản tuần.", "Cấu hình"),
                .init("Bản sao hôm nay", "Đã kiểm tra hash (minh họa).", "Khôi phục bản sao"),
                .init("Thư mục lưu", "Thư mục local được cấp quyền.", "Thay đổi")
            ],
            primaryAction: "Sao lưu ngay",
            secondaryAction: nil,
            tab: .overview,
            isSettingsGroup: true,
            isNotificationCenter: false
        ),
        .a133_presets: DetailPageSpec(
            id: .a133_presets,
            title: "Cấu hình cá nhân",
            subtitle: "Preset chỉ lưu intent, policy và thông số được phép.",
            rows: [
                .init("Vocal tự nhiên", "Thông minh · Pitch và timing tắt.", "Áp dụng"),
                .init("Pop cân bằng", "Mix & Master · Balanced.", "Đổi tên / Xóa"),
                .init("Master nhẹ", "Chỉ Mastering · Natural.", "Đổi tên / Xóa")
            ],
            primaryAction: "Lưu cấu hình mới",
            secondaryAction: "Nhập cấu hình",
            tab: .overview,
            isSettingsGroup: false,
            isNotificationCenter: false
        ),
        .a134_processing_plan: DetailPageSpec(
            id: .a134_processing_plan,
            title: "Kế hoạch xử lý",
            subtitle: "Các action có bằng chứng, giới hạn, dependencies và dự phòng.",
            rows: [
                .init("01 · Phân tích", "Vai trò, LUFS, phổ, dynamics, masking.", "Xem dữ liệu"),
                .init("02 · Gain & EQ", "Vocal ưu tiên · gain +1 dB, cut 2 dB (ví dụ).", "Xem thông số"),
                .init("03 · Masking", "Giảm có điều kiện khi vocal hoạt động.", "Xem nguyên nhân"),
                .init("04 · Mastering & QC", "Limiter có giới hạn; A/B cùng loudness.", "Xem tiêu chí")
            ],
            primaryAction: "Xử lý theo kế hoạch",
            secondaryAction: "Nghe thử nhanh",
            tab: .overview,
            isSettingsGroup: false,
            isNotificationCenter: false
        ),
        .a135_qc_metric: DetailPageSpec(
            id: .a135_qc_metric,
            title: "Chi tiết chỉ số QC",
            subtitle: "Số đo minh họa; backend cung cấp giá trị và ngưỡng.",
            rows: [
                .init("True Peak", "−1,2 dBTP · Ceiling −1 dBTP · Đo sau resample/encode.", "Xem đoạn"),
                .init("LUFS tích hợp", "−14,0 LUFS · Mục tiêu −14 ±0,5 LU.", "Xem phương pháp"),
                .init("Mono compatibility", "Proxy · Không kết luận chất lượng nghệ thuật.", "Nghe mono"),
                .init("Clipping mới", "0 mẫu vượt ngưỡng · So với nguồn.", "Xem bằng chứng")
            ],
            primaryAction: "Quay lại kết quả",
            secondaryAction: nil,
            tab: .results,
            isSettingsGroup: false,
            isNotificationCenter: false
        ),
        .a137_tooltip_focus: DetailPageSpec(
            id: .a137_tooltip_focus,
            title: "Tooltip & điều hướng bàn phím",
            subtitle: "Focus rõ · mô tả tiếng Việt · VoiceOver · phím Tab/Shift+Tab.",
            rows: [
                .init("Threshold", "Ngưỡng bắt đầu nén. Đơn vị dBFS.", "−18 dBFS"),
                .init("Ratio", "Tỷ lệ giảm độ động trên ngưỡng.", "3:1"),
                .init("True Peak", "Đỉnh liên mẫu ước lượng sau oversampling.", "−1 dBTP"),
                .init("Khóa thông số", "Giữ giá trị khi chạy tự động.", "Đã khóa")
            ],
            primaryAction: "Đóng hướng dẫn",
            secondaryAction: nil,
            tab: .overview,
            isSettingsGroup: false,
            isNotificationCenter: false
        ),
        .a138_localization: DetailPageSpec(
            id: .a138_localization,
            title: "Ngôn ngữ & hiển thị",
            subtitle: "Ví dụ bản song ngữ. Không cắt chữ; cho phép xuống dòng.",
            rows: [
                .init("Tiếng Việt", "Tự động Mix & Master · Xem báo cáo chi tiết.", "Tiếng Việt"),
                .init("English", "Auto Mix & Master · View detailed report.", "English"),
                .init("Định dạng số", "−14,0 LUFS (vi) / −14.0 LUFS (en).", "Theo ngôn ngữ")
            ],
            primaryAction: "Áp dụng ngôn ngữ",
            secondaryAction: nil,
            tab: .overview,
            isSettingsGroup: false,
            isNotificationCenter: false
        )
    ]
}
