# Review bản sửa R1/R2 — 18/12/2026

**Kết luận: hai lỗi gốc đã được khắc phục trong các ca kiểm; còn 1 hồi quy mức nhẹ ở thông báo lý do A/B không khả dụng.** Không phát hiện lỗi Critical/High/Medium trong phạm vi review. Chưa sửa thêm code.

Review bằng [Open Code Review — delegation mode](/Users/teakay/.codex/plugins/cache/open-code-review/open-code-review-codex/1.0.0/skills/open-code-review-delegate/SKILL.md), OCR CLI **1.14.10** chọn tệp/rule; host đọc và kiểm chứng. Không dùng native LLM pipeline của OCR. Đối chiếu bản sửa với các yêu cầu đã duyệt trong hội thoại, baseline/delta của đợt triển khai và hành vi thực thi; không dùng log pass cũ làm kết quả review mới.

## Cần sửa — P3/Low: mất lý do vượt giới hạn cân độ to

**Vị trí:** `AudioStudioUI/Sources/StudioBackend/Audio/AudioPlayerService.swift:272–273`, trong `finishLoudnessMeasurement`.

Khi cặp âm thanh đã đo được nhưng chênh lệch lớn hơn giới hạn giảm **12 dB**, bridge trả `reason="range"`. Code mới bỏ mọi result có `reason` bằng cách gán `comparison.measurement=nil`. Getter `loudnessReason` tại dòng 212 vì vậy trả `unmeasured`; controller chuyển giá trị này vào UI ở dòng 364. Nhánh cảnh báo range vẫn tồn tại trong `StudioUIState.swift:408` nhưng không nhận được lý do đúng.

| Bước kiểm | Mong đợi / baseline trước R1/R2 | Bản hiện tại |
|---|---|---|
| PCM A/B | Sine stereo 48 kHz, amplitude 0,001 / 0,1, thời lượng 1 giây | Cùng byte và cùng hash với baseline |
| Kết quả đo thật qua Python/bridge | `reason=range` | `reason=range` — đúng |
| Player giữ lý do | `range` | **`unmeasured`** |
| UI tiếng Việt | “Chênh lệch quá lớn để cân độ to an toàn.” | **“Chưa đủ dữ liệu để cân độ to hai bản.”** |
| UI tiếng Anh | “The loudness difference exceeds the safe matching range.” | **“Loudness matching is unavailable for this pair.”** |
| Gain và byte âm thanh | Unavailable, A/B gain 0 dB, không sửa nguồn | Đúng — không có lỗi gain hay sửa byte từ phát hiện này |

Đã chạy một probe native mới qua **worker đo thật → bridge → player → computed label UI**, không fake `reason`. Bản hiện tại thất bại **3 assertion thuộc cùng 1 nguyên nhân**, không phải 3 lỗi. Cùng probe chạy trên baseline trước R1/R2 đạt. Baseline chỉ được khôi phục trong bản QA tạm bằng cách đảo hai patch triển khai; kiểm hash trước/sau xác nhận đúng baseline, sau đó khôi phục QA về source hiện tại. Workspace thật không bị đảo patch.

Bằng chứng: [probe hiện tại](evidence/ab-role-residual-review-2026-12-18/probes.log), [đối chứng baseline](evidence/ab-role-residual-review-2026-12-18/baseline-control.log), [PCM hai phía giống byte/hash](evidence/ab-role-residual-review-2026-12-18/range-fixture-comparison.json), [source probe](evidence/ab-role-residual-review-2026-12-18/R1R2ReviewRangeProbe.swift), [comment theo schema OCR](evidence/ab-role-residual-review-2026-12-18/comments.json).

**Hướng sửa trong phạm vi:** giữ failure reason độc lập với cache gain, hoặc giữ descriptor lỗi nhưng tuyệt đối không dùng như measurement `ready`. Chỉ cần một ca tích hợp kiểm `range` đi hết đến UI; không thay giới hạn 12 dB, không đo lại, không thay DSP/export hoặc thêm tính năng.

## Không cần sửa thêm ở các phần đã kiểm

| Yêu cầu / luồng | Kết quả và bằng chứng mới |
|---|---|
| R1: xác nhận cũ trong FIFO sau CAS conflict | Đạt: revision dừng ở **1**, role chưa khóa, **0** lệnh xử lý; xác nhận mới tăng revision **2**, xử lý đúng một lần, giữ gain −2 dB của writer khác. |
| R1: refresh thất bại trước/sau commit | Đạt các test giữ nháp, Reload chỉ đọc trước commit rồi cần xác nhận mới; retry sau commit không ghi lại role. Probe FIFO bổ sung sau commit: hai xác nhận cũ giữ revision **1**, role đã khóa, **0** lệnh xử lý trong lúc inspect lỗi; Reload mới chỉ đọc và resume **1** lần, revision vẫn **1**. Lệnh xử lý được spy chặn, không coi là đã chạy render/job thật. |
| R2: đổi file rồi Play/resume | Đạt: phát unity ngay; nội dung đổi nhưng giữ inode/kích thước/mtime vẫn bị hash pinned từ chối. Peak PCM trong lúc xác minh là **0,2**; đổi nội dung cho unavailable và gain 0, không tự nhận hash mới làm baseline. |
| R2: vòng đời và tài nguyên | Đạt các ca hết hạn, callback muộn, hủy, pause, toggle, seek, quay lại Solo/preview. Hash-only không gọi decoder/meter; giới hạn đọc 1 MiB; watchdog gồm hello/khởi động, hủy session riêng. Worker khác vẫn giao tiếp được. Không có vòng retry nền sau lỗi tạm. |
| Dữ liệu và các chức năng liên quan | Đạt nhóm kiểm preview/clock/loop/selection/legacy/stem/meter; role locked/neutral/cancel, đổi intent/project, phân tích lại và snapshot. Luồng linked edit → preview → render → MP3 export đạt; byte nguồn/mix/master/export và liên kết routing/effect/automation được kiểm trong test. |

Log: [Swift hồi quy](evidence/ab-role-residual-review-2026-12-18/swift-regression.log), [Python](evidence/ab-role-residual-review-2026-12-18/python-regression.log), [probe FIFO sau commit](evidence/ab-role-residual-review-2026-12-18/R1R2ReviewRoleFIFOProbe.swift), [DB](evidence/ab-role-residual-review-2026-12-18/database-checks.json).

## Tổng kết kiểm chứng

- **58 bài Swift đạt:** 27 XCTest + 31 Swift Testing; một số bài có nhiều bộ tham số. Đây là lượt chạy mới của review trên source hiện tại.
- **24 ca Python đạt:** đo Pair và hash-only verification, gồm hash đổi, file đổi giữa lần đọc, deadline, dữ liệu đầu vào và launch token.
- **2 probe mới:** FIFO sau commit đạt; probe mất `range` thất bại đúng nhánh lỗi. **1 probe đối chứng baseline đạt** với byte PCM giống hệt.
- **84 tệp SQLite QA** của regression/probe có `integrity_check=ok`, `foreign_key_check` rỗng. Số này gồm các backup fixture, không phải 84 dự án độc lập. Test luồng liên kết xuất được MP3 **66.285 byte**, revision **15**; có xác nhận `MONITOR_IMMUTABILITY_OK` trong log.

[Lệnh, môi trường, cwd và exit code](evidence/ab-role-residual-review-2026-12-18/commands-and-results.json).

## Coverage và thay đổi hành vi có chủ ý

- **Scoped production review:** `total_files=7`, `reviewed_files=7`, `skipped_files=0`, `coverage_rate=100%` tính trên 7 tệp reviewable được chọn cho R1/R2. [Checklist đầy đủ và lý do loại trừ](evidence/ab-role-residual-review-2026-12-18/file-coverage.json).
- Inventory workspace có **358** tệp thay đổi, **240** reviewable. Scoped preview loại tổng cộng **351** tệp; 233 reviewable ngoài đợt R1/R2 không thuộc kết luận này. Phạm vi 7/240 tương ứng **2,92%** toàn inventory reviewable, không phải review toàn checkout.
- **6 tệp test** của delta bị OCR loại bởi `default_path`, không tính vào coverage review production. Các test liên quan vẫn được chạy và dùng làm bằng chứng. [Preview toàn inventory](evidence/ab-role-residual-review-2026-12-18/preview-full.json), [scoped preview](evidence/ab-role-residual-review-2026-12-18/preview-scoped.json), [rules](evidence/ab-role-residual-review-2026-12-18/rules.json).
- Hành vi đúng theo phương án duyệt: sau conflict, xác nhận đã xếp hàng không còn tự lưu/resume; người dùng cần thao tác xác nhận mới. Khi Play cần xác minh lại cặp A/B, ứng dụng tạm phát ở mức gốc rồi mới khôi phục matching nếu hợp lệ. Có thêm bước hash bất đồng bộ nhưng không chặn phát và không đo LUFS lại. Vị trí: controller 508–514 và player 214–239, 537–542.
- Đối chiếu hash bảo đảm **13 tệp source/test** của đợt triển khai không đổi trong review, QA được trả về source hiện tại. Không sửa production/test trong workspace thật; chỉ thêm báo cáo và evidence. [Manifest và bảo toàn workspace](evidence/ab-role-residual-review-2026-12-18/source-preservation.json).

**Giới hạn:** không chạy GUI smoke hoặc nghe trên thiết bị thật trong lượt này; kiểm nhãn thông qua UI state và kiểm âm thanh bằng native CoreAudio offline. Không kết luận toàn bộ ứng dụng hết lỗi. Cần sửa P3 trên để giữ đúng phản hồi hiện có; chưa cần mở rộng phạm vi sang tính năng khác.
