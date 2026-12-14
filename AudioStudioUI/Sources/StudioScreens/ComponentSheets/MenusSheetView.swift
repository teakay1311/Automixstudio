import SwiftUI
import StudioDesignSystem

public struct MenusSheetView: View {
    private let menus: [(String, [String])] = [
        ("Menu dự án", ["Đổi tên", "Nhân bản dự án", "Mở thư mục", "Xuất báo cáo", "Xóa dự án"]),
        ("Menu track", ["Đổi vai trò", "Mở thông số track", "Khóa thông số", "Nhân bản track", "Xóa track khỏi project"]),
        ("Menu model", ["Thông tin & giấy phép", "Kiểm tra inference", "Cập nhật", "Mở thư mục model", "Gỡ cài đặt"]),
        ("Menu phiên bản", ["Nghe A/B", "Đổi tên phiên bản", "Khôi phục phiên bản", "Xuất bản này", "Xóa phiên bản"]),
        ("Chọn chế độ", ["Nhanh", "Thông minh (mặc định)", "Chuyên sâu"]),
        ("Chọn định dạng", ["WAV 24-bit", "WAV 32-bit Float", "WAV 16-bit", "FLAC", "MP3 320 kbps", "AAC / M4A"])
    ]

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Menu ngữ cảnh & popover")
                    .studioFont(26, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text("Các menu có chung chiều cao dòng, icon và trạng thái destructive.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 44), GridItem(.flexible(), spacing: 44), GridItem(.flexible(), spacing: 44)], alignment: .leading, spacing: 36) {
                ForEach(menus, id: \.0) { title, rows in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(title)
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        VStack(spacing: 0) {
                            ForEach(rows, id: \.self) { row in
                                let isDanger = row.hasPrefix("Xóa") || row.hasPrefix("Gỡ")
                                HStack(spacing: 12) {
                                    StudioIcon(isDanger ? .trash : .chev, size: 16, color: isDanger ? StudioColors.red : StudioColors.muted)
                                    Text(row)
                                        .studioFont(14)
                                        .foregroundStyle(isDanger ? StudioColors.red : StudioColors.ink)
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 38)
                            }
                        }
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(StudioColors.bg))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(StudioColors.line, lineWidth: 1))
                    }
                }
            }
            Spacer()
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StudioColors.bg)
    }
}
