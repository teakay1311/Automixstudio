# Bản vá Antigravity follow-up — 17/12/2026

Đã triển khai 15 nhóm lỗi NEW-1…NEW-10 và R-1…R-5 của `remediation_verification_report_2026_12_17.md` (bản cập nhật 14:02). Giữ nguyên các chỉnh sửa hợp lệ có sẵn trong nhánh `codex/antigravity-remediation-20261216` tại HEAD `6879cbd`.

## Phạm vi và kết quả

| Nhóm | Điều chỉnh | Bằng chứng |
|---|---|---|
| NEW-1 | Gọi xuất tự động sau commit phiên bản render. Dùng spec đóng băng, version thực tế và định danh/idempotency ổn định; lỗi xuất không đổi kết quả render. | `queue-pass-export.log`: gọi public `queue.add`, 10/10 QC PASS, xuất WAV thật, 1 export liên kết đúng version; kiểm tra fail-closed, một lần và retry trong bộ Swift. |
| NEW-2 | Chọn đúng lớp plugin: ID canonical, tên chính xác; cho phép đường dẫn/tên file cũ với bundle một lớp; từ chối nhầm tên, ID lạ và nhiều lớp mơ hồ. Build lại worker thực tế. | `native-identity.json`: tải AUv2 và VST3 thật; bundle hash không đổi. `native-unit.log`: 11 khẳng định một/nhiều lớp. Worker được chép từ executable đã kiểm chứng, SHA trong manifest; `workspace-native-check.log` xác minh lại AUv2/VST3 tại đường dẫn runtime thật sau khi chuyển. |
| NEW-3 | Envelope nhập preset gửi intent đã làm sạch theo hợp đồng hiện có. | Backend import qua router đạt; `gui-preset-import.ax.txt` và ảnh: nút footer mở picker, cấu hình xuất hiện, thông báo thành công. |
| NEW-4 | Lệnh đọc giữ owner thông báo; các callback đọc bắt owner trước await. Lệnh thay đổi vẫn tạo owner mới. | `FollowupRoutingAndNoticeTests`; hồi quy quyền thông báo/export/model của bộ Swift. |
| NEW-5 | Bộ lọc preset nhận alias `effectId`; bỏ reference/plugin ngoài và làm sạch tham chiếu theo type canonical. | `testFollowupPresetImportDropsLegacyAliasesForForeignEffects`: giữ Dynamic EQ hợp lệ, bỏ tham chiếu sidechain ngoại lai và nhập thành công. |
| NEW-6 | Chuẩn hóa fallback legacy trong bộ nhớ; bỏ sửa DB/revision trong hàm đọc. | `testR01LegacyFallbackReadIsPureAndRevisionStable`: đọc lặp cho cùng revision, projects không đổi; các ca fallback/CAS/undo tiếp tục đạt. |
| NEW-7 | Tính biên region từ `projects.sample_rate`, tỉ lệ nguồn và offset track. | Ca SQL 96 kHz không có sampleRate trong document, offsetMs, vùng hợp lệ được nhận; vùng ngoài track bị từ chối, không tăng revision. |
| NEW-8 | Refresh trạng thái model separation đã xác minh sau lifecycle/list, reset khi đóng project; banner thiếu model cho mọi loại dự án cần separation. | Hồi quy model/UI, build ứng dụng. Không bổ sung tải model ngoài registry, không cung cấp DSP fallback cho separate_only. Chưa tải/gỡ model lớn thật trong đợt này. |
| NEW-9 | Đọc cả src/dst và sourceId/destId; phát sinh JSON chỉnh sửa canonical đúng schema. | `testLegacyEdgesHydrateCanonicalizeAndRetainDraft`: giữ bản nháp hợp lệ, không cảnh báo nhầm, JSON không còn khóa legacy/locked; hồi quy Routing độc lập đạt. |
| NEW-10 | Bỏ các cancellation đã có terminal dedup đúng session/key/hash trước LIMIT, sắp thứ tự ổn định; phục hồi claim chưa admission bằng metadata DB và giữ lease. | `testFollowupTerminalCancellationsDoNotStarveRecoveryLimit`: 1.001 bản hủy không chặn attempt bị ngắt; ca claim/recovery/lease/idempotency đạt. |
| R-1 | Động từ chung tiếp tục qua mục tiêu có phần trăm tuyệt đối. | Câu ba mục tiêu có phần trăm ở giữa và các ca tăng/giảm đều đạt; có bằng chứng âm tính trước sửa. |
| R-2 | Bỏ tiểu từ kết câu nhé/nha/đi/ạ ngoài nội dung được trích dẫn. | Bốn tiểu từ, phủ định và nội dung trích dẫn đạt trong bộ Python. |
| R-3 | Nối footer Lưu/Hoàn tác khóa, Kiểm tra Routing, Nhập preset; Mastering đọc cấu hình live; reset hiển thị mode thật; dialog Queue đọc mode thật, ghi rõ xuất tự động tắt, gửi revision đã xem và kiểm tra CAS tại admission. | GUI khóa → Lưu → Hoàn tác và Queue review → thêm → hoàn thành; ca stale queue không tạo job. Lưu chỉ gọi project.save, không phát lại thay đổi khóa. |
| R-4 | Chuyển 13 nhánh raw messageKey sang showError; thêm 34 khóa VI/EN, các chuỗi UI thiếu và nhãn cứng đúng phạm vi. | `static-checks.json`: đủ 34 khóa ở cả hai ngôn ngữ; toàn bộ UI/locale regression và build đạt. |
| R-5 | So sánh evidence canonical và enum bằng cùng phép so sánh có phân biệt bool/number. | 10 ca follow-up Python đạt; false không thay được sample 0 hoặc phần tử enum số; bộ semantic đầy đủ đạt. |

## Cổng kiểm chứng

1. Python đầy đủ: **1.108 passed, 11 skipped, 0 failed** (`python-full-final.log`). Các ca cần POSIX shared memory chạy ngoài sandbox trên dữ liệu tạm; lỗi EPERM ở lượt sandbox được xác nhận là giới hạn môi trường.
2. Swift hồi quy: **68 UI + 217 backend (1 skipped) + 26 Swift Testing**, không lỗi (`swift-full-final.log`). Không chạy bộ render 150 ảnh snapshot. Sau đó chạy riêng hai ca tăng cường: QC PASS tự xuất WAV và recovery sau 1.001 cancellation; đều đạt (`queue-pass-export.log`).
3. Validators: **26 bundle + 12 plugin merge**, đạt. App Swift và native worker build thành công. `Plugin_Engine/validate_extension.py` là validator gói V5 lịch sử cần ZIP gốc, không phải cổng source hiện tại; không có ZIP đó trong workspace nên không ghi nhận script này là pass.
4. GUI: ba chuỗi ngắn nhập preset, khóa/Lưu/Hoàn tác, Queue. Dữ liệu riêng dưới `AUTOMIX_QA_ROOT`; ứng dụng QA đã đóng. Không dùng kho dữ liệu ứng dụng thật.
5. SQLite QA: integrity_check=ok, foreign_key_check rỗng; tracks/effects/buses/routing_edges trở lại nguyên trạng sau undo; version/snapshot ban đầu còn nguyên (`gui-integrity.json`). Queue hiển thị partial tương ứng QC WARN của mẫu ngắn, không tự bỏ qua QC.

## Giữ nguyên và giới hạn

- Mục #10 đã chốt: giữ `autoRange: null` của `parametric_eq.frequency` và `limiter.ceiling`; không mở phạm vi tự động. Hợp đồng IPC, schema và registry alias không đổi (`static-checks.json`).
- Không thêm IPC, migration, dependency, màn hình hoặc tính năng mới. Không commit, push, phát hành hoặc tạo installer.
- Không khẳng định đã kiểm tra mọi plugin, tải model thật, nghe A/B toàn bộ hoặc mọi cấu hình máy. Native editor lifecycle có hồi quy tự động; đợt GUI ngắn này không mở editor của plugin thương mại.
- Công cụ GUI hết phiên ở lần mở đầu; reset phiên và chạy lại thành công. Bằng chứng GUI ghi ở lượt chạy thực tế sau khôi phục, không suy từ lần gọi lỗi.

## Đối chiếu và phục hồi

`evidence/antigravity-followup-2026-12-17/copy-manifest.json` ghi SHA trước/sau của từng tệp. Trước khi chuyển, toàn bộ 510 tệp baseline trong workspace được xác nhận chưa đổi; sau chuyển, các tệp ngoài phạm vi giữ nguyên. Native worker cũ và baseline đầy đủ nằm tại `/private/tmp/AutoMixStudio-antigravity-followup-r_st0yvs/` (dữ liệu tạm có thể bị hệ thống dọn).

Để phục hồi riêng đợt này, dùng baseline theo manifest, giữ nguyên mọi thay đổi về sau. Không dùng git reset vì checkout đã có chỉnh sửa hợp lệ trước đợt vá. Worker cũ: `PluginWorker-before`; chỉ thay lại khi ứng dụng đã đóng.

Chạy lại kiểm tra native nhiều lớp bằng `python3 NativeWorkers/tests/run_identity_selection.py <native-build>`, với CMake Unix Makefiles đã cấu hình `-DCMAKE_EXPORT_COMPILE_COMMANDS=ON` và build target PluginWorker. Các test Swift/Python mới được lưu cùng mã nguồn.
