# Review bản sửa tồn đọng Antigravity — 19/12/2026

**Chưa thể xác nhận hoàn tất toàn bộ yêu cầu bảo toàn dữ liệu: còn 1 lỗi High ở source legacy khi lưu Effect Editor.** Các nhánh sửa trực tiếp khác và bộ hồi quy được chọn đạt. Lượt review này chạy mới **193 ca Python và 70 ca Swift**, không lấy số test cũ làm kết quả mới; probe độc lập tìm thấy trường hợp chưa được bộ test đó bắt.

Chế độ **Open Code Review delegation / workspace**, OCR CLI v1.14.10. Chỉ review đợt sửa 9 nhóm tồn đọng + 1 nhánh dư theo [hợp đồng đã duyệt](evidence/antigravity-residual-review/20261219/approved-contract.md), giữ các sửa cũ làm ngữ cảnh. Không sửa mã sản phẩm/test trong repository, không commit/merge/release hoặc dùng dữ liệu thật.

## F1 — High: Save có thể âm thầm xóa source hợp lệ của effect legacy

Vị trí serialize: [EffectEditorView.swift:299](../AudioStudioUI/Sources/StudioScreens/Effects/EffectEditorView.swift#L299), dòng 299–300. Nguyên nhân dữ liệu đến từ `StudioUIState.swift:979`: hydrate chỉ đọc `document.params`, bỏ qua `paramsJson`. `EffectSourceSelection` ở `FollowupInput.swift:8–11` coi khóa không được hydrate là None; builder gửi JSON null. Backend nhận đây là thay đổi hợp lệ nên lưu null, không báo lỗi.

Điều kiện tái hiện: một effect `offset_phase` hoặc `parallel_compression` có source hợp lệ trong `paramsJson`; source vẫn thuộc project và graph không có cycle. Áp dụng cả khi chỉ có legacy và khi `params` mới chứa tham số khác nhưng source vẫn nằm trong legacy. Mở editor rồi lưu tham số mà không chọn bỏ nguồn cũng tạo payload null.

### Tái hiện có đối chứng

Probe liên kết trực tiếp các module Debug sản phẩm hiện tại, không viết lại logic hydrate/serialize/mutation. Luồng: tạo project/bus/effect QA → xác minh source qua canonical reader và RoutingGraph → hydrate UI thật → gọi builder editor thật → dispatch `effect.setParams` đúng schema → đọc lại SQLite/canonical params.

| Định dạng | Effect | Trước Save | Source trong payload | Sau Save | Kết quả |
|---|---|---|---|---|---|
| Chỉ paramsJson | offset_phase | legacy-0-key | null | null | Mất binding; Save thành công |
| Chỉ paramsJson | parallel_compression | legacy-1-key | null | null | Mất binding; Save thành công |
| paramsJson + params khác | offset_phase | mixed-0-key | null | null | Mất binding; Save thành công |
| paramsJson + params khác | parallel_compression | mixed-1-key | null | null | Mất binding; Save thành công |
| Chỉ params mới | offset_phase | modern-0-key | modern-0-key | modern-0-key | Đối chứng giữ đúng ID |
| Chỉ params mới | parallel_compression | modern-1-key | modern-1-key | modern-1-key | Đối chứng giữ đúng ID |

**4/4 ca legacy/mixed mất source; 2/2 ca modern giữ source.** Các bus nguồn vẫn tồn tại, `integrity_check=ok`, `foreign_key_check` rỗng: đây là mất liên kết về ngữ nghĩa, không phải lỗi FK hay nguồn đã bị xóa. [Kết quả JSON](evidence/antigravity-residual-review/20261219/legacy-source-result.json), [probe Swift](evidence/antigravity-residual-review/20261219/LegacySourceProbe.swift), [log](evidence/antigravity-residual-review/20261219/legacy-source-probe.log), [DB QA đã backup đúng WAL](evidence/antigravity-residual-review/20261219/legacy-source-qa.sqlite).

Đối chứng PCM riêng giữ cùng input và mọi tham số parallel compression, chỉ đổi source từ `key` sang null: maxAbsDifference = **0.4182718992**, RMS từ **0.5009999871** xuống **0.1009947434**. Điều này chứng minh việc mất binding có thể đổi âm thanh ở lần render sau; đây là fixture tổng hợp, không phải đo trên bài nhạc của người dùng. [Probe Python](evidence/antigravity-residual-review/20261219/source_audio_impact.py), [kết quả](evidence/antigravity-residual-review/20261219/source-audio-impact.json).

Phân loại nguồn gốc: phần hydrate trước đợt vá đã bỏ qua `paramsJson`, nên **không kết luận đây là regression mới do đợt vá tạo ra**. Đây là tồn đọng còn đi qua đường serialize mới, chưa đáp ứng yêu cầu giữ các nguồn hợp lệ và liên kết dữ liệu. [Đối chiếu baseline](evidence/antigravity-residual-review/20261219/legacy-baseline-analysis.json).

Hướng sửa nhỏ nhất đề xuất: gộp legacy params và modern params trước khi hydrate, modern thắng từng khóa; thu metadata null từ giá trị sau gộp. Không tự ghi lại/migrate tài liệu khi đọc. Bổ sung regression mở → sửa tham số khác → save → reopen giữ ID cho cả hai effect và ba định dạng trên. **Chưa thực hiện sửa này.**

## Đối chiếu đầy đủ với kế hoạch

| Mục | Kết luận review |
|---|---|
| 1. Routing đọc nguồn legacy | Đạt ở validator: dùng canonical reader, giữ precedence/off/strictness, kiểm tra cycle. Luồng lưu editor liên quan vẫn còn F1. |
| 2. JSON null thành string null | Đạt với dữ liệu modern và null thật; string ID `null` được phân biệt. Chưa bảo toàn đầy đủ source legacy/mixed do F1. |
| 3. Timeline UI/player | Đạt các ca set/clear, malformed khác absent, nil-player, frame canonical và preview trả muộn. |
| 4. Batch Queue dialog | Đạt preflight giữ dialog khi stale/missing, dispatch một lần, CAS race không tạo job/snapshot và không auto-retry. |
| 5. Locale hữu hạn | Đạt các literal trong phạm vi, placeholder, dialog/model special-case và render EN; không coi là đã dịch toàn bộ UI. |
| 6. Mixer rỗng | Đạt mã miền `mix.noAudioInRegion`. |
| 7. Backend thiếu/hỏng | Đạt phân biệt Unavailable/Mismatch ở các fixture, giữ stamp/version/revision và chính sách job. |
| 8. Graph source sai kiểu | Đạt lỗi miền cho input sai; None/valid/off có đối chứng PCM. |
| 9. Cache count | Đạt orphan/shared/missing-file/retry và các guard bảo vệ đã chọn; không phát hiện xóa nhầm nguồn. |
| 10. Nhánh preview dư | Xóa đúng nhánh bị bao phủ; preview/full-render và R1 trong suite chọn vẫn đạt. |

Không phát hiện thêm lỗi được kiểm chứng trong phần còn lại của đợt vá. Không nhận định toàn ứng dụng không còn lỗi hoặc mọi workflow/thiết bị/plugin đã được thử.

## Kiểm chứng chạy mới và tính nguyên vẹn

| Bằng chứng | Kết quả |
|---|---|
| Python: residual boundaries, followup 6.1.2, F1–F4/R1, preview, snapshot graph | **193 passed**, 28,80 giây; [log mới](evidence/antigravity-residual-review/20261219/python-review.log). |
| Swift: Routing/null/Timeline/Queue/cache, preset/region, A/B, role/FIFO, job policy và UI/model | **70 passed = 53 XCTest + 17 Swift Testing**, không failure/skip trong bộ chọn; [log mới](evidence/antigravity-residual-review/20261219/swift-review.log). |
| Source legacy probe | 6 ca đối chứng; 4 tái hiện F1, 2 modern giữ ID. Không cộng các ca này thành test pass của sản phẩm. |
| PCM impact probe | Một field source thay đổi, PCM khác rõ ràng như số liệu F1; không ghi file audio thật. |
| UI smoke review | Một lần render QA phase/parallel/queue, dùng root riêng; ảnh và [OCR](evidence/antigravity-residual-review/20261219/render-smoke/ocr.json) được giữ. Không tự động click toàn bộ UI hoặc chạy lại smoke toàn ứng dụng. |
| Read-only source verification | 1.137 tệp baseline và 26 tệp code/test của bản vá được đối chiếu; không có source/test drift hoặc xóa tệp. HEAD giữ nguyên `df350f6455a731b41e4f4770eb135464eef04b0e`. [Hash proof](evidence/antigravity-residual-review/20261219/read-only-verification.json), [scope gốc](evidence/antigravity-residual-review/20261219/scope.json). |

Các test A/B và role/FIFO tiếp tục đạt; preset/snapshot/job/region và bảo toàn file nguồn có bằng chứng từ các ca chọn. DB QA của F1 sạch integrity/FK nhưng vẫn mất source, vì vậy không dùng kết quả FK sạch để phủ nhận F1. Frozen output cũ không được render lại hoặc sửa trong review.

## Coverage OCR và các loại trừ

| Phạm vi | Tổng | Reviewed | Skipped / excluded | Coverage |
|---|---:|---:|---:|---:|
| Mã sản phẩm của đợt vá mới | 17 | 17 | 0 | **100%** |
| Toàn bộ reviewable_files trong workspace OCR | 157 | 23 | 134 skipped ngoài phạm vi đợt vá | **14,65%** |
| Tệp test thuộc đợt vá | 9 | 0 theo OCR | 9 default_path; chỉ chạy kiểm chứng black box | Không nhận là review mã test |

23 tệp reviewed gồm 17 tệp mã sản phẩm và 6 JSON evidence; JSON được áp dụng rule về tên khóa, còn số liệu/hash được xác minh riêng. OCR preview có tổng 335 entry, trong đó 178 excluded: 25 default_path, 145 unsupported_ext, 8 binary. Markdown báo cáo cũ và ảnh/log không được tính vào coverage review mã; chúng chỉ là tài liệu/kết quả đối chiếu.

Mỗi `(path,status)` trong 157 reviewable entry đều có trạng thái reviewed hoặc skipped với lý do. Không dùng 100% của 17 tệp để nhận đã review toàn bộ workspace đang có các sửa cũ chưa commit. [Preview](evidence/antigravity-residual-review/20261219/preview.json), [rules](evidence/antigravity-residual-review/20261219/rules.json), [checklist](evidence/antigravity-residual-review/20261219/checklist.json), [coverage](evidence/antigravity-residual-review/20261219/coverage.json), [comments đúng schema OCR](evidence/antigravity-residual-review/20261219/findings.json).

## Tác động hành vi đã xác nhận và giới hạn

Các thay đổi đúng chủ đích: cache orphan nay tăng số mục đã dọn; backend có manifest nhưng thiếu binary/library được báo Mismatch ngay thay vì bỏ qua ứng viên; invalid Timeline payload không tái dùng vùng chọn cũ; dialog Queue stale giữ nguyên ngữ cảnh thay vì đóng im lặng. Các thay đổi này phù hợp kế hoạch và không phải finding lỗi mới.

Native audio/UI được chạy ngoài sandbox với `AUTOMIX_QA_ROOT=/private/tmp/automix-residual-review-20261219/qa`; các probe chỉ tạo fixture riêng. Không chạy ứng dụng đang cài, không mở DB sản xuất, không thay volume hoặc dữ liệu người dùng. Probe Swift gọi serializer thực ngoài view đã mount nên có cảnh báo SwiftUI State; với F1, đường onAppear cũng khởi tạo cùng kiểu None từ params bị thiếu, đã đối chiếu mã. Không nhận đã tự động nhấn Save trên toàn bộ giao diện thật.

Kết luận nghiệm thu: cần xử lý F1 và kiểm chứng lại source legacy/mixed trước khi xác nhận yêu cầu bảo toàn dữ liệu đã hoàn tất. Review này dừng ở báo cáo, không tự sửa thêm code.
