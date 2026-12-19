# Review sau sửa R1 — ngưỡng bypass noise/breath

**Không phát hiện lỗi mới cần sửa trong phạm vi R1. Bản sửa đáp ứng kế hoạch đã duyệt trong các ca đã kiểm chứng.** Lỗi sai đơn vị và lệch lane hằng sát ngưỡng đã được khắc phục; không phát hiện hồi quy trong các luồng liên quan đã chạy. Lượt này chỉ review và lưu evidence, không sửa thêm code sản phẩm.

Review theo skill **Open Code Review — delegation**, workspace mode, HEAD `df350f6455a731b41e4f4770eb135464eef04b0e`. OCR chọn tệp/quy tắc, host đọc mã và kiểm chứng. So với baseline trước R1 để phân biệt bản vá mới với các sửa hợp lệ chưa commit từ các lượt trước.

## 1. Findings

| Mức độ | Số lỗi mới được xác nhận |
|---|---:|
| Critical / High | 0 |
| Medium | 0 |
| Low có giá trị cần báo | 0 |

[Findings JSON](evidence/r1-bypass-review/20261218/findings.json) là danh sách rỗng. Không diễn giải kết quả này thành bảo đảm toàn bộ ứng dụng không còn lỗi; phạm vi mã, ca chạy và giới hạn nằm ở dưới.

## 2. Đối chiếu từng yêu cầu kế hoạch

| Yêu cầu | Kết luận và căn cứ |
|---|---|
| Khôi phục guard phần trăm | Đạt. `AudioEngine/dsp.py:746,875` dùng đúng phép chia100 trước so với1e−3; guard reduction dB giữ nguyên. Mức0,05 trả PCM nguyên trạng và không báo thiếu noise profile giả. |
| Không chặn automation động | Đạt. Điều kiện không có control tương ứng vẫn được giữ; ca scalar0/lane tăng và lane khác được chạy lại trong nhóm R1. |
| Scalar/lane hằng tương đương | Đạt. `graph.py:503–507` vẫn gọi validation, sau đó chỉ giữ giá trị gốc cho hai key liên quan. 648 tổ hợp bổ sung cho sai khác scalar/hằng bằng0; invalid points/bounds/smoothing/interpolation vẫn bị từ chối. |
| Không tái phát F1–F4 | Đạt các ca hiện có chạy lại trong bộ144 Python: pitch có automation, vùng/consent, preview/crop, offset và downmix. Không đổi lại detector/STFT hoặc cơ chế xử lý liên tục. |
| Đồng bộ DSP revision4 | Đạt. Python checker, Swift checker, build generator và metadata runtime cùng4; không còn hardcode current revision3 ở nguồn runtime liên quan. Native binary/library vẫn đúng hash. |
| Giữ policy job cũ | Đạt các ca chạy lại. Matrix10 state, legacy missing/revision2/revision3, Resume/Retry/queue.resume, shutdown/recovery và chặn job/request/result sai stamp có log đạt. Đường coordinator vẫn chặn trước worker/publish theo cơ chế cũ. |
| Giữ dữ liệu liên kết | Đạt trên fixture QA. Ca IPC → snapshot/preset → reopen giữ giá trị phân số, ID/target, points/locks, region và nguồn. Snapshot dependency, A/B và publication/source protection cũng đạt. |
| Giới hạn scope/smoke | Đạt. Năm tệp mã sản phẩm thay đổi đúng R1; không thêm feature/schema/dependency. Lượt review không chạy thêm full smoke/GUI; kiểm tra lại hash bằng chứng của đúng một smoke lượt sửa và đọc lại runtime/DB/artifact hiện tại. |

Đối chiếu [kế hoạch đã duyệt](https://chatgpt.com/space/page_7c5d14db5030819199c6a44cf2c67717), [delta riêng mã sản phẩm R1](evidence/r1-bypass-review/20261218/production-r1-delta.diff) và các caller `resolve_parameters`, `apply_effect`, worker render, `ProcessingJobs.swift:88–103`, `RenderJobs.swift`.

## 3. Kiểm chứng chạy mới

| Kiểm tra | Kết quả mới |
|---|---|
| Python theo đúng bộ bắt buộc | **144 passed**, 28,83 giây; không failure/skip. [Log](evidence/r1-bypass-review/20261218/python-current.log) |
| Swift theo đúng filter đã chốt | **22 ca riêng biệt đạt = 11 XCTest + 11 Swift Testing**, không failure/skip. Có marker `R1_JOB_MATRIX_OK`, `R1_FRACTIONAL_LINKS_OK`, `R1_RESULT_MISMATCH_REJECTED`. [Log](evidence/r1-bypass-review/20261218/swift-current.log) |
| Oracle PCM trước hồi quy | **648 tổ hợp đạt**: 18 giá trị thường/sát ngưỡng, noise/breath, mono/stereo, 44,1/48/96kHz, manual/auto và các interpolation. MaxAbs scalar so bản DSP trước F1–F4 là **3,725290298461914e−9**, thấp hơn1e−6; scalar/hằng **0**. Recipe input không bị mutate. |
| Validation lane hằng | Cả4 trường hợp duplicate frame, sai bounds, smoothing không hợp lệ và interpolation không hỗ trợ đều bị từ chối. Không bỏ validation để giữ giá trị gốc. |
| Swift/Python thực thi từ bundle | Cả hai đọc revision4 từ bundle QA, Python executable/module đúng đường dẫn đóng gói. Lặp lại negative checks revision3/hash sai/backend thiếu đều bị từ chối đúng loại lỗi. |
| Bundle/DB/output hiện tại | **216/216 tệp runtime khớp nguồn**, chữ ký deep/strict exit0; binary chính khớp manifest. DB integrity=`ok`, không lỗi khóa ngoại; job/request-result provenance4, hai artifact mix/master, nguồn và file export khớp SHA256 đã lưu. |

Probe mới dùng **bản DSP trước hồi quy có SHA256 đã kiểm tra** làm oracle, không chỉ lặp lại công thức guard mới trong assertion. Giữ quy tắc làm tròn Float64 của biểu thức chia100; không thêm epsilon để ép kết quả.

[Probe kiểm chứng](evidence/r1-bypass-review/20261218/independent_review.py), [648 kết quả](evidence/r1-bypass-review/20261218/independent-current.json), [Swift bundle](evidence/r1-bypass-review/20261218/packaged-swift-current.log), [Swift negative](evidence/r1-bypass-review/20261218/packaged-swift-negative-current.json), [Python bundle](evidence/r1-bypass-review/20261218/packaged-python-current.json), [DB/artifact hiện tại](evidence/r1-bypass-review/20261218/package-db-current.json).

Lệnh/cwd/env/exit code nằm trong [execution.json](evidence/r1-bypass-review/20261218/execution.json). Không cộng648 phép so sánh probe vào số test runner166, không dùng ca bị deselect/runner chọn0 làm bằng chứng đạt.

## 4. Bằng chứng smoke được tái dùng và giới hạn

Đã kiểm tra **29/29 hash** của evidence lượt sửa, tất cả khớp. Smoke trước dùng harness liên kết module Swift sản phẩm mới và worker đóng gói thật; luồng preview → render → QC/export → reopen hoàn tất, QC10/10 gate PASS khoảng−14LUFS, preview bằng crop và graph đối chứng có maxAbs0.

Lượt này **không nhận đã chạy lại smoke đó**, không mở thêm GUI hoặc khởi động dữ liệu sản xuất. Đã đọc lại DB/file thực, xác nhận nguồn, completed export, mix/master và runtime giữ đúng hash. [Đối chiếu evidence cũ](evidence/r1-bypass-review/20261218/prior-evidence-verification.json).

Test source bị OCR loại theo mặc định: đã thực thi các suite cần thiết nhưng **không source-review test trong lượt này**. Bằng chứng không thay thế kiểm tra trên mọi thiết bị/plugin hoặc toàn bộ điều hướng GUI. Nền tảng hiện tại là macOS27.3 arm64; bundle QA ký ad hoc, chưa phải DMG phát hành/notarized.

## 5. Thay đổi hành vi có chủ ý

Noise/breath tĩnh dưới ngưỡng trở lại bỏ qua như trước hồi quy; vì vậy cùng recipe0,05 không còn làm đổi PCM hoặc ép học noise profile. Lane hằng giữ độ chính xác scalar; lane biến thiên vẫn xử lý liên tục. Đây là mục tiêu của bản vá, không phải regression mới.

DSP revision **3→4** phân biệt lần xử lý mới. Job cũ chưa hoàn tất vẫn theo policy giữ việc cũ và thao tác Resume/Retry/queue.resume rõ ràng; không tự đổi thành4 chỉ vì reconcile. Version/output hoàn tất không bị tính lại. Căn cứ: `pitch_time.py:26`, `RuntimeLocator.swift:39`, `build_pitch_time.py:59`, `ProcessingJobs.swift:88–103` và các ca legacy/matrix vừa chạy.

## 6. Coverage OCR và bảo toàn workspace

| Chỉ số | Kết quả |
|---|---:|
| `total_files` — toàn bộ entry preview đầu lượt | 275 |
| `reviewed_files` | 5 |
| `skipped_files`, gồm OCR exclusions | 270 |
| `coverage_rate`, mẫu số toàn bộ275 entry | **1,8182%** |
| Trong137 reviewable: reviewed / skipped | 5 / 132 |
| OCR excluded | 138 |
| Coverage riêng mã sản phẩm mới R1 | **5/5 = 100%** |

Preview còn gom nhiều sửa cũ và QA/evidence của các lượt trước. Mỗi `(path,status)` đều có disposition/lý do: sửa cũ giữ nguyên hash ngoài R1; artifact ngoài patch mã; hoặc OCR exclusion. Không nhận đã review lại275 tệp/toàn ứng dụng. [Coverage từng tệp](evidence/r1-bypass-review/20261218/coverage.json), [preview](evidence/r1-bypass-review/20261218/preview.json), [rules](evidence/r1-bypass-review/20261218/rules.json).

Đã đọc toàn bộ plain HEAD diff của tệp tracked và toàn source của tệp added cho5 tệp R1, rồi đối chiếu delta với baseline trước R1. **1.114 tệp có sẵn lúc bắt đầu review không đổi trong lượt này**; **1.077 tệp ngoài phần vá R1 giữ nguyên hash so với baseline trước sửa**. [Scope/hash](evidence/r1-bypass-review/20261218/scope-verification.json).

Không cần đề xuất sửa code bổ sung từ kết quả lượt review này. [Tổng hợp có cấu trúc](evidence/r1-bypass-review/20261218/summary.json).
