# Review bản sửa `reason=range` — 18/12/2026

**Kết luận: đã thực hiện đúng và đủ kế hoạch sửa `reason=range` trong các ca nghiệm thu đã kiểm; không phát hiện lỗi mới cần sửa thêm.** Không có finding Critical/High/Medium/Low. Chưa sửa thêm code ứng dụng hoặc test trong workspace thật.

Review bằng **Open Code Review — delegation mode**, OCR CLI **1.14.10** chọn tệp/rule và host thực hiện phân tích. Không dùng native LLM pipeline của OCR. Phạm vi là delta mới nhất: **một dòng production và ba test**, tách khỏi những chỉnh sửa hợp lệ trước đó trong checkout chưa commit. Hash hai tệp khớp manifest triển khai; mọi kết quả dưới đây là lượt chạy mới của review.

## 1. Đối chiếu kế hoạch

| Yêu cầu | Kết quả review |
|---|---|
| Giữ lý do bị từ chối trong đúng Pair | Đạt. `AudioPlayerService.swift:272` giữ result đã qua guard; `reason != nil` vẫn cho trạng thái `unavailable`. Đo thật trả `range`; player và UI state đều giữ `range`, nhãn VI/EN đúng. |
| Descriptor lỗi không trở thành gain/cache hợp lệ | Đạt. Getter gain tại dòng 282 vẫn yêu cầu matching bật, trạng thái `ready` và `reason == nil`; đường bắt đầu xác minh chỉ chấp nhận trạng thái phù hợp và hash pinned. Refusal không tự tạo lượt đo/xác minh mới. |
| Giữ reason theo vòng đời monitor | Đạt: bật/tắt matching không đổi clock/generation; preview giữ trạng thái riêng; Solo trả `solo`; trở về Normal khôi phục `range` của primary. |
| Không để dữ liệu cũ ghi đè | Đạt: Pair mới bắt đầu `pending/unmeasured`, callback của Pair cũ hoặc request đã hủy bị bỏ qua; kết quả muộn không xóa `range` hợp lệ mới. Guard identity loại descriptor của nguồn đã đổi. |
| Giữ nguyên bảo vệ R1/R2 và giới hạn thay đổi | Đạt các ca hash/identity, deadline/hủy session, preview/legacy/selection và FIFO role. Không đổi worker, controller/view, câu chữ, IPC/schema, DSP/export, dependency hoặc giới hạn 12 dB. |

Đã lần theo các nơi đọc `measurement`, `cachedMeasurement`, `loudnessReason` và `matchingGains`: việc giữ result lỗi không mở đường áp dụng gain, khởi động retry nền hoặc thay đổi dữ liệu persist. Controller tiếp tục lấy getter player tại dòng 364; UI dùng mapping hiện có tại `StudioUIState.swift:408`.

## 2. Kiểm chứng độc lập

| Nhóm | Kết quả mới |
|---|---|
| Bộ hồi quy bắt buộc | **22 hàm test Swift đạt**: 1 XCTest + 21 Swift Testing; có hàm chạy nhiều bộ tham số. Bao gồm cả ba test mới đúng tên trong kế hoạch. |
| Worker Python | **24 ca đạt**: đo Pair, refusal, hash thay đổi, thay file giữa lần đọc, deadline và validation. |
| Probe bổ sung của review | **1/1 đạt**: đo thật để nhận `range`, sau đó phát PCM CoreAudio offline ở B và bật → tắt → bật matching. Peak cả ba lượt là **[0,1; 0,1; 0,1]**, đúng mức gốc; player giữ `range/unavailable`, gain 0 và không phát sinh measurement mới. Hash A/B không đổi. |
| Dữ liệu QA còn lưu | **6 tệp SQLite fixture** có `integrity_check=ok`, `foreign_key_check` rỗng; gồm các backup fixture, không phải sáu dự án độc lập. |

Log mới: [Swift regression](evidence/ab-range-reason-review-2026-12-18/swift-regression.log), [Python](evidence/ab-range-reason-review-2026-12-18/python-regression.log), [PCM probe](evidence/ab-range-reason-review-2026-12-18/pcm-probe.log), [source probe tái chạy](evidence/ab-range-reason-review-2026-12-18/RangeReasonPCMReviewProbe.swift), [DB checks](evidence/ab-range-reason-review-2026-12-18/database-checks.json).

Probe chỉ được thêm vào test target của bản QA tạm; đã gỡ sau khi lưu bằng chứng. Không sửa production để kiểm chứng và không dùng log nghiệm thu cũ làm kết quả review mới.

## 3. Chức năng liên quan và liên kết dữ liệu

- **Âm lượng:** test attenuation thực vẫn đạt với sai số PCM **0,00001**; probe mới xác nhận refusal phát unity bằng PCM, không chỉ kiểm getter gain.
- **Preview/Solo/clock:** test so preview A/B với vùng full có `maxPCMDelta=0`; khôi phục normal và legacy, pause/resume, seek/selection đều đạt.
- **R1:** FIFO role vẫn dừng ở revision 1, chưa khóa role và 0 lệnh xử lý sau conflict; thao tác xác nhận mới tiếp tục một lần, giữ thay đổi gain của writer khác.
- **Archive và output:** `verifiedLegacyVersionAndPreviewMeasureWithoutDatabaseMutation` giữ nguyên archive/hash. `linkedEditsPreviewAndExport` đạt các kiểm tra snapshot, effect/automation, khôi phục version và xuất MP3. Riêng thao tác monitor sau render/export giữ nguyên archive và hash source/mix/master/export; log có `MONITOR_IMMUTABILITY_OK`, revision 15. MP3 fixture có **66.285 byte**.

Không phát hiện hồi quy trong những luồng này; kết luận không bao gồm các chức năng ngoài nhóm kiểm đã nêu.

## 4. Coverage, thay đổi hành vi và giới hạn

- **Coverage review production:** `total_files=1`, `reviewed_files=1`, `skipped_files=0`, `coverage_rate=100%` trên **một tệp production được chọn**. Đã đọc đầy đủ diff HEAD làm ngữ cảnh và đối chiếu delta mới với baseline trước sửa. [Checklist và exclusions](evidence/ab-range-reason-review-2026-12-18/file-coverage.json), [delta production đã review](evidence/ab-range-reason-review-2026-12-18/reviewed-production.diff).
- Snapshot inventory đầu lượt có **388 tệp thay đổi, 260 reviewable**. Scoped preview loại **387** tệp, trong đó 259 reviewable thuộc các thay đổi khác. Coverage của phạm vi này so với toàn inventory reviewable là **1/260 ≈ 0,38%**; không phải review toàn checkout.
- Tệp test thuộc delta bị OCR loại với lý do **`default_path`**, không được tính vào coverage production. Ba test mới và các test liên quan vẫn được đọc làm ngữ cảnh kiểm chứng và thực thi. [Full preview](evidence/ab-range-reason-review-2026-12-18/preview-full.json), [scoped preview](evidence/ab-range-reason-review-2026-12-18/preview-scoped.json), [rules](evidence/ab-range-reason-review-2026-12-18/rules.json).
- **Thay đổi hành vi có chủ ý:** trước sửa, cặp đã đo nhưng lệch vượt giới hạn bị báo “chưa đủ dữ liệu”; nay báo đúng “Chênh lệch quá lớn để cân độ to an toàn.” và bản tiếng Anh tương ứng. Gain, trạng thái refusal và điều kiện phát không đổi. Vị trí quyết định là `AudioPlayerService.swift:272–273`.
- **Bảo toàn:** toàn bộ **810 tệp có sẵn** lúc bắt đầu review không đổi; hai tệp source/test của đợt sửa vẫn khớp manifest. **221 tệp** source/test/package liên quan khớp QA. Chỉ thêm báo cáo/evidence trong workspace. [Manifest và parity](evidence/ab-range-reason-review-2026-12-18/source-preservation.json), [comments theo schema OCR: rỗng](evidence/ab-range-reason-review-2026-12-18/comments.json).

[Lệnh, môi trường, cwd và exit code](evidence/ab-range-reason-review-2026-12-18/commands-and-results.json).

**Giới hạn:** không chạy smoke GUI hoặc nghe trên thiết bị thật, đúng phạm vi đã chốt; nhãn kiểm qua UI state, âm thanh qua CoreAudio offline. Không có kiểm tra bắt buộc bị bỏ qua. Không khẳng định toàn bộ ứng dụng không còn lỗi; riêng bản sửa `reason=range` có đủ bằng chứng nghiệm thu trong phạm vi kế hoạch.
