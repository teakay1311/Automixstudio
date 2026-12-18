# Review A/B cùng độ to và xác nhận lead/beat — 2026-12-17

**Kết luận: còn 2 lỗi mức trung bình (P2), chưa thể nghiệm thu đầy đủ theo kế hoạch.** Không phát hiện lỗi Critical/High trong phạm vi đã kiểm. Chưa sửa production code.

Review dùng **Open Code Review — delegation mode**, OCR CLI 1.14.10 chọn tệp/rule, host đọc code và kiểm chứng. Không dùng native LLM pipeline của OCR. Phạm vi là delta A/B + role vừa triển khai, tách khỏi các bản sửa cũ đang cùng nằm trong checkout chưa commit.

## Cần sửa — R1: xác nhận đã xếp hàng có thể tự retry sau CAS conflict

- **Vị trí:** `AudioStudioUI/Sources/AudioStudioApp/StudioBackendController.swift:2208–2213`, cùng nhánh nhận context tại 502–506 và FIFO tại 208–216. UI gửi context nhưng không chốt revision/attempt tại thời điểm bấm: `CustomDialogsPartA.swift:80–82`.
- **Điều kiện:** hai lần xác nhận cùng vào FIFO trong lúc hàng đợi còn bận; project đã đổi revision so với lúc mở dialog. Không phải trường hợp click đôi thành công thông thường đã có test.
- **Nguyên nhân:** lần đầu bị CAS conflict rồi refresh/reload draft sang revision mới, nhưng giữ nguyên `liveRoleContext`. Sau `defer`, `liveRoleApplying=false`; lần xác nhận cũ thứ hai trong FIFO được chấp nhận và dùng revision mới mà người dùng chưa xem/xác nhận lại sau cảnh báo.
- **Ảnh hưởng:** lưu/khóa role và gửi `processing.start` ngoài yêu cầu “giữ nháp, cần xác nhận lại, không tự retry”. Draft và liên kết không bị hỏng trong probe, nhưng quyết định xử lý có thể tiếp tục sớm.

Tái hiện bằng FIFO production được `controller.start` cài đặt, chỉ dùng barrier DEBUG để giữ đuôi hàng đợi; không thay handler production. Tạo project revision 0 và mở dialog, writer QA khác tăng revision lên 1, xếp hai xác nhận cùng context trước khi thả barrier.

| Kết quả | Mong đợi sau conflict | Thực tế |
|---|---|---|
| Project revision | 1, chưa lưu role | **2** |
| Role lock | false | **true** |
| Dialog | Còn mở để xem lại | **Đã đóng** |
| Lệnh `processing.start` | 0 | **1** |

Lệnh xử lý được spy chặn ngay để không chạy render trong probe; DB probe có **0 job thực**, không được diễn giải là đã tạo một job. Đây là bằng chứng đã gửi lệnh tiếp tục; handler thật là đường enqueue hiện có.

**Đối chứng:** cùng setup nhưng chỉ có một xác nhận trong FIFO → revision 1, role chưa khóa, dialog còn mở, `processing.start=0`. Hướng sửa trong phạm vi: vô hiệu hóa attempt/các xác nhận cũ đang chờ sau conflict hoặc lỗi cần xem lại, vẫn giữ nháp hợp lệ; chỉ thao tác xác nhận mới được lưu/resume.

## Cần sửa — R2: Play dùng measurement cũ khi PCM đổi sau trạng thái ready

- **Vị trí:** `AudioStudioUI/Sources/StudioBackend/Audio/AudioPlayerService.swift:209–217`; gain cache được dùng tại 239–243. Guard identity chỉ nằm trong `beginLoudnessMeasurement`; `play` tại 495 trở đi không gọi guard đó. Controller `dispatchTransport` tại 475–484 cũng không thực hiện bước invalidation/sync này.
- **Điều kiện:** Pair đã được đo thành công, sau đó nội dung file trên đĩa thay đổi, rồi Play/resume trực tiếp mà không qua thao tác gọi lại `beginLoudnessMeasurement`. Không phải lỗi xuất hiện với mọi cặp bất biến.
- **Nguyên nhân:** trạng thái ready/gain được cache đúng theo Pair nhưng vòng đời phát chưa nối đầy đủ với guard đổi file.
- **Ảnh hưởng:** âm lượng nghe và nhãn “đã cân” không còn đúng PCM hiện tại; không đạt điều kiện đổi hash phải bỏ measurement cũ. Không chứng minh được hỏng source/export từ lỗi này; probe chủ động thay PCM của fixture để tái hiện.

Tạo native preview đã xác minh descriptor/hash: A amplitude 0,1, B amplitude 0,2. Đo thật qua bridge/BS.1770 nhận `gainB=-6.020599913279625 dB`. Sau đó đổi PCM B về amplitude 0,1, cập nhật mtime, xác nhận hash khác, rồi Play bằng CoreAudio offline.

| Kết quả | Mong đợi | Thực tế |
|---|---|---|
| Trạng thái | Unavailable sau đổi identity | **ready** |
| Gain B | Unity = 0 dB | **−6,0206 dB cũ** |
| Peak PCM phát được | 0,1 ở unity | **0,05** |

**Đối chứng:** gọi guard identity hiện có trước Play → unavailable, gain 0, peak thực 0,1. Không sửa production code để tạo đối chứng. Hướng sửa: nối invalidation vào lifecycle Play/resume/activate phù hợp, bỏ measurement/gain cũ và đồng bộ nhãn UI; giữ hash/đo nặng ngoài audio callback, không chặn khả năng phát hợp lệ khác.

## Bằng chứng mới của lượt review

| Nhóm | Kết quả |
|---|---|
| Bộ kiểm hiện có theo dependency | **52 bài Swift đạt**, có bài chạy nhiều bộ tham số. Preview/clock, meter, selection/legacy, role/locale, import/analysis/notice, stem resolver, linked edit → preview → render → MP3 export. |
| Worker đo Pair | **14 ca Python đạt**: hai hướng gain, bằng nhau, mono/stereo/rate, silence/short/gated/range/hash/layout/nonfinite, byte nguồn không đổi. |
| Probe độc lập bổ sung | **2 bài tái hiện lỗi thất bại đúng các invariant cần giữ**; tổng 5 assertion thất bại thuộc **2 nguyên nhân**, không phải 5 lỗi. |
| Ca đối chứng | **2/2 đạt**: bỏ click thứ hai khỏi FIFO và gọi guard identity sẵn có trước Play. |
| DB probe và control | `integrity_check=ok`, `foreign_key_check` rỗng; track vẫn trỏ đúng asset/bus; gain −2 của writer khác được giữ. |

Log chính: [Swift regression](evidence/ab-role-review-2026-12-17/swift-regression.log), [Python](evidence/ab-role-review-2026-12-17/python-regression.log), [hai probe tái hiện](evidence/ab-role-review-2026-12-17/probes-rendered.log), [đối chứng](evidence/ab-role-review-2026-12-17/controls-rendered.log), [DB](evidence/ab-role-review-2026-12-17/probe-db-checks.json).

[Source probe tái chạy](evidence/ab-role-review-2026-12-17/ABRoleReviewProbes.swift) chỉ được đưa vào test target của bản sao `/tmp` trong lúc kiểm chứng. Đã gỡ khỏi target QA sau khi lưu bằng chứng. Cờ `REVIEW_CONTROL=1` chỉ điều khiển ca đối chứng trong probe. Lệnh, cwd, env, QA root, exit code nằm tại [commands.json](evidence/ab-role-review-2026-12-17/commands.json).

## Đối chiếu kế hoạch và tính năng liên quan

| Yêu cầu | Đánh giá |
|---|---|
| Đo đúng PCM, attenuation-only ≤12 dB, unavailable/unity khi không đo được; không dùng LUFS master đơn lẻ | Đạt các ca đã kiểm. Không cần đổi DSP/output/schema để sửa hai lỗi còn lại. |
| Pair riêng cho full/preview, Solo unity, toggle/seek/loop, callback muộn và đổi nguồn | Các ca hiện có đạt; **chưa đầy đủ invalidation khi file đổi rồi Play — R2**. |
| Role từ track thật, giữ role khóa/duet, neutral/cancel, gate đúng task/project, phân tích lại và snapshot mới | Đạt các ca đã kiểm. |
| Typed batch/CAS atomic, giữ nháp hợp lệ, commit rồi refresh lỗi chỉ retry đọc; xác nhận mới sau conflict | Atomic/draft/read retry đạt; **click đã xếp hàng vẫn có thể retry và resume — R1**. |
| Liên kết asset→track→bus/effect/automation, snapshot/version cũ và export | Không phát hiện hồi quy trong nhóm đã chạy; kiểm byte nguồn/output và archive không đổi do matching. Hai lỗi trên vẫn ảnh hưởng trực tiếp quyết định Mix và tính đúng của monitor. |

Các thay đổi có chủ ý cần giữ: trước đây UI suy gain từ mốc −14 LUFS chung và chỉ áp lên B; nay đo hai bản, chỉ giảm phía to, có thể chưa khả dụng. Beat+vocal chưa xác nhận role nay dừng trước Mix mới để hỏi; Master/Restore/Separate và multitrack không có gate mới. Native matching được ưu tiên hơn payload số legacy khi native mode đang hoạt động, theo phương án đã duyệt.

## Coverage và giới hạn

- **Scoped OCR: `total_files=14`, `reviewed_files=14`, `skipped_files=0`, `coverage_rate=100%`** — chỉ tính tệp production của đợt A/B + role.
- Full inventory có 331 tệp thay đổi, 223 reviewable; 209 reviewable ngoài đợt này được chuyển sang loại trừ bằng scoped preview. Coverage so với toàn inventory reviewable là 14/223 = 6,28%; không tuyên bố đã review toàn bộ checkout.
- 6 tệp test trong scope bị OCR loại bởi `default_path`; không tính vào coverage review tĩnh. Các test liên quan vẫn được thực thi. [Checklist và lý do loại trừ](evidence/ab-role-review-2026-12-17/file-coverage.json), [preview](evidence/ab-role-review-2026-12-17/preview-scoped.json), [rules](evidence/ab-role-review-2026-12-17/rules.json), [findings theo schema OCR](evidence/ab-role-review-2026-12-17/comments.json).
- Toàn bộ 20 tệp source/test trong manifest triển khai vẫn đúng hash và khớp QA; không sửa chúng trong lượt review này. Chỉ thêm báo cáo/bằng chứng. Không chạy thêm GUI smoke hàng loạt; dùng kiểm tra native offline/controller/DB cô lập.
- Page kế hoạch gốc hiện trả `page_read_forbidden` với kết nối Pages của lượt này. Đối chiếu dựa trên các yêu cầu/phương án đã duyệt trong hội thoại, baseline/delta và tài liệu triển khai đã lưu; không xem báo cáo pass cũ là bằng chứng review mới. Không kiểm toàn bộ ứng dụng hoặc thiết bị/nhạc thật khác.

Nên sửa riêng R1/R2 trong một đợt được duyệt, giữ các chỉnh sửa hợp lệ hiện tại; chưa cần mở rộng tính năng. Không commit, phát hành hoặc sửa code trong lượt review này.
