<p align="center">
  <img src="docs/images/app-icon.png" width="108" alt="Biểu tượng AutoMixStudio">
</p>

<h1 align="center">AutoMixStudio</h1>

<p align="center">Ghép giọng hát với nhạc nền, cân chỉnh từng track và hoàn thiện bản nhạc ngay trên máy Mac.</p>

<p align="center">
  <a href="https://github.com/teakay1311/Automixstudio/releases/latest/download/AutoMixStudio-6.1.2-arm64.dmg"><strong>Tải AutoMixStudio 6.1.2 cho Mac</strong></a> ·
  <a href="https://github.com/teakay1311/Automixstudio/releases/latest">Xem bản phát hành</a>
</p>

<p align="center">macOS 14 trở lên · Apple Silicon (chip dòng M) · Giao diện tiếng Việt và tiếng Anh</p>

![Tổng quan dự án có giọng hát và nhạc nền](docs/images/overview.png)

## Bạn có thể làm gì?

- Nhập nhiều tệp âm thanh, chỉnh âm lượng và vị trí trái phải của từng track trong Mixer.
- Dùng Mix & Master tự động, nghe so sánh bản gốc với bản đã xử lý và xem kết quả kiểm tra âm thanh.
- Lưu dự án để chỉnh tiếp, xuất nhạc dưới dạng WAV, FLAC, MP3 hoặc AAC.

## Cài đặt

1. [Tải tệp DMG](https://github.com/teakay1311/Automixstudio/releases/latest/download/AutoMixStudio-6.1.2-arm64.dmg) và mở tệp vừa tải.
2. Kéo **AutoMixStudio** vào **Applications** (Ứng dụng).
3. Mở **AutoMixStudio** trong Applications.

Bản này được ký cục bộ (ad hoc), chưa được Apple công chứng. Nếu macOS chặn lần mở đầu tiên, hãy kiểm tra nguồn tải và đối chiếu mã SHA-256 trong bản phát hành. Chỉ khi tin cậy tệp, vào **Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Vẫn mở** nếu tùy chọn này xuất hiện. [Xem hướng dẫn của Apple](https://support.apple.com/vi-vn/102445).

## Tạo bản mix đầu tiên

1. Chọn **Dự án mới**, sau đó chọn kiểu dự án phù hợp với các tệp đang có.
2. Bấm **Thêm file** (⌘O) để nhập giọng hát và nhạc nền.
3. Mở **Mixer**, cân âm lượng để nghe rõ giọng hát rồi lưu bằng ⌘S.
4. Quay lại **Tổng quan** và chọn **Tự động Mix & Master**.
5. Mở **Kết quả**, nghe A/B, kiểm tra cảnh báo nếu có rồi chọn **Xuất bài nhạc**.

## Giao diện

Ảnh được kết xuất từ giao diện SwiftUI với dữ liệu minh họa. Số liệu và tên track sẽ thay đổi theo dự án.

| Mixer · Cân từng track | Mastering · Hoàn thiện âm thanh |
| :---: | :---: |
| ![Các thanh chỉnh âm lượng trong Mixer](docs/images/mixer.png) | ![Đường EQ và tùy chọn mastering](docs/images/mastering.png) |

![So sánh bản gốc và bản master, xem chỉ số âm thanh trước khi xuất](docs/images/results.png)

## Mã nguồn và giấy phép

Mã do dự án phát hành theo [Apache License 2.0](LICENSE). JUCE, pluginval và các thư viện đi kèm có [giấy phép riêng](THIRD_PARTY_NOTICES.md). Xem [hướng dẫn build](docs/BUILD.md) và [mã nguồn đi kèm bản phát hành](https://github.com/teakay1311/Automixstudio/releases/tag/v6.1.2).
