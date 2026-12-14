# Audio Studio — Master Specification V5.0 + UI Kit V4.0

Gói đồng bộ để triển khai bởi AI Coding Agent, không phải ứng dụng chạy được. Bắt đầu đọc `00_MASTER_SPEC.md`, tiếp theo `01_EXECUTION_RULES.md`, các `registries/` và `contracts/`. UI Kit V4.0 có 145 SVG; `UI_Kit/preview.html` xem offline. `TEST_CASES.md` là kế hoạch nghiệm thu; `VALIDATION_REPORT.md` chỉ phản ánh kiểm tra file/registry/schema. 

Nguồn chuẩn: hard safety và quyền người dùng > schema/registry (keys, enums, fields, action IDs) > execution rules (algorithms) > master scope > mockup. Không tự ý bỏ chức năng, đổi UI style, biến processing task thành quality mode, sử dụng số demo như dữ liệu thật hoặc coi model chưa verified là installed. Không thêm API trả phí, không bắt người dùng mở Terminal. Cài đặt phải luôn full Workspace, VI mặc định/EN tùy chọn. M1 16 GB mục tiêu, DSP local, AI tải có chọn lọc. 

Thứ tự triển khai: domain/IPC/SQLite → shell + import/player → DSP/analysis → mixing/master/QC/export → model manager → automation/queue/UX → testing & release. Mỗi bước chạy tests; ghi rõ blocked feature, không giả kết quả. `validate_bundle.py` cần Python + jsonschema; chạy từ root. Rebuild artboard: `cd UI_Kit && python upgrade.py && python build_preview.py` (Pillow cần thiết cho generator). SVG tĩnh, font fallback phụ thuộc hệ điều hành, không kèm font file. Không có URL tải checkpoint/hashes giả; release gate thực tế vẫn còn.


## V6.0 — Plugin Engine
Đọc 00_MASTER_SPEC.md và Plugin_Engine/IMPLEMENTATION_CONTRACT.md. Hợp đồng gốc đã merge 36 command Plugin, namespace DTO riêng. Migration database_v2_plugin.sql sau v1; không áp dụng lần hai. UI Kit V5 có 150 artboard (145 giữ lại, 5 mới). Chạy `python validate_bundle.py` và `python Plugin_Engine/test_semantic.py`; bộ extension độc lập dùng validate_extension.py với ZIP V5 nguyên bản. Đây là đặc tả, không phải ứng dụng chạy được.
