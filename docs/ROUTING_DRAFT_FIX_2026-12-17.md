# Sửa bản nháp Routing — OCR2-01 — 17/12/2026

Đã sửa lỗi cache giữ ID track/bus/đường nối đã mất, khiến phần Routing còn hợp lệ không lưu được và mở lại dự án vẫn bị chặn. Phạm vi: 4 file nguồn, 2 file test và báo cáo này. Không đổi backend, IPC, schema database hay dependency. Không commit/push/phát hành.

## Hành vi sau sửa

- Graph database được chấp nhận xác định đối tượng và liên kết hiện hữu; các chỉnh sửa mới nhất trên UI được ưu tiên so với cache của bản nháp lỗi.
- Khôi phục và ghi lại cache đã đối soát: giữ mục hợp lệ khác giá trị DB; bỏ mục mất track/bus/edge và bỏ các mục DB đã phản ánh. Không tự gán bus, thay ID hay tạo liên kết.
- Chỉ đối soát sau mọi bước tải dự án có thể phát sinh lỗi. Graph Routing thiếu bảng, sai ownership, sai liên kết hoặc có vòng lặp không được dùng để loại nháp. Giữ nguyên kiểm tra khóa/vòng lặp/CAS khi lưu.
- Batch đang chạy giữ snapshot và operations gốc. Completion chỉ ghi nhận đúng batch, không xóa các giá trị mới hơn hoặc cache của batch mới. Retry tạo batch mới từ graph/revision hiện tại và chỉ gửi phần còn cần lưu.
- Cảnh báo Việt/Anh nằm ngay trong Routing, gắn theo project, không thay toast. Refresh/mở lại không phục hồi ID đã loại. Cảnh báo được xóa khi lần lưu tiếp theo hoàn tất và không còn phần mới hơn chưa lưu; trường hợp 0 lệnh không ghi DB hay lịch sử undo.
- Chỉ bảo toàn vòng đời nháp đã lưu thất bại/đang chờ; không thêm tính năng lưu bền mọi chỉnh sửa chưa lưu.

## Vị trí thay đổi

- `Sources/StudioFixtures/LiveWorkflowState.swift`: chụp chỉnh sửa mới, đối soát cache, kiểm tra graph trước khi đối soát và completion theo batch.
- `Sources/StudioFixtures/StudioUIState.swift`: điểm capture/restore trong clear/hydrate; cảnh báo theo project. Chặn revision lùi chỉ khi cần bảo vệ cache Routing; giữ hành vi tải phiên bản hiện có khi không có cache này.
- `Sources/StudioScreens/StatesAndDetails/LiveRoutingRows.swift`: cảnh báo trong phần Routing.
- `Sources/StudioDesignSystem/Tokens/StudioLocalization.swift`: bản dịch cảnh báo.
- `Tests/StudioBackendTests/PostReviewWorkflowTests.swift`: thêm 4 ca hồi quy IPC/SQLite.
- `Tests/StudioUITests/RoutingDraftRecoveryTests.swift`: thêm 10 ca vòng đời/cache/ownership/cảnh báo.

Các đường dẫn trên tương đối với `AudioStudioUI/`.

## Kiểm chứng tự động trên mã cuối

**124 test case đạt, 0 thất bại, 0 bỏ qua**: 103 kiểm thử bàn giao + 14 hồi quy mới trong repository + 7 kiểm chứng độc lập chỉ có ở bản QA. Đây là bộ tập trung, không phải toàn bộ suite của ứng dụng. Build Debug của `AudioStudioApp` đạt.

| Tiêu chí | Bằng chứng |
|---|---|
| Lỗi gốc được tái hiện trước sửa | `before.log`: 2 ca thất bại, 3 assertion; không dispatch được lệnh hợp lệ, gồm sau mở lại dự án |
| Xóa track/edge rồi lưu phần còn lại | 2 ca độc lập cũ chuyển sang đạt; ca mới kiểm tra IPC thật, DB, mở lại, batch mới và giá trị cuối |
| Mất bus đích không tự remap | Ca mới giữ bus thực tế trong DB, chỉ gửi các chỉnh sửa khác còn hợp lệ |
| Partial save không gửi lại phần đã commit | 3 ca track/edge/bus bắt đầu bằng prefix đã commit 1 lệnh, gây CAS ở lệnh tiếp theo; retry lần lượt chỉ còn 1/2/2 lệnh |
| Nháp mới thắng cache cũ; completion cũ không xóa nháp mới | Test UI cho refresh, clear/reopen, đổi project, batch mới và thay đổi sau khi chụp snapshot |
| Graph cũ/hỏng không làm mất nháp | Test revision thấp, JSON hỏng, thiếu bảng, sai project, sai liên kết, vòng lặp; thêm ca lỗi intent ở bước cuối của hydrate |
| Nhánh lỗi cuối hydrate được bảo vệ | `late-hydration-before.log`: 1 ca thất bại với 2 assertion trên bản sửa trung gian; ca này đạt trong mã cuối |
| Cảnh báo đúng chỗ và không ảnh hưởng notice khác | Test Việt/Anh, theo project, refresh lặp và giữ nguyên toast/owner; ảnh/AX GUI bên dưới |
| Đối soát/0 lệnh không ghi DB | So sánh toàn archive trước/sau, revision giữ nguyên, lịch sử undo/redo rỗng |
| Liên kết dữ liệu và lịch sử được giữ | Nguồn âm thanh có SHA256 không đổi; snapshot không rỗng và phiên bản lịch sử giữ nguyên; project B không đổi; undo/redo sau retry đạt; SQLite integrity=ok, khóa ngoại không vi phạm |

Nhóm hồi quy cũ đạt gồm Region, Export, trạng thái phiên bản, typed Routing, undo/redo, render/export/playback separate-only, plugin pin/restore, batch và worker ownership. Các log ghi đầy đủ tên ca và kết quả.

## Một luồng GUI QA

Trên database QA riêng, mở Routing có một mục nháp trỏ tới track đã mất và một chỉnh sửa bus hợp lệ. Đã thấy cảnh báo trong Routing, lưu 1 thay đổi thành công, cảnh báo biến mất; mở lại dự án vẫn giữ tuyến đã lưu và không phục hồi nháp lỗi.

SQLite xác nhận revision **15→16**, bus của track **qa-group→bus-master-qa-post-review**; snapshot, phiên bản và bảng artifact giữ nguyên, `integrity_check=ok`, không vi phạm khóa ngoại.

Cách cô lập: bundle có launcher cố định `AUTOMIX_QA_ROOT` vào thư mục QA. Một hook tạm chỉ trong controller của bản QA tạo trạng thái cache lỗi cho ca GUI; hook đã được hoàn nguyên và không chuyển vào workspace. Thao tác Lưu qua UI dùng handler/database thật. Lỗi CAS/xóa đối tượng đã được kiểm chứng riêng bằng IPC thật trong các test tự động.

Ảnh GUI được chụp trước điều chỉnh cuối chuyển restore đến cuối hydrate; thay đổi cuối bảo vệ nhánh tải thất bại, được test riêng và chạy lại toàn bộ bộ tập trung trên mã cuối. Không lặp smoke GUI.

Giới hạn: dataset GUI chỉ sao chép SQLite, không sao chép các file audio kết quả theo đường dẫn tương đối, nên thông báo thiếu mix/master xuất hiện lúc mở dự án. Không sửa mã ngoài phạm vi để xử lý fixture này và không dùng ca GUI để khẳng định khả năng nghe/playback. Các test backend dùng nguồn QA thật riêng. Không kiểm tra thiết bị âm thanh vật lý. Thư mục dữ liệu ứng dụng mặc định vẫn không tồn tại; không dùng dữ liệu ứng dụng thật.

## Bằng chứng và tái chạy

Thư mục bằng chứng: `/private/tmp/AutoMixStudio-routing-fix-ni2ndv0b`.

- [Kết quả cuối 124 test](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/acceptance-final-v4.log>) và [tổng hợp](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/test-summary.json>).
- [Tái hiện trước sửa](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/before.log>), [nhánh lỗi cuối hydrate](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/late-hydration-before.log>).
- [Ảnh trước lưu](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/gui/routing-before.png>), [sau lưu](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/gui/routing-after.png>), [mở lại](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/gui/routing-reopened.png>) và [đối chiếu DB GUI](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/gui/verification.json>).
- [Patch riêng của lần sửa](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/implementation.patch>), [tính toàn vẹn workspace](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/workspace-integrity.json>), [build cuối](</private/tmp/AutoMixStudio-routing-fix-ni2ndv0b/build-final-v4.log>).

Trong bản sao QA, chạy từ `AudioStudioUI/` với `AUTOMIX_QA_ROOT` trỏ tới thư mục QA riêng:

```sh
swift test --disable-sandbox --filter 'StudioUITests|PostReviewWorkflowTests|AntigravityRemediationTests|RemediationRegressionTests|WorkerOwnershipRegressionTests|Review2EvidenceTests'
swift build --disable-sandbox --product AudioStudioApp
```

Bản workspace có 117 test thuộc filter trên; 7 test `Review2EvidenceTests` nằm trong bản QA của vòng review trước. Lệnh đầy đủ cùng cache paths và QA root được lưu tại `commands.txt` trong thư mục bằng chứng. Không chạy GUI bằng executable trần nếu chưa cố định QA root.

Các log `acceptance-final.log`/`-v2.log` là kiểm tra trung gian: một lỗi biên dịch ở test truy cập trường internal đã sửa bằng API công khai; guard revision quá rộng đã được thu hẹp theo cache Routing, bảo toàn test trạng thái phiên bản. Chỉ dùng `acceptance-final-v4.log` làm kết quả mã cuối.
