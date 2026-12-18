# GUI smoke – QA riêng, 2026-12-17

Bundle `local.automix.abrole.qa`, DB `/private/tmp/AutoMixStudio-ABRole-noqilywe/gui/native-app/studio.sqlite`. Tương tác qua CUA, dữ liệu tone tổng hợp 1 giây, ba track dùng chung asset QA. Không dùng project thật.

1. Bấm “Xử lý · Mix & Master”: a31 hiển thị QA Vocal.wav / Giọng chính và QA Beat.wav / Nhạc nền; QA Backing.wav / Giọng bè disabled + Khóa. AX có Picker mang tên từng track, nút Hủy, Dùng trung tính, Xác nhận.
2. Escape đóng dialog. Mở lại rồi Xác nhận: dialog đóng, một tác vụ xử lý chạy và có phiên bản kết quả. DB cuối chỉ một job; ba roleLocked=true.
3. Kết quả hiện “Đã cân độ to hai bản”. Tắt matching và chuyển A: hiện “Đã tắt cân độ to”; bật lại, chuyển B: trở về “Đã cân độ to hai bản”.
4. Tổng quan → Solo Vocal → Nghe thử nhanh: hiện “Đang phát bản nghe thử nhanh.”, player hoạt động. Quan hệ preview/Solo/return và gain đã kiểm thêm bằng CoreAudio offline test.
5. Sau lần build cuối sửa nhãn thanh phát/đồng hồ, kiểm lại cùng DB: cả vùng A/B và footer cùng chuyển ready/off/ready; đồng hồ vẫn 00:00 / 00:01. Đóng ứng dụng QA bằng Cmd+Q.

GUI có QC WARN trên tone 1 giây; job partial theo cơ chế QC sẵn có, mix/master đã publish với hash hợp lệ. Đây không phải đánh giá chất âm nhạc thật. Xem gui-db-invariants.json. Không thay đổi mức âm lượng hệ thống.
