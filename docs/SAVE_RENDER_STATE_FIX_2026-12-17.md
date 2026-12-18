# Sửa gộp trạng thái render sau Lưu — 17/12/2026

Đã triển khai kế hoạch đã duyệt cho phần F2 còn sót. Sau refresh, Save giữ trạng thái render đã hydrate có căn cứ; không còn phục hồi cờ UI cũ một cách vô điều kiện. Chỉ sửa **StudioBackendController.swift** và bổ sung test vào **SaveCompletionTests.swift**; các thay đổi hợp lệ trước đó được giữ nguyên.

## Thay đổi thực tế

| Phần | Điều chỉnh |
|---|---|
| Nguồn trạng thái | Publication modern, selected/current version và invalidation đã hydrate luôn thắng state UI cũ. SelectedID=nil không dùng ngoại lệ legacy. |
| Tương thích legacy | Helper private chỉ nhận đúng nhánh legacy revision fallback, version thuộc đúng project, raw publication field hợp lệ. Giữ phân biệt thiếu/null/false và identity ID/owner/snapshot/versionRevision. Không fingerprint cả graph hoặc đưa project revision vào source identity. |
| Save-only | Chỉ giữ fresh khi có căn cứ trước Save, nguồn render không đổi, CAS tăng đúng một revision và PID/token/selected/historical/workspace còn phù hợp. Không phục hồi wasStale=true. |
| Results | Hai route.results khác riêng payload stale được coi cùng workspace cho ngoại lệ legacy. Không tự đổi tab hoặc chọn version. |
| Guard hiện có | Giữ một request Save, kiểm committed revision sau await, bảo vệ notice owner, history và revision mới hơn. Không đổi hydrate chung, FIFO/CAS hoặc backend publication. |

Khi kiểm tra tính tương thích, phát hiện điều kiện chỉ so `projectRevision == versionRevision` trước mỗi Save sẽ làm legacy fresh thành stale ở **lần Save thứ hai**, dù không đổi audio. Đã thêm một bằng chứng fresh nhỏ trong bộ nhớ controller, gắn đúng selection, source và revision vừa xác minh. Nó cho phép chuỗi Save-only tiếp tục giữ fresh; không ghi metadata vào DB, không giữ toàn graph và không áp dụng sang selection mới hoặc nguồn/revision không khớp. Đây là phần bảo toàn hành vi Lưu liên tiếp trong cùng phạm vi F2.

## Kiểm chứng mới

| Lượt | Kết quả |
|---|---|
| Mã cũ + regression mới | 12 test controller chạy; 4 test method thất bại với 25 assertion, bắt được ghi đè state, fallback không đủ căn cứ và legacy Results bị stale do Save-only. |
| Đối chứng Lưu liên tiếp với bản sửa trung gian | Lần Save thứ hai/thứ ba thất bại 4 assertion; xác nhận cần giữ bằng chứng fresh cho chuỗi Save-only. |
| Bản sửa cuối — controller | **13/13 SaveCompletionTests đạt**, gồm 6 test method mới với các biến thể dữ liệu. |
| Bản sửa cuối — UI liên quan | **20/20 đạt**: RenderAndLocale, RoutingDraftRecovery, FollowupRoutingAndNotice. |
| Bản sửa cuối — F1 recovery | **7/7 ExportRecoveryCompletion đạt**. |
| Native Release fixture hiện có | **11 CHECK đạt** và negative sentinel trả đúng exit 73; runner/binary không sửa. |

Tổng XCTest cuối: **40 đạt, 0 thất bại**, tiến trình exit 0. Native được tính riêng. Không cộng số pass từ các vòng triển khai/review trước vào kết quả này.

Những ca được kiểm gồm:

1. Publication cùng revision commit trong refresh trên Overview, Mixer, Mastering và Results; sau đó chọn Results vẫn có trạng thái fresh đúng.
2. Metadata modern đổi true→false/false→true hoặc UI cũ vốn sai; hydrate không bị state cũ đè lại.
3. Legacy thiếu một/hai field, null; fresh Save-only được giữ, bao gồm Results payload tự đổi. Snapshot/presence/owner không khớp, sai kiểu, graph không rõ hoặc user đổi workspace không được dùng để phục hồi fresh.
4. Legacy đang stale và selected historical vẫn stale, giữ selected version. Save thực liên tiếp ba lần vẫn fresh, không thêm publication field hoặc sửa version DB; selection mới không nhận bằng chứng cũ.
5. Các guard A→B/A→B→A, await history, revision mới hơn, notice mới, refresh lỗi, Undo/Redo và Routing tiếp tục đạt.

## Bằng chứng và tính toàn vẹn dữ liệu

Trong [thư mục bằng chứng](evidence/save-render-state-fix-2026-12-17/):

| Tệp | Nội dung |
|---|---|
| [swift-red.log](evidence/save-render-state-fix-2026-12-17/swift-red.log), [consecutive-red.log](evidence/save-render-state-fix-2026-12-17/consecutive-red.log) | Phép kiểm thực sự phát hiện lỗi trên mã cũ/bản trung gian. |
| [swift-final.log](evidence/save-render-state-fix-2026-12-17/swift-final.log), [green-command.json](evidence/save-render-state-fix-2026-12-17/green-command.json) | Log cuối 40 test và lệnh/cwd/QA root thực tế. |
| [native-regression.log](evidence/save-render-state-fix-2026-12-17/native-regression.log) | 11 CHECK và sentinel của runner hiện có. |
| [qa-database-evidence.json](evidence/save-render-state-fix-2026-12-17/qa-database-evidence.json) | 4 fixture commit render và 1 fixture Lưu legacy liên tiếp: project/version/job và kiểm tra SQLite. |
| [qa-source-parity.json](evidence/save-render-state-fix-2026-12-17/qa-source-parity.json) | Bản QA khớp 125 source Swift/UI, 45 test Swift và 2 test native. |
| [baseline-manifest.json](evidence/save-render-state-fix-2026-12-17/baseline-manifest.json), [incremental-manifest.json](evidence/save-render-state-fix-2026-12-17/incremental-manifest.json) | Hash trước/sau, đúng hai tệp code/test của đợt này. |
| [implementation-only.patch](evidence/save-render-state-fix-2026-12-17/implementation-only.patch) | Patch riêng để review/hoàn tác đợt sửa, giữ các sửa cũ. |
| [reachability.md](evidence/save-render-state-fix-2026-12-17/reachability.md), [summary.json](evidence/save-render-state-fix-2026-12-17/summary.json) | Giới hạn đường phát sinh và tóm tắt máy đọc được. |

Baseline **585 tệp**: chỉ hai tệp đã duyệt đổi hash, **583 tệp còn lại nguyên hash**. Chỉ thêm báo cáo và bằng chứng của đợt này. Cả năm fixture DB có integrity_check=`ok`, foreign_key_check rỗng. Test Save thật so sánh document ngoài revision, version và history; test Lưu liên tiếp xác nhận không chèn currentVersionId/renderStale vào dự án legacy.

Không sửa schema, IPC, dependency, ResourceManager, backend render/export hoặc logic native. Guard #10 vẫn null cho hai autoRange đã chốt. SHA-256 PluginWorker vẫn là `d3a9fcbb7772c3c40902fbeb1f97d860d3c6c464d4f837224b9ad199fb80d844`. Dữ liệu ứng dụng mặc định không tồn tại trước/sau; runtime chỉ dùng DB và đường dẫn QA/tạm.

Đã chạy `git diff --check` và `git apply --reverse --check` với patch riêng, đều đạt. Đây chỉ là kiểm tra khả năng hoàn tác, chưa áp dụng hoàn tác. Baseline đầy đủ còn tại `/private/tmp/AutoMixStudio-SaveRender-hg8ujnm1/baseline`; thư mục tạm có thể được hệ thống dọn.

## Giới hạn xác minh

Fixture publication sử dụng Save/controller/finishRenderJob thật nhưng dựng snapshot/job và điều khiển thứ tự hoàn tất bằng DB. Không chạy admission/DSP/GUI end to end trong ca này. Rà nguồn xác nhận FIFO và CAS chặn chuỗi render r0 hoàn tất sau Save tăng lên r1 tự publish thành r1; queue dialog cũng truyền reviewed revision. **Chưa xác minh đường GUI một cửa sổ thông thường gây ra tổ hợp fixture**; không trình bày phép kiểm này như một GUI reproduction.

Không chạy thêm GUI smoke, render/xuất audio, Python toàn bộ, 150 snapshot, model download, plugin AU/VST thực, installer hoặc Release ứng dụng. Chỉ native fixture dùng flags Release. Không commit/push/phát hành.

Trong phạm vi các kiểm chứng trên, chưa ghi nhận thất bại còn lại. Kết quả này không phải bảo đảm mọi cấu hình hoặc mọi tính năng ngoài phạm vi đều không lỗi.
