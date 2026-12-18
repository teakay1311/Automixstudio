# Sửa thông báo asset.permissionRequired — 17/12/2026

Đã triển khai bản sửa theo kế hoạch và câu chữ VI/EN được duyệt. Lỗi import nguồn mất/không đọc được hiển thị thông báo có nghĩa; reference dùng chung key cũng được dịch. Ba ca mục tiêu đạt sau sửa và một lượt regression tập trung đạt **28/28 test method, 0 failure**.

## Thay đổi và phạm vi

| Tệp | Thay đổi của đợt này |
|---|---|
| AudioStudioUI/Sources/StudioDesignSystem/Tokens/StudioLocalization.swift | Thêm đúng một entry asset.permissionRequired vào mỗi errorMapVI/errorMapEN |
| AudioStudioUI/Tests/AudioStudioAppTests/NoticeAndAnalysisTests.swift | Thêm hai test method; mở rộng ca partial import hiện có cho key permission, kiểm asset/track/bus và giữ các biến thể cũ |

VI: **Không thể đọc tệp âm thanh. Hãy kiểm tra tệp còn tồn tại và quyền truy cập.**

EN: **Could not read the audio file. Check that it still exists and that access is allowed.**

Không đổi backend error key, Controller, localizeError/fallback, IPC/schema, cơ chế quyền, FIFO/CAS/idempotency, owner, Save Render State, Routing, model, export hoặc dependency. Production sau khi bỏ hai dòng mới khớp byte với baseline. Chỉ thêm báo cáo/evidence ngoài hai tệp source/test nêu trên; không commit/push/phát hành.

## Bằng chứng trước và sau

Các test mới được chạy trước khi thêm bản dịch: **3 method thất bại với 9 assertion**, đều tại phần thông báo/key chưa dịch. Đối chứng asset.import.failed và assertion graph/revision/integrity đạt. Sau khi chỉ thêm hai mapping, cùng ba method đạt, exit 0.

| Ca | Trước sửa | Sau sửa và điều kiện được kiểm |
|---|---|---|
| Import nguồn mất VI/EN qua handleDroppedFiles → router → Bridge → commitAssetImports thật | Tổng hợp còn asset.permissionRequired | Đúng toàn bộ câu gồm count 0, basename và bản dịch đã duyệt; error flag/persistence, project đang chọn và màn hình mixer giữ nguyên |
| Đối chứng import lỗi asset.import.failed | Đã dịch đúng | Vẫn đúng VI/EN; không đổi graph/revision |
| Partial import, gồm key cũ và permission | Permission chưa được dịch | Giữ phần thành công và revision 1; track-A/asset-A và track-new/asset-new liên kết đúng project/bus; không tạo asset cho phần lỗi |
| Reference thiếu nguồn qua dispatchIntentFromNative | Backend trả key đúng nhưng showError còn raw key | Key backend giữ nguyên; showError dịch đúng khi đổi VI→EN→VI; fallback key lạ giữ nguyên |
| Dữ liệu reference có sẵn | Các assertion dữ liệu đã đạt | Giữ asset-reference, reference-A, intent/referenceId, effect params và revision 1; toàn bộ project archive trước/sau giống nhau |

Test reference stage URL QA không tồn tại, dùng intent hợp lệ đang lưu. Lỗi phát sinh trong prepareAudioAsset trước transaction cập nhật reference, không dùng lỗi schema làm bằng chứng thay thế. Fixture có reference asset/effect sẵn để kiểm bảo toàn dữ liệu, không chỉ kiểm trạng thái trống.

Lượt biên dịch fixture đầu tiên thiếu await khi đọc thuộc tính actor dbURL; đã sửa trong tệp test trước lượt red hợp lệ. Giữ log initial-compile để phân biệt lỗi biên dịch fixture với lỗi ứng dụng đã tái hiện; không tính lượt đó là red test thành công.

## Regression và dữ liệu

| Nhóm chạy một lượt sau khi ca mục tiêu đạt | Kết quả |
|---|---:|
| NoticeAndAnalysisTests | 11/11 |
| RenderAndLocaleTests | 10/10 |
| PostReviewPresentationTests | 7/7 |
| Tổng | **28/28, 0 failure, exit 0** |

Nhóm này kiểm lại owner/FIFO, local action/picker, lỗi analysis, thông báo hết hạn, locale, export presentation/return route và các trường hợp có sẵn. Các biến thể VI/EN trong vòng lặp không được cộng thành test method riêng. Không cộng 3 method của lượt green vào 28 method regression vì chúng được chạy lại trong nhóm này.

Đọc lại **39 DB chính của fixture sau sửa**: 11 từ lượt green và 28 từ lượt regression; không tính bản sao studio.v1.bak.sqlite. Tất cả integrity_check=ok, foreign_key_check rỗng và không có track liên kết thiếu/sai project với asset hoặc bus. Các ca import thất bại toàn bộ và reference so sánh project archive trước/sau ngay trong test; không yêu cầu settings/bookmark hoặc request dedup bất biến toàn DB.

Baseline gồm **690 tệp**. Chỉ hai tệp source/test được phép sửa đổi; **688 tệp còn lại giữ nguyên hash**. QA khớp **170 tệp Swift source/test và Package.swift** với workspace trước/sau. git diff --check và kiểm áp dụng ngược incremental patch đều đạt; chưa thực thi hoàn tác.

## Tái hiện, bằng chứng và hoàn tác

Thư mục [evidence](evidence/import-permission-fix-2026-12-17/) có lệnh/cwd/environment, log và exit riêng cho red, green, regression; database-evidence.json, baseline manifest, QA parity, summary.json và implementation.patch. QA source và AUTOMIX_QA_ROOT cụ thể được ghi trong các command JSON; không chạy trên DB người dùng.

| Tài liệu | Nội dung |
|---|---|
| [red.log](evidence/import-permission-fix-2026-12-17/red.log) | 3 method/9 assertion tái hiện thiếu bản dịch |
| [green.log](evidence/import-permission-fix-2026-12-17/green.log) | Cùng 3 method đạt sau hai mapping |
| [regression.log](evidence/import-permission-fix-2026-12-17/regression.log) | 28 method đạt và thông báo VI/EN thực tế |
| [database-evidence.json](evidence/import-permission-fix-2026-12-17/database-evidence.json) | Integrity/FK, revision, assets/effects và liên kết track–asset–bus của 39 DB chính |
| [summary.json](evidence/import-permission-fix-2026-12-17/summary.json) | Kết quả, phạm vi hash/parity và giới hạn |

Chạy lại regression bằng args/cwd/environment trong regression-command.json khi QA checkout còn tồn tại; nếu tạo bản sao QA mới phải xác nhận source parity và đặt QA root mới. Nếu hoàn tác, kiểm hash hiện tại và gỡ đúng implementation.patch của đợt này; không reset checkout hoặc phục hồi cả tệp từ HEAD vì baseline đã có nhiều chỉnh sửa hợp lệ.

Không chạy GUI smoke, hộp thoại quyền macOS thật, worker/DSP, giải mã/render/export audio hoặc toàn bộ suite. Partial import dùng error response được kiểm soát và DB/CAS thật cho metadata; không coi đó là audio end to end. Kết quả xác nhận phạm vi bản vá và các luồng đã kiểm, không khẳng định mọi chức năng toàn ứng dụng đã chạy thử.

Kết nối Pages trả page_read_forbidden trong lượt triển khai, nên chưa cập nhật được trạng thái Page kế hoạch. Tiếp tục theo nội dung kế hoạch đã được duyệt trong cuộc trò chuyện; không cần người dùng chốt thêm để hoàn thành bản sửa này.
