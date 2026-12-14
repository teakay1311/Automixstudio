import SwiftUI
import StudioDesignSystem

public struct NotificationsSheetView: View {
    private let items: [(String, String, StudioNoticeKind, String?)] = [
        ("Đã lưu dự án", "Các thay đổi đã được lưu tự động.", .ok, nil),
        ("Đã tải model", "HTDemucs đã qua kiểm tra inference.", .ok, "Chi tiết"),
        ("Đã hoàn thành mixing", "Kết quả đã được lưu thành phiên bản mới.", .ok, "Nghe thử"),
        ("Đã thêm vào hàng đợi", "Sẽ xử lý tuần tự.", .info, "Hàng đợi"),
        ("Thiếu model", "Có thể tải ngay hoặc tiếp tục bằng DSP.", .warn, "Tải model"),
        ("Đang giảm tải RAM", "Đã giải phóng cache không cần thiết.", .warn, "Chi tiết"),
        ("Đã tạm dừng vì nhiệt độ", "Tác vụ nặng sẽ chờ điều kiện an toàn.", .warn, "Chi tiết"),
        ("Tải model bị gián đoạn", "Kiểm tra mạng và thử lại.", .error, "Thử lại"),
        ("Không đọc được file", "File hợp lệ khác được giữ nguyên.", .error, "Chi tiết"),
        ("QC cần nghe xác nhận", "Chỉ số tự động chưa đủ kết luận.", .warn, "Nghe A/B"),
        ("Đã hoàn tác", "Khôi phục phiên bản trước đó.", .info, "Làm lại"),
        ("Đã xuất file", "WAV 24-bit · kiểm tra thành công.", .ok, "Mở thư mục")
    ]

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Thông báo & trạng thái hệ thống")
                    .studioFont(26, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text("Toast không chặn luồng · cảnh báo có hành động · lỗi cần quyết định dùng hộp thoại.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24)], spacing: 20) {
                ForEach(items, id: \.0) { item in
                    StudioNoticeBanner(title: item.0, body: item.1, kind: item.2, actionTitle: item.3)
                }
            }
            Spacer()
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StudioColors.bg)
    }
}
