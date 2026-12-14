import SwiftUI
import StudioDesignSystem

public struct EmptyLoadingErrorSheetView: View {
    private let states: [(String, String, String, Bool)] = [
        ("Chưa có dự án", "Kéo thả file để bắt đầu.", "Tạo dự án", false),
        ("Không có kết quả tìm kiếm", "Thử từ khóa khác.", "Xóa tìm kiếm", false),
        ("Hàng đợi trống", "Thêm dự án để xử lý tuần tự.", "Thêm dự án", false),
        ("Chưa có kết quả", "Chạy Auto Mix & Master trước.", "Xử lý tự động", false),
        ("Đang phân tích", "Đọc đặc trưng âm thanh…", "Hủy", true),
        ("Đang xác minh model", "Kiểm tra checksum và inference…", "Hủy", true),
        ("Model chưa cài", "Tải khi cần hoặc dùng DSP.", "Tải xuống", false),
        ("Không thể tải báo cáo", "Thử đọc lại cache hợp lệ.", "Thử lại", false),
        ("Đã tạm dừng", "Có thể tiếp tục từ checkpoint.", "Tiếp tục", false)
    ]

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Trạng thái trống, tải & lỗi")
                    .studioFont(26, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text("Mỗi trạng thái có lý do, bước tiếp theo và không tạo màn hình cụt.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 38), GridItem(.flexible(), spacing: 38), GridItem(.flexible(), spacing: 38)], spacing: 30) {
                ForEach(states, id: \.0) { item in
                    let idx = states.firstIndex(where: { $0.0 == item.0 }) ?? 0
                    VStack(spacing: 12) {
                        StudioIcon(idx < 4 ? .audio : .info, size: 26, color: StudioColors.muted)
                        Text(item.0)
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text(item.1)
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                        StudioButton(item.2, kind: .secondary, width: 166, height: 36)
                        if item.3 {
                            StudioProgressBar(progress: 0.5, height: 5)
                                .padding(.horizontal, 36)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 214)
                    .background(RoundedRectangle(cornerRadius: 10).fill(StudioColors.soft))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(StudioColors.line, lineWidth: 1))
                }
            }
            Spacer()
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StudioColors.bg)
    }
}
