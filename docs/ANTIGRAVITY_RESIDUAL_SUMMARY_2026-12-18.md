# Tổng hợp tồn đọng Antigravity — lượt kiểm tra lại 18/12/2026

**Antigravity nêu 9 nhóm tồn đọng và 1 mục dọn mã**, sau khi gộp các nhận xét trùng nhau. Đây là tổng hợp lượt phản hồi mới khoảng **15:55–15:57 ngày18/12/2026**, không lấy lại toàn bộ danh sách của báo cáo sáng cùng ngày.

Đã đối chiếu các đoạn mã được chỉ ra và thấy chúng còn khớp nhận xét. Lượt tổng hợp này chưa chạy test/probe/GUI để tái hiện độc lập, chưa sửa code; các nhận định dưới đây được ghi rõ là kết quả Antigravity và quan sát tĩnh. Thứ tự đề xuất ưu tiên dựa trên tác động đến luồng sử dụng và dữ liệu, không phải kết quả chấm lại severity bằng runtime.

## 1. Các luồng nên ưu tiên xem xét

| # | Vấn đề Antigravity nêu | Tác động | Vị trí hiện tại |
|---|---|---|---|
| 1 | Routing bỏ qua nguồn lưu theo định dạng cũ `paramsJson` | Kiểm tra `.source` đọc thẳng `params`, nên có thể bỏ sót nguồn không còn tồn tại hoặc cạnh gây vòng lặp đối với dữ liệu legacy. | `StudioBackend/Core/RoutingGraph.swift:78`; so với parser chung `NativeEffectState.read`. |
| 2 | Effect Editor đổi JSON null thành chuỗi `"null"` | Mở effect có source rỗng rồi lưu khi không sửa dropdown có thể gửi source sai, bị `effect.sourceUnavailable`, làm thao tác lưu thất bại. | `StudioFixtures/StudioUIState.swift:984–985`; `StudioScreens/Effects/EffectEditorView.swift:193–194,286–295`. |
| 3 | Nút “Vùng chọn” không đồng bộ lại state giao diện | Chỉ dispatch set/clear; handler cập nhật player nhưng không cập nhật `liveSelectionStartSec/EndSec`. Nút/highlight/overlay có thể không phản ánh vùng đang được player dùng. | `TimelineWorkspaceView.swift:67–77`; `StudioBackendController.swift:418–433`. |
| 4 | Dialog thêm vào hàng đợi đóng dù không thêm được job | Dialog đóng trước khi xác thực; khi project thiếu hoặc revision thay đổi, nhánh batch add không dispatch và không báo lỗi. | `StructuredDialogView.swift:260,355–358`, dialog `a61_batch_add`. |
| 5 | Dịch EN còn thiếu hoặc không khớp khóa | Có thông báo/nhãn còn tiếng Việt trong chế độ English; khóa automation dùng “Thời điểm” nhưng bản dịch khai báo “Thời gian”. | `CustomDialogsPartB.swift:166`; `StudioLocalization.swift:136`; cùng Queue, license, sort, Track Inspector, checkbox/dialog. |

Các nhận xét trùng đã gộp: Timeline đồng thời được Antigravity đánh dấu H7 sửa một phần và regression mới; localization xuất hiện trong L9 và danh sách regression; mỗi nhóm chỉ đếm một lần. M15 còn tồn đọng riêng `a61_batch_add`, không kéo lại phần rename/automation đã sửa.

## 2. Các vấn đề nhỏ hơn và tình huống biên

| # | Vấn đề Antigravity nêu | Tác động/giới hạn | Vị trí |
|---|---|---|---|
| 6 | Mix danh sách track rỗng còn trả lỗi tự do | Trả `No tracks to mix` thay vì mã miền thống nhất `mix.noAudioInRegion`; liên quan cách hiển thị/bản địa hóa lỗi. | `AudioEngine/mixer.py:752–753`, L3 còn một phần. |
| 7 | Thiếu `libsndfile.1.dylib` chưa được chuyển thành lỗi miền | `backend_path` chưa xét thư viện; bước đọc hash có thể ném FileNotFoundError thay cho lỗi backend rõ ràng. Đây là trường hợp bundle thiếu/hỏng, không phải chứng cứ bundle QA hiện tại bị thiếu. | `AudioEngine/pitch_time.py:17–30`. |
| 8 | Graph nhận source sai kiểu có thể ném TypeError | Source là dict/list sẽ lỗi khi tra membership thay vì `effect.sourceUnavailable`. Đây là phòng vệ đầu vào sai kiểu ở engine; cần xét validator/caller trước khi coi là lỗi người dùng gặp qua UI. | `AudioEngine/graph.py:588–594`. |
| 9 | Đếm số mục cache đã xóa chưa chính xác | Đếm hàng bị xóa trong `cache_entries`; artifact không có hàng tương ứng có thể đã xóa nhưng counter không tăng. Chưa có bằng chứng từ nhận xét này về xóa nhầm hoặc mất nguồn. | `StudioBackend/Storage/CacheCleanup.swift:117–119`. |
| 10 | Nhánh preview offset_phase không thể chạy tới | Đã return True ở nhánh bao quát phía trên. Đây là mục dọn mã dư, chưa phải lỗi chức năng cần mở rộng đợt vá. | `AudioEngine/snapshot_renderer.py:78,83–84`. |

## 3. Trạng thái kiểm chứng và liên hệ bản vá R1

Antigravity báo Python/Plugin_Engine **1.252 passed,23 skipped**; log Swift chạy toàn bộ kết thúc thành công. Các số này thuộc lượt Antigravity, không phải test chạy mới của lượt tổng hợp này. Các test bị skip là giới hạn bằng chứng, không tự động trở thành lỗi sản phẩm.

Không đưa các mục Antigravity xác nhận FIXED trở lại danh sách tồn đọng. Phần lớn các mục trên thuộc UI/routing hoặc các nhánh lỗi biên của các sửa trước; chưa có bằng chứng rằng lỗi ngưỡng bypass R1 tái phát. Năm tệp mã R1 hiện vẫn khớp SHA256 của lượt review R1 gần nhất. Giữ nguyên sự phân biệt: review R1 có phạm vi5/5 tệp của bản vá, còn lượt Antigravity kiểm tra rộng hơn.

## 4. Nguồn mới nhất được dùng

Thư mục hội thoại AutoMixStudio: `/Users/teakay/.gemini/antigravity/brain/f4235eea-8b75-477d-aea1-1e2a38073dfe/`.

- Frontend/Native verifier: `.system_generated/messages/5e9519b8-5e68-41a5-9805-af6af291c92c.json`, timestamp `2026-12-18T08:57:44Z`.
- AudioEngine verifier: `.system_generated/messages/ffd1bd65-d8e4-48f4-8ad3-1c4ac4b25f1c.json`, timestamp `2026-12-18T08:56:59Z`.
- StudioBackend verifier: `.system_generated/messages/cd627273-1020-423d-8ffa-c49c15d1758d.json`, timestamp `2026-12-18T08:55:53Z`.
- Test results: `.system_generated/messages/b82b9cd8-468f-41db-8321-3ab72cf08fb9.json` và `8a042f33-e915-43b4-b621-c7b930d28d8d.json`.

File `full_audit_report.md` trong thư mục này vẫn có mtime khoảng10:59, nên không coi đó là báo cáo follow-up15:57. Kết quả mới hơn17:23 ở thư mục Antigravity khác thuộc **Skill Hub**, đã loại khỏi tổng hợp AutoMixStudio.

Chưa lập kế hoạch sửa hoặc thực thi các mục trên trong lượt này.
