# Sửa ba lỗi sau review — 16/12/2026

Đã triển khai OCR-01, OCR-02 và OCR-03 theo kế hoạch đã chốt. Không thay schema SQLite, hợp đồng IPC, registry, DSP, Python, native worker, dependency bên ngoài, số phiên bản hoặc bản phát hành. Các thay đổi có trước trong nhánh `codex/antigravity-remediation-20261216` được giữ nguyên ngoài phần sửa có chủ đích của đợt này.

## Kết quả từng lỗi

| Lỗi | Thay đổi | Bằng chứng |
|---|---|---|
| OCR-01: Breath/Noise Reduction từ chối vùng chuỗi | `NativeParameterSchema` chỉ kiểm tra thứ tự frame đối với object đã qua schema; hai hiệu ứng vẫn dùng string/null. Pitch/Timing giữ nguyên object/null và validation. | Test trước sửa thất bại ở sáu lựa chọn hợp lệ; sau sửa lưu qua IPC, tạo snapshot, lưu/áp dụng preset và đọc `paramsJson` cũ đều đạt. Preset nhập ngoài vẫn xóa quyền/tham chiếu theo chính sách cũ. |
| OCR-02: Routing sai tên trường/kiểu edge | UI gửi `groupBusId`; adapter thật giải mã edge thành object và kiểm tra mọi payload trước khi bắt đầu. Một lần Lưu được điều phối qua hàng đợi mutation hiện có, dùng các IPC và transaction cũ. | Gọi hàm UI thật, dùng đúng adapter ứng dụng, xác nhận DB và UI sau hydrate; replay, mở lại, undo/redo đều đạt. GUI lưu bus và send cùng một lần, báo đã lưu hai thay đổi. |
| OCR-03: Xuất xong vẫn ở màn hình chờ | Ngữ cảnh theo project/version/export ID/token; hoàn tất trả về màn hình gốc, hủy dùng màn hình hiện có. Callback cũ chỉ được dọn chính ID của nó. | GUI xuất thành công và lỗi trùng tên đều quay về Mixer, không còn màn hình chờ. Test kiểm tra hủy, xuất lại, hủy muộn, điều hướng, đổi project, callback cũ và thông báo mới. |

Tham số và dữ liệu cũ không được migrate hoặc ghi lại hàng loạt. Các caller snapshot/preset dùng cùng bộ đọc đã sửa. Việc áp dụng preset vẫn tôn trọng khóa và không kế thừa quyền hoặc plugin từ preset nhập ngoài.

## Routing: lỗi giữa chuỗi và dữ liệu liên kết

- `routing.saveDraft` chỉ là hành động nội bộ UI; không thêm wire command. Controller và test dùng chung `IPCCommandRouter.saveRoutingDraft` để chuẩn hóa và thực hiện các lệnh cũ.
- Thứ tự: tắt đường nối → chuyển bus → bật đường nối. Mỗi lệnh có idempotency key riêng; revision kế tiếp lấy từ phản hồi thành công trước đó.
- Dừng ở lỗi đầu tiên hoặc khi ngữ cảnh project thay đổi. Giữ phần đã commit; không rollback ngầm, không tự vượt CAS, không gửi tiếp phần còn lại.
- Chỉ nạp graph một lần sau chuỗi. Trạng thái UI giữ các giá trị mong muốn chưa đạt trong DB; retry dựng danh sách mới và không gửi lại phần đã lưu. Khóa riêng editor và chặn Lưu lặp khi đang xử lý; playback không bị khóa.
- Ca kiểm thử chủ động tạo xung đột bằng kết nối SQLite thứ hai ở từng vị trí đầu/giữa/cuối: số lệnh commit chính xác, không có lệnh sau lỗi, nháp còn lại đúng và retry đạt. Payload sai ở lệnh cuối bị phát hiện trước bất kỳ mutation nào. Kiểm tra khác project, cycle, khóa và target thiếu không tạo thay đổi trái phép.

## Xuất file: quyền sở hữu giao diện

- Chỉ tạo ngữ cảnh sau preflight/hộp thoại nơi lưu. Đóng hộp thoại không tạo export hoặc trạng thái chờ.
- Thành công/lỗi quay lại màn hình làm việc trước lúc xuất theo lựa chọn đã chốt. Màn hình kết quả dùng trạng thái stale hiện tại. Hủy giữ màn hình đã hủy và ngữ cảnh gốc cho Xuất lại; rời luồng hủy hoặc đổi project sẽ giải phóng ngữ cảnh này.
- Callback của export cũ không đổi route, xóa ID của lần mới hoặc ghi đè thông báo mới. Thông báo lỗi không truyền owner cũng nhận quyền sở hữu mới: có test thất bại trước sửa và đạt sau sửa cho trường hợp này.
- Không đổi worker encode, publish, QC, retry, lịch sử hoặc xuất tự động. GUI xác nhận file đã xuất không bị thay khi chọn lại cùng đích; DB ghi một export completed và một export failed.

## Kiểm chứng trên mã cuối

| Kiểm tra | Kết quả | Log/bằng chứng |
|---|---|---|
| Swift: toàn bộ StudioUITests và nhóm backend liên quan | **103 đạt = 55 UI + 48 backend**, 0 lỗi, 0 bỏ qua; gồm 12 test mới | [acceptance-final-v2.log](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/acceptance-final-v2.log) |
| Validator bundle | **26 kiểm tra đạt** | [bundle-validation.log](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/bundle-validation.log) |
| Validator plugin/contract | **12 kiểm tra đạt** | [plugin-validation.log](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/plugin-validation.log) |
| Build Debug AudioStudioApp | Build riêng từ clone QA, cùng nội dung mã sản phẩm bàn giao | [build-final.log](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/build-final.log) |
| GUI và SQLite | Lưu thông số; lưu bus/send; xuất thành công, lỗi trùng tên và đóng hộp thoại; UI trở về Mixer | [GUI DB verification](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/gui-database-verification.json) |

Ảnh GUI: [Routing](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/gui-routing.png), [xuất thành công](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/gui-export-success.png), [xuất thất bại](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/gui-export-failure.png), [lưu hiệu ứng](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/gui-effect-save.png). Các cây accessibility nguyên bản được giữ cạnh ảnh, tên `gui-*.ax.txt`.

Project GUI được tạo bằng IPC và render DSP thật trên dữ liệu riêng trong `gui2/native-app`. Đối chiếu sau GUI: file nguồn giữ nguyên SHA-256; snapshot cũ và hai artifact render giữ nguyên; bus=`qa-group`, send enabled; `breath.region` và `noise_reduction.region` vẫn là `Verse`; SQLite integrity=`ok`, foreign key errors=0. File WAV đã xuất khớp hash ghi trong export completed sau cả lần thử trùng tên.

Một lượt GUI đã được thực hiện. Hủy tác vụ đang chạy, xuất lại và các race được kiểm tra tự động ở backend/UI state; không khẳng định đã bắt được thao tác hủy giữa chừng trên GUI với clip tám giây. GUI kiểm tra các nhánh chức năng trước sửa cuối về quyền sở hữu thông báo không truyền owner; thay đổi cuối này được kiểm tra bằng ca trước/sau, toàn bộ UI suite và build cuối, không lặp smoke GUI.

Không chạy lại ma trận DSP, AI, native plugin hoặc 150 snapshot: các mã đó không thay đổi. Không dùng kết quả những lượt cũ để cộng vào số kiểm tra mới. Không thực hiện Release, DMG, ký, cài đặt, commit hoặc push.

## Các lỗi môi trường và việc hoàn tác

- Log `region-before.log` là ca hồi quy cố ý chạy trên mã trước sửa, không phải lỗi còn lại. `notice-before.log` chứng minh callback xuất cũ ghi đè lỗi mới trước khi sửa quyền sở hữu thông báo.
- Lần compile harness mới đầu tiên thiếu `await` khi đọc URL của DB actor; đã sửa test, không nới kiểm tra sản phẩm. Log được giữ để truy vết.
- Lần tạo fixture GUI đầu bị sandbox chặn phép đọc dung lượng volume và trả `processing.insufficientDiskReserve`. Không hạ ngưỡng an toàn. Chạy fixture riêng với quyền macOS cần thiết đã đạt; `gui-seed-native.log` ghi phiên bản render thực tế. Log acceptance đầu có lỗi fixture này; log acceptance cuối chỉ kiểm tra sản phẩm và đạt toàn bộ.
- Sau khi đóng GUI QA, một lần gọi đọc trạng thái đã khiến công cụ tự khởi động lại app mà thiếu biến môi trường QA. App tạo mới thư mục bootstrap mặc định tại `~/Library/Application Support/AutoMixStudio` lúc 23:23, chỉ có project trống, 0 assets/tracks/effects/jobs/snapshots/versions/exports. Đã đóng tiến trình, kiểm tra creation time và toàn bộ file, rồi **di chuyển nguyên thư mục vừa tạo** vào thư mục bằng chứng `incident-empty-app-support`; không xóa. Đường dẫn mặc định đã trở lại trạng thái chưa tồn tại. Launcher QA tạm đã được khóa cứng vào `AUTOMIX_QA_ROOT` để công cụ mở lại vẫn dùng dữ liệu thử. Không có dữ liệu ứng dụng có trước bị sửa. Chi tiết: [incident](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/gui-relaunch-incident.json), [file manifest](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/gui-relaunch-files.json).

## Phạm vi diff và phục hồi

Mốc trước sửa gồm 504 file, diff có trước và trạng thái Git, lưu tại `/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/baseline`. Đợt này sửa bảy file có sẵn, thêm một file trạng thái workflow và hai file test, cùng báo cáo này. 497 file baseline ngoài phần sửa giữ nguyên; toàn bộ AudioEngine, NativeWorkers, Plugin_Engine, contracts và registries không đổi. Dependency thêm trong Package.swift chỉ nối target test với module StudioScreens đã có.

[implementation.patch](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/implementation.patch) và [changed-files.json](/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/changed-files.json) tách sửa đổi đợt này khỏi các thay đổi có trước. Nếu cần phục hồi, dùng mốc và diff theo từng file; không reset hoặc xóa toàn bộ nhánh đang có thay đổi.

Giới hạn còn lại: chưa kiểm tra toàn ứng dụng trên mọi màn hình, AI inference, nghe A/B nhạc thật, hiệu năng M1 hay installer. Kết luận hoàn tất áp dụng cho ba lỗi và các luồng liên quan có bằng chứng nêu trên.
