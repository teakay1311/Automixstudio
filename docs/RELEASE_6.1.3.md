# AutoMixStudio 6.1.3 — macOS Apple Silicon

Phiên bản 6.1.3, build 15, dành cho Apple Silicon arm64 và macOS 14 trở lên. Đây là bản tổng hợp các sửa lỗi được duyệt kể từ 6.1.2.

## Điều chỉnh chính

- Hoàn thiện các tham số DSP đã khai báo trong phạm vi duyệt, gồm nguồn phase/detector, vùng noise/breath, formant và vibrato; sửa ngưỡng bypass và giữ cơ chế bảo vệ EQ/limiter.
- Giữ source legacy và tham số chưa chỉnh khi lưu Phase/Parallel Compression; đồng bộ dữ liệu qua snapshot, preset, undo/redo và Routing.
- Sửa các biên nhập/xuất, worker/plugin, hàng đợi, lưu trữ, đối chiếu A/B và phần giao diện liên quan theo các báo cáo đã kiểm chứng.
- Job cũ chưa hoàn tất được giữ an toàn. Khi chọn Resume/Retry hiện có, tác vụ chạy lại từ đầu bằng DSP mới, giữ snapshot/file nguồn và không dùng dữ liệu xử lý trung gian cũ. Output đã hoàn tất được giữ nguyên.

## Tải và kiểm tra

[Tải DMG 6.1.3](https://github.com/teakay1311/Automixstudio/releases/download/v6.1.3/AutoMixStudio-6.1.3-arm64.dmg) · [Trang phát hành](https://github.com/teakay1311/Automixstudio/releases/tag/v6.1.3)

Đối chiếu SHA-256 với `SHA256SUMS.txt` của release. Bộ cài được ký ad hoc, chưa được Apple công chứng. Gói mã nguồn bên thứ ba và giấy phép được phát hành cùng DMG; không cần cài Homebrew để chạy runtime đóng gói.

## Bằng chứng mã nguồn

Xem [tổng hợp sửa Antigravity](ANTIGRAVITY_612_FOLLOWUP_2026-12-18.md), [sửa các biên còn lại](ANTIGRAVITY_RESIDUAL_FIXES_2026-12-19.md) và [review source legacy cuối](REVIEW_LEGACY_SOURCE_SAVE_2026-12-19.md). Các báo cáo lịch sử mô tả trạng thái tại thời điểm thực hiện; bằng chứng build và phát hành được lưu riêng trong `dist/release-evidence-6.1.3/` trên máy dựng.
