# Review độc lập bản vá Antigravity follow-up — 17/12/2026

**Kết luận: chưa sửa đầy đủ theo kế hoạch. Có 3 vấn đề mức Medium đã kiểm chứng: 2 lỗi hành vi và 1 lỗi cổng kiểm tra native.** Không ghi nhận Critical/High trong phạm vi này. Chưa sửa thêm mã nguồn ứng dụng.

Review dùng **Open Code Review — delegation**, CLI v1.14.10 chọn file/rule; host phân tích, đối chiếu 15 nhóm NEW-1…NEW-10 và R-1…R-5 cùng các quyết định đã chốt. Kết quả này thay cho suy luận “test cũ đều pass thì đã hoàn tất”.

## Các vấn đề cần sửa

### F1 — Medium: mất yêu cầu auto-export nếu dừng sau commit render, trước claim

- Vị trí: [ProcessingJobs.swift:137](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/AudioStudioUI/Sources/StudioBackend/Core/ProcessingJobs.swift:137>) và [ExportPublication.swift:391](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/AudioStudioUI/Sources/StudioBackend/Core/ExportPublication.swift:391>).
- Tình huống: job đã lưu version, publication=committed, state=completed/partial, outputRequirements.enabled=true; process dừng trước khi claimQueuedAutoExport ghi outputExport. Có cả thao tác ghi journal giữa commit và claim nên đây là một khoảng gián đoạn thật.
- Nguyên nhân: startup recovery chỉ chọn job có outputExport.state=queued. Job chưa claim không có trường này; scheduler chỉ nhận queued/paused nên không quay lại job terminal. Không có hàng exports cho export.retry liên kết.
- Bằng chứng độc lập: tái dựng điểm gián đoạn bằng spec WAV hợp lệ và gọi recoverInterruptedExports. Kết quả `REVIEW_UNCLAIMED completed nil exports []`; **1 test thất bại ở 2 assertion**. Đối chứng chỉ khác việc đã claim thì phục hồi tạo được attempt failed; kiểm tra pure-read/SQLite integrity và FK cũng đạt.
- Ảnh hưởng: bản render/version vẫn còn; file xuất đã yêu cầu không được tạo và yêu cầu không được ghi nhận để thử lại. Không kết luận mất file render.
- Hướng sửa trong phạm vi: ghi nhận metadata auto-export cùng giao dịch commit, hoặc phục hồi cả job committed/enabled chưa claim bằng dữ liệu đóng băng. Giữ nguyên version/render, lease, idempotency và lịch sử retry; không render lại, không tự ghi đè file ngoài.
- Log: [swift-independent-valid-spec.log](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/swift-independent-valid-spec.log>); fixture: [IndependentFollowupReviewTests.swift](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/IndependentFollowupReviewTests.swift>).

### F2 — Medium: hoàn tất Lưu của A có thể sửa sai trạng thái render của B

- Vị trí: [StudioBackendController.swift:588](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/AudioStudioUI/Sources/AudioStudioApp/StudioBackendController.swift:588>).
- Tình huống: Lưu A, chuyển sang B khi refresh project đang await. A và B cùng revision sau lưu, selectedVersion=nil và viewingHistoricalVersion=false; B đang renderStale=true.
- Nguyên nhân: refreshCurrentProject có thể trả false khi selection đã đổi nhưng caller bỏ qua kết quả; sau await không kiểm tra lại PID/selection. Điều kiện dùng activeProjectRevision hiện tại của B nên vẫn đúng; `wasStale` của A ghi vào UI của B.
- Bằng chứng độc lập: gọi **handleUICommand thật**; stub IPC điều khiển chính xác thứ tự hoàn tất và chỉ thêm access seam vào bản QA để gán dependency/selection. Không đổi thân phương thức production. Kết quả `REVIEW_SAVE_SELECTION Optional("B") false Optional("Đã lưu dự án.")`; **1 test thất bại ở 1 assertion** vì B phải giữ stale=true.
- Ảnh hưởng đã chứng minh: trạng thái UI của dự án khác bị đổi và nhận thông báo Lưu sai ngữ cảnh. Test này không chứng minh DB của B bị sửa; không quy thành mất dữ liệu.
- Hướng sửa: kiểm tra lại PID, selection token, kết quả refresh và revision đã commit trước khi khôi phục trạng thái/route hoặc phát thông báo. Dùng revision kết quả lưu đã chụp, không chỉ so với activeProjectRevision có thể đổi qua await.
- Log: [save-selection.log](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/save-selection.log>); fixture: [SaveProjectSelectionReviewTests.swift](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/SaveProjectSelectionReviewTests.swift>); seam QA: [app-test-access-seam.swift](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/app-test-access-seam.swift>).

### F3 — Medium: test native Release tắt assert nhưng vẫn báo PASS

- Vị trí: [run_identity_selection.py:18](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/NativeWorkers/tests/run_identity_selection.py:18>).
- Nguyên nhân: runner tái sử dụng command CMake Release có `-DNDEBUG` mà không bật lại assert. Vì vậy kết quả cũ “11 assertions passed” không chứng minh các assert đã chạy.
- Bằng chứng âm tính: dùng đúng runner, build và phần include production, thay thân fixture tạm bằng `assert(false && "REVIEW_ASSERT_MUST_FAIL")`. Nó vẫn in `REVIEW_ASSERT_WAS_DISABLED` và **thoát 0**. Command chứa -DNDEBUG được lưu riêng.
- Hướng sửa: biên dịch test với -UNDEBUG hoặc dùng điều kiện trả mã lỗi luôn thực thi; bổ sung negative control để cổng test tự chứng minh có thể thất bại.
- Phân biệt với mã runtime: **11 ca kiểm tra độc lập dùng CHECK, có đếm số đã thực thi, đều đạt**. AUv2 và VST3 cài sẵn cũng tải đúng; ID/tên sai bị từ chối, bundle hash không đổi. Không có bằng chứng chọn nhầm lớp ở mã native hiện tại; lỗi nằm ở độ tin cậy bài kiểm tra trong repo.
- Bằng chứng: [native-compile-command.json](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/native-compile-command.json>), [native-sentinel.log](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/native-sentinel.log>), [native-independent.log](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/native-independent.log>), [native-real.log](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/native-real.log>).

## Đối chiếu đủ 15 nhóm của kế hoạch

“Không thấy lỗi bổ sung” dưới đây áp dụng cho source/luồng đã kiểm tra, không phải bảo đảm mọi cấu hình máy và mọi dữ liệu đầu vào đều đúng.

| Nhóm | Kết quả đợt review | Bằng chứng chính |
|---|---|---|
| NEW-1 — auto-export | **Chưa đầy đủ: F1** | Public queue.add → render → QC PASS → WAV thật đạt; recovery trước claim thất bại. |
| NEW-2 — native identity/binary | Mã runtime đạt kiểm tra; **cần sửa test F3** | AUv2/VST3 thật, CHECK thực thi 11 ca một/nhiều lớp; SHA binary hiện tại được ghi. |
| NEW-3 — import preset | Không thấy lỗi bổ sung | Router import với intent/importedPreset hợp lệ, sanitizer và hồi quy preset đạt. Không lặp lại GUI picker trong đợt review này. |
| NEW-4 — notice ownership | Không thấy lỗi bổ sung | Read giữ owner, mutation đổi owner; FollowupRoutingAndNoticeTests và các ca model/locale đạt. |
| NEW-5 — alias preset | Không thấy lỗi bổ sung | Bỏ reference/external theo effectId; sidechain ngoại lai được làm sạch, native hợp lệ được giữ. |
| NEW-6 — legacy read/CAS | Không thấy lỗi bổ sung | Đọc lặp không đổi revision/document; đối chứng độc lập, integrity/FK và các ca fallback đạt. |
| NEW-7 — region/rate | Không thấy lỗi bổ sung | 96 kHz theo SQL, offsetMs và từ chối vùng ngoài track; hồi quy region đạt. |
| NEW-8 — model presence/banner | Không thấy lỗi bổ sung trong mức kiểm tra này | Source cập nhật sau list/lifecycle, reset khi đổi project, banner theo separate_only; 25 model UI regressions đạt. Không tải/gỡ model lớn thật. |
| NEW-9 — legacy Routing | Không thấy lỗi bổ sung | src/dst canonical, giữ draft hợp lệ; 10 Routing recovery và các ca liên quan đạt. |
| NEW-10 — export recovery limit | Không thấy lỗi bổ sung ở cửa sổ đã claim | 1.001 cancellation không chặn recovery; lease/dedup/cancel/retry đạt. F1 là cửa sổ trước claim, ghi riêng để không lẫn hai tình huống. |
| R-1 — shared verb/percent | Không thấy lỗi bổ sung | Python câu ba mục tiêu, phần trăm giữa câu, tăng/giảm đạt. |
| R-2 — tiểu từ | Không thấy lỗi bổ sung | nhé/nha/đi/ạ, trích dẫn và phủ định đạt. |
| R-3 — UI nối dữ liệu | **Chưa đầy đủ: F2** | Footer/queue CAS/frozen-source đạt; hoàn tất Save sau đổi project làm sai UI. |
| R-4 — lỗi và bản dịch | Không thấy lỗi bổ sung trong các nhánh mục tiêu | Các raw key mục tiêu đã qua showError; bảng VI/EN và locale regressions đạt; tên/file path dữ liệu không bị dịch. |
| R-5 — bool so với number | Không thấy lỗi bổ sung | Evidence False không thay sample 0; enum/fixedCanonical và toàn bộ semantic/Python đạt. |

Mục **#10** đã chốt là cơ chế bảo vệ: hai `autoRange` của parametric_eq.frequency và limiter.ceiling vẫn null. Đây không phải lỗi cần mở phạm vi tự động trong đợt này ([guard-runtime.json](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/guard-runtime.json>)).

## Kiểm chứng mới đã chạy

| Bộ kiểm tra | Kết quả thực tế |
|---|---|
| Python đầy đủ trên bản QA khớp source | **1.108 passed, 11 skipped**, 0 failed; 78,38 giây. |
| Swift hiện có trong các nhóm liên quan | **91 ca đạt**: UI 45, backend 44, Swift Testing 2. Có E2E import/edit/intent/render/QC/export và queue tự xuất QC PASS. |
| Swift DB độc lập | 2 ca đối chứng đạt; 1 ca trước-claim thất bại ở 2 assertion. Chạy lại bằng spec WAV hợp lệ vẫn thất bại. |
| App-controller độc lập | 1 ca đổi selection trong Save thất bại ở 1 assertion. |
| Native runtime | AUv2 + VST3 đúng định danh; sai ID/tên bị chặn; bundle không đổi. |
| Native negative control | assert(false) vẫn exit 0 với runner hiện tại: cổng test lỗi. |
| Native CHECK độc lập | **11/11 phép kiểm tra thực thi đạt**, không phụ thuộc NDEBUG. |

Log đầy đủ: [python-review.log](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/python-review.log>), [swift-review.log](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/swift-review.log>). Các dòng “test target failed” trong log review là kết quả tái hiện lỗi mới, không được che bằng số pass của bộ cũ.

Không chạy 150 ảnh snapshot, benchmark, tải model lớn, mở toàn bộ GUI hoặc editor plugin thương mại. Không dùng kết quả GUI cũ như bằng chứng đã chạy lại GUI trong đợt này. Không thể kết luận mọi tính năng khác đều không lỗi; không thấy hồi quy bổ sung ngoài F1/F2 trong phạm vi đã chạy.

## Coverage OCR và phạm vi thực sự

- Preview đầu tiên: **101 mục = 70 reviewable + 31 loại mặc định**. Checkout chứa nhiều vòng sửa chưa commit. Không gộp phát hiện của các vòng cũ vào đợt review này.
- Dùng manifest triển khai mới để giới hạn source: preview scoped **21 reviewable**, đã review **21**, skipped **0**, coverage **100% trên tập reviewable đã scoped**. Tổng preview vẫn 101; **80 excluded = 49 ngoài manifest mới + 31 mặc định**. Đây không phải tuyên bố đã static-review 101 mục hoặc toàn ứng dụng.
- Checklist đầu tiên vẫn ghi rõ 49 mục outside-scope là skipped có lý do; checklist scoped ghi đủ từng cặp path/status. Quy tắc và mọi lý do loại được lưu trong preview/rules/checklist JSON.
- OCR mặc định loại 5 tệp test thuộc manifest mới (Python follow-up, AntigravityRemediationTests, RoutingDraftRecoveryTests, QueuedAutoExportWorkflowTests, identity_selection.cpp); không tính chúng vào 21/21 static-review. Các test được chạy và bổ sung negative control độc lập; F3 phát hiện từ compile command và execution chứ không tin thông báo PASS có sẵn.
- CLI ở **delegation**: OCR chọn file/rule; host review. Không chạy pipeline LLM riêng của OCR.

Machine summary: [summary.json](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/summary.json>); findings đúng cấu trúc OCR: [comments.json](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/comments.json>); checklist: [checklist.json](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/checklist.json>) và [scoped-checklist.json](</Users/teakay/Downloads/ỨNG DỤNG + EXTENSIONS/AutoMixStudio/docs/evidence/followup-review-2026-12-17/scoped-checklist.json>).

## Tính toàn vẹn và cách tái hiện

Trước kiểm tra, xác nhận **261 tệp source/config/test của bản QA trùng hash workspace**. Sau review, toàn bộ 70 mục reviewable gốc và 26 source/test trong manifest triển khai cùng native binary giữ nguyên hash; chỉ thêm báo cáo/bằng chứng review vào workspace. Thư mục dữ liệu ứng dụng mặc định vẫn không tồn tại. Không commit/push, không thêm tính năng hoặc sửa lỗi tự động.

Reproductions nằm trong thư mục evidence. DB fixture chụp điểm gián đoạn trong dữ liệu riêng; app fixture sử dụng dependency injection/access seam trong QA để điều khiển await, không sửa thân logic production. Package/controller QA đã phục hồi; file test tạm đã được tách khỏi source QA sau khi lưu bằng chứng.

Lệnh đã dùng cho baseline Swift: `swift test --filter 'IndependentFollowupReviewTests|AntigravityRemediationTests|RoutingDraftRecoveryTests|FollowupRoutingAndNoticeTests|QueuedAutoExportWorkflowTests|NativeEditorLifecycleTests|LiveModelDialogRegressionTests|RenderAndLocaleTests|E2EWorkflowTests'` trên bản QA, với AUTOMIX_QA_ROOT riêng và cache Swift ngoài workspace. Python: `AudioEngine/.venv/bin/python -B -m pytest AudioEngine/tests Plugin_Engine -p no:cacheprovider -q` với PYTHONDONTWRITEBYTECODE=1.

Native kiểm tra độc lập có thể chạy lại bằng `python3 docs/evidence/followup-review-2026-12-17/native-independent/run_identity_selection.py <native-build>` sau khi build CMake Unix Makefiles với compile_commands.json. Bản sentinel tương ứng cố tình có assert(false): runner hiện tại trả 0 chính là lỗi F3. Không dùng sentinel như test pass để phát hành.
