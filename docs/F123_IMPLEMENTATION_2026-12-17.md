# Hoàn tất sửa F1–F3 — 17/12/2026

Đã triển khai đúng ba finding của `OPEN_CODE_REVIEW_FOLLOWUP_2026-12-17.md`. Người dùng duyệt kế hoạch và đề xuất khuyến nghị: khởi động lại chỉ ghi nhận lần tự xuất bị gián đoạn, người dùng thử lại qua cơ chế hiện có. Không tự xuất file trong recovery.

## Thay đổi và bằng chứng

| Finding | Thay đổi thực tế | Nghiệm thu mới |
|---|---|---|
| F1 — yêu cầu tự xuất biến mất trước claim | `ExportPublication.swift`: recovery nhận committed/enabled chưa claim, quét jobs bằng cursor từng trang 1.000 hàng; lấy lease, đọc lại scope/version/snapshot/spec và cập nhật export + dedup + job trong một transaction. Giữ kết quả terminal thực, ID/key/session của initial attempt và liên kết retry child. | 7 `ExportRecoveryCompletionTests` đạt: reopen/replay; rollback ghi dở; eligibility/WARN/FAIL; giữ terminal/dedup; lease bận và hơn 1.000 candidate; conflict; retry dùng version/spec gốc sau khi project thay đổi. |
| F2 — Save của A sửa UI của B | `StudioBackendController.swift`: chụp requested/committed revision và ngữ cảnh; xác minh PID/token/revision sau await; không khôi phục stale/route cũ khi có thay đổi mới. Helper kiểm lại sau history, giữ hydration revision mới hơn, bảo vệ notice owner. Bỏ tải history trùng ở Save. | 7 `SaveCompletionTests` chạy controller thật đạt: A→B, A→B→A; đổi project trong await history bằng barrier; revision mới hơn; thông báo/route/version mới; inspect lỗi; hydrate lỗi không đè thông báo; Save qua backend thật giữ document ngoài revision và không tạo Undo. |
| F3 — Release bỏ assert nhưng báo PASS | Chỉ sửa fixture/runner native: CHECK luôn chạy, đếm đủ 11, negative sentinel phải exit 73 đúng marker; positive sai trả lỗi ra runner. Kiểm source/object provenance trước compile/link. | Release flags vẫn có `-DNDEBUG`; positive thực thi 11/11, sentinel exit 73. Đảo expected value trong fixture QA làm runner exit 73, không in PASS; fixture QA được khôi phục. |

Chỉ thêm một test target nội bộ `AudioStudioAppTests`; access seam và các test controller nằm trong `#if DEBUG`. Không thêm API public hoặc hành vi Release. Các tệp test mới:

- `AudioStudioUI/Tests/StudioBackendTests/ExportRecoveryCompletionTests.swift`.
- `AudioStudioUI/Tests/AudioStudioAppTests/SaveCompletionTests.swift`.

## Kết quả kiểm chứng cuối

| Bộ kiểm tra | Kết quả |
|---|---|
| UI — RoutingDraftRecovery, FollowupRoutingAndNotice, RenderAndLocale | **20/20 XCTest đạt**. |
| Backend — AntigravityRemediation, ExportRecoveryCompletion, PlanPhase4And5 | **41/41 XCTest đạt**. |
| Controller SaveCompletion | **7/7 XCTest đạt**. |
| Public queue.add → render → QC → auto-export WAV | **1/1 workflow Swift Testing đạt**, 6,575 giây; QC **10/10 PASS**, initial export completed, file đích tồn tại, project revision không đổi do render/export. |
| Native Release fixture | **11 CHECK đạt**, sentinel và mutation đều bị phát hiện đúng exit 73. |

Tổng cuối: **68 XCTest + 1 workflow thực = 69 test đạt, 0 thất bại**; trong đó 14 regression mới. Native được tính riêng. Không dùng số pass của lượt review trước thay cho kết quả này.

Lượt sandbox trước đó: toàn bộ XCTest đạt nhưng workflow bị `processing.insufficientDiskReserve`. Đã kiểm tra cùng Foundation API: sandbox trả available=0, ngoài sandbox trả 492.545.482.889 byte, dù filesystem còn hơn 400 GiB. Chạy lại ngoài sandbox trên dữ liệu QA riêng đã đạt; **không sửa ResourceManager hoặc hạ ngưỡng bảo vệ**. Log lượt bị chặn được giữ cùng log cuối, không tính nó là pass.

## Liên kết dữ liệu, phạm vi và tính toàn vẹn

Recovery không render/encode/publish, không ghi file âm thanh đích và không xóa journal. File lease nội bộ cạnh DB là cơ chế bảo vệ hiện có. Job render vẫn completed/partial; initial outputExport không đổi sang kết quả của retry child.

Đối chiếu hash trước/sau trên baseline **551 tệp**: chỉ **5 tệp hiện có** thay đổi, **546 tệp còn lại nguyên hash**; thêm **2 tệp regression** và báo cáo/bằng chứng của đợt này. Những chỉnh sửa hợp lệ trước đó được giữ nguyên. Cả **125 tệp production source UI/Swift**, **45 tệp test Swift** và **2 tệp test native** của bản QA khớp workspace, không có tệp thừa/thiếu/lệch trong các nhóm đó. Ba fixture QA cũ ngoài workspace đã chuyển sang thư mục phục hồi tạm trước lượt kiểm chứng cuối.

SQLite evidence từ **7 DB fixture QA**: integrity_check đều `ok`, foreign_key_check đều rỗng. Các regression so sánh dữ liệu project/version, dedup và outcome terminal trước/sau; ca rollback xác nhận không để lại attempt hoặc dedup ghi dở.

Cơ chế bảo vệ #10 còn nguyên: `autoRange: null` cho `parametric_eq.frequency` và `limiter.ceiling`. Source native production không thay đổi; SHA-256 binary PluginWorker trước/sau vẫn:

`d3a9fcbb7772c3c40902fbeb1f97d860d3c6c464d4f837224b9ad199fb80d844`.

Không thêm schema, migration, IPC, dependency, màn hình hoặc nút mới. Thư mục dữ liệu ứng dụng mặc định vẫn không tồn tại trước/sau; runtime dùng dữ liệu QA/tạm. Không commit, push, đóng gói installer hoặc phát hành.

## Bằng chứng có thể kiểm tra

Tất cả đường dẫn dưới đây nằm trong `docs/evidence/f123-remediation-2026-12-17/`:

| Tệp | Nội dung |
|---|---|
| `swift-verified.log`, `swift-final-command.json` | Lệnh, source QA, kết quả cuối 69 test và QC thực. |
| `swift-regression-final.log`, `disk-probe.json` | Lượt workflow bị sandbox chặn và đối chứng dung lượng; không phải kết quả nghiệm thu cuối. |
| `native-final.log`, `native-compile-command.json` | 11 CHECK, sentinel và compile flags Release thực tế. |
| `native-mutation-final.log`, `native-final-result.json` | Expected value cố ý sai khiến runner exit 73, không báo PASS. |
| `qa-source-verification.json`, `qa-database-evidence.json`, `guard10.json` | Hash parity, dữ liệu liên kết/SQLite và cơ chế bảo vệ #10. |
| `baseline-manifest.json`, `incremental-manifest.json`, `implementation-only.patch`, `summary.json` | Baseline, đúng 7 tệp code/test của đợt này, bản vá riêng và tóm tắt máy đọc được. |

Đã chạy `git diff --check` đạt. Đã kiểm tra `git apply --reverse --check docs/evidence/f123-remediation-2026-12-17/implementation-only.patch` đạt; chỉ kiểm tra khả năng hoàn tác, **chưa áp dụng hoàn tác**. Bản sao baseline đầy đủ ở `/private/tmp/AutoMixStudio-F123-izk7rojp/baseline`; dữ liệu tạm có thể bị hệ thống dọn sau này.

## Giới hạn kiểm chứng

Không chạy GUI smoke, 150 snapshot, Python toàn bộ, tải model, thử lại plugin AU/VST thật hoặc build installer/Release ứng dụng. Đường đại diện dùng controller thật với barrier/stub điều khiển race, Save qua DB/router thật và một workflow render/xuất WAV thực. Native fixture dùng flags Release; điều đó không được trình bày thành kiểm thử GUI/Release toàn ứng dụng.

Không phát hiện thất bại còn lại trong bộ kiểm tra cuối và các luồng liên quan đã nêu. Kết quả này không phải bảo đảm mọi cấu hình hoặc mọi tính năng ngoài phạm vi đều không lỗi.
