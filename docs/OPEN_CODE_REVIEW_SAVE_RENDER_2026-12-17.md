# Review bản sửa trạng thái render sau Lưu — 17/12/2026

**Kết luận: chưa phát hiện lỗi cần sửa trong đợt thay đổi mới. Bản sửa đáp ứng kế hoạch F2 đã duyệt trong phạm vi đã kiểm chứng.** Không có finding Critical/High/Medium/Low. Các kiểm chứng liên quan đều đạt; kết luận này không bảo đảm mọi tính năng ngoài phạm vi hoặc mọi cấu hình thực tế đều không lỗi. Chưa sửa thêm mã nguồn ứng dụng.

Review dùng **Open Code Review — delegation**, CLI v1.14.10: OCR chọn tệp và quy tắc, host đọc diff, truy vết hợp đồng và chạy kiểm chứng. Không chạy pipeline LLM riêng của OCR hoặc agent review độc lập.

## Phạm vi và đối chiếu kế hoạch

Đối chiếu [kế hoạch được duyệt](https://chatgpt.com/space/page_06eda1d1157c8191b28486122f13da54), snapshot sequence 3, với manifest và patch riêng của [đợt triển khai](SAVE_RENDER_STATE_FIX_2026-12-17.md). Kế hoạch lần này chỉ xử lý phần F2 còn sót; F1 recovery và F3 native được kiểm hồi quy, không gộp thành một đợt sửa mới.

Hai tệp trong manifest vẫn khớp SHA-256 đã bàn giao:

- `AudioStudioUI/Sources/AudioStudioApp/StudioBackendController.swift`
- `AudioStudioUI/Tests/AudioStudioAppTests/SaveCompletionTests.swift`

| Yêu cầu | Mã hiện tại / chứng cứ | Kết luận |
|---|---|---|
| Không phục hồi cờ UI cũ đè publication đã hydrate | Controller:633–650 giữ hydrate mặc định; chỉ gán fresh trong ngoại lệ legacy. Fixture cũ tái chạy trên Overview nay UI=false, DB=false, currentVersionId=fresh-version | Đạt |
| Publication modern, selected nil, historical và invalidation có căn cứ thắng UI cũ | Helper:16–29 loại nhánh modern/historical/invalidated; SaveCompletion kiểm true→false, false→true, UI cũ sai và historical | Đạt |
| Legacy fresh không stale chỉ vì Save tăng revision | Helper:9–38 so raw presence/value, owner, selected ID, snapshot và version revision; nhánh Save:612–650 kiểm trước/sau và CAS +1 | Đạt |
| Lưu legacy liên tiếp, không dùng UI=false đơn thuần làm căn cứ | Proof private gắn selection/source/revision tại :83, :614–618, :636–649; ba Save thật giữ fresh, selection mới không nhận proof cũ | Đạt |
| Giữ route, version selection và guard qua await | Results chỉ khác stale payload được nhận cùng workspace; guard PID/token/revision vẫn giữ. Các ca A→B/A→B→A, history await, revision mới hơn, notice và đổi workspace/version đạt | Đạt |
| Không sửa DB/version để chữa UI, không mở rộng phạm vi | Save thật giữ document ngoài revision, không thêm Undo entry; legacy không được chèn publication field. 583 tệp ngoài hai tệp sửa vẫn khớp baseline triển khai | Đạt |

Không có await, dependency, schema, IPC, public API, thao tác chọn version hoặc điều hướng mới trong patch này. Shared hydrate/updateRenderStatus, FIFO/CAS và backend publication giữ nguyên.

## Kết quả kiểm chứng mới

Source QA được so hash trước khi chạy: **125 source Swift/UI, 45 tệp test Swift, 2 tệp test native khớp workspace**. Runtime dùng bản QA và DB tạm riêng.

| Bộ kiểm tra chạy trong review này | Expected | Actual |
|---|---|---|
| SaveCompletionTests | 13 test đạt | 13/13, 0 failure |
| RenderAndLocale / RoutingDraftRecovery / FollowupRoutingAndNotice | 7 + 10 + 3 đạt | 20/20, 0 failure |
| ExportRecoveryCompletion | 7 regression F1 đạt | 7/7, 0 failure |
| Fixture độc lập từ review phát hiện lỗi trước | Overview có render mới phải fresh; Results giữ fresh; không-render giữ stale | 3/3 đạt |
| Fixture độc lập bổ sung | Chỉnh intent thật vô hiệu hóa proof; đổi selected version/workspace trong Save không bị phục hồi fresh | 2/2 đạt |
| Native runner hiện có | 11 CHECK thực thi; negative sentinel phải thất bại có kiểm soát | 11/11 đạt, sentinel exit 73; runner exit 0 |

**Tổng XCTest cuối: 45 đạt, 0 thất bại**, gồm 40 regression hiện có và 5 ca độc lập. Native tính riêng. Không cộng các lượt chạy cũ hoặc lượt thử lặp vào số pass.

Ca chỉnh intent độc lập sử dụng controller/router/DB thật: legacy Save revision 0→1→2 vẫn fresh; `intent.apply(task=mix_only)` tăng lên 3 và stale; Save tiếp lên 4 vẫn stale. DB lưu task=mix_only và renderStale=true, selected version vẫn v, hàng render_versions không đổi, Undo chỉ có một thao tác chỉnh intent. Điều này kiểm tra proof không che mất chỉnh sửa dữ liệu liên quan.

Ca đổi selection/workspace độc lập: sau một Save legacy hợp lệ, chọn version other và chuyển Mixer trong inspect của Save kế tiếp; UI giữ other/Mixer và stale=true, revision=2. Không bị kéo về Results hoặc dùng proof của v.

**10 DB fixture** liên quan được đọc lại ở chế độ read-only: integrity_check=ok, foreign_key_check rỗng. Gồm 5 fixture DB thật của bộ triển khai chạy mới và 5 fixture độc lập cuối. Bằng chứng lưu project revision/publication, version owner/snapshot/document và job terminal state; fixture không dựng audio/artifact thực.

Hai test độc lập mới ở lượt đầu thất bại do fixture của reviewer thiếu `liveProjectId=A` trước hydrate(resetPresentation:false), bị guard hiện có tại StudioUIState:833 từ chối trước khi chạy Save. Đã bổ sung binding đúng trong **fixture QA**, không đổi production hoặc hạ assertion. Log lần đầu và giải thích được giữ trong evidence; lượt cuối 5/5 đạt. Đây không phải lỗi ứng dụng.

## Tác động hành vi và liên kết dữ liệu

Trước bản vá, Save trên Overview có thể lấy wasStale=true cũ ghi đè kết quả hydrate fresh. Hiện tại publication đã hydrate được giữ, và `selectProjectTab(.results)` lấy đúng liveRenderStale. `ResultsWorkspaceView:139–177` dùng stale để chọn banner và hành động “Xử lý lại”/“Xuất bài nhạc”; nhánh hiển thị này đã được rà nguồn, chưa chạy GUI để xác nhận hình ảnh/nút thực tế.

Legacy fresh chỉ được giữ trong Save-only có chứng cứ. Publication, historical hoặc nguồn không khớp không được đổi thành fresh. Proof không được ghi DB và không thay selected/current ID, snapshot, QC hoặc âm thanh. Không thấy hồi quy trong Routing, notice/history, render status và F1/F3 qua các kiểm chứng đã chạy.

**Giới hạn đường phát sinh:** fixture cũ dùng Save và finishRenderJob thật, nhưng dựng job/snapshot ở revision sau Save và điều khiển thứ tự hoàn tất qua inspect. Đây là bằng chứng phép gộp state; chưa tái hiện chuỗi GUI một cửa sổ thông thường. Nguồn hiện tại cho thấy render r0 không publish thành r1 sau Save vì CAS; processing.start/Save chung FIFO, queue dialog gửi reviewed revision. Không kết luận có hỏng DB/audio hoặc đã chạy admission/DSP end to end từ fixture này.

## Coverage OCR

Preview workspace ban đầu: **170 mục = 123 reviewable + 47 loại mặc định**. Checklist lưu đủ 123 cặp path/status; **1 reviewed, 122 skipped**, mỗi mục ngoài manifest mới có lý do cụ thể. Coverage trên tập reviewable ban đầu là **0,81%**, do phạm vi review chỉ là đợt sửa mới.

Preview scoped: **1 reviewable, 1 reviewed, 0 skipped, coverage 100%**. 169 mục excluded gồm 122 ngoài phạm vi và 47 loại mặc định. Đã đọc đủ **1.303 dòng diff Controller so với HEAD**, patch riêng của đợt mới, Swift rule và caller/contract cần thiết; không chỉ đọc các hunk mới.

`SaveCompletionTests.swift` nằm trong manifest nhưng OCR loại `default_path`; không tính là tệp được OCR static-review. Bộ test được chạy trong QA, đối chiếu tên ca/kết quả và bổ sung fixture độc lập để kiểm hành vi production. Không tuyên bố review toàn bộ checkout hoặc mọi test source.

## Bằng chứng và tính toàn vẹn

Trong [thư mục bằng chứng](evidence/save-render-state-review-2026-12-17/):

| Nhóm | Tệp |
|---|---|
| Phạm vi, kế hoạch, rule và coverage | `plan-snapshot.json`, `preview-full.json`, `preview-scoped.json`, `rules.json`, `checklist.json`, `scoped-checklist.json`, `diff-read-receipt.json` |
| Test mới chạy | `swift-review.log`, `swift-command.json`, `independent-review.log`, `independent-command.json`, `native-review.log`, `native-command.json` |
| Fixture độc lập tái hiện được | `RenderCommitSaveReviewTests.swift`, `SaveFreshnessReviewTests.swift`; thêm vào target AudioStudioAppTests của bản QA khớp source, chạy lệnh trong independent-command.json |
| DB và source | `database-evidence.json`, `qa-parity.json`, `integrity-summary.json`, `source-baseline.json`, `workspace-manifest.json`, `guard10.json` |
| Findings và kết luận máy đọc được | `comments.json` rỗng, `summary.json`, `git-diff-check.txt`, `ocr-version.txt` |

Source baseline chụp đầu review không đổi hash. Đối chiếu baseline trước triển khai 585 tệp: đúng hai tệp mới vẫn khớp hash sau sửa và **583 tệp còn lại nguyên hash**. Bản kê 599 tệp không bị Git ignore, chụp trước khi ghi báo cáo, cũng nguyên hash. Chỉ thêm báo cáo/bằng chứng review; hai fixture độc lập đã được gỡ khỏi test target QA sau khi lưu bản sao, không thêm vào workspace test target.

PluginWorker SHA-256 vẫn `d3a9fcbb7772c3c40902fbeb1f97d860d3c6c464d4f837224b9ad199fb80d844`. Guard #10 giữ autoRange=null cho parametric_eq.frequency và limiter.ceiling. `git diff --check` đạt. Dữ liệu ứng dụng mặc định không tồn tại trước/sau. Không commit/push/phát hành.

Không chạy GUI smoke, DSP/render/xuất WAV, toàn bộ Python/snapshot, plugin AU/VST thực hoặc installer/Release ứng dụng trong review này. Native fixture dùng build Release hiện có, đã kiểm provenance qua runner. Log có cảnh báo cache SwiftPM trong sandbox không ghi được; build và các lệnh kiểm chứng cuối vẫn exit 0.
