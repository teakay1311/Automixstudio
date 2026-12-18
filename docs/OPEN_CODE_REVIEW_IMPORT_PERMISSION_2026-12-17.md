# Review bản sửa thông báo import permission — 17/12/2026

**Kết luận: bản vá đúng và đủ trong phạm vi kế hoạch đã duyệt; chưa phát hiện lỗi cần sửa hoặc hồi quy trong các luồng đã kiểm.** Không có finding Critical/High/Medium/Low có bằng chứng để báo. Review chỉ đánh giá đợt sửa `asset.permissionRequired`, không gộp các lỗi hoặc thay đổi cũ của toàn bộ checkout.

Thực hiện bằng [Open Code Review — delegation](https://github.com/alibaba/open-code-review), CLI v1.14.10: OCR chọn tệp và trả rule Swift; host đọc diff, truy caller và kiểm runtime. Không chạy pipeline LLM riêng của OCR hoặc agent review độc lập. Các ca kiểm độc lập bên dưới do host viết riêng trong QA để bổ sung bằng chứng, không phải một lượt đánh giá từ agent khác.

## Đối chiếu kế hoạch

| Yêu cầu đã duyệt | Kết luận và bằng chứng mới |
|---|---|
| Sửa đúng một key bằng hai mapping VI/EN; giữ câu chữ đã duyệt | Đúng. `StudioLocalization.swift:467,562` chứa hai câu đã duyệt. Loại đúng hai dòng này khỏi tệp hiện tại thu được hash production trước triển khai; mọi byte khác được giữ |
| Chỉ một tệp production và một tệp test hiện có; không thêm tính năng | Đúng. Đối chiếu manifest trước triển khai: chỉ StudioLocalization.swift và NoticeAndAnalysisTests.swift thay đổi. Không đổi Controller, localizeError, backend/IPC/schema/quyền/FIFO/CAS/owner hoặc các bản sửa khác |
| Import lỗi toàn bộ giữ dữ liệu; partial import giữ phần thành công và liên kết | Đạt ca backend thật nguồn mất ở VI/EN; partial/control hiện có đạt khi chạy lại. Graph/revision, asset/track/bus được kiểm trong test và đọc DB sau chạy |
| Kiểm caller reference dùng chung key và đổi ngôn ngữ | Đạt cả test có sẵn và probe mới gọi UI command reference.apply thật qua Controller → native intent → Bridge. Dialog/nháp được giữ; intent/reference/effect/revision không đổi; thông báo theo VI→EN→VI |
| Regression gọn, QA riêng, có bằng chứng và hoàn tác | Đạt. Một lượt mới chạy 28 regression + 3 method độc lập, tổng 31/31; QA root riêng. Có scope/hash/parity/log/DB và patch triển khai đã lưu; không thực thi hoàn tác |

Không còn lỗi trong kế hoạch này được chứng minh là chưa xử lý. Kết luận không mở rộng thành xác nhận mọi finding Antigravity của các đợt trước hoặc mọi chức năng toàn ứng dụng đã được kiểm lại.

## Thay đổi hành vi có chủ đích

Trước sửa, import nguồn không đọc được tạo tổng hợp kiểu `Đã nhập 0 tệp. Lỗi: removed-before-import.wav: asset.permissionRequired`. Sau sửa, raw key được thay bằng **“Không thể đọc tệp âm thanh. Hãy kiểm tra tệp còn tồn tại và quyền truy cập.”**; EN dùng **“Could not read the audio file. Check that it still exists and that access is allowed.”**

Controller đã dịch error fragment tại `StudioBackendController.swift:2727–2728`; không cần thay Controller. `prepareAudioAsset` tại `AudioEngineBridge.swift:433` phát cùng key khi token không resolve được hoặc tệp không đọc được. Caller import tại :456 và reference tại :722 đều dùng key này, nên bản dịch chung bao phủ đúng hai đường đi. Reference lỗi trước transaction tại :724; bản vá không thêm thao tác ghi dữ liệu.

Số lượng, basename, thứ tự lỗi, error flag, persistence và owner của tổng hợp import giữ hành vi hiện tại. Tổng hợp import vẫn có ngôn ngữ tại lúc tạo; chỉ thông báo key đơn tự đổi theo ngôn ngữ hiện tại. Không xem việc tổng hợp cũ không tự dịch lại là lỗi hoặc thêm tính năng cho hành vi này.

## Kiểm chứng runtime mới trong review

Không dùng kết quả 28/28 hay 39 DB của lượt triển khai làm kết quả của lượt review này. Đã chạy lại từ mã QA khớp workspace và bổ sung fixture riêng chỉ trong QA.

| Bộ kiểm chạy mới | Method đạt |
|---|---:|
| NoticeAndAnalysisTests | 11/11 |
| RenderAndLocaleTests | 10/10 |
| PostReviewPresentationTests | 7/7 |
| ImportPermissionIndependentReviewTests, chỉ thêm tạm trong QA | 3/3 |
| Tổng | **31/31; 0 failure; exit 0** |

Các biến thể ngôn ngữ trong vòng lặp không được cộng thành method riêng. Ba probe độc lập bao gồm:

1. **Dialog reference thật:** gọi `reference.apply` với tệp QA không tồn tại, strength 72 và preserveDynamics=false. UI hiển thị chính xác VI/EN, giữ dialog/path nháp và giải phóng liveIntentApplying. Project archive trước/sau giống nhau; referenceId, effect đã có, strength đã lưu 50 và revision 1 được giữ. Đổi VI→EN→VI trên cùng thông báo đạt.
2. **Token không resolve:** gọi asset.import và dispatchIntentFromNative với token không tồn tại. Backend vẫn trả đúng asset.permissionRequired; import count=0/revision=1 và trạng thái file failed; showError dịch đúng VI/EN, key lạ vẫn fallback như cũ; archive không đổi.
3. **Thứ tự và owner khi import nhiều tệp lỗi:** backend thật xử lý hai nguồn mất, gồm basename tiếng Việt. Tổng hợp đúng toàn bộ chuỗi và thứ tự; error notice không tự hết hạn. Giữ lượt import trong hàng đợi, tạo thông báo mới rồi thả hàng đợi: thông báo mới và owner được giữ; graph/revision/selection/màn hình mixer không đổi.

Regression hiện có kiểm lại import thành công một phần, đối chứng asset.import.failed, analysis, các local action/picker, FIFO/owner, locale và export presentation/return route. Partial import dùng response lỗi được kiểm soát, với phần metadata thành công ghi qua DB/CAS thật; không coi đây là kiểm chứng giải mã âm thanh hoặc DSP.

## Dữ liệu và tính toàn vẹn

Đọc lại **33 DB chính** được tạo trong lượt review mới: 28 fixture của regression và 5 fixture từ 3 method độc lập. Không tính backup studio.v1.bak.sqlite. Tất cả integrity_check=ok, foreign_key_check rỗng, không có liên kết track–asset–bus thiếu/sai project hoặc referenceId trỏ tới asset thiếu/sai project.

Các ca lỗi toàn bộ/reference còn so sánh toàn bộ project archive trước/sau ngay trong runtime; archive bao gồm graph và metadata lịch sử thuộc project. Không yêu cầu SQLite bất biến toàn byte vì settings/bookmark/request dedup được phép ghi theo cơ chế hiện có. Fixture không có audio/history thật ngoài QA; không suy diễn việc đọc các bảng trống thành kiểm chứng render/version thực tế.

QA khớp **170 tệp Swift source/test và Package.swift** với workspace trước chạy và sau gỡ fixture độc lập. **711 tệp baseline workspace giữ nguyên hash trong review**; chỉ thêm báo cáo/evidence mới. Toàn bộ 23 hash evidence của đợt triển khai cũng được xác minh. Tệp diff tạm 279 dòng đã đọc hết hai phần, lưu hash/receipt rồi xóa. Fixture độc lập đã được lưu bản sao bằng chứng và gỡ khỏi QA target; không sửa code/test trong workspace.

## Coverage và các mục bị loại

Preview workspace có **282 mục thay đổi tích lũy = 196 reviewable + 86 bị OCR loại**. Trong 86 mục: 27 default_path, 56 unsupported_ext, 3 binary. Checklist đủ mọi cặp path/status trong tập reviewable: **total_files=196, reviewed_files=1, skipped_files=195, coverage_rate=0,51%**. Mỗi mục skipped có lý do nằm ngoài bản vá permission vừa triển khai; không âm thầm bỏ qua.

Preview thu hẹp theo đúng bản vá production: **total_files=1, reviewed_files=1, skipped_files=0, coverage_rate=100%**; 281 mục khác gồm 195 mục ngoài phạm vi và 86 mục bị bộ lọc loại. Đã đọc đủ 279 dòng HEAD diff của StudioLocalization.swift với rule Swift nhóm 1, rồi đối chiếu baseline để phân biệt hai dòng mới với các sửa cũ trong cùng tệp. Chỉ các caller/contract cần thiết được đọc làm ngữ cảnh, không tính thành tệp OCR đã review.

NoticeAndAnalysisTests.swift bị OCR loại default_path. Không tính tệp này vào static-review coverage hoặc bỏ qua bộ lọc để đọc lại source test; đã thực thi test và thêm probe runtime riêng trong QA. Coverage 100% ở đây thuộc một tệp production của bản vá, không phải toàn bộ checkout hoặc toàn ứng dụng.

## Bằng chứng và giới hạn

| Tài liệu | Nội dung |
|---|---|
| [swift-review.log](evidence/import-permission-review-2026-12-17/swift-review.log) | Log mới 31 method, actual VI/EN, archive/owner checks |
| [swift-command.json](evidence/import-permission-review-2026-12-17/swift-command.json) | Args/cwd/QA root/module cache dùng thực tế |
| [ImportPermissionIndependentReviewTests.swift](evidence/import-permission-review-2026-12-17/ImportPermissionIndependentReviewTests.swift) | Fixture/probe độc lập có thể chạy lại trên QA khớp source |
| [database-evidence.json](evidence/import-permission-review-2026-12-17/database-evidence.json) | 33 DB: integrity/FK/revision/asset/effect/liên kết |
| [summary.json](evidence/import-permission-review-2026-12-17/summary.json) | Findings rỗng, số liệu coverage/runtime/hash và giới hạn |

Thư mục evidence còn có preview đầy đủ/scoped, rule, checklist với lý do skip, comments.json đúng cấu trúc (mảng rỗng), baseline, scope verification, diff read receipt và QA parity trước/sau cleanup. `git --no-pager diff --check` đạt.

Không chạy GUI smoke, NSOpenPanel hoặc hộp thoại quyền macOS thật, worker/decoder/DSP, render/export audio, model download hay toàn bộ suite. Save/Routing/native/model được giữ nguyên source/hash; không tuyên bố đã chạy lại runtime toàn bộ các tính năng đó. Các kết quả xác nhận luồng trình bày/controller/backend lỗi đầu vào và dữ liệu QA liên quan. Không tự sửa thêm code, commit, push hoặc phát hành.
