# Review bản sửa Save source legacy — 2026-12-19

**Kết luận: chưa phát hiện lỗi cần sửa trong phạm vi bản vá vừa triển khai.** Các hạng mục của kế hoạch đã được đáp ứng trong những trường hợp kiểm chứng dưới đây. Không phát hiện hồi quy ở các luồng liên quan đã kiểm tra; kết luận này không thay thế việc audit mọi chức năng của toàn ứng dụng.

Lượt này chỉ review và kiểm chứng, **không sửa code sản phẩm hoặc test**. Bằng chứng mới nằm trong [thư mục review](evidence/legacy-source-save-review/20261219/).

## 1. Cách review và phạm vi

Dùng [open-code-review-delegate](/Users/teakay/.codex/plugins/cache/open-code-review/open-code-review-codex/1.0.0/skills/open-code-review-delegate/SKILL.md), chế độ **delegation**: OCR chọn file/cấp quy tắc; host phân tích và kiểm chứng. Đã đọc toàn bộ diff HEAD của 5 file sản phẩm, đồng thời tách riêng phần mới bằng baseline trước đợt sửa để không quy các thay đổi cũ thành lỗi mới.

| Coverage | Kết quả |
|---|---:|
| `total_files` thuộc scoped preview | 5 |
| `reviewed_files` | 5 |
| `skipped_files` trong scoped preview | 0 |
| `coverage_rate` | 100% file sản phẩm trong phạm vi |

Preview workspace có 372 ứng viên. Scoped preview loại 367: 172 thay đổi/evidence ngoài phạm vi, 25 đường dẫn loại mặc định, 157 phần mở rộng không hỗ trợ, 13 binary. **Ba file test của bản vá bị OCR loại mặc định**, nên không tính là đã review source test trong coverage trên; chúng được chạy để kiểm chứng, có thêm probe độc lập. Không tuyên bố coverage 100% toàn workspace.

[Scoped preview](evidence/legacy-source-save-review/20261219/preview.scoped.json) · [Rules](evidence/legacy-source-save-review/20261219/rules.scoped.json) · [Checklist 5 file](evidence/legacy-source-save-review/20261219/checklist.json) · [Đối soát mọi entry của preview workspace](evidence/legacy-source-save-review/20261219/workspace-accounting.json)

## 2. Đối chiếu kế hoạch với thực tế

| Yêu cầu | Kiểm chứng | Kết quả |
|---|---|---|
| Hydrate legacy/mixed/modern và giữ source | `StudioUIState.swift:982` hợp nhất từng khóa; `NativeEffectState.swift:6` là helper merge-only. Ma trận mounted Save/reopen kiểm tra cả hai effect. | Đạt |
| Modern ưu tiên theo sự hiện diện, phân biệt null và ID `"null"` | Reader/UI tests; 4 IPC Save ưu tiên modern; probe đổi sang None, ID `"null"`, node khác. | Đạt |
| Giữ mọi tham số chưa chỉnh, precision, hidden knee/makeup, khóa thiếu | `EffectEditorView.swift:344` lọc PATCH bằng touched controls; backend hợp nhất trước khi patch tại `AudioEngineBridge.swift:368`. So sánh toàn bộ object theo baseline độc lập. | Đạt |
| Callback đánh dấu đúng, giữ draft khi VI/EN, reset theo context | Callback source đánh dấu trước return; mounted test đổi slider/toggle/select/source, chuyển ngôn ngữ và effect/target/project. | Đạt |
| No-op vẫn Save `{}`, effect mới giữ default hiện có | `EffectEditorView.swift:361` cho phép patch rỗng riêng effect nguồn hiện có. Test mounted và 6 ca no-op độc lập đi qua IPC/SQLite. | Đạt |
| Dữ liệu hỏng không bị bỏ qua hoặc ghi dở | `EffectEditorView.swift:300,373` chặn trước dispatch; backend từ chối container sai và validate toàn bộ params. UI malformed không gửi lệnh; 26 document sai bị IPC từ chối, giữ project/revision/history. | Đạt |
| Locks, CAS, source đã mất/vòng lặp giữ tính nguyên tử | 2 đổi khóa, 2 revision cũ, 6 nguồn thiếu/tự tham chiếu/downstream bị từ chối; archive và undo/redo không đổi. | Đạt |
| Snapshot/preset/undo/redo và các dữ liệu khác được giữ | Ma trận 6/6, source remap preset, frozen snapshot và project B; hash nguồn đối chiếu độc lập. | Đạt |
| Luồng liên quan vẫn đúng trong phạm vi thử | EQ stable band ID, Routing draft/recovery, region string/null/object, snapshot dependencies; 4 probe Save Pitch/Timing đối chiếu hành vi trước khi tách action. | Đạt |

## 3. Bằng chứng chạy lại

**39/39 test qua**, gồm 36 XCTest và 3 Swift Testing; không có cảnh báo trong log lượt cuối. Các suite: ResidualWorkflow (7), RoutingDraftRecovery (10), EQBandPersistence (2), PostReviewWorkflow (14), ResidualBoundary (3), SnapshotDependency (3).

[Log chạy lại](evidence/legacy-source-save-review/20261219/review-tests.log) · [Ma trận Save/reopen/snapshot/preset/undo/redo mới](evidence/legacy-source-save-review/20261219/rerun-legacy-save-matrix.json)

**Probe độc lập: 28/28 trường hợp qua**, liên kết trực tiếp các thư viện Debug của ứng dụng:

1. **24 ca nguồn** = 2 effect × 3 kiểu lưu × 4 thao tác (không đổi, None, ID `"null"`, node hợp lệ khác). Mount editor, dùng handler nguồn và action Save thật, chuyển VI/EN, gửi IPC, đọc SQLite/canonical reader và xác nhận toàn bộ tham số chưa chỉnh giữ nguyên. Replay cùng request không tăng revision lần nữa.
2. **4 ca action Pitch/Timing** xác nhận cờ permission thực tế của form và đối số action giữ hành vi trước đợt sửa. Form Pitch khóa/không có payload không gửi lệnh như trước; Pitch mở và hai trạng thái Timing giữ mode tương ứng.

[Source probe để tái chạy](evidence/legacy-source-save-review/20261219/ReviewProbe.swift) · [Kết quả từng ca](evidence/legacy-source-save-review/20261219/independent-probe.json) · [Log probe](evidence/legacy-source-save-review/20261219/probe-runtime.log) · [Ghi chú fixture/oracle](evidence/legacy-source-save-review/20261219/probe-method-notes.json)

**Đối chiếu dữ liệu độc lập:** cả hai DB QA có `integrity_check=ok`, `foreign_key_check=0`; hash file nguồn khớp ma trận. Snapshot đã đóng băng có hash nhúng = khóa snapshot = hash canonical tính lại (loại `snapshotHash` khỏi input theo `ProjectSnapshot.build`).

[Đối chiếu SQLite/hash nguồn](evidence/legacy-source-save-review/20261219/sqlite-independent-checks.json) · [Hash snapshot tính lại](evidence/legacy-source-save-review/20261219/snapshot-hash-checks.json)

Ảnh editor từ lượt QA mới: [Phase](evidence/legacy-source-save-review/20261219/source-editor-smoke/87-phase.png), [Parallel](evidence/legacy-source-save-review/20261219/source-editor-smoke/90-parallel.png). Ảnh chỉ chứng minh render; các assertions và dữ liệu SQLite chứng minh việc lưu/giữ liên kết.

## 4. Thay đổi hành vi có chủ ý

- Save effect nguồn hiện có trước đây serialize lại cả form; hiện gửi riêng tham số đã chạm, tránh tự làm tròn hoặc thay giá trị không chỉnh. IPC vẫn nhận object params như cũ. Vị trí: `EffectEditorView.swift:344`.
- Khi không chỉnh gì, Save vẫn gửi `{}` qua transaction hiện có. Với dữ liệu legacy hợp lệ, backend có thể chuyển toàn bộ params đã merge sang trường modern mà giữ nguyên giá trị. Vị trí: `EffectEditorView.swift:361`, `AudioEngineBridge.swift:416`.
- Legacy/container hỏng hiện được báo nguồn chưa xác minh và chặn Save; không đoán thành None hoặc tự bỏ dữ liệu. Vị trí: `StudioUIState.swift:984`, `EffectEditorView.swift:300,549`.

Các thay đổi này đúng kế hoạch, không phải findings lỗi.

## 5. Giới hạn và trạng thái

Không có findings Critical/High/Medium/Low cần báo. [Comments JSON](evidence/legacy-source-save-review/20261219/comments.json) rỗng.

Hash cả 8 file bàn giao khớp evidence triển khai. Mọi file đã tồn tại khi bắt đầu review giữ nguyên hash sau kiểm tra; chỉ thêm báo cáo/evidence review. Không commit/merge/push/build DMG hoặc sửa dữ liệu người dùng.

Đây là kiểm chứng editor đã mount bằng `NSHostingView`, handler/action thật và IPC/SQLite, không phải lượt chuột/bàn phím toàn ứng dụng. Không chạy lại đánh giá chất lượng âm thanh diện rộng vì DSP không thay đổi. Các source đã mất từ trước không được tự suy đoán phục hồi. Không có điểm cần người dùng chốt trong phạm vi bản vá này.

[Tổng hợp coverage, hash và giới hạn](evidence/legacy-source-save-review/20261219/coverage-and-verification.json)
