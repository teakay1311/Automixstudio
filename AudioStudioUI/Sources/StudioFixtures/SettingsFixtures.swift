import StudioDesignSystem

public struct SettingsRowSpec: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: String

    public init(_ label: String, _ value: String) {
        self.id = label
        self.label = label
        self.value = value
    }
}

public struct AIModelRowSpec: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let role: String
    public let size: String
    public let backend: String
    public let status: String

    public init(_ name: String, _ role: String, _ size: String, _ backend: String, _ status: String) {
        self.id = name
        self.name = name
        self.role = role
        self.size = size
        self.backend = backend
        self.status = status
    }
}

public enum SettingsFixtures {
    public static let settingPaths: [String: String] = [
        "Ngôn ngữ": "locale", "Chế độ mặc định": "defaults.mode", "Giữ đặc trưng âm thanh": "defaults.preserveCharacter",
        "Tự lưu dự án": "autoSave", "Khi xử lý xong": "openResultOnCompletion", "Chế độ hiệu năng": "performance.profile",
        "Ngân sách RAM mục tiêu": "performance.budgetGB", "GPU Apple Silicon": "performance.acceleration", "Giải phóng model sau khi dùng": "performance.unloadModel",
        "Thiết bị phát": "audio.deviceId", "Sample rate dự án": "audio.defaultRate", "Buffer phát lại": "audio.bufferFrames", "Định dạng mặc định": "audio.exportFormat",
        "Giới hạn cache": "storage.cacheGB", "Dọn cache cũ": "storage.cacheDays", "Sao lưu dự án": "storage.backupEnabled"]

    /// Display labels paired with the exact JSON value accepted by the existing settings schema.
    public static let settingChoices: [String: [(String, String)]] = [
        "Ngôn ngữ": [("Tiếng Việt", "\"vi\""), ("English", "\"en\"")],
        "Chế độ mặc định": [("Nhanh", "\"fast\""), ("Thông minh", "\"smart\""), ("Chuyên sâu", "\"professional\"")],
        "Khi xử lý xong": [("Mở kết quả", "true"), ("Giữ màn hình hiện tại", "false")],
        "Chế độ hiệu năng": [("Tiết kiệm", "\"eco\""), ("Cân bằng", "\"balanced\""), ("Hiệu năng", "\"performance\"")],
        "Ngân sách RAM mục tiêu": (4...8).map { ("\($0) GB", String($0)) },
        "GPU Apple Silicon": [("Bật", "true"), ("Tắt", "false")],
        "Thiết bị phát": [("Mặc định hệ thống", "\"system-default\"")],
        "Sample rate dự án": [("44,1 kHz", "44100"), ("48 kHz", "48000"), ("96 kHz", "96000")],
        "Buffer phát lại": [("512 frames", "512"), ("1024 frames", "1024"), ("2048 frames", "2048")],
        "Định dạng mặc định": [("WAV 24-bit", "\"wav\""), ("FLAC 24-bit", "\"flac\""), ("MP3", "\"mp3\""), ("AAC", "\"aac\"")],
        "Giới hạn cache": [5, 10, 20, 40].map { ("\($0) GB", String($0)) },
        "Dọn cache cũ": [0, 7, 30, 90].map { ("\($0) ngày", String($0)) }]

    public static let tabDescriptions: [StudioSettingsTab: String] = [
        .general: "Cá nhân hóa giao diện và hành vi mặc định của ứng dụng.",
        .models: "Tải và quản lý model chạy cục bộ. Không cần cài bằng Terminal.",
        .plugins: "Quản lý và kiểm thử plugin hiệu ứng VST3 / AUv2 cục bộ.",
        .performance: "Tự điều phối tài nguyên để giữ máy Mac hoạt động ổn định.",
        .audio: "Thiết bị nghe, chất lượng project và cấu hình xuất mặc định.",
        .storage: "Quản lý vị trí dữ liệu, dung lượng và bộ nhớ đệm.",
        .diagnostics: "Kiểm tra môi trường, nhật ký, giấy phép và báo cáo kỹ thuật."
    ]

    public static let rowsByTab: [StudioSettingsTab: [SettingsRowSpec]] = [
        .general: [
            .init("Ngôn ngữ", "Tiếng Việt"),
            .init("Giao diện", "Sáng"),
            .init("Chế độ mặc định", "Thông minh"),
            .init("Giữ đặc trưng âm thanh", "Bật"),
            .init("Tự lưu dự án", "Bật"),
            .init("Khi xử lý xong", "Mở kết quả"),
            .init("Hướng dẫn ngắn", "Bật"),
            .init("Tạo dự án khi kéo thả", "Bật"),
            .init("Phím tắt", "Xem phím tắt"),
            .init("Thiết lập mặc định", "Khôi phục")
        ],
        .performance: [
            .init("Chế độ hiệu năng", "Cân bằng"),
            .init("Ngân sách RAM mục tiêu", "6 GB"),
            .init("GPU Apple Silicon", "Tự động"),
            .init("Giải phóng model sau khi dùng", "Bật"),
            .init("Tác vụ nặng đồng thời", "1 · cố định"),
            .init("Bảo vệ nhiệt & bộ nhớ", "Luôn bật")
        ],
        .audio: [
            .init("Thiết bị phát", "Mặc định hệ thống"),
            .init("Sample rate dự án", "Theo nguồn"),
            .init("Buffer phát lại", "Tự động"),
            .init("Định dạng mặc định", "WAV 24-bit"),
            .init("Kênh xuất", "Stereo"),
            .init("Chất lượng MP3", "320 kbps"),
            .init("Chất lượng AAC", "256 kbps"),
            .init("Loudness / True Peak", "Auto / −1 dBTP"),
            .init("Dither PCM", "Tự động"),
            .init("Kiểm tra sau mã hóa", "Bật"),
            .init("Xuất nhanh", "Dùng thiết lập gần nhất")
        ],
        .storage: [
            .init("Thư mục dự án", "Thay đổi"),
            .init("Thư mục model", "Thay đổi"),
            .init("Thư mục xuất file", "Thay đổi"),
            .init("Giới hạn cache", "20 GB"),
            .init("Dọn cache cũ", "30 ngày"),
            .init("Sao lưu dự án", "Bật")
        ],
        .diagnostics: [
            .init("Môi trường ARM64", "Kiểm tra"),
            .init("Python / FFmpeg / DSP", "Kiểm tra"),
            .init("MLX / Core ML", "Kiểm tra"),
            .init("Giấy phép code & weights", "Xem chi tiết"),
            .init("Kiểm thử inference", "Chạy kiểm tra"),
            .init("Nhật ký xử lý", "Mở log"),
            .init("Báo cáo tài nguyên", "Xuất báo cáo"),
            .init("Phiên bản ứng dụng", "Kiểm tra cập nhật")
        ]
    ]

    public static let aiModels: [AIModelRowSpec] = [
        .init("HTDemucs MLX", "4 nhóm stem", "160 MiB", "MLX", "Sẵn sàng"),
        .init("Mel-Band RoFormer", "Vocal / instrumental", "64 MiB", "MLX", "Chưa cài"),
        .init("BS-RoFormer-SW", "6 nhóm stem nâng cao", "667 MiB", "MLX", "Chưa cài"),
        .init("YAMNet Lite", "Nhận diện âm thanh", "4 MB", "LiteRT", "Sẵn sàng"),
        .init("Basic Pitch", "Nhận diện nốt nhạc", "Theo phiên bản", "Core ML", "Chưa cài"),
        .init("CREPE Tiny", "Cao độ vocal", "Theo phiên bản", "CPU / ML", "Chưa cài"),
        .init("DeepFilterNet", "Khử nhiễu thử nghiệm", "Theo phiên bản", "Kiểm tra", "Thử nghiệm"),
        .init("FxNorm-Automix", "Mixing 4 stem thử nghiệm", "Theo phiên bản", "Kiểm tra", "Chưa xác minh")
    ]

    public static let performanceMetrics: [(String, String)] = [
        ("RAM ứng dụng", "2,1 GB"),
        ("CPU", "18%"),
        ("GPU", "12%"),
        ("Áp lực bộ nhớ", "Bình thường")
    ]

    public static let storageMetrics: [(String, String)] = [
        ("Dự án", "12 GB"),
        ("Model", "164 MiB"),
        ("Cache", "2,4 GB"),
        ("Bản xuất", "8 GB")
    ]

    public static let lifecycleRows: [(String, String, String)] = [
        ("HTDemucs MLX", "Sẵn sàng", "Chi tiết"),
        ("Mel-Band RoFormer", "Đang tải · 64%", "Tạm dừng"),
        ("BS-RoFormer-SW", "Tạm dừng", "Tiếp tục"),
        ("YAMNet Lite", "Đang xác minh", "Hủy"),
        ("Basic Pitch", "Đang giải nén", "Hủy"),
        ("CREPE Tiny", "Có bản cập nhật", "Cập nhật"),
        ("DeepFilterNet", "Lỗi tải", "Thử lại"),
        ("FxNorm-Automix", "Không tương thích", "Xem nguyên nhân"),
        ("Runtime phụ thuộc", "Thiếu dependency", "Khắc phục"),
        ("Checkpoint cũ", "Đang gỡ", "Đang gỡ…")
    ]

    public static let runtimeRows: [(String, String, String)] = [
        ("macOS / ARM64", "Đang kiểm tra phiên bản", "Kiểm tra lại"),
        ("Python runtime", "Thiếu thành phần", "Cài đặt"),
        ("FFmpeg", "Sẵn sàng", "Chi tiết"),
        ("DSP libraries", "Cần xác minh", "Kiểm tra"),
        ("MLX / Core ML", "Chưa xác minh tương thích", "Kiểm tra"),
        ("Model smoke test", "Chưa chạy", "Chạy kiểm tra")
    ]
}
