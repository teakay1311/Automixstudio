# Review bản sửa 5 tồn dư UI và thông báo — 17/12/2026

**Kết luận: còn 1 lỗi Medium ở thông báo lỗi import đã tái hiện. Chưa thể xác nhận mục tiêu xử lý hết lỗi hiển thị đã hoàn tất.** Không ghi nhận Critical/High hoặc lỗi hỏng liên kết dữ liệu trong phạm vi đã kiểm. Chưa sửa thêm mã nguồn ứng dụng.

Review dùng **Open Code Review — delegation**, CLI v1.14.10: OCR chọn tệp/rule, host đọc toàn bộ diff của các tệp được chọn, truy caller và chạy kiểm chứng. Không chạy pipeline LLM riêng của OCR hoặc agent review độc lập. Chỉ đánh giá đợt sửa mới trong [báo cáo triển khai](UI_RESIDUAL_FIXES_2026-12-17.md) và manifest 7 tệp; không gộp các finding cũ đã xử lý.

## Cần sửa — Medium: lỗi thật từ import vẫn hiện raw key ở cả VI và EN

Vị trí dòng mới: `AudioStudioUI/Sources/AudioStudioApp/StudioBackendController.swift:2727–2728`; phụ thuộc bảng dịch `StudioDesignSystem/Tokens/StudioLocalization.swift`.

Khi tệp được chọn/kéo vào không còn đọc được trước lúc lượt nhập xử lý, `AudioEngineBridge.prepareAudioAsset` tại :433–434 phát sinh `DatabaseError.invalidMutation("asset.permissionRequired")`. `importAssetBatch` tại :448–467 giữ key này trong `reports[].error`; `DatabaseError.errorDescription` trả nguyên key. `commitAssetImports` vẫn trả một kết quả batch có mục failed và importedCount=0.

Nhánh UI mới gọi `StudioStrings.localizeError(errorFragment, language:)` tại Controller:2727, nhưng `asset.permissionRequired` không có trong errorMapVI/EN. Hàm localizeError trả nguyên chuỗi không tìm thấy; summary ghép filename với raw key rồi đưa vào showError. Vì summary không phải một key đơn, getter của toast không dịch được phần key bên trong.

**Đã kiểm bằng backend thật**, không chỉ giả định dựa trên tên key: test gọi `handleDroppedFiles` → FIFO/controller → router → AudioEngineBridge/commitAssetImports → inspect/hydrate/summary. Tệp đầu vào QA không tồn tại, mô phỏng mất/không đọc được nguồn trước xử lý; không mở GUI hoặc chạy worker/DSP vì lỗi được phát hiện trước bước đọc audio.

| Ca kiểm | Expected | Actual |
|---|---|---|
| Backend thật, nguồn không đọc được, VI | Filename/count được giữ; lỗi đọc/quyền truy cập dễ hiểu | `Đã nhập 0 tệp. Lỗi: removed-before-import.wav: asset.permissionRequired` |
| Cùng ca, EN | Lỗi có nghĩa bằng EN | `Files imported: 0. Errors: removed-before-import.wav: asset.permissionRequired` |
| Đối chứng có kiểm soát, fallback asset.import.failed, VI/EN | Không raw key | Đạt ở cả hai ngôn ngữ, hiển thị Không thể nhập tệp âm thanh./Could not import the audio file. |

Bộ độc lập có **2 test method: 1 đạt, 1 thất bại với 2 assertion**, exit 1. Hai assertion thất bại chỉ kiểm raw permission key ở VI/EN; các kiểm error flag, filename, project graph và SQLite đều đạt.

**Ảnh hưởng:** người dùng biết có file lỗi nhưng không nhận được giải thích có nghĩa để xử lý tệp/quyền đọc. Chưa có bằng chứng mất file hoặc hỏng project/track/asset/bus. Graph của bốn fixture trước/sau giữ nguyên; integrity=ok và không lỗi khóa ngoại.

Đây là **lỗi cũ còn sót**, không gọi là hồi quy do bản vá mới: trước sửa UI ghép raw error trực tiếp; sau sửa đã dùng bộ dịch nhưng thiếu mapping của error thật này. Những key đã liệt kê trong kế hoạch được thêm đúng; danh mục kế hoạch cũng bỏ sót key phát sinh từ chính caller import đã đưa vào phạm vi. Vì vậy, không nên kết luận “đã xử lý đầy đủ mọi lỗi hiển thị import” chỉ từ các ca dùng asset.import.failed.

Hướng sửa đề xuất, **chưa triển khai**: bổ sung mapping VI/EN cho `asset.permissionRequired` tại lớp trình bày và kiểm lại error fragment từ prepareAudioAsset. Nếu rà các key cùng đường đi, chỉ bổ sung key có nguồn/bằng chứng cụ thể; giữ nguyên backend error contract, tên file, count, owner và dữ liệu thành công. Không cần thay schema, thêm tính năng hoặc sửa backend để xử lý finding này.

Bằng chứng: [log kiểm độc lập](evidence/ui-residual-review-2026-12-17/independent-import-review.log), [fixture tái hiện](evidence/ui-residual-review-2026-12-17/ResidualImportReviewTests.swift), [DB và liên kết](evidence/ui-residual-review-2026-12-17/database-evidence.json), [comment OCR đúng cấu trúc](evidence/ui-residual-review-2026-12-17/comments.json).

## Đối chiếu kế hoạch và tác động hành vi

| Nhóm | Kết luận trong phạm vi kiểm | Bằng chứng |
|---|---|---|
| 1. Owner khi local action/mở-Hủy picker | Đạt các kiểm state/controller và rà nhánh hiện tại; chưa kiểm modal GUI thật | Ba local commands giữ owner; 7 picker giữ owner trước confirm; payload thực thi và export.cancel vẫn claim. PostReviewPresentation đạt, gồm late cancellation/retry/new notice/returnRoute. |
| 2. Lỗi phân tích và caller import | Phân tích thủ công, owner, persistence và partial import dùng key đã dịch đạt; thông báo import lỗi nguồn còn sót như trên | NoticeAndAnalysis 9/9 đạt, nhưng probe backend thật độc lập thất bại trên asset.permissionRequired. |
| 3. CTA thiếu model | Đúng lựa chọn đã duyệt trong các ca đã kiểm | Cùng method footer sử dụng mở a39_model_download, không processing.start khi chỉ mở dialog; task khác/có model/đang xử lý và snapshot được giữ. |
| 4. Nhãn Routing | Đạt | Live Lưu Routing/Save Routing, fixture Thêm kết nối giữ nguyên; callback Save/Undo/preset import và draft recovery đạt. |
| 5. VI/EN và fallback | Thực hiện đúng danh mục 24 chuỗi UI + 9 key lỗi VI/EN, nhưng mục tiêu error fragment thật chưa đầy đủ | Các key trong manifest có dịch, không duplicate/đổi key cũ; bốn nhóm fallback nil/rỗng đạt. Thiếu permission key vừa tái hiện. |

Các thay đổi có chủ đích: picker chưa xác nhận giữ quyền thông báo cho tác vụ đang chờ; import lỗi một phần dùng error notice giữ lâu thay vì success toast tự hết hạn; nút thiếu model mở hộp thoại hiện có; Routing đổi nhãn Live. Nhãn/footer được dịch tại nơi hiển thị; command, payload, ID, schema và backend không đổi.

Summary import phức hợp dùng ngôn ngữ lúc tạo như kế hoạch; không đánh giá việc không tự dịch lại summary đang mở là lỗi mới. Review không yêu cầu thêm callback/tính năng cho các detail action đang chưa được nối trong baseline.

## Kiểm chứng mới trong review

Source QA trước chạy khớp **173 tệp**: 125 source Swift/UI, 46 tệp test Swift, 2 native test. Cả 7 tệp trong manifest vẫn khớp hash bản triển khai. Test dùng QA root riêng; không mở dữ liệu ứng dụng thật.

| Bộ kiểm | Kết quả review mới |
|---|---:|
| NoticeAndAnalysisTests | 9/9 đạt |
| RenderAndLocaleTests | 10/10 đạt |
| PostReviewPresentationTests | 7/7 đạt |
| RoutingDraftRecoveryTests | 10/10 đạt |
| FollowupRoutingAndNoticeTests | 3/3 đạt |
| SaveCompletionTests | 13/13 đạt |
| **Tổng regression hiện có** | **52/52 đạt, 0 failure, exit 0** |
| Bộ độc lập ResidualImportReviewTests | **1/2 đạt; 1 method thất bại ở 2 assertion, exit 1** |

Không dùng tổng pass của regression để che ca độc lập thất bại; không cộng các biến thể VI/EN thành test method riêng. Các lượt triển khai trước không tính vào kết quả review này.

Đọc lại **25 DB fixture** trong review: 21 của regression controller và 4 của bộ độc lập. Tất cả integrity_check=ok, foreign_key_check rỗng. Năm fixture regression có metadata import qua CAS với hai track liên kết đúng asset/bus/project; bốn fixture độc lập giữ nguyên graph khi không nhập được file. Không kết luận mọi cấu hình dữ liệu ngoài phạm vi đều không lỗi.

Không chạy GUI smoke, NSOpenPanel/NSSavePanel thật, model download, DSP/render/WAV, toàn bộ Python/150 snapshot hoặc AU/VST. Native/runtime F1/F3 không sửa và không chạy lại trong review này; source/hash được kiểm giữ nguyên. Đây là kiểm chứng controller/state/backend lỗi đầu vào và metadata, không phải audio end to end.

## Coverage OCR và giới hạn phạm vi

Preview workspace ban đầu: **236 mục = 163 reviewable + 73 bị OCR lọc tự động**: 26 default_path, 44 unsupported_ext và 3 binary. Checklist lưu đủ 163 cặp path/status: **5 reviewed, 158 skipped** do nằm ngoài manifest đợt mới, có lý do cụ thể từng mục. Coverage trên tập reviewable ban đầu là **3,07%**.

Preview scoped: **5 reviewable, 5 reviewed, 0 skipped, coverage 100%**; excluded=231 gồm 158 ngoài phạm vi và 73 bị bộ lọc OCR loại. Đã đọc đủ **2.188 dòng HEAD diff** của 5 tệp production và rule Swift chung; sau đó đối chiếu patch riêng, caller và contract liên quan. HEAD diff có các sửa cũ; finding của báo cáo này chỉ thuộc phần hoàn thiện 5 tồn dư mới.

Hai tệp test trong manifest bị OCR loại `default_path`: RenderAndLocaleTests.swift và NoticeAndAnalysisTests.swift. Không tính chúng là tệp được OCR static-review; đã thực thi các test và bổ sung fixture độc lập trong QA. Không tuyên bố review toàn bộ checkout, toàn bộ test source hoặc mọi chức năng ứng dụng.

## Bằng chứng, tính toàn vẹn và tái hiện

Trong [thư mục bằng chứng](evidence/ui-residual-review-2026-12-17/):

| Nhóm | Tệp |
|---|---|
| Scope/rule/coverage | `preview-full.json`, `preview-scoped.json`, `rules.json`, `checklist.json`, `scoped-checklist.json`, `diff-read-receipts.json`, `ocr-version.txt` |
| Test mới chạy | `swift-command.json`, `swift-review.log`, `swift-exit.txt`, `independent-command.json`, `independent-import-review.log` |
| Fixture và dữ liệu | `ResidualImportReviewTests.swift`, `database-evidence.json`, `qa-parity.json`, `qa-parity-after-cleanup.json` |
| Baseline/kết luận | `baseline-manifest.json`, `baseline-status.txt`, `head.txt`, `approved-plan.md`, `integrity-summary.json`, `guard10.json`, `comments.json`, `summary.json`, `git-diff-check.txt` |

**665 tệp baseline workspace giữ nguyên hash trong review**; chỉ thêm báo cáo/evidence. Không sửa production/test của workspace. Fixture độc lập chỉ thêm vào QA, đã giữ bản sao bằng chứng rồi gỡ khỏi test target QA. Các tệp diff tạm ngoài repository đã đọc hết, lưu hash/line receipt rồi xóa theo workflow OCR.

QA PluginWorker vẫn SHA-256 `d3a9fcbb7772c3c40902fbeb1f97d860d3c6c464d4f837224b9ad199fb80d844`; guard #10 vẫn null cho hai autoRange. Dữ liệu ứng dụng mặc định không tồn tại trước/sau. `git diff --check` đạt; không commit/push/phát hành hoặc tự sửa finding.

Tái hiện: trên QA khớp source, thêm bản sao ResidualImportReviewTests.swift vào target AudioStudioAppTests hiện có, đặt AUTOMIX_QA_ROOT riêng và chạy lệnh trong independent-command.json. Ca backend thật phải thất bại đúng raw permission key ở VI/EN; mapped control đạt. Không chạy bằng cách sửa/xóa tệp hay dữ liệu dự án thật.
