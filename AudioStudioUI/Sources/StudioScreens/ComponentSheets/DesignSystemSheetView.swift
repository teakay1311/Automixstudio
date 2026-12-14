import SwiftUI
import StudioDesignSystem

public struct DesignSystemSheetView: View {
    private let tokens: [(String, String, Color)] = [
        ("Nền", "#FFFFFF", StudioColors.bg),
        ("Sidebar", "#F6F6F6", StudioColors.side),
        ("Hover", "#ECECEC", StudioColors.hover),
        ("Viền", "#E4E4E4", StudioColors.line),
        ("Chữ chính", "#171717", StudioColors.ink),
        ("Chữ phụ", "#666666", StudioColors.muted),
        ("Thành công", "#28764B", StudioColors.green),
        ("Cảnh báo", "#986319", StudioColors.amber),
        ("Lỗi", "#B53838", StudioColors.red)
    ]

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Design system · Light / Tiếng Việt")
                    .studioFont(26, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text("SF Pro trên macOS · Inter fallback trong SVG · grid 4/8 pt · nút 36–40 pt.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }

            HStack(spacing: 18) {
                ForEach(tokens, id: \.0) { name, hex, col in
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(col)
                            .frame(width: 130, height: 70)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioColors.line, lineWidth: 1))
                        Text(name).studioFont(12, weight: .medium).foregroundStyle(StudioColors.ink)
                        Text(hex).studioFont(11).foregroundStyle(StudioColors.muted)
                    }
                }
            }

            HStack(alignment: .top, spacing: 48) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Typography").studioFont(17, weight: .semibold).foregroundStyle(StudioColors.ink)
                    Text("Hoàn thiện bài nhạc").studioFont(32, weight: .semibold).foregroundStyle(StudioColors.ink)
                    Text("Thông số track").studioFont(21, weight: .semibold).foregroundStyle(StudioColors.ink)
                    Text("Độ rõ giọng hát và cân bằng nhạc nền").studioFont(14).foregroundStyle(StudioColors.ink)
                    Text("Thông tin phụ · 48 kHz · 24-bit").studioFont(12).foregroundStyle(StudioColors.muted)
                }
                .frame(width: 640, alignment: .leading)

                VStack(alignment: .leading, spacing: 18) {
                    Text("Nút & điều khiển").studioFont(17, weight: .semibold).foregroundStyle(StudioColors.ink)
                    HStack(spacing: 12) {
                        StudioButton("Xử lý tự động", kind: .primary, width: 190, height: 36)
                        StudioButton("Tinh chỉnh", kind: .secondary, width: 160, height: 36)
                        StudioButton("Xóa", kind: .danger, width: 135, height: 36)
                        StudioButton("Đã cài", kind: .quiet, width: 135, height: 36)
                    }
                    HStack(spacing: 24) {
                        StudioField(label: "Chế độ xử lý", value: "Thông minh").frame(width: 310)
                        StudioToggle(isOn: true)
                        StudioToggle(isOn: false)
                        StudioChip("Sẵn sàng", kind: .greenBg)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Điều hướng & biểu tượng").studioFont(17, weight: .semibold).foregroundStyle(StudioColors.ink)
                let icons: [StudioIconName] = [.plus, .search, .queue, .settings, .close, .check, .download, .audio, .play, .pause, .undo, .redo, .panel, .sliders, .folder, .warning, .more, .mic, .lock, .refresh, .headphones, .trash]
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 11), spacing: 18) {
                    ForEach(icons, id: \.self) { ic in
                        VStack(spacing: 8) {
                            StudioIcon(ic, size: 25, color: StudioColors.ink)
                            Text(ic.rawValue).studioFont(11).foregroundStyle(StudioColors.muted)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Quy tắc hiển thị").studioFont(17, weight: .semibold).foregroundStyle(StudioColors.ink)
                Text("Sidebar 240 pt · co gọn khi cần · Inspector 450 pt theo ngữ cảnh · nội dung cuộn độc lập.").studioFont(13).foregroundStyle(StudioColors.muted)
                Text("Một hành động chính mỗi trạng thái · focus rõ · keyboard / VoiceOver · màu không phải tín hiệu duy nhất.").studioFont(13).foregroundStyle(StudioColors.muted)
                Text("Trạng thái loading có tiến trình hoặc nhãn · nút disable có lý do · destructive có xác nhận.").studioFont(13).foregroundStyle(StudioColors.muted)
            }
            Spacer()
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(StudioColors.bg)
    }
}
