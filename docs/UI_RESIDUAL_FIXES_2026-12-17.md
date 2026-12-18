# Sửa 5 tồn dư UI và thông báo — 17/12/2026

**Đã triển khai đủ 5 nhóm theo kế hoạch đã duyệt. Lượt cuối 52/52 test mục tiêu đạt, 0 thất bại.** Chỉ thay đổi 5 tệp production và 2 tệp test; 627 tệp baseline còn lại giữ nguyên hash. Chưa commit/push/phát hành.

Kế hoạch: [Sửa 5 tồn dư UI và thông báo trong AutoMixStudio](https://chatgpt.com/space/page_a253fa93abd48191b7b4f171a6708058). Người dùng đã duyệt đề xuất dùng hộp thoại tải model hiện có. Không thêm màn hình, tính năng, dependency, target hoặc framework.

## Vấn đề và nguyên nhân

| Nhóm từ Antigravity | Nguyên nhân đã truy nguồn | Bản sửa thực tế |
|---|---|---|
| 1. Thao tác cục bộ/Hủy picker làm mất thông báo đang chờ | handleUICommand nhận owner trước khi biết có thực hiện tác vụ; export panel còn nhận thêm owner ngay khi mở | Ba lệnh plugin cục bộ giữ owner. Phân loại picker theo command/payload; chỉ nhận owner khi xác nhận thao tác. Giữ exportPresentationToken và claimExportNotice. |
| 2. Lỗi phân tích là raw key/toast thường | analysis.run gán error vào toastMessage; helper tự ghi success không owner; import ghép raw error rồi luôn báo success thường | Hai caller nhận và giữ owner. Helper trả error key, không tự phát success; caller dùng showError hoặc summary thành công. Partial import giữ dữ liệu thành công và danh sách lỗi đã dịch. |
| 3. Nút thiếu model không khớp hành động | Live dùng nhãn chờ model/DSP nhưng callback luôn processing.start | Thiếu model ở separate_only mở a39_model_download bằng openModelDialog, nhãn Tải model/Download model. Không tự tải hoặc đổi task. |
| 4. Nút lưu Routing mang nhãn Thêm kết nối | Footer dùng trực tiếp nhãn fixture dù callback là LiveRoutingRows.save | Live dùng Lưu Routing/Save Routing; callback và snapshot fixture giữ nguyên. |
| 5. Thiếu bản dịch và fallback | Một số literal/key chưa có map; footer không qua t; fallback ghép cmd.failed không có bản dịch | Thêm 24 chuỗi enMap và 9 key lỗi ở mỗi errorMapVI/EN; dịch title tại nơi hiển thị. Bốn nhánh fallback dùng operation.failed/processing.failed khi key nil/rỗng, vẫn ưu tiên key thật của backend. |

Môi trường kiểm chứng: macOS arm64, Apple Swift 6.4.2, build/test Debug trên bản QA riêng. `toolchain.json` ghi phiên bản và đường dẫn cụ thể. Không thay backend analysis/import/export, schema, IPC, FIFO/CAS, DSP, native, public API hoặc guard #10.

## Phạm vi tệp

| Tệp production | Phần thay đổi |
|---|---|
| `AudioStudioUI/Sources/AudioStudioApp/StudioBackendController.swift` | noticeOwner phân loại picker; owner sau OK ở QC/diagnostics/preset; import nhận owner trước khi chờ FIFO; phân tích/summary có guard; fallback và prompt stem |
| `AudioStudioUI/Sources/StudioFixtures/StudioUIState.swift` | Ba lệnh plugin cục bộ vào tập giữ owner |
| `AudioStudioUI/Sources/StudioScreens/CoreFlows/OverviewWorkspaceView.swift` | Tái sử dụng task label và action thực của footer để xử lý đúng thiếu model; helper nội bộ dùng kiểm chứng |
| `AudioStudioUI/Sources/StudioScreens/StatesAndDetails/DetailPageView.swift` | Nhãn Routing Live, dịch primary/secondary title và nút đọc thông báo |
| `AudioStudioUI/Sources/StudioDesignSystem/Tokens/StudioLocalization.swift` | Các mục dịch đã xác minh; không sửa/xóa key có sẵn |

Test được thêm vào `RenderAndLocaleTests.swift` và tệp mới `NoticeAndAnalysisTests.swift` trong target có sẵn. Controller chỉ bổ sung hai seam nội bộ trong `#if DEBUG` để chờ/giữ FIFO bằng async barrier; không có trong Release. Không tạo service hoặc abstraction để giả lập AppKit.

## Hành vi và phần liên quan đã bảo toàn

**Thông báo:** closeDetail/selectRows/copyLog không chiếm owner. Các cửa vào audio import/export, preset import, diagnostics export không path và QC export giữ owner trước panel; đường có destPath/path thực thi và export.cancel tiếp tục nhận/claim owner như tác vụ thực. Preset import đã có begin sau OK nên không thêm begin trùng. Import qua callback và drag/drop cùng nhận owner tại enqueue, trước khi chờ mutation FIFO; completion không thể chiếm lại thông báo mới.

Hủy chọn stem, cảnh báo QC, thư mục hoặc Save panel không nhận owner mới hoặc tạo live export. Không phục hồi owner cũ khi Hủy. Preflight error kiểm PID/selection/presentation token/owner trước khi hiện; beginLiveExport vẫn là nơi tạo owner của lần xuất thực. QC/diagnostics success và catch sau await được scope owner; late cancellation/returnRoute/retry hiện có giữ nguyên.

**Phân tích và import:** giữ `analyzeProjectTracks -> String?`, force flag, request/CAS và các guard revision. Helper không tự ghi success. Khi refresh sau analysis không thành công, caller không báo success; refreshPresets cũng trả trạng thái để summary import preset không xóa lỗi refresh. Đây là phụ thuộc trực tiếp của việc giữ thông báo có nghĩa sau await; không đổi helper hydrate dùng chung.

Import giữ nguyên số file thành công, basename/thứ tự lỗi và các track/asset đã ghi. Chỉ dịch error fragment trước khi ghép tên file. Partial dùng error notice để không tự mất như success; không rollback phần thành công. Summary tiếng Anh dùng “Files imported: N.” để giữ đúng ý và tránh sai ngữ pháp ở N=1. Summary phức hợp dùng ngôn ngữ lúc tạo; không thêm tính năng dịch lại toàn bộ summary đang mở khi đổi ngôn ngữ. Lỗi key đơn và nhãn tiếp tục đổi ngôn ngữ bằng cơ chế hiện có.

**Model và Routing:** đang xử lý vẫn mở Hủy; có model hoặc task khác vẫn dispatch processing.start với profile cũ. Đóng model dialog giữ project/revision/selected version/route/Routing draft. Nhãn/footer được dịch ở lớp trình bày; command, payload, enum và ID không đổi. Các case detail chưa có action vẫn giữ nguyên, không nối tính năng mới. Snapshot Mode tiếp tục dùng nhãn mẫu “Thêm kết nối” và “Chờ lựa chọn model / DSP”.

`localization-manifest.json` liệt kê đủ 24 chuỗi UI mới, 9 key lỗi VI/EN, không key cũ nào bị thay/xóa. Gồm 5 literal đã gọi t nhưng thiếu enMap, nhãn DetailPageSpec, summary/prompt của các luồng được sửa. Ba summary preset/QC/diagnostics là chuỗi trực tiếp của các sibling Import/Export cần scope owner, nên được dịch cùng đợt. Không ép danh mục thành “12 chuỗi” theo con số chưa liệt kê trong báo cáo Antigravity.

## Tái hiện và kiểm chứng giả thuyết

Giả thuyết được kiểm theo thứ tự: nhận owner quá sớm; helper/caller phân tích bỏ qua ownership/error presentation; nhãn và fallback không qua cùng bản dịch. Các phép kiểm chạy trên controller/state thật cùng router handler điều khiển kết quả, DB SQLite thật và graph project/asset/track/master-bus hợp lệ.

| Lượt kiểm | Kết quả | Cách diễn giải |
|---|---|---|
| Đối chứng đã sửa fixture | **6 test thất bại, 60 assertion**, exit 1 | Trong QA, phục hồi đúng Controller, StudioUIState và Localization từ baseline trước sửa; view helper hiện tại giữ để biên dịch nhưng không được 6 probe này thực thi. Xác nhận lỗi owner/phân tích/fallback và bản dịch trên fixture hợp lệ. |
| Kiểm riêng controller sau chỉnh fixture | **9/9 đạt**, exit 0 | Gồm partial import, FIFO, preflight classification, analysis notice và fallback |
| Lượt cuối toàn bộ nhóm mục tiêu | **52/52 đạt**, exit 0 | Source QA khớp workspace; số test liệt kê bên dưới |

Lượt đầu đã có lỗi fixture: thiếu bus master khiến SQL INSERT...SELECT không tạo track, nên không được dùng số 76 assertion ban đầu làm bằng chứng lỗi ứng dụng. Đã bổ sung bus/master graph và XCTUnwrap để chặn test tiếp tục nếu fixture không hợp lệ; sau đó chạy lại đối chứng baseline và bản sửa. Giữ cả log ban đầu lẫn log đối chứng đúng để kiểm tra được quá trình.

Build cũng bắt một tham chiếu task label dùng chung còn sót khi tách CTA và yêu cầu isolation trong async barrier của test. Đã giữ taskLabel dùng chung, dùng vòng for-await cho barrier, không tắt kiểm tra compiler hoặc giảm assertion. Các log trung gian được giữ; chúng không tính vào kết quả pass cuối.

## Kết quả nghiệm thu mới

| Bộ test trong lượt cuối | Pass / tổng | Nội dung liên quan |
|---|---:|---|
| NoticeAndAnalysisTests | **9/9** | Ba local commands; phân loại 7 picker; payload thực thi/cancel; errors VI/EN/persistent; newer notice/project switch; refresh failure; bốn nhóm fallback; partial import và FIFO |
| RenderAndLocaleTests | **10/10** | Nhãn/error map; nút model thực dùng trong footer; Live/Snapshot; các kiểm ngôn ngữ và payload có sẵn |
| PostReviewPresentationTests | **7/7** | Export success/failure/retry/late cancellation, new notice/current stale, route và partial Routing |
| RoutingDraftRecoveryTests | **10/10** | Valid edits, pruning, cache, partial ACK, cycle/lock/project isolation |
| FollowupRoutingAndNoticeTests | **3/3** | Background reads/notice và các footer Save/Undo/import hiện có |
| SaveCompletionTests | **13/13** | Save freshness/legacy/historical, revision, selection/history await và notice |
| **Tổng** | **52/52** | **0 failure** |

Đây là 12 test method mới trong phạm vi hiện có: 9 controller và 3 UI; các biến thể dữ liệu trong method không được tính thành nhiều test độc lập. Lượt riêng 9/9 không cộng thêm vào 52. Hai target khác không có test khớp filter, không được tính là đã kiểm toàn bộ backend hoặc snapshot.

**DB:** đọc lại 21 SQLite fixture của NoticeAndAnalysisTests trong `qa-final` bằng kết nối read-only: tất cả integrity_check=ok, foreign_key_check rỗng. Năm fixture nhập metadata qua `mutateProject` với CAS thật tăng revision 0→1; từng fixture giữ track-A/asset-A/master-A và thêm đúng track-new/asset-new cùng project A. Tập graph liên kết được lưu trong `database-evidence.json`.

Các handler import/analysis điều khiển response và cập nhật metadata bằng DB thật; không decode file `/qa/*.wav`, không chạy worker phân tích/DSP hoặc ghi audio trong các ca này. Vì backend không đổi, các fixture nhằm chứng minh pipeline UI/notice/CAS/linkage, không được trình bày thành import/render âm thanh end to end.

## Bằng chứng và hoàn tác

Trong [thư mục evidence](evidence/ui-residual-fixes-2026-12-17/):

| Nhóm | Tệp |
|---|---|
| Kế hoạch/baseline | `approved-plan.json`, `baseline-manifest.json`, `baseline-status.txt`, `baseline-head.txt`, `baseline-environment.json` |
| Đối chứng đúng | `corrected-baseline-fixture.swift`, `corrected-red-command.json`, `swift-red-corrected.log`, `corrected-red-exit.txt` |
| Nghiệm thu cuối | `green-final-command.json`, `swift-final.log`, `final-exit.txt`, `qa-source-parity.json`, `toolchain.json` |
| Dữ liệu/chuỗi/phần bất biến | `database-evidence.json`, `localization-manifest.json`, `protected-logic.json`, `guard10.json`, `worker-hash.json` |
| Diff/khả năng hoàn tác | `incremental-manifest.json`, `implementation-only.patch`, `git-diff-check.txt`, `patch-reverse-check.txt`, `summary.json` |

QA khớp **173 tệp**: 125 source Swift/UI, 46 tệp test Swift và 2 tệp native test. Baseline có **633 tệp**: 6 tệp baseline thay đổi có chủ đích, 627 tệp nguyên hash, thêm 1 tệp test mới. Chỉ thêm báo cáo/evidence ngoài 7 tệp code/test đã nêu. Baseline bản sao đầy đủ còn tại `/private/tmp/AutoMixStudio-UIResidual-fix-ntedjvll/baseline`; thư mục tạm có thể được hệ thống dọn.

Nhánh project.save và toàn bộ refreshCurrentProject được so trực tiếp với baseline, nguyên văn không đổi. Backend F1 recovery/export, native/F3 và registry vẫn nguyên hash. QA PluginWorker SHA-256 vẫn `d3a9fcbb7772c3c40902fbeb1f97d860d3c6c464d4f837224b9ad199fb80d844`; hai autoRange guard #10 vẫn null. Không chạy lại native fixture/live plugin probe trong đợt UI này.

`git diff --check` và `git apply --reverse --check` cho patch riêng đều exit 0. Đây là kiểm tra khả năng hoàn tác, chưa áp dụng hoàn tác; không reset checkout hoặc xóa dữ liệu. Thư mục dữ liệu ứng dụng mặc định không tồn tại trước/sau.

## Giới hạn và phòng ngừa hồi quy

Không chạy GUI smoke, tương tác NSOpenPanel/NSSavePanel thật, tải model, DSP/render/WAV, Python toàn bộ, 150 snapshot, AU/VST thật hoặc installer/Release app. Phần picker được kiểm qua cùng hàm phân loại owner dùng bởi controller, state/context tests và rà trực tiếp các nhánh OK/Hủy/await; không gọi đó là GUI reproduction. Nút model được gọi qua cùng method mà footer sử dụng, kiểm bằng state và command log.

Các test mục tiêu được giữ trong repository để bắt lại lỗi owner/phân tích/nhãn/dịch. Trong phạm vi bằng chứng trên, chưa ghi nhận failure còn lại. Kết quả không phải bảo đảm mọi cấu hình hoặc mọi tính năng ngoài phạm vi đều không lỗi.
