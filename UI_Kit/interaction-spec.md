# Quy tắc ưu tiên V4.0

Các hành động, tham số, thông báo và state trong `../registries/` và `../contracts/` là nguồn chuẩn; mô tả dưới đây là tham chiếu bố cục trước nâng cấp, không override spec V5. Cài đặt full workspace. Pitch và timing consent tách riêng; CTA theo công việc; tinh chỉnh áp dụng rồi render/QC, không tạo phiên bản trước render; stem list theo model; limiter bypass không tắt QC. 23 artboard bổ sung xem manifest và ui_actions.

# Đặc tả liên kết UI và trạng thái

## 1. Luồng chính
- Dự án mới (01) → chọn/kéo thả file (30) → nhận diện dạng đầu vào (02–04) → xác nhận vai trò (31) hoặc offset (32) chỉ khi không chắc chắn → phân tích → Auto Mix & Master → tiến trình (06) → Kết quả (18) → Xuất (35) → hoàn tất (37).
- Không bắt buộc tải model để dùng DSP. Nếu cần model: 05 → 39 → 40 → 43; nếu không tương thích/lỗi: 41–42 → chọn fallback, thông báo rõ phạm vi giảm. Cài đặt 21 cho phép tải lẻ, tải bộ tương thích, cập nhật (44), gỡ (45).
- Tinh chỉnh theo cảm nhận (29) → xác nhận ý định nếu cần (58/59) → preview → lưu phiên bản → QC (26) → xuất. Kết quả không đạt (50/51/62) → bản hợp lệ trước hoặc giảm can thiệp. Không tự ghi đè file nguồn.
- Chuyên sâu: Tổng quan → Timeline (07), Mixer (08), track inspector (09), hiệu ứng (10–16), Mastering (17), tham chiếu (34), lịch sử (27). Chọn track/bus mở inspector tương ứng. Các tham số thủ công khóa không bị Auto Process ghi đè (70).
- Hàng đợi (19) → thêm (61) → tuần tự một job nặng → hoàn tất (72) hoặc retry (67). Điều kiện tài nguyên (47–49) luôn ưu tiên an toàn máy. Hủy (46) lưu checkpoint hợp lệ; recovery (52), file nguồn mất (53), lỗi file (54).

## 2. Quy tắc trạng thái
- Project: empty → importing → validating → analyzing → ready → queued/processing → reviewing → completed/exported. Failed, cancelled, paused và degraded là trạng thái riêng; không được báo thành công nếu fallback làm thiếu phạm vi xử lý. Không khóa UI khi worker chạy; chỉ khóa thao tác xung đột cùng project.
- Model: not-installed → downloading → paused / verifying → ready; incompatible / failed / update-available / uninstalling. Kiểm tra hệ điều hành, checksum, license và inference smoke test trước ready. Không tự cài bản cập nhật nếu chưa kiểm tra.
- Mỗi project có manifest, graph, params, automation, phiên bản, báo cáo QC và lịch sử model. Thay đổi nguồn/config chỉ invalidate cache phụ thuộc. Các panel đọc cùng project state; mọi thay đổi ghi theo command để undo/redo. Tách trạng thái preview và render cuối.
- Toast (74) dành cho kết quả không cần quyết định; banner có hành động cho lỗi có thể sửa; dialog chặn chỉ cho xóa, quyền chỉnh pitch/timing, lỗi không thể tiếp tục, quyết định fallback hoặc ghi đè. Không dùng màu làm tín hiệu duy nhất; mô tả lỗi phải có hướng khắc phục.
- Báo cáo QC phân biệt chỉ số kỹ thuật đo được và đánh giá cảm nhận chưa xác nhận. A/B bù độ trễ và cân bằng loudness; không giả lập điểm chất lượng.

## 3. Bố cục và accessibility
- Cài đặt (20–25) là trang toàn Workspace, giữ sidebar chính, header 72 pt và tab ngang đến y=121; không có modal bao ngoài hay sidebar phụ. Sáu tab dùng chung layout. Danh sách model có cột chức năng, dung lượng, backend, trạng thái và nút hành động. Các tab cài đặt còn lại dùng hàng mô tả + control (toggle, dropdown, slider, nút mở thư mục hoặc thông tin chỉ đọc). Lưu tự động. Khi hẹp, tab ngang cuộn, danh sách model chuyển cột phụ thành thông tin thứ cấp, không thu nhỏ chữ.
- Hộp thoại model 39–45, 63–64 và dọn cache 57 hiển thị trên trang Cài đặt tương ứng; đóng hộp thoại trở lại đúng tab và trạng thái. Model đang tải/không tương thích/lỗi/cập nhật phải hiển thị đúng trạng thái trong danh sách.
- Sidebar 240 pt, có thể thu gọn (78); main workspace co giãn. Thanh điều hướng project và thanh transport dùng chung. Inspector 450 pt khi mở; ở cửa sổ hẹp chuyển sang sheet hoặc drawer, không ép timeline quá hẹp. Nội dung dọc cuộn; footer hành động cố định.
- Tối thiểu 1024 × 700 pt đề xuất; cần kiểm thử 1280 × 800, 1440 × 900 và lớn hơn. Không tự scale font nhỏ hơn để nhét dữ liệu; text dài xuống dòng, scroll hoặc tooltip, ưu tiên chữ tiếng Việt. Focus ring rõ; hỗ trợ tab/shift-tab, Escape đóng dialog không destructive, Enter thực hiện primary nếu phù hợp. Cmd+N tạo project, Cmd+O nhập, Cmd+S lưu, Cmd+Z/Shift+Cmd+Z undo/redo, Space phát/dừng (không chặn nhập text), Cmd+, cài đặt. VoiceOver label cho icon-only, slider và waveform có mô tả.
- Primary button chỉ một hành động chính tại một thời điểm. Khi đang chạy, thay primary bằng tiến trình và nút hủy. Dialog giữ focus và trả focus khi đóng; dùng native file picker/permission sheet khi cần.

## 4. Ánh xạ chức năng DSP / AI
| Nhóm | Artboard |
|---|---|
| Input, timeline, classification | 01–07, 30–32, 54 |
| Gain, pan, track/bus, routing | 08–09, 15–16, 68, 70 |
| EQ, dynamic EQ, dynamics, de-esser, gate, transient, multiband | 10–11, 69 |
| Restoration, noise, hum, clipping | 12 |
| Pitch, timing, formant | 13, 60 |
| Reverb, delay, stereo, phase, saturation | 14 |
| Masking, sidechain, automation, optimizer | 15–16, 02–06, 33 |
| Mastering, reference, limiter, loudness | 17, 34, 62 |
| A/B, QC, preservation, version, refinement | 18, 26–29, 50–51, 58–59 |
| Model manager, install / update / uninstall / license | 05, 21, 39–45, 63–64, 66, 71 |
| Resource manager, recovery, batch | 19, 22, 24–25, 46–49, 52–53, 57, 61, 67, 72 |
| Playback, export, format, stems | 23, 35–38, 65, 73 |
| Project, search, rename/delete | 01, 28, 55–56 |
| Component states, menus, tokens, compact | 74–78 |

## 5. Giới hạn và nghiệm thu
UI kit là artboard tĩnh. Cần bổ sung interaction thật, native file picker, dữ liệu runtime, các biểu đồ theo dữ liệu âm thanh, engine DSP/AI, persistence, benchmark trên M1 16 GB và kiểm thử khả dụng. Các panel nâng cao thể hiện nhóm thông số; chi tiết từng control cần được gắn với schema tham số thật của engine và giới hạn model khi lập trình. Không được để số liệu minh họa xuất hiện như số đo thực tế.

## 6. Bổ sung V4.0 — ưu tiên áp dụng nếu khác nội dung V2.2

### Điều hướng và ngữ cảnh
- Workspace duy nhất: Tổng quan, Mixer, Mastering, Kết quả. Cài đặt toàn Workspace, tab ngang. Inspector theo đối tượng, không chiếm màn hình mặc định; màn hình effect editor sử dụng đồ thị chuyên biệt, control ở bên phải; nút Lưu thông số lưu draft (không render toàn bài). Nghe thử nhanh ở transport, Auto Mix & Master là hành động chạy toàn pipeline. Chỉ một nút chính trong mỗi trạng thái; nút phụ không tự chạy pipeline.
- 92 Chọn công việc: Mix & Master, chỉ Mixing, chỉ Mastering, chỉ phục hồi, chỉ tách nhạc. Điều kiện: Mixing cần track có thể mix; stereo có thể tách nếu được phép; chỉ tách yêu cầu model tương thích; chỉ Mastering không cần tách. Đầu ra: master, pre-master, stereo phục hồi hoặc stems tương ứng. Bản đã render được đánh dấu lỗi thời nếu thay nguồn/thiết lập (94). Không âm thầm xuất bản lỗi thời.
- 93/115: lưu preset theo mục tiêu/chính sách, không mặc định sao chép thông số tuyệt đối từ bài khác. 29: thanh cảm nhận và yêu cầu ngôn ngữ tự nhiên cập nhật cùng một intent; không cộng dồn hiệu ứng trùng. Khi yêu cầu mơ hồ, hiển thị 59. 95–109: trạng thái hiển thị tại chỗ; khi đang chạy chỉ khóa mutation gây xung đột, playback/điều hướng vẫn hoạt động. Không dùng dialog cho trạng thái recoverable. 37/72: thông báo hoàn tất; 47/48: banner và checkpoint.

### Điều khiển DSP chi tiết
| Artboard | Module | Đặc tả tương tác |
|---|---|---|
| 09 | Nhóm hiệu ứng | Mở từng nhóm, hiển thị trạng thái Auto/Manual/Off và lock |
| 10,79 | EQ tĩnh/động | Band CRUD, chọn filter, frequency, gain, Q; detector, threshold, range, ratio, attack/release. Frequency hợp lệ dưới Nyquist, Q dương. |
| 11,80,81,82,83,90,91 | Dynamics | Compressor, multiband, de-esser, gate/expander, transient, parallel, sidechain; detector/GR, crossover tăng dần; dry/wet 0–100%; ratio và thời gian không âm, validate theo thuật toán. |
| 12 | Restoration | Noise, hum, click, clip, DC, plosive, breath, dereverb; chỉ bật nếu phân tích có căn cứ; test A/B. |
| 13,88 | Pitch & timing | Key/scale, strength, retune, formant, vibrato, offset, stretch, vùng chọn. Pitch/timing nghệ thuật tắt; quyền chỉnh riêng từng tính năng; control phụ disabled khi tắt. |
| 14,84,85,86,87 | Không gian/tone | Reverb, saturation, delay, stereo/Mid-Side, phase. Delay sync quy đổi theo BPM; kiểm tra mono, bù latency; chỉ căn phase nguồn liên quan. |
| 15,91 | Routing/masking | Nguồn detector, track đích, bus, dải tần, range, attack/release; từ chối vòng lặp routing. |
| 16 | Automation | Thêm/xóa điểm, vùng chọn, smoothing, lock; lưu đường cong, tránh discontinuity. |
| 17,89 | Mastering | Mục tiêu loudness, ceiling true peak, limiter, oversampling, EQ/dynamics, reference. Nếu không khả thi giảm mục tiêu và báo 62. |
| 07,08 | Timeline/Mixer | Track riêng biệt, offset, vùng chọn, zoom, chiều cao, group/bus, solo/mute, FX, gain/pan; undo/redo. |

Tất cả control: Auto sinh đề xuất, Manual lưu giá trị và lock nếu chọn, Off bypass; không reset trạng thái hiệu ứng giữa chunk. Lưu tham số cập nhật graph/version; preview vùng chọn và bù độ trễ; full render tạo bản mới; QC kỹ thuật là điều kiện bắt buộc, nghe A/B cho chất lượng nghệ thuật. Các slider trong artboard là ví dụ vị trí, không định nghĩa min/max tuyệt đối. Schema DSP thật phải khai báo type, unit, min/max, step, default, dependency và disabled reason, đồng bộ từ engine.

### Model, runtime và tài nguyên
- 21/110: danh sách model, download/pause/resume/verify/unpack/ready/update/incompatible/error/remove. Không tự tải mọi model, kiểm tra hệ điều hành, license và dung lượng trước; 39/40/43/44/45. 111: kiểm tra runtime, cài dependency tương thích không qua Terminal, smoke test. Chỉ dùng model đã vượt kiểm tra. Các trạng thái trong 110 là mẫu độc lập, không phải một cài đặt thật.
- 22: RAM/CPU/GPU/memory pressure phải lấy từ runtime; một job AI nặng, giảm tải/tạm dừng bắt buộc. 24: cache/model/project/export tách biệt; dọn cache không xóa nguồn. 25/111/113: diagnostics, cập nhật, license, log. 112 reset setting không xóa dữ liệu. 116 phím tắt. 19 hàng đợi: reorder job đang chờ, pause all, cancel job đang chạy và retry lỗi; không reorder job đã chạy/đã xong.

### Responsive & accessibility
- 118–122: canvas kích thước thật. <=1100 pt dùng sidebar icon rail 64 pt; giữ nhãn VoiceOver/tooltip, mở overlay danh sách dự án khi cần. 1280: sidebar 220 pt; 1440: 240 pt; lớn: giới hạn tối đa chiều rộng nhóm control, waveform/track list co giãn. Tab ngang scroll khi cần. Ở màn hình hẹp metadata model xuống dòng, action vẫn ở bên phải; inspector chuyển sheet/drawer; không scale chữ. Sidebar thu gọn giữ đủ tạo/tìm/queue/project/settings; 78 là mẫu 1440. Các vùng nội dung scroll riêng, transport cố định; dialog max-width=min(size, viewport-32), max-height=viewport-32 và cuộn phần thân.
- 117: normal, hover, selected, disabled, loading, invalid, focus, lock, tooltip, toast/banner. Disabled có lý do, không kích hoạt khi click/keyboard. Tab order theo reading order, focus trap và trả focus modal, keyboard điều khiển slider, text tương phản tối thiểu 4.5:1 cho chữ thường. Native UI kiểm thử VoiceOver, full localization (vi/en), text dài, cỡ chữ accessibility; SVG không thể chứng minh các yêu cầu này.

### Nghiệm thu V4.0
- Kiểm thử luồng 3 loại đầu vào, 5 công việc, preview, render, fallback, A/B, export nhiều loại và xung đột tên. Kiểm thử từng action với engine thật; UI không hiển thị số demo như số đo. Cần benchmark M1 16 GB và kiểm thử trên macOS thực tế. Không chấm 10/10 khi chưa có kết quả nghiệm thu tương tác, tính khả dụng, dữ liệu và hiệu năng.


## V5 Plugin
Artboard 146–150: library / detail popup / batch progress / empty / paused. Bốn cột, không inspector; progress trên table; checkbox và mọi action giữ stable grid. Xem Plugin_Engine/PLUGIN_SPEC.md §11 và plugin_ui_actions.json. Không dùng SVG thử nghiệm trước đó.
