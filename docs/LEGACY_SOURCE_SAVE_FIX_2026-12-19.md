# Sửa lỗi Save Effect Editor làm mất source legacy — 2026-12-19

Đã triển khai đúng phạm vi hai effect `offset_phase` / `parallel_compression` và editor `a87_phase` / `a90_parallel`. Các liên kết source legacy, tham số chưa chỉnh sửa và tham số ẩn được giữ qua Save, mở lại, snapshot, preset và undo/redo trong các trường hợp đã kiểm chứng.

## 1. Nguyên nhân và điều chỉnh

| Vị trí | Nguyên nhân | Điều chỉnh |
|---|---|---|
| `StudioUIState.swift` | Hydrate chỉ đọc `params`, không đọc `paramsJson` | Hai effect nguồn hợp nhất legacy và modern theo từng khóa; modern ưu tiên cả khi giá trị là JSON null. Giữ phân biệt null với ID chuỗi `"null"`. |
| `NativeEffectState.swift` | Logic merge canonical cần dùng lại mà không thay đổi layout raw | Tách helper chỉ merge parameters; không chèn bands/defaults và không chuẩn hóa root fields. Reader vẫn xử lý bands/locks như trước. |
| `AudioEngineBridge.swift` | Chỉ đọc legacy khi modern rỗng, sau đó xóa `paramsJson` | Riêng `effect.setParams` của hai effect nguồn bắt đầu từ toàn bộ baseline hợp nhất; kiểm tra locks theo baseline đó, validate toàn bộ kết quả và lưu trong transaction hiện có. |
| `EffectEditorView.swift` | Save serialize lại toàn form có thể thay đổi source hoặc làm tròn tham số không chạm | Effect hiện có chỉ gửi các khóa đã chỉnh bằng slider/toggle/select/source. Save không thay đổi gì vẫn gửi `{}`. Effect mới tiếp tục gửi default đầy đủ như trước. |
| UI/error mapping | Dữ liệu legacy hỏng có thể bị hiểu là không có nguồn | Giữ metadata lỗi riêng cho effect, hiển thị nguồn chưa xác minh và chặn Save trước mọi lệnh. Thông báo VI/EN dùng `effect.invalidParameters`. |

Callback nguồn đánh dấu đã chỉnh trước nhánh return. Hydrate/render/đổi ngôn ngữ không đánh dấu tham số đã chỉnh. Đổi effect/target/project hoặc dữ liệu effect sẽ hydrate lại theo context; đổi VI/EN giữ draft. Các khóa theo dõi chứa project, target, effect và artboard/control.

## 2. Quy tắc dữ liệu được giữ

- `paramsJson` thiếu hoặc JSON null: không có legacy; chuỗi `"{}"`: legacy rỗng hợp lệ.
- Giá trị null bên trong object là parameter null. ID chuỗi `"null"` vẫn là ID, không chuyển thành None.
- Modern thắng theo sự hiện diện của khóa; chỉ khóa thiếu mới lấy legacy. Không tự thêm default vào baseline.
- Legacy không phải chuỗi/null, chuỗi JSON không phải object hoặc JSON sai cú pháp: từ chối Save. Container modern sai kiểu cũng bị từ chối trong Save thuộc phạm vi này.
- Không loại legacy cho tới khi toàn bộ params hợp nhất được xác thực và transaction thành công. Giữ root IDs, mode và các biểu diễn khóa hợp lệ; không migration DB hoặc suy đoán phục hồi liên kết đã mất từ trước.

## 3. Bằng chứng kiểm chứng

**39/39 kiểm thử qua, 0 lỗi, 0 cảnh báo trong lượt cuối**: 36 XCTest + 3 Swift Testing. Build Debug cần cho lượt test đã thành công.

| Nhóm bằng chứng | Kết quả |
|---|---|
| Tái hiện trước sửa ở backend | Test mixed thất bại 7 assertions: mất hai source cùng các tham số legacy không chỉnh. [Log red](evidence/legacy-source-save-fix/20261219/red-backend-reproduction.log). |
| Hai effect × legacy/mixed/modern | 6/6 trường hợp đi từ editor đã mount → action Save → IPC router → SQLite → mở lại → snapshot/preset → undo/redo; source và toàn bộ tham số mong đợi khớp. [Ma trận](evidence/legacy-source-save-fix/20261219/legacy-save-matrix.json). |
| Precision, tham số ẩn, khóa thiếu | Offset/attack có phần lẻ được giữ nguyên; knee/makeup legacy không bị mất; khóa không có trong baseline không bị thêm do Save tham số khác. Root IDs/mode/locks không bị chuẩn hóa ngoài ý muốn. |
| Thao tác UI | Slider/toggle/select/source gửi đúng khóa đã chạm; chọn None và ID `"null"` phân biệt; lựa chọn không hợp lệ không đánh dấu source; VI↔EN giữ draft; context mới bỏ touched keys cũ; effect mới vẫn dùng payload mặc định đầy đủ. |
| Từ chối an toàn | 26 document sai được IPC từ chối với domain error; 2 đổi khóa, 2 revision cũ và 6 source đã mất/tự tham chiếu/downstream bị chặn. Project data, revision và undo/redo giữ nguyên. UI legacy lỗi không gửi lệnh. |
| Ưu tiên modern/null | 4 Save thật xác nhận modern null và ID chuỗi `"null"` thắng legacy; reader/UI cũng kiểm tra null thật và legacy rỗng. |
| Luồng liên quan | Routing draft/recovery, source remap khi áp preset, region string/null/object, EQ band theo stable ID và snapshot dependency đều qua. |
| Dữ liệu liên kết | Hash file nguồn và snapshot đã đóng băng không đổi; project B không đổi; SQLite `integrity_check=ok`, `foreign_key_check=0`. |

[Log lượt cuối](evidence/legacy-source-save-fix/20261219/targeted-tests.log) · [Lệnh chạy và tổng hợp](evidence/legacy-source-save-fix/20261219/verification.json)

Smoke native giới hạn trong hai editor liên quan bằng `NSHostingView`, dùng chính handler của control và action mà nút Save gọi, sau đó kiểm chứng IPC/SQLite. Đây không phải lượt thao tác chuột/bàn phím toàn ứng dụng. Ảnh: [Phase](evidence/legacy-source-save-fix/20261219/source-editor-smoke/87-phase.png), [Parallel](evidence/legacy-source-save-fix/20261219/source-editor-smoke/90-parallel.png). Không chạy lại smoke rộng hoặc đánh giá âm thanh toàn bộ vì thuật toán DSP không thay đổi.

## 4. Phạm vi và trạng thái bàn giao

Baseline lúc được duyệt có **1.198 file**. Chỉ **5 file sản phẩm + 3 file test** thay đổi; **1.190 file baseline còn lại giữ nguyên SHA-256**, bao gồm các chỉnh sửa hợp lệ đã có trước đợt này. Báo cáo/evidence là các file mới phục vụ bàn giao.

[Diff riêng đợt sửa](evidence/legacy-source-save-fix/20261219/approved-scope.diff) · [Manifest trước sửa](evidence/legacy-source-save-fix/20261219/baseline-sha256.json) · [Trạng thái workspace trước sửa](evidence/legacy-source-save-fix/20261219/baseline-status.txt)

Chưa commit/merge/push hoặc build DMG. Không thêm tính năng, dependency, schema hay thay đổi thuật toán/revision DSP. Không có quyết định sản phẩm còn cần chốt cho phạm vi này. Các source đã bị lưu mất trước đợt sửa không được tự phục hồi vì null có thể là lựa chọn có chủ ý của người dùng.
