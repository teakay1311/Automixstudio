# Review bản sửa F1–F3 — 17/12/2026

**Kết luận: chưa hoàn tất toàn bộ kế hoạch. Có 1 lỗi Medium còn sót trong F2 đã tái hiện.** Không ghi nhận Critical/High trong phạm vi này. F1 và F3 đạt các kiểm chứng liên quan đã chạy. Chưa sửa thêm mã nguồn ứng dụng.

Review sử dụng **Open Code Review — delegation**, CLI v1.14.10: OCR chọn file và rule, host đọc diff, truy vết caller và kiểm chứng. Không chạy pipeline LLM riêng của OCR hoặc sub-agent độc lập. Chỉ đánh giá đợt sửa F1–F3 theo manifest triển khai, không gộp lỗi các vòng cũ.

## Cần sửa — Medium: Save có thể phục hồi trạng thái render cũ trên Overview

Vị trí: `AudioStudioUI/Sources/AudioStudioApp/StudioBackendController.swift:596–599`.

**Tình huống đã kiểm chứng:** dự án A đang stale=true, người dùng Lưu trên Overview. Save thành công, revision tăng từ 0 lên 1. Trong lúc tải lại project, một render của revision 1 commit, đặt DB.currentVersionId=`fresh-version` và DB.renderStale=false mà không tăng revision. Sau hydrate, nhánh Save vẫn phục hồi `wasStale=true` đã chụp trước đó.

Điều kiện PID/token/revision đều đúng, selectedVersion vẫn nil, historical vẫn false và Overview không đổi route. Vì vậy, các guard mới chưa phân biệt “cùng revision nhưng đã có kết quả render mới”. `finishRenderJob` tại `Storage/RenderJobs.swift:251–253` thực sự cập nhật currentVersionId/renderStale theo CAS mà không tăng revision. Nhánh `queue.add` cũng không thuộc FIFO các mutation trong controller; revision không thể được dùng một mình như định danh của trạng thái render.

Fixture độc lập dùng **handleUICommand(project.save), backend Save, finishRenderJob và projectArchive thật**; chỉ handler inspect được điều khiển để đặt đúng thứ tự hoàn tất. Dữ liệu render là fixture DB, không chạy DSP hoặc GUI trong ca tái hiện này. Không thay thân phương thức production.

| Ca đối chứng | DB sau Save | UI sau Save | Kết quả |
|---|---|---|---|
| Overview, không có render xen vào | revision=1, stale=1 | stale=true | Đạt |
| Overview, render revision 1 commit trong refresh | revision=1, stale=0, currentVersionId=fresh-version | **stale=true** | **Thất bại 1 assertion** |
| Results, cùng tình huống render commit | revision=1, stale=0, currentVersionId=fresh-version | stale=false | Đạt |

Results không lỗi ở ca đối chứng vì `updateRenderStatus` cập nhật route.results theo trạng thái mới, khiến guard so sánh route của Save không còn đúng. Overview không có thay đổi route đó.

**Ảnh hưởng:** UI không nhất quán với dữ liệu bản render. Khi chuyển sang tab Results, `StudioUIState.selectProjectTab` tại dòng 1002 dùng cờ stale sai; `ResultsWorkspaceView:139–177` sẽ hiển thị cảnh báo kết quả cũ và nút “Xử lý lại” thay cho hành động xuất. Không có bằng chứng DB hoặc audio/version bị mất hay hỏng; DB của cả ba fixture đều integrity=ok và không có lỗi khóa ngoại.

**Hướng sửa đề xuất, chưa triển khai:** điều kiện giữ trạng thái trình bày cũ phải xét thêm nguồn/định danh bản render, chẳng hạn currentVersionId và trạng thái render đã lưu trước/sau refresh. Khi đã hydrate một kết quả render mới hợp lệ, giữ trạng thái mới. Vẫn cần giữ hành vi Save không vô hiệu hóa âm thanh chỉ vì tăng revision, fallback legacy và lựa chọn historical; không mở rộng tính năng.

Bằng chứng trực tiếp: [log ba ca đối chứng](evidence/f123-review-2026-12-17/same-revision-render-review.log), [fixture độc lập](evidence/f123-review-2026-12-17/RenderCommitSaveReviewTests.swift), [dữ liệu DB sau từng ca](evidence/f123-review-2026-12-17/same-revision-render-database.json).

## Đối chiếu kế hoạch

| Hạng mục | Kết luận hiện tại | Bằng chứng mới |
|---|---|---|
| F1 — phục hồi trước claim | Đạt trong phạm vi đã kiểm | 7 regression recovery đạt: durable/reopen, replay, rollback, eligibility, terminal/dedup, lease/cursor, conflict và retry lineage. Workflow public queue.add → render → WAV thật cũng đạt. |
| F2 — Save đúng ngữ cảnh | **Chưa đầy đủ** | 7 regression triển khai đạt, bao gồm A→B/A→B→A, await history, revision mới hơn và notice. Bộ độc lập phát hiện trường hợp render đổi mà revision/route Overview không đổi như trên. |
| F3 — test native Release thực sự chạy | Đạt trong phạm vi đã kiểm | Chạy runner hiện tại: negative sentinel exit 73 đúng marker và positive thực thi đủ 11 CHECK. Source provenance/link object guard có trong runner; không thay binary production. |

Hành vi sau crash của F1 đúng phương án đã duyệt: tạo failed initial attempt có thể retry, giữ version/spec đã đóng băng; startup không tự encode hoặc ghi file xuất. F3 nay có thể thất bại thật thay vì báo PASS khi assert bị tắt. Đây là thay đổi hành vi có chủ đích của bản vá.

## Kiểm chứng đã chạy lại

| Bộ kiểm tra | Kết quả mới |
|---|---|
| XCTest UI liên quan | 20/20 đạt: RoutingDraftRecovery, FollowupRoutingAndNotice, RenderAndLocale |
| XCTest backend liên quan | 41/41 đạt: AntigravityRemediation, ExportRecoveryCompletion, PlanPhase4And5 |
| XCTest controller của bản sửa | 7/7 SaveCompletion đạt |
| Workflow queue tự render/xuất WAV | 1/1 đạt, 6,691 giây; QC 10/10 PASS, initial export completed |
| Bộ độc lập cuối cho render/Save | **2/3 đạt, 1 ca thất bại ở 1 assertion**, tiến trình exit 1 |
| Native Release fixture | 11/11 phép kiểm tra thực thi đạt; sentinel phải trả exit 73 |

Như vậy bộ 69 test của bản triển khai vẫn đạt khi chạy lại, nhưng chưa bao phủ ca còn sót. Hai đối chứng ban đầu đều chạy trên Results và đạt; sau khi bổ sung Overview, bộ độc lập cuối tái hiện đúng khác biệt. Không cộng các lượt đối chứng lặp vào số 69 hoặc che ca thất bại bằng tổng pass.

Runtime chạy ngoài sandbox trên dữ liệu QA riêng, giữ ngưỡng bảo vệ dung lượng hiện có. Không chạy GUI smoke, Python toàn bộ, 150 snapshot, model download, plugin AU/VST thực hoặc installer/Release ứng dụng trong đợt review này. Native fixture dùng compile flags Release. Không thấy hồi quy bổ sung ngoài lỗi F2 trên các luồng đã kiểm; không kết luận mọi tính năng ngoài phạm vi đều không lỗi.

## Coverage OCR và phạm vi thực sự

Manifest mới có **7 tệp code/test**. Preview workspace ban đầu có **138 mục: 98 reviewable + 40 loại mặc định**. Vì checkout chứa nhiều vòng sửa chưa commit, 94 mục reviewable ngoài manifest mới được ghi skipped với lý do cụ thể.

Preview đã scoped có **4 reviewable**, đã đọc đủ diff/file mới và rule cho **4/4**, skipped=0, coverage=100% trên tập reviewable đã scoped. Tổng 138 mục vẫn gồm **134 excluded = 94 ngoài manifest + 40 mặc định**. Không tuyên bố đã review toàn bộ workspace.

Ba tệp trong manifest bị OCR loại `default_path`: `SaveCompletionTests.swift`, `ExportRecoveryCompletionTests.swift`, `identity_selection.cpp`. Chúng không được tính là static-review; đã chạy kiểm chứng hiện tại và bổ sung fixture độc lập. `run_identity_selection.py` nằm trong 4 tệp được static-review. Checklist ban đầu vẫn ghi đủ 98 cặp path/status: 4 reviewed, 94 skipped; coverage trên tập reviewable ban đầu là 4,08% do chủ động giới hạn đợt sửa.

Preview/rule/checklist nguyên bản, lý do loại và findings đúng cấu trúc OCR nằm trong [thư mục bằng chứng](evidence/f123-review-2026-12-17/): `preview.json`, `scoped-preview.json`, `rules.json`, `checklist.json`, `scoped-checklist.json`, `comments.json`, `summary.json`.

## Tính toàn vẹn và tái hiện

Trước chạy test, **125 source Swift/UI, 45 test Swift và 2 test native** trong bản QA khớp hash workspace. Sau review, **567 tệp baseline workspace không đổi hash**; cả 7 tệp trong manifest triển khai vẫn khớp hash đã bàn giao. Chỉ thêm báo cáo/bằng chứng review. Fixture độc lập nằm trong QA, đã lưu bằng chứng và tách khỏi source QA sau kiểm tra; không thêm vào test target của workspace.

Binary PluginWorker vẫn có SHA-256 `d3a9fcbb7772c3c40902fbeb1f97d860d3c6c464d4f837224b9ad199fb80d844`. Hai autoRange của cơ chế bảo vệ #10 vẫn null. Thư mục dữ liệu ứng dụng mặc định không tồn tại trước/sau; không commit/push hoặc sửa code tự động.

Lệnh và cwd thực tế: `swift-command.json`, `native-command.json`. Log đầy đủ: `swift-review.log`, `same-revision-render-review.log`, `native-review.log`. Bằng chứng hash và DB: `baseline-manifest.json`, `qa-source-parity.json`, `same-revision-render-database.json`, `integrity-summary.json`, `guard10.json`.

Để tái hiện, đưa bản sao fixture `RenderCommitSaveReviewTests.swift` vào target `AudioStudioAppTests` của **bản QA**, dùng đúng source đã kiểm và chạy `swift test --filter RenderCommitSaveReviewTests` với AUTOMIX_QA_ROOT riêng. Ca Overview phải thất bại với code hiện tại; hai đối chứng phải đạt. Không chạy fixture bằng cách sửa dữ liệu ứng dụng thật.
