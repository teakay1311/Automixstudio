import SwiftUI
import StudioDesignSystem

public struct ControlStatesSheetView: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Trạng thái điều khiển & thông báo")
                    .studioFont(26, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text("Trạng thái có nhãn, focus rõ, màu không là tín hiệu duy nhất.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }

            HStack(spacing: 24) {
                stateButton("Mặc định", "Thao tác", .secondary, disabled: false, redBorder: false)
                stateButton("Hover", "Thao tác", .quiet, disabled: false, redBorder: false)
                stateButton("Đang chọn", "Thao tác", .primary, disabled: false, redBorder: false)
                stateButton("Vô hiệu hóa", "Không khả dụng", .quiet, disabled: true, redBorder: false)
                stateButton("Đang tải", "Đang tải…", .quiet, disabled: false, redBorder: false)
                stateButton("Lỗi nhập", "Thao tác", .secondary, disabled: false, redBorder: true)
            }

            Text("Focus, lựa chọn, khóa và lỗi")
                .studioFont(17, weight: .semibold)
                .foregroundStyle(StudioColors.ink)

            HStack(alignment: .top, spacing: 28) {
                Text("Đang focus bằng bàn phím")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.ink)
                    .padding(.horizontal, 14)
                    .frame(width: 300, height: 42, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.blue, lineWidth: 2))

                VStack(alignment: .leading, spacing: 6) {
                    Text("Giá trị ngoài phạm vi")
                        .studioFont(13)
                        .foregroundStyle(StudioColors.red)
                        .padding(.horizontal, 14)
                        .frame(width: 300, height: 42, alignment: .leading)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.red, lineWidth: 1))
                    Text("Nhập giá trị từ −24 đến +24 dB.")
                        .studioFont(12)
                        .foregroundStyle(StudioColors.red)
                }

                StudioControlRow(label: "Gain", value: "−2 dB", kind: .slider, sliderProgress: 0.44)
                    .frame(width: 300)

                HStack(spacing: 8) {
                    StudioIcon(.lock, size: 22, color: StudioColors.ink)
                    Text("Đã khóa thủ công").studioFont(13).foregroundStyle(StudioColors.ink)
                }
                .padding(.top, 10)
            }

            HStack(spacing: 0) {
                StudioCheckbox("Đã chọn", isChecked: true)
                    .frame(width: 172, alignment: .leading)
                StudioCheckbox("Chưa chọn", isChecked: false)
                    .frame(width: 180, alignment: .leading)
                StudioCheckbox("Không khả dụng", isChecked: false, isDisabled: true)
                    .frame(width: 320, alignment: .leading)
                StudioToggle(isOn: true)
                    .frame(width: 60, alignment: .leading)
                StudioToggle(isOn: false)
                Spacer(minLength: 0)
            }

            Text("Tooltip, banner và toast")
                .studioFont(17, weight: .semibold)
                .foregroundStyle(StudioColors.ink)

            HStack(alignment: .top, spacing: 42) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("True Peak").studioFont(14, weight: .semibold).foregroundStyle(StudioColors.bg)
                    Text("Đỉnh liên mẫu, khác với sample peak.").studioFont(12).foregroundStyle(StudioColors.bg)
                }
                .padding(16)
                .frame(width: 430, height: 75, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(StudioColors.ink))

                StudioNoticeBanner(title: "Kết quả đã lỗi thời", body: "Thay đổi thông số cần render lại.", kind: .warn, actionTitle: "Xử lý lại")
                    .frame(width: 870, height: 67)
            }

            HStack(spacing: 24) {
                StudioNoticeBanner(title: "Đã xuất bài nhạc", body: "File được kiểm tra sau mã hóa.", kind: .ok, actionTitle: "Mở thư mục")
                    .frame(width: 660, height: 67)
                StudioNoticeBanner(title: "Thiếu quyền ghi", body: "Chọn lại thư mục đích.", kind: .error, actionTitle: "Khắc phục")
                    .frame(width: 660, height: 67)
            }

            HStack(spacing: 24) {
                StudioNoticeBanner(title: "Đang giảm tải", body: "Ứng dụng tự giải phóng cache.", kind: .info)
                    .frame(width: 660, height: 67)
                StudioNoticeBanner(title: "Tải model bị gián đoạn", body: "Có thể tiếp tục khi mạng ổn định.", kind: .warn, actionTitle: "Thử lại")
                    .frame(width: 660, height: 67)
            }
            Spacer()
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StudioColors.bg)
    }

    private func stateButton(_ label: String, _ title: String, _ kind: StudioButtonKind, disabled: Bool, redBorder: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).studioFont(13).foregroundStyle(StudioColors.muted)
            StudioButton(title, kind: kind, width: 194, height: 36, isDisabled: disabled)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(redBorder ? StudioColors.red : .clear, lineWidth: 1))
        }
    }
}
