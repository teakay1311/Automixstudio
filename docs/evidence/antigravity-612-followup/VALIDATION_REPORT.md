# Báo cáo kiểm tra bundle V6.0 / UI V5.0

Kiểm tra tự động trên dữ liệu thiết kế, schema và file; không phải nghiệm thu ứng dụng.

| Kiểm tra | Kết quả | Chi tiết |
|---|---|---|
| SVG manifest | PASS | 150 |
| SVG XML | PASS | 150 parse successfully |
| UI mapping | PASS |  |
| Unique parameter IDs | PASS | 189 |
| DSP defaults/ranges | PASS | 32 groups; 189 parameters |
| All board references | PASS |  |
| All parameter/action links | PASS |  |
| Notification code uniqueness | PASS | 151 |
| Notifications/locale/action refs | PASS | 151 events; VI/EN nonempty; variable declarations |
| Command binding references | PASS | 634 action records; 144 command definitions |
| JSON schemas | PASS | 4 Draft 2020-12 schemas structurally valid |
| Snapshot fixture | PASS | valid against domain schema |
| IPC positive/negative fixtures | PASS | valid start accepted; fractional intensity rejected |
| IPC idempotency guard | PASS |  |
| SQLite bootstrap | PASS |  |
| State matrix closure | PASS | 9 axes |
| Master style weights | PASS |  |
| Unverified releases blocked | PASS |  |
| Preview parity | PASS |  |
| Task-aware master CTA | PASS |  |
| Missing model fallback | PASS |  |
| Compressor new controls | PASS |  |
| One refine action | PASS |  |
| Separate consent | PASS |  |
| Dynamic EQ positive range | PASS |  |
| Limiter safety copy | PASS |  |

## Chưa kiểm thử
- Chưa chạy engine DSP, model, SwiftUI/AppKit, VoiceOver, resize tương tác hoặc benchmark Apple M1.
- Action registry kiểm tra tham chiếu và required-field binding; không chứng minh mọi action đã có adapter thực thi. Các response result adapter-specific còn cần type-level implementation/test.
- Model release URL/hash/license chưa được khóa; downloadEnabled=false cho đến khi có release đã xác minh.
- Các ngưỡng thuật toán và bộ profile là đề xuất cần hiệu chỉnh với bộ dữ liệu và nghe A/B.
- Kiểm tra SVG tĩnh không chứng minh đầy đủ không có lỗi căn chỉnh, tooltip, label overflow hay trạng thái chưa vẽ; dynamic controls từ registry.
- Không chấm 10/10 sản phẩm trước release gate.
