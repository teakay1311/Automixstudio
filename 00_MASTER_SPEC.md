# Audio Studio Master Specification V6.0 — Plugin integration

**Quy tắc ưu tiên:** Phần Plugin V6.1 ở cuối tài liệu và `Plugin_Engine/IMPLEMENTATION_CONTRACT.md` ghi đè chỉ các nội dung liên quan Plugin, snapshot v2 và UI Plugin. V5 native DSP/model/project vẫn áp dụng. Các bản ghi V5 được giữ nguyên.

# AUDIO STUDIO — MASTER SPECIFICATION V5.0

**Đặc tả sản phẩm, kiến trúc kỹ thuật, xử lý âm thanh, UI/UX, dữ liệu, trạng thái và nghiệm thu**  
Ngày: 08/12/2026 | Đối chiếu: Audio Studio UI Kit V4.0 (145 SVG) + đặc tả Auto Mixing & Mastering V3.0  
Nền tảng mục tiêu: MacBook Pro Apple M1, 16 GB unified memory, SSD 1 TB.  
Ngôn ngữ mặc định: tiếng Việt; tiếng Anh tùy chọn. Giao diện sáng, tối giản lấy cảm hứng từ ChatGPT.

## 0. Cách sử dụng tài liệu

Đây là đặc tả thống nhất để thiết kế và lập trình ứng dụng, không phải báo cáo rằng ứng dụng đã hoạt động. Tài liệu này thay thế các quyết định mâu thuẫn trong các bản mô tả trước; UI Kit V4.0 là tham chiếu trực quan, không phải nguồn của thông số DSP thật. Mọi waveform, RAM, phiên bản model, % tiến trình, LUFS và trạng thái cài đặt trên SVG chỉ là dữ liệu minh họa. Khi có khác biệt: yêu cầu an toàn và bất biến dữ liệu > tài liệu này > đặc tả tương tác của kit > hình minh họa. Không tự loại bỏ tính năng chỉ vì SVG không vẽ hết; dùng component dùng chung và các trạng thái được quy định tại đây.

- **BẮT BUỘC**: phải hoạt động thật trước khi nghiệm thu phạm vi tương ứng. **TÙY CHỌN**: có thể tắt, nhưng phải cung cấp đúng khi được tích hợp. **THỬ NGHIỆM**: không là dependency của đường xử lý chính; không hiện như chức năng sẵn sàng nếu chưa qua kiểm thử.
- Các giá trị số DSP, ngưỡng RAM, tốc độ, số vòng tối ưu là **giá trị khởi tạo hoặc mục tiêu nghiệm thu đề xuất**, không phải benchmark hay chuẩn thẩm mỹ phổ quát. Điều chỉnh sau khi đo trên M1; ghi phiên bản profile. Mọi chức năng chưa có backend phải được đánh dấu chưa khả dụng, không mô phỏng thành công.
- V5 cập nhật trực tiếp SVG V3.0 thành UI Kit V4.0 (145 artboard). Phụ lục A và `registries/ui_actions.json` ánh xạ mọi artboard. `01_EXECUTION_RULES.md` quy định ngưỡng/thuật toán, registry và schema là nguồn chuẩn cho key, đơn vị và command. Khi có xung đột, yêu cầu an toàn > schema/registry cho hợp đồng dữ liệu > quy tắc thực thi V5 > mô tả cấp cao > SVG minh họa.
- Chưa có phiên bản macOS thực tế, chưa chạy engine hay benchmark trên máy người dùng, chưa xác minh đầy đủ license/checkpoint. Không khóa cứng phiên bản runtime, URL tải trọng số, SHA-256 hoặc số đo tốc độ khi chưa kiểm chứng. Model Manager phải kiểm tra release cụ thể, có phương án DSP độc lập.

## Mục lục

1. Phạm vi và nguyên tắc sản phẩm
2. Kiến trúc và hợp đồng module
3. Điều hướng, design system và tương tác
4. Dự án, file nguồn, timeline và player
5. Phân tích âm thanh và ra quyết định
6. AI Model Manager và xử lý AI
7. DSP: đặc tả từng hiệu ứng, tham số và thuật toán
8. Mixing, automation, routing và tối ưu
9. Mastering và nhạc tham chiếu
10. QC, phiên bản, tinh chỉnh theo cảm nhận/ngôn ngữ
11. Pipeline cho ba đầu vào, năm công việc, ba chế độ
12. Xuất file và hàng đợi
13. Cài đặt, runtime, tài nguyên, lưu trữ và chẩn đoán
14. Mô hình dữ liệu, IPC, state machine và recovery
15. Danh mục thông báo, popup và hành động
16. Bảo mật, giấy phép, cài đặt và cập nhật
17. Kiểm thử, tiêu chuẩn nghiệm thu và triển khai
18. Phụ lục A: ánh xạ 145 SVG; Phụ lục B: nguồn kỹ thuật
19. Hợp đồng V5 và tiêu chuẩn nguồn duy nhất

---

# 1. Phạm vi và nguyên tắc sản phẩm

## 1.1 Mục tiêu

Ứng dụng xử lý nhạc local theo quy trình nhập → tự phân tích → tự xử lý → nghe A/B → xuất. Người dùng thông thường không cần hiểu thông số EQ, LUFS, routing; người dùng chuyên sâu có quyền chỉnh từng tham số. Không xây dựng DAW sáng tác hoàn chỉnh: không bao gồm MIDI sequencer, tạo nhạc/giọng mới, thu đa kênh trực tiếp, kho plugin không kiểm soát, trình chỉnh sửa video hoặc dịch vụ cloud. Không thay đổi giai điệu, lời hát, chất giọng, tốc độ, cấu trúc khi chưa được phép. Không yêu cầu API trả phí, LLM lớn hoặc huấn luyện model khi chạy.

| Dạng đầu vào | Điều kiện | Đầu ra chính |
|---|---|---|
| Beat + Vocal | Một beat/instrumental và một hoặc nhiều vocal phù hợp timeline | Bản mix và master stereo, pre-master, vocal/instrumental xử lý riêng nếu khả dụng |
| Đa track | Nhiều track mono/stereo cùng bài nhạc; có thể có nhiều vocal, nhạc cụ, FX | Mix stereo, master, từng track/stem/bus khi có dữ liệu |
| Bản hoàn chỉnh | Một file đã hòa trộn (thường stereo; mono vẫn hỗ trợ theo khả năng) | Master/refined stereo; stem riêng chỉ khi thực hiện tách |

Ba dạng là **loại dự án**, không phải chế độ chất lượng. Ứng dụng cho phép đổi phân loại có xác nhận khi dữ liệu thay đổi. Các file bài hát độc lập phải tạo nhiều dự án qua hàng đợi, không tự cộng nhiều bài thành một bản mix. Nếu input chưa rõ (ví dụ nhiều file stereo không có chung timeline), hỏi đúng một quyết định hữu ích: nhiều track cùng bài hay nhiều bài độc lập.

## 1.2 Ba trục cấu hình độc lập

| Trục | Giá trị | Mặc định |
|---|---|---|
| Công việc | Mix & Master; chỉ Mixing; chỉ Mastering; chỉ phục hồi; chỉ tách nhạc | Mix & Master với track riêng; chỉ Mastering với stereo nếu không cần remix |
| Chất lượng | Nhanh; Thông minh; Chuyên sâu | Thông minh |
| Tài nguyên | Tiết kiệm; Cân bằng; Hiệu năng | Cân bằng |
| Ý đồ âm thanh | Tự động hoặc thể loại/mục tiêu cảm nhận/reference; độ mạnh 0–100 | Tự động, 50%, giữ bản sắc |
| Mục tiêu loudness | Tự động, profile, tùy chỉnh | Tự động theo mục tiêu, không ép mọi bài -14 LUFS |

Công việc quyết định phạm vi đầu ra. Chất lượng quyết định độ sâu phân tích/tối ưu. Tài nguyên quyết định mức song song, cache, phân khối và quyền sử dụng backend. Không dùng ba trục thay thế lẫn nhau. Chế độ Nhanh không chạy AI tách nhạc mặc định; nếu người dùng chọn công việc **chỉ tách nhạc**, yêu cầu model tương thích, dùng profile inference tiết kiệm hoặc chuyển chế độ với giải thích; DSP không thể thay thế tách stem thực sự.

## 1.3 Bất biến toàn hệ thống

1. File nguồn bất biến, không normalize/cắt/xóa/ghi đè. Các thay đổi là recipe không phá hủy, file trung gian hoặc output mới. Không xóa file gốc khi xóa track/project. Nếu nguồn nằm trong thư mục project, vẫn bảo vệ bản copy nguồn và cho người dùng quyết định xử lý thư mục riêng; không xóa nhầm theo đường dẫn.
2. Chỉ áp dụng hiệu ứng khi có căn cứ hoặc người dùng chủ động bật; Auto có quyền bypass. Giữ nguyên cao độ/timing nghệ thuật mặc định, cho phép riêng từng track và loại chỉnh sửa. Alignment kỹ thuật cũng cần chứng cứ và không tự di chuyển mơ hồ.
3. Thông số khóa và lựa chọn thủ công là ràng buộc cứng của optimizer; không lách bằng thay đổi hiệu ứng khác cùng mục tiêu nếu người dùng khóa phạm vi. Nếu xung đột an toàn đầu ra, báo và đề xuất sửa; không âm thầm bỏ khóa.
4. Dữ liệu phiên bản và QC phải trỏ đúng snapshot đã render. Preview không phải final. Không dùng kết quả cũ như mới. Không báo thành công nếu phạm vi yêu cầu không hoàn thành.
5. Một tác vụ âm thanh nặng tại một thời điểm trên M1, một model AI nặng resident/hoạt động tại một thời điểm (model phân tích nhẹ cũng tính vào ngân sách). UI và playback không bị khóa toàn cục; nếu quá tải, ưu tiên an toàn và báo trạng thái.
6. Chất lượng đầu ra không bị giảm sample rate/bit depth/codec âm thầm để tiết kiệm tài nguyên. Có thể giảm độ phân giải phân tích, số candidate, dùng backend nhẹ, tạm dừng hoặc thông báo phạm vi fallback.
7. QC kỹ thuật bắt buộc, nhận định thẩm mỹ chỉ là proxy và nghe A/B của người dùng. Không dùng điểm chất lượng giả hoặc số từ SVG. Chỉ hiển thị số đo thật; chưa có dữ liệu dùng “Chưa đo” hoặc “Không khả dụng”.
8. Offline sau khi runtime/model cần thiết đã cài; network chỉ cho tải, kiểm tra cập nhật, trang giấy phép khi người dùng yêu cầu. Không gửi audio, transcript, đường dẫn cá nhân hay log ra ngoài mặc định.

# 2. Kiến trúc và hợp đồng module

## 2.1 Kiến trúc triển khai

```text
SwiftUI/AppKit (UI, accessibility, project store, native dialogs)
 ├─ AVFoundation/Core Audio (player, device, A/B)
 ├─ Coordinator (commands, job scheduling, UI state, permission)
 ├─ SQLite + file store (manifest, snapshots, events, cache index)
 └─ Local IPC ↔ ARM64 audio worker process
                 ├─ I/O & analysis (FFmpeg, SoundFile, NumPy/SciPy, Librosa)
                 ├─ AI adapters (MLX/Metal, Core ML, LiteRT/ONNX nếu cần)
                 ├─ Decision + processing graph + DSP (Pedalboard/custom DSP)
                 ├─ Optimizer + mastering + QC
                 └─ Export encoder + verified output
 Resource manager / model registry / license / recovery xuyên suốt
```

Native ARM64 là mặc định. SwiftUI/AppKit cho ứng dụng desktop; playback và đo meter realtime không thực hiện trên UI thread. Python worker cách ly để có thể hủy/khởi động lại khi inference lỗi; dùng native C++/Accelerate/vDSP cho hotspot sau profiling. Không khởi chạy shell tùy ý; gọi executable với argv đã kiểm tra. Không tải PCM khổng lồ qua IPC; truyền ID, metadata, đường dẫn được cấp quyền, block/preview qua file hoặc buffer giới hạn. Engine chạy khi app đang mở; không cam kết tiếp tục sau khi thoát nếu chưa có service được thiết kế riêng.

## 2.2 Registry module và quan hệ

| ID | Module | Đầu vào → đầu ra | Phụ thuộc / trách nhiệm |
|---|---|---|---|
| CORE-01 | Project Manager | commands → manifest, revisions | Lưu nguyên tử, undo/redo, lock, autosave |
| CORE-02 | Input Validation & Audio I/O | file → PCM stream + AudioAsset | Decode, probe, kiểm tra, resample, hash |
| CORE-03 | Timeline & Playback | assets/offset/graph → playhead, audio | Bù độ trễ, transport, waveform cache |
| INT-01 | Track Classification | metadata/features → RoleEstimate | Tên file, model nhẹ, confidence, sửa thủ công |
| INT-02 | Audio Analysis | source/track/bus → FeatureSet | Loudness, phổ, dynamics, rhythm, pitch, noise, phase |
| INT-03 | Style & Structure | features → StyleProfile/sections | Genre gợi ý, vùng đại diện; không ép thể loại |
| INT-04 | Smart Decision | features+intent+constraints → ProcessingPlan | Xác định vấn đề, ưu tiên, model/hiệu ứng, lý do |
| AI-01 | Model Manager | registry/device → compatible installed model | Tải, xác minh, cài, version pin, license, memory |
| AI-02 | Stem Separation | stereo/compound track → StemSet | Segments/overlap, quality gate, residual remix |
| AI-03 | Lightweight inference | clips → labels/F0/note events | YAMNet, Basic Pitch, CREPE; không xử lý âm thanh trực tiếp |
| DSP-01 | Audio Restoration | track/issues → repaired signal | Noise, hum, click, clip, DC, breath/plosive |
| DSP-02 | Pitch & Timing | permission/F0/offset → corrected signal | Không tự chỉnh nghệ thuật |
| DSP-03 | Gain & EQ | track/features → gain, filters | Gain staging, static/dynamic EQ |
| DSP-04 | Dynamics | audio/detector → processed audio | Compressor, multiband, gate, expander, de-esser, transient |
| DSP-05 | Tone & Space | audio/send → harmonic/spatial signal | Saturation, reverb, delay, stereo/M-S, phase |
| DSP-06 | Vocal & Instrument Profiles | role/intent → chain constraints | Lead/backing, drums, bass, guitar, beat... |
| MIX-01 | Processing Graph | plan + params → DAG | Routing, sidechain, FX bus, latency, state |
| MIX-02 | Spectral Masking | aligned features → pairwise decisions | Giảm cạnh tranh, ưu tiên vai trò |
| MIX-03 | Dynamic Automation | sections/envelopes → automation curves | Smoothing, clamp, lock |
| MIX-04 | Adaptive Mixing | individual tracks → mix/pre-master | Pan, gain, group balance, bus |
| MIX-05 | Global Optimizer | candidates/baseline → accepted recipe | Render excerpt, match loudness, bounded search |
| MST-01 | Adaptive Mastering | stereo/intent → candidate master | Tonal/dynamics/stereo, independent mastering |
| MST-02 | Reference Matching | source + reference → correction | So sánh đặc tính, strength, không sao chép nhạc |
| MST-03 | Loudness & True Peak | candidate/target → compliant master | BS.1770, oversampling, limiter, two-pass |
| QC-01 | Technical & Perceptual QC | output/baseline → QCReport | Hard gates, proxy, confidence, fallback |
| QC-02 | Preservation & Versioning | revision/output → valid version | Non-destructive, rollback, identity checks |
| QC-03 | Refinement & A/B | text/sliders/version → intent, preview | Intent mapping, comparison, consent |
| OPS-01 | Resource Manager | system metrics/job → limits/pause | Memory pressure, thermal, cache, cancellation |
| OPS-02 | Recovery Manager | errors/checkpoints → resumable state | Retry hữu hạn, phục hồi, fallback rõ ràng |
| OPS-03 | Queue Manager | immutable JobSpec → ordered execution | Một job nặng; reorder pending, pause, retry |
| OPS-04 | Export Engine | valid version + ExportSpec → checked files | Encode, dither, collision, atomic publish |
| OPS-05 | Runtime & License | device/manifest → eligibility | Signed install, checksum, legal gating |
| UI-01 | Localization & Notification | event/code → user-facing content | vi/en, severity, actions, dedup, logs |

Các module là trách nhiệm logic, không cần mỗi module là một process. Không nhân bản cùng thuật toán giữa Mixer/Mastering/Results. Mỗi effect đăng ký với một schema tham số, graph compiler và UI editor cùng đọc schema. UI không tự đặt công thức DSP khác backend.

# 3. UI/UX và design system

## 3.1 Bố cục cố định và linh hoạt

- Sidebar chính 240 pt tại 1440, 220 pt tại 1280; có rail icon 64 pt khi thu gọn hoặc viewport ≤1100 pt; tooltip/VoiceOver và danh sách dự án dạng drawer vẫn truy cập đủ. Các mục: Dự án mới, Tìm kiếm, Hàng đợi, lịch sử theo thời gian, Cài đặt ở đáy, trạng thái hệ thống không gây nhiễu. Tên dài ellipsis có tooltip. Không tạo sidebar cài đặt thứ hai.
- Workspace có header tên dự án/trạng thái lưu/loại/số track, menu ⋯, thanh tab **Tổng quan / Mixer / Mastering / Kết quả**. Timeline là dạng mở rộng từ Tổng quan, không thành hệ điều hướng độc lập. Inspector chỉ mở theo lựa chọn; rộng tối đa khoảng 450 pt, ở cửa sổ hẹp chuyển drawer/sheet, không ép timeline. Màn hình effect chuyên sâu tận dụng vùng đồ thị bên trái, thông số bên phải, cuộn độc lập.
- Cài đặt là **trang full Workspace**, giữ sidebar chính, header khoảng 72 pt, thanh tab ngang: Chung, Model AI, Hiệu năng, Âm thanh & xuất file, Lưu trữ, Chẩn đoán. Không modal chứa cả cài đặt. Cài đặt tự lưu sau validate; thông báo không ghi được. Tab ngang cuộn nếu hẹp; bảng model hạ metadata xuống dòng chứ không thu nhỏ font.
- Transport cố định đáy workspace dự án; Play/Pause, thời gian, seek, preview, A/B khi có, duy nhất một primary action theo công việc/trạng thái. Khi chạy, thay primary bằng progress và Hủy; nút phụ không chạy lại pipeline. Không hiển thị hai nút tinh chỉnh chính trùng nhau. Queue và Settings không cần transport chiếm diện tích, playback đang phát có thể hiện mini transport nếu cần.
- Khởi tạo được phép có khoảng trắng tập trung upload; khi đã nhập, ưu tiên waveform, track, phổ và thông tin có ích; không nhồi card trang trí. Chiều cao track thích ứng theo số lượng, cuộn theo vùng. Không hiện nhiều biểu đồ lặp lại; đồ thị phải đúng module và nguồn dữ liệu.

## 3.2 Token và component

| Token | Giá trị thiết kế |
|---|---|
| Canvas / sidebar / hover | #FFFFFF / #F5F5F5 / #EFEFEF |
| Border / primary / text chính / phụ | #E0E0E0 / #212121 / #171717 / #666666 |
| Semantic | Xanh thành công, vàng/cam cảnh báo, đỏ lỗi; dùng icon+chữ, kiểm tra contrast, không dùng màu duy nhất |
| Font | SF Pro theo system font macOS, hỗ trợ dấu tiếng Việt; SVG dùng fallback Inter/Arial, không đóng gói font |
| Cỡ chữ | tiêu đề trang 20–24 pt, section 14–16, body/control 13–14, caption 11–12; cho phép tăng cỡ chữ |
| Spacing | 4/8/12/16/24/32 pt; row compact 32–44 pt; mục model 48–64 pt tùy nội dung |
| Radius | 6–12 pt, nút primary pill nếu thích hợp; focus ring rõ; shadow tối thiểu |
| Icon | SF Symbols/native hoặc bộ đồng nhất; biểu tượng-only có accessible label, tooltip |

Component chung: button primary/secondary/tertiary/destructive/icon, toggle, checkbox, segmented control, combobox, number field + unit, slider có edit số, dropdown, search, table/list, timeline waveform, peak/loudness meter, progress determinate/indeterminate, banner, toast, inline error, popover/context menu, sheet/dialog, empty/loading/skeleton/error/read-only. State: normal, hover, active, selected, focused, disabled kèm lý do, loading, invalid, locked. Không thực thi hành động disabled qua click/phím. Phím Tab/Shift+Tab theo thứ tự đọc; Escape đóng dialog không xác nhận phá hủy; Enter chỉ primary an toàn; focus trap và trả focus khi đóng. Chữ thường tương phản ≥4,5:1; test VoiceOver, tăng cỡ chữ và tiếng Việt dài.

| Kích thước cửa sổ (pt) | Hành vi |
|---|---|
| 1024×700 (tối thiểu đề xuất) | Rail 64, tab ngang cuộn, inspector sheet/drawer, footer cố định, model list xuống dòng |
| 1280×800 | Sidebar 220, waveform co giãn, inspector tùy chọn |
| 1440×900 | Sidebar 240, bố cục chuẩn 145 SVG |
| 1920×1080 | Mở rộng waveform/track list; giới hạn chiều rộng nhóm control, không kéo chữ quá dài |

Dialog max-width=min(kích thước phù hợp, viewport−32), max-height=viewport−32; phần thân cuộn, action không khuất; không scale toàn bộ UI theo tỷ lệ. Kiểm thử ở cửa sổ thực, không chỉ SVG.

## 3.3 Ngôn ngữ và ba cấp điều khiển

Toàn bộ UI, thông báo, tooltip, menu, accessibility và lỗi dùng key localization vi/en; tên model, đơn vị và thuật ngữ EQ, Compressor, Mixing, Mastering, LUFS, True Peak giữ nguyên kèm giải thích. Từ thông thường dịch nhất quán: dự án, tải xuống, sẵn sàng, nghe thử, tạm dừng, tiếp tục, xuất file, hoàn tác. Không nối chuỗi dịch thủ công; dùng placeholder có tên, locale số/ngày; tên file và model không dịch. Settings đổi ngôn ngữ không mất project.

- Cấp 1: một nút xử lý theo công việc đã chọn; tự detect, Smart, style/loudness tự động; chỉ hỏi khi thật sự cần quyết định.
- Cấp 2: Tinh chỉnh cảm nhận (rõ vocal, bass, không gian, lực/độ động) và ô yêu cầu tiếng Việt/Anh. Cùng cập nhật một IntentSpec, không cộng dồn hiệu ứng.
- Cấp 3: chọn track/bus/master → editor chuyên sâu. Auto/Thủ công/Tắt theo effect; lock riêng từng tham số hoặc effect. Auto sinh đề xuất; Manual lưu và bảo vệ tham số do người dùng xác định; Off bypass. Chuyển mode không tự xóa tham số cũ. “Lưu thông số” commit draft, không render toàn bài; nghe thử để đánh giá; kết quả cũ được đánh dấu lỗi thời.

Phím tắt: Cmd+N dự án mới; Cmd+O nhập file; Cmd+S lưu; Cmd+Z/Shift+Cmd+Z hoàn tác/làm lại; Space phát/dừng nếu focus không ở input; Cmd+, cài đặt; Esc đóng sheet/clear selection theo ngữ cảnh. Menu chuột phải track: đổi tên/vai trò, solo/mute, thông số, nhân bản có chủ ý, xóa khỏi dự án; menu project: mở/đổi tên/nhân bản recipe nếu hỗ trợ/xóa, mở vị trí. Không xóa từ phím tắt nếu chưa có xác nhận phù hợp.

# 4. Dự án, nhập file, timeline và playback

## 4.1 Projects

Tạo project từ nút, kéo thả hoặc chọn file native. Project ID UUID, tên không rỗng sau trim, tên trùng được phép nếu khác ID; tránh dùng tên hiển thị làm đường dẫn vật lý. Lịch sử sắp theo thời điểm mở gần nhất, nhóm hôm nay/7 ngày trước/cũ hơn; tìm tên, tên file, loại dự án, trạng thái (không đọc nội dung audio để tìm). Autosave debounced sau command, checkpoint khi chuyển phase/thoát; Cmd+S buộc commit. Hiện “Đang lưu”, “Đã lưu”, “Chưa lưu được” đúng trạng thái. Đổi tên không thay asset hash; xóa project xác nhận, giữ nguồn ngoài và không xóa output người dùng đã xuất; job đang dùng project phải dừng an toàn trước xóa. Project chỉ đọc cho phép xem/nghe và lưu bản sao ở nơi có quyền. Khi file thiếu, relink bằng picker, kiểm tra fingerprint/metadata; nếu khác, hỏi chấp nhận nguồn mới và invalidate phân tích/kết quả; không tự thay thế file cùng tên.

## 4.2 Import/validation

Định dạng mục tiêu WAV PCM/float, FLAC, AIFF, MP3, M4A/AAC không DRM; mono/stereo. Không giả định hỗ trợ mọi codec từ đuôi file; runtime FFmpeg probe, decode test và kiểm tra toàn bộ stream khi cần. Multichannel >2: mặc định yêu cầu channel mapping/downmix có xác nhận hoặc từ chối; không drop channel. Sample rate source lưu nguyên, project rate ưu tiên 44.1/48 kHz theo nguồn chủ đạo hoặc user; 96 kHz tùy chọn sau benchmark. Dữ liệu nội bộ float32 PCM, sum float64/precision phù hợp khi cần; giữ độ chính xác, không normalize import. Resample chất lượng cao, chống alias; không nâng sample rate chỉ để quảng cáo chất lượng.

| Bước | Chi tiết và hành vi lỗi |
|---|---|
| Chọn file | Native picker nhiều file, drag/drop, danh sách tên/định dạng/thời lượng, bỏ file trước commit |
| Validate | Kiểm tra quyền đọc, size, decode, số kênh, sample rate, duration, dữ liệu finite, DRM/unsupported; lỗi từng file không làm mất file hợp lệ |
| Duplicate | Fingerprint/hash + size/metadata; không tự nhân đôi; nút “Thêm bản sao” tạo track tham chiếu asset, không copy file không cần thiết |
| Phân loại | Phân biệt một bài/đa bài, role gợi ý + confidence, hỏi với trường hợp mơ hồ; có “Dùng trung tính” |
| Timeline | Giữ khoảng lặng đầu/cuối, offset sample chính xác, không tự trim; track xuất đồng mốc 0 hoặc offset được xác nhận |
| Lưu | Managed local copy hoặc tham chiếu được cấp quyền; ghi manifest nguyên tử, tạo waveform thumbnail/cache. Nếu tham chiếu mất quyền dùng relink, nếu copy fail không commit asset chưa hoàn chỉnh |

Đầu ra AudioAsset: id, source locator/bookmark, fingerprint, original format/rate/channels/frames, decode status, project PCM ref, source timecode nếu có, warnings. Track tách riêng khỏi Asset; có nhiều track cùng Asset nếu chủ ý. Kiểm tra file thay đổi bên ngoài khi mở/chạy; chỉ invalidate phần liên quan, giữ phiên bản output cũ.

## 4.3 Timeline/track

Ruler mm:ss theo playback; vùng chọn [startFrame,endFrame), zoom vào playhead/vùng chọn, scroll, đổi row height, marker đầu/cuối, offset ms quy đổi sample; grid beat chỉ hiển thị nếu tempo confidence đủ. Track row: tên, role, mono/stereo, trạng thái, waveform, M/S, gain/pan, menu; chọn mở Inspector. Đổi role, gain, pan, offset, mute/solo lưu command. Mute và solo phải có logic rõ: solo mode exclusive/multi theo modifier; mute ưu tiên với track được mute; playback audition mặc định không được âm thầm trở thành render setting nếu là solo tạm, phân biệt render mute với audition. Bù latency PDC cho tất cả path, xử lý stereo và mono đúng; offset âm chỉ được phép nếu timeline có quy tắc pre-roll hoặc trim vùng trước 0 có xác nhận. Automation và selection dùng sample positions, không làm trôi sync khi đổi zoom.

## 4.4 Playback và preview

Player dùng AVFoundation/Core Audio, thiết bị output mặc định macOS; đổi device sample rate xử lý riêng với project. Play/pause/seek, loop vùng chọn, volume nghe độc lập không ảnh hưởng gain export. Khi mở version khác, giữ playhead nếu tương thích. A/B switch cùng timestamp, bù latency, fade ngắn chống click. Match loudness chỉ áp dụng monitor, không sửa file export. Bản đa track A là baseline mix với timeline/roles đúng (không cộng raw ở mức clipping), B là mix/master đã xử lý; stereo A là nguồn hoặc version đã chọn. Cho nghe original, preview, final; label rõ. Preview nhanh 10–30 s ở vùng chọn hoặc đoạn đại diện, có pre-roll để tái tạo state và tail phù hợp; không ghi master. Không chạy AI nặng mới chỉ để preview nếu chưa có stem; báo khi cần job riêng. Mất thiết bị playback không làm mất render. Waveform min/max pyramid lưu cache, meter cập nhật giới hạn ~15–30 Hz khi đang hiển thị; khi pause/ẩn dừng cập nhật nặng.

# 5. Phân tích âm thanh và ra quyết định

## 5.1 Feature extraction và cache

Phân tích từng track, cặp/nhóm cạnh tranh và stereo tổng. Tách analysis-only proxy khỏi audio render; downsample 22.05/24 kHz cho beat/chroma/một số feature, 16 kHz mono cho model yêu cầu; phân tích full rate cho high band, phase stereo và true peak. FFT 2048, hop 256–512 ở 22.05/24 kHz cho phổ thông; FFT 4096–8192 cho bass/độ phân giải thấp tần; Hann, chuẩn hóa window/energy nhất quán. Không đánh giá vùng trên Nyquist của proxy; thống kê phổ trên dải ERB/Bark 24–32 bands, full-band nếu cần. Tính streaming, giữ overlap, lưu feature compact theo timestamp/track/revision; không cache toàn STFT của 32 track nếu không cần.

| Feature | Cách tính / đơn vị | Dùng cho | Không được suy diễn |
|---|---|---|---|
| Peak, RMS, crest | max(abs(x)), sqrt(mean(x²)), 20log10; crest peak−RMS (dB) | Gain, transient, clipping | Peak sample không phải dBTP |
| Loudness | BS.1770 K-weighting và gating; integrated LUFS, momentary 400 ms, short-term 3 s, LRA theo phương pháp EBU phù hợp | Balance, master, A/B | Track cực ngắn/silence LUFS có thể undefined; dùng RMS/active energy, không hiển thị 0 |
| Activity | Envelope, adaptive floor, hysteresis, onset/voiced detector | Gain rider, masking, noise | Không cắt silence phục vụ sync |
| Spectrum | STFT magnitude/power, median/percentile band energy, centroid, rolloff, spectral flatness | EQ, resonance, noise, timbre | Đỉnh harmonic là âm nhạc, không mặc định là lỗi |
| Dynamics | Active envelope percentiles, transients, release, crest, LRA nếu đủ dài | Compressor, automation | Nguồn đã nén không cần nén thêm |
| F0/nốt | pYIN confidence, CREPE khi cần, Basic Pitch note events | Phân tích key, đề xuất pitch | Key không xác định duy nhất mọi nốt mục tiêu |
| Rhythm | Onset strength, beat/tempo candidates, confidence, beat grid | Delay sync, gợi ý timeline | Không ép nhạc rubato vào BPM cố định |
| Harmony | Chroma/HPCP tương đương, key/scale candidates theo đoạn | Pitch context, style | Modulation và chromatic notes hợp lệ |
| Stereo | L/R RMS, M/S ratio, correlation theo band, mono downmix loss | Pan/width, phase | Correlation thấp tự nó không phải lỗi |
| Delay/phase | Cross-correlation/GCC-PHAT cho nguồn liên quan, polarity thử nghiệm, coherence | Alignment/PDC | Không căn phase hai nhạc cụ độc lập |
| Noise/hum | Vùng hoạt động thấp, percentile PSD, tần số lưới điện/harmonic, SNR ước lượng | Restoration | Tiếng room/reverb hoặc texture có thể chủ ý |
| Clipping/click | Plateau gần đỉnh, chênh sai phân, outlier cục bộ, finite | Validation/restoration/QC | Không phục hồi chính xác thông tin đã mất |
| Structure | Novelty/self-similarity, phân đoạn năng lượng, lặp đoạn, onset | Automation, representative excerpts | Nhãn verse/chorus chỉ gợi ý, có unknown |
| Masking | Năng lượng theo band, hoạt động đồng thời, ưu tiên role, ngưỡng cảm nhận hiệu chỉnh | Cross-adaptive EQ/gain | Chồng lấn không luôn là xung đột |

Tách thông tin `measured` (số đo), `estimated` (ước lượng), `suggested` (đề xuất); kèm confidence, phương pháp, sample rate, phiên bản detector, thời gian, phạm vi. Silence trả `null` kèm lý do cho phép đo không xác định, không dùng NaN/Infinity trong JSON. Giới hạn log/graph data theo độ phân giải UI. Cache key = hash asset + decode/resample spec + region/offset + analysis version + feature config; phân tích track raw không phụ thuộc gain nếu đã định nghĩa ở raw, phân tích sau xử lý phải gắn graph hash. Thay style không phân tích lại file thô; thay offset invalidate masking/alignment; thay gain invalidate mix-related features; thay output codec chỉ invalidate export QC.

## 5.2 Role, genre và độ tin cậy

Role catalog: lead vocal, backing/harmony/double/ad-lib, instrumental/beat, kick/snare/hat/cymbal/tom/percussion/drum kit, electric/synth/sub bass, acoustic/electric/rhythm/lead guitar, piano/keys/organ/synth, strings/brass/woodwinds, FX/ambience/room, other. Role do người dùng khóa ưu tiên cao nhất. Tên file/token (lead, vox, kick, bass...), metadata và track context kết hợp classifier nhẹ trên đoạn đại diện, không dùng YAMNet làm nguồn duy nhất vì model nhận diện sự kiện âm thanh không chuyên vai trò mixing. So sánh envelope/spectral/transient/harmonic; có thể nhiều label. Confidence phải được hiệu chỉnh trên tập validation; đề xuất ngưỡng khởi tạo ≥0.8 auto nếu các nguồn nhất quán, theo quy tắc định lượng ở 01_EXECUTION_RULES, 0.5–0.8 gợi ý, thấp hơn/contradiction yêu cầu xác nhận chỉ khi ảnh hưởng xử lý. Không gọi confidence heuristic là xác suất đã calibrate. Role unknown → neutral processing, không tự cắt/dồn pan.

Style profiles: Pop, Ballad, EDM, Hip Hop, Rock, Acoustic, Classical, Lo-fi, Cinematic, R&B, Auto, Custom. Tách thể loại (context) và mục tiêu mix/master (Natural, Balanced, Warm...). Pop/hip hop ưu tiên rõ vocal nếu có; EDM ưu tiên kick/sub và transient; ballad/acoustic/classical ưu tiên dynamics/natural space; rock kiểm soát guitar/drum masking; lo-fi giữ texture chủ ý; cinematic giữ không gian và tương phản động; R&B vocal mượt, bass sâu. Đây là prior nhẹ, không hard-code EQ/gain. Có nhiều genre cùng lúc, unknown dùng Balanced/Natural. Tempo/key/structure có confidence và cho sửa metadata; user chọn override không đồng nghĩa yêu cầu thay pitch/tempo.

## 5.3 Smart Decision Engine

Input: FeatureSet, RoleProfile, StyleProfile, IntentSpec, UserLocks, Permissions, ModelCapabilities, ResourceBudget, previous version. Output ProcessingPlan gồm từng Issue (id, evidence, severity 0–1, confidence, track/time/band), action (target, effect, parameters, bounds, reason, priority, estimated cost/risk, prerequisite), dependency graph, fallback, output types và constraints.

Quy trình: validate → xác định công việc → phát hiện vấn đề → chọn action theo vai trò/intent → kiểm tra quyền pitch/timing, lock, model, RAM → lập DAG → thử baseline/candidate → QC → commit. Điểm ưu tiên khởi tạo `priority * severity * confidence * max(0, benefit-risk)` trên thang đã chuẩn hóa. Hard constraints không đưa vào điểm để đánh đổi. Bỏ action nếu thiếu dữ liệu hoặc lợi ích không rõ; khi cần consent hoặc model, hiện banner/action chứ không đoán.

| Issue / evidence | Action ưu tiên | Điều kiện bỏ qua / giới hạn |
|---|---|---|
| Vocal chìm khi hoạt động, ratio band so với beat thấp | Gain riding nhẹ; dynamic EQ sidechain giảm masking trên beat; cân bằng lại | Không boost vocal cực đoan, không giảm toàn beat liên tục; nghe cùng loudness |
| Vocal không đều giữa câu | Gain rider trước compressor; compression vừa | Không ép mọi câu cùng mức, giữ biểu cảm |
| Âm S nổi bật theo detector | De-esser split-band hoặc wideband | Chỉ khi sự kiện âm xát, không cắt treble cả bài |
| Cộng hưởng/mud/harsher lặp bất thường | Corrective EQ/dynamic EQ | Phân biệt fundamental/formant; giới hạn EQ |
| Kick–bass cạnh tranh theo onset/band | EQ bổ trợ, sidechain band hoặc gain | Không tạo pumping; không cắt sub nếu không có lỗi |
| Noise/hum/click có bằng chứng | Restoration nhẹ, test A/B | Texture chủ ý/thiếu noise profile → bypass |
| Nguồn bị clip | Giảm gain cho headroom, de-clip tùy chọn | Không tuyên bố phục hồi hoàn toàn |
| Stereo mono loss/correlation bất thường | Phân tích band, width/mid-side, alignment nguồn liên quan | Không đảo polarity tự động cho nguồn độc lập |
| Pitch/timing nghi lệch | Đề xuất nghe thử, xin phép riêng | Tắt mặc định, không tự quantize |
| Thiếu không gian hoặc quá khô | Send reverb/delay nhẹ nếu intent phù hợp | Không thêm nếu đã có không gian hoặc mastering stereo mặc định |
| Master đã tốt | Bypass hoặc loudness/peak an toàn | Không tạo thay đổi để báo đã xử lý |

Không xử lý “AI” theo câu prompt tùy ý. Mọi action phải ánh xạ vào effect registry đã xác minh, có validation, bounded parameter và log lý do. Mỗi quyết định có `auto`, `manual`, `off`, `locked` và kết quả trước/sau; UI báo những thay đổi thật, bỏ qua/không khả dụng và nguyên nhân.

# 6. Model AI và quy trình sử dụng

## 6.1 Danh mục model

| Model/adapter | Công dụng | Ưu tiên | Giới hạn |
|---|---|---|---|
| HTDemucs MLX | 4 stem vocal/drums/bass/other | Khuyến nghị tổng quát | Chỉ khi cần tách; không phải auto mixing |
| Mel-Band RoFormer (checkpoint vocal cụ thể) | 2 stem vocal/instrumental | Khuyến nghị khi chỉ cần vocal | Kiểm tra checkpoint/label thực tế |
| BS-RoFormer-SW | Stem nâng cao (có checkpoint 6 stem) | Nâng cao, khi model nhẹ không đủ | Không mặc định tất cả BS-RoFormer tách 6 stem |
| YAMNet bản LiteRT/TFLite | Gợi ý loại âm thanh | Phân tích nhẹ, tùy chọn | Mono 16 kHz theo model; không phân biệt chắc lead/backing |
| Basic Pitch Core ML/ONNX/TFLite | Note events/pitch bends | Tùy chọn | Không phải pitch correction renderer |
| CREPE Tiny hoặc bản tương thích | F0 đơn âm | Tùy chọn khi pYIN chưa đủ | Không dùng cho polyphonic mix như ground truth |
| DeepFilterNet | Khử nhiễu tiếng nói/thu âm thử nghiệm | Experimental, opt-in | Có thể làm hỏng singing/harmonic; A/B, không mặc định |
| FxNorm-Automix | Mixing 4 stem nhóm | Experimental | Dependency/IR/weights/license; không dùng cho số track tùy ý, không phụ thuộc |
| SonicMaster, MEGAMI, Diff2Mix, Diff-MST | Nghiên cứu mở rộng | Không nằm trong bản chính | Chi phí, license, checkpoint và tương thích chưa đáp ứng |

Dung lượng minh họa kit: HTDemucs ~160 MiB, Mel-Band ~64 MiB, BS-RoFormer-SW ~667 MiB, YAMNet ~4 MB, **không hard-code**; dung lượng chính thức lấy từ artifact đã khóa phiên bản. Không coi dung lượng trọng số là RAM chạy. Backend đề xuất `mlx-audio-separator`/adapter tương thích Apple Silicon, tránh nhiều runtime trùng lặp. README hiện hành của thư viện có yêu cầu OS riêng; trọng số/MLX wheels có thể khác, phải check từng tổ hợp chứ không áp một mốc macOS chung. Không tải tất cả model mặc định; bộ khuyến nghị theo tính năng, OS, giấy phép, dung lượng và benchmark. DSP hoạt động dù chưa có model AI nếu runtime cơ bản đủ.

## 6.2 Model Registry và tải một nút

Mỗi record: model_id, display_name, task, stem_labels, version, upstream URL/license, code license, checkpoint license, conversion provenance, artifact(s) URL/size/SHA256, runtime versions, OS min/max tested, architecture, dtype, segment/overlap/batch supported, memory estimate+benchmark version, download dependency, smoke test, deprecation/update metadata. Registry release ký/xác minh; chỉ cho URL HTTPS allowlist của artifact đã kiểm chứng; không ghi placeholder thành URL tải thật. State chi tiết ở mục 14. User được xem nguồn/giấy phép trước khi cài nếu cần.

Luồng: chọn Tải xuống/Tải bộ khuyến nghị → compatibility preflight (macOS ARM64, runtime, license, đủ SSD gồm temp+unpack, không đang gỡ/cài) → xác nhận nếu tải lớn/license cần consent → download vào file `.part`, resume nếu server hỗ trợ và artifact identity không đổi → checksum → giải nén an toàn chống path traversal → cài vào thư mục version riêng → smoke test bằng clip kiểm thử có license → validate finite, channels, labels, length, memory/time → atomic mark ready. Download không nạp model vào RAM; smoke test dùng slot job nặng. Lỗi checksum cách ly file, retry sạch hữu hạn. Pause/resume/cancel có trạng thái; cancel dọn phần tải hoặc giữ resume khi user chọn. Không tự cài dependency hệ thống bằng sudo. Không tự update model đang dùng; giữ version cũ nếu bản mới lỗi; project pin version và thông báo khi thiếu. Gỡ chỉ khi không chạy, cảnh báo project còn phụ thuộc; không xóa audio/export; license metadata vẫn lưu trong provenance. Trạng thái “Đã cài” khác “Sẵn sàng”; ready cần kiểm thử thành công.

## 6.3 Stem separation và residual-preserving remix

1. Lập kế hoạch cần 2/4/6 stem theo intent và khả năng model; nếu chỉ cần vocal ưu tiên 2 stem đã benchmark; nếu muốn bass/drum chọn 4; 6 chỉ khi cần chi tiết và ngân sách đủ. Không chạy nhiều model chỉ để tự động ensemble. Không tách input đã có stem riêng, trừ track compound cần xử lý với sự chấp thuận.
2. Decode/resample đúng sample rate và channel layout của checkpoint; ghi phép biến đổi, không ép model vào input ngoài khả năng. Chia segment theo cấu hình model, overlap-add window có tổng trọng số chuẩn hóa; giữ sample alignment, padding và tail; segment nhỏ hơn chỉ nếu model hỗ trợ và đã kiểm tra chất lượng. Batch 1. Output stem ở project rate, cùng timeline/length hoặc có metadata padding.
3. Kiểm tra sum/residual, finite, phase/lag, energy bounds, silence, artefact biên, leakage proxy; không gọi SDR/SIR thật khi không có ground-truth stem. Kiểm thử SDR/SI-SDR trên dataset có stem gốc; với bài người dùng chỉ proxy và nghe solo/A/B. Model không đạt → thử một model khác có ngân sách hoặc giữ stereo. Chỉ yêu cầu tách thuần túy thì fallback DSP không được báo hoàn thành.
4. Khi sửa riêng stem trên stereo, ưu tiên `y=x+Σ(F_i(s_i)−s_i)` với tất cả signal đồng sample rate, độ dài, channel, delay; residual `r=x−Σs_i` giữ nguyên. Nếu user yêu cầu remix toàn bộ, dùng Σ stem đã xử lý + residual theo policy rõ ràng; xem QC. Không tự áp dụng nếu stem leakage/artefact làm delta xấu, so sánh master stereo không tách. Bypass phải trở về x trong tolerance. Không thay đổi original.
5. Preview stem (artboard 71): danh sách solo/mute, player đồng bộ, A/B cùng loudness, gợi ý leakage/quality không tuyệt đối; Chấp nhận stem, Thử model khác, Giữ stereo gốc. Nếu chỉ tách, QC theo stem và export từng stem; không mastering tự động. Ghi model version, checkpoint hash, segment, overlap, dtype, device, elapsed/peak memory, quality notes trong manifest.

# 7. Đặc tả DSP theo hiệu ứng

## 7.1 Hợp đồng chung cho effect

`prepare(sampleRate, channels, maxBlock, params)`; `process(block, detectorBlock?, automation, state) -> audio`; `latencySamples`, `tailSamples/finiteTailPolicy`, `reset`, `flush`, `estimateMemory`, `serializeParams`, `validate`; không reset state giữa block. Nếu backend không serialize state, checkpoint ở node/file boundary và replay từ đầu node với preroll thay vì giả resume state. Mỗi params schema có id, localized label/tooltip, type, units, min/max/step/default, enum, scale linear/log, dependency, auto/off/manual, lock, validation, automation support, scope track/bus/master. Schema engine là nguồn duy nhất. Giá trị ở bảng là range đề xuất UI an toàn; auto range thường hẹp hơn manual range. Tần số clamp theo Nyquist thực tế (≤0.45×Fs cho filter design đề xuất); attack/release dương, ratio hợp lệ, dry/wet 0–100, finite. Giá trị ngoài range hiển thị lỗi inline, không silent clamp input manual; engine cũng reject. Auto có thể clamp theo ngân sách và ghi log. Bypass giữ PDC, dùng crossfade/smoothing khi thay đổi realtime. Khi Off, controls phụ disabled; Manual và Auto không trộn lẫn nếu chưa có precedence rõ.

## 7.2 Gain, filter, EQ (UI 09, 10, 79)

Gain staging dùng `gain=10^(ΔdB/20)`. Đo active RMS/loudness/peak theo role; không normalize mọi track cùng LUFS. Ước lượng gain target theo balance relative; baseline cộng track có headroom (khởi tạo peak mix -6 đến -3 dBFS, không ép tuyệt đối). Auto range khởi tạo ±6 dB, manual -24..+24 dB, mute = zero gain riêng; fader âm vô cực là trạng thái mute, không JSON Infinity. Smooth gain automation; đo sau mỗi bus, nếu clip float nội bộ không ghi clipped PCM, hạ gain trước export. Pan equal-power mono `L=x*cos(θ), R=x*sin(θ)`, θ=(pan+1)π/4; stereo balance khác mono panner, không mặc định downmix stereo.

EQ: phân tích phổ percentile/median, cộng hưởng tồn tại theo thời gian, role importance, masking; dùng biquad SOS (bell, low/high shelf, HP/LP, notch) hoặc backend ổn định, validate poles; smooth/crossfade khi đổi coefficients. Tạo band tối thiểu, thử correction trước/tonal sau; auto ±1–4 dB cut, +1–3 dB boost, Q 0.5–2 broad, 3–10 narrow; tránh boost/cut cùng band triệt tiêu. HP dựa vào nguồn (không mặc định cắt bass), LP chỉ nếu lý do. Static EQ UI: spectrum trước/sau, đường response thật và band handles; CRUD band, enable, type, frequency 20..min(20k,0.45Fs) Hz (log), gain -18..+18 dB manual, Q 0.1–18, slope tùy filter 6/12/24/48 dB/oct nếu backend hỗ trợ, chọn band, reset/lock/save. Đường response do engine tính, không dùng ảnh minh họa làm dữ liệu.

Dynamic EQ: detector bandpass/envelope, so sánh level với threshold, soft knee, attack/release, giới hạn range; dùng external sidechain khi cần. Ví dụ reduction magnitude `min(range, max(0, level-threshold)*(1−1/ratio))`. Mức gain cập nhật trơn, không nhảy coefficients. Auto reduction 1–4 dB, tối đa đề xuất 6 dB thông thường. UI: frequency/Q, threshold -80..0 dBFS, ratio 1:1..10:1, range 0..12 dB (cut/boost tùy mode), attack 1..250 ms, release 10..2000 ms, detector RMS/peak/band/external, sidechain source, gain reduction meter; bypass nếu ratio=1/range=0. Test sweep, impulse, stable filter, block boundary, compare band-specific delta.

## 7.3 Dynamics (UI 11, 80–83, 90–91)

Compressor hard-knee static `Y=X` nếu X≤T, `Y=T+(X−T)/R` nếu X>T; GR=Y−X. Soft knee nội suy liên tục; RMS/peak envelope, linked stereo detector tránh lệch image; attack/release một pole `α=exp(−1/(τFs))` hoặc tương đương đã test, lookahead buffer/PDC. Makeup không tự nâng quá nhiều; loudness-match candidate. Auto threshold từ percentiles active, ratio từ variation và role, release theo decay/onset. Manual threshold -80..0 dBFS, ratio 1..20 (1 bypass), attack 0.1..250 ms, release 10..2000 ms, knee 0..24 dB, makeup -12..+18 dB, lookahead 0..20 ms, detector peak/RMS, stereo link, dry/wet. Auto khởi tạo vocal 2–4:1 attack 10–30/release 50–150 ms; bass 2–4:1 15–40/80–200; kick 2–4:1 10–35/40–120; guitar 1.5–3:1 10–30/50–150; mix bus 1.2–2:1 20–50/100–300. Các thông số này không phải preset cứng. Auto GR trung bình nhẹ, peak GR budget khởi tạo vocal ~6 dB, mix bus ~2–3 dB; vượt cần lý do và QC. UI transfer curve đúng trục input/output dB, threshold marker, GR trace/meter và detector mode.

| Effect | Thuật toán, điều kiện | Controls và giới hạn khởi tạo | QC / fallback |
|---|---|---|---|
| Multiband | Crossover có tổng tái kết hợp đúng thiết kế (ví dụ Linkwitz–Riley), 2–4 band; nén band có vấn đề, không mặc định nén mọi dải | Crossovers tăng dần 20..0.45Fs, band enable/solo, threshold/ratio/attack/release/makeup từng band, link, dry/wet | Test response/crossover sum và phase, không tạo lỗ phổ; fallback wideband |
| De-esser | Detector tỷ lệ năng lượng sibilance 4–10 kHz tùy vocal, hoạt động phụ âm; split-band/wideband | Frequency/range, threshold, max GR 0–12 dB, attack 0.1–30 ms, release 10–200 ms, detector listen; auto 1–4 dB | Không làm lisp/mất sáng, bypass nếu thiếu bằng chứng |
| Gate | Envelope dưới threshold, hysteresis, hold, min gain, soft open/close | Threshold -90..0, range 0–80 dB, attack 0.1–100 ms, hold 0–1000 ms, release 10–2000 ms | Không cắt đuôi vocal/reverb, mặc định expander nhẹ hơn |
| Expander | Downward expansion dưới T, output giảm có giới hạn | Ratio 1–10, threshold/attack/hold/release/range như gate | Giữ breath/ambience chủ ý; bypass nếu floor biến thiên |
| Transient shaper | So sánh envelope nhanh/chậm để tách attack/sustain | Attack/sustain -100..100% theo backend đã hiệu chỉnh, mix 0–100, sensitivity | Giữ onset/timing; kiểm peak, không tạo click |
| Parallel comp | `dry*(1-mix)+wet*mix` sau PDC và gain balance; chỉ khi muốn dày mà giữ transient | Compressor params, mix 0–100%; auto mix nhẹ ~10–30% | Kiểm phase/comb filtering; nếu không bù delay được thì bỏ |
| Sidechain | External detector track/bus căn timeline; broadband hoặc band-limited | Source dropdown, target, detector filter, threshold/ratio/attack/release, max GR, lookahead; no self feedback | Không pumping hoặc duck khi detector không hoạt động; bypass nếu source mất |

Gate/expander không dùng cùng lúc nếu không có mục tiêu riêng. Dynamics order do plan xác định (gain riding trước/hoặc sau tùy lý do). Không cố dùng limiter cho track để ép loudness. Các control detector listen chỉ nghe audition, không đổi render. Khi lưu thông số lock, Auto không ghi đè.

## 7.4 Restoration (UI 12)

Chẩn đoán trước xử lý, chỉ chạy vùng cần thiết, tạo clip A/B. Các filter FFmpeg `afftdn`, `adeclick`, `adeclip` có thể làm backend tùy build, nhưng phải kiểm thử và expose tham số phù hợp; không phải mọi tính năng restoration có sẵn trong Pedalboard. DeepFilterNet experimental, opt-in với singing.

| Hiệu ứng | Cách hoạt động | Control / mặc định | Guardrail |
|---|---|---|---|
| Noise reduction | Ước lượng noise PSD từ vùng ít hoạt động, spectral gating/Wiener, temporal/frequency smoothing, overlap-add | Noise profile Auto/chọn vùng, reduction 0–18 dB, auto 3–6 dB, smoothing, strength, nghe noise residual | Không tạo musical noise, giữ harmonic; không có vùng tin cậy thì giảm mạnh action/bypass |
| De-hum | Tìm narrowband 50/60 Hz và harmonics tồn tại độc lập với nhạc, adaptive notch | Auto/50/60/custom, Q, harmonics 0–8, depth | Không triệt fundamental nhạc; test trước/sau |
| De-click/de-crackle | Outlier sai phân/impulse + nội suy cục bộ/robust filtering | sensitivity, max duration, amount | Không nhầm transient trống, giữ boundary |
| De-clip | Ước lượng plateau waveform và nội suy/spectral reconstruction, hạ gain | threshold, strength, detect-only, headroom | Không cam kết phục hồi mất thông tin; reject nếu artefact tăng |
| DC offset | Đo mean hoặc HP rất thấp/stateful | Auto/tắt, cutoff thấp theo nguồn | Không cắt sub-bass ngoài ý muốn |
| De-plosive | Low-frequency burst gần âm tiết; dynamic low shelf/HP cục bộ | sensitivity, range, attack/release | Không giảm body vocal liên tục |
| Breath control | Activity/voiced/breath estimate, gain envelope nhẹ | amount, max attenuation, manual region | Không xóa hơi thở nghệ thuật hoặc phụ âm |
| De-reverb | Ước lượng tail, spectral/temporal suppression hoặc adapter đã kiểm thử | strength/decay, mặc định Off | Không dùng noise gate thay dereverb; nếu chưa backend đáng tin cậy thì disabled và giải thích |

Restoration-only áp dụng trên file/track được chọn; output stereo/mono theo nguồn hoặc processed tracks; không tự chạy mix/master. Nếu output integer cần peak-safe, chỉ giảm gain cần thiết và ghi báo cáo, không tăng loudness. Source clipping detection và new clipping QC tách riêng.

## 7.5 Pitch & Timing (UI 13, 32, 60, 88)

Pitch analysis pYIN monophonic, confidence+voicing; CREPE Tiny nếu adapter hiệu quả; Basic Pitch cho nốt đa âm hoặc hỗ trợ context, không dùng trực tiếp làm renderer. Tìm note target từ F0, note segmentation, user key/scale và hòa âm, không áp nearest scale note khi modulation/vibrato/melisma hoặc không chắc. Delta cents `1200*log2(f_target/f0)`; apply strength 0–100% trên đường correction được làm mượt; retune time 20–500 ms khởi tạo, preserve formant/vibrato tùy backend; bỏ unvoiced/consonant, không sửa chỗ confidence thấp. Backend Rubber Band hoặc pitch-shifter được kiểm thử, hỗ trợ thời gian/cao độ biến thiên theo segment nếu khả dụng; nếu không hỗ trợ formant phải disable control, không giả. Pitch mode Auto chỉ chạy khi consent riêng track, Manual cho chọn note/vùng; key/scale Auto hoặc nhập, tuning A4 tùy chỉnh (440 Hz mặc định), max shift/cents có giới hạn (auto khởi tạo ±50 cents trừ user), preview nốt và A/B. Không chỉnh trống/bản stereo đầy đủ nếu chưa tách và có target đáng tin.

Timing: phân biệt technical offset do import/latency với artistic timing. Offset sample-accurate theo user hoặc timestamp đáng tin; GCC-PHAT/correlation chỉ cho take/nguồn cùng sự kiện, không căn vocal vào beat tùy ý. Artistic: onset/phoneme/envelope alignment, select region, stretch factor giới hạn khởi tạo 0.95–1.05 cho auto khi được phép; manual rộng hơn theo backend, crossfade biên và giữ duration/timeline theo policy explicit; không thay toàn BPM. UI waveform overlay, offset ms/samples, vùng, stretch, timing strength, keep pitch, apply/undo. Permission pitch và timing riêng, tắt mặc định; nút “cho phép” không đồng nghĩa apply toàn bộ. Lưu original, corrected recipe; đổi project sample rate convert frame positions đúng. Test F0 drift, formant/vibrato, duration, no unvoiced distortion, alignment/latency; nếu không cải thiện giữ bản gốc.

## 7.6 Tone, không gian, stereo (UI 14, 84–87)

| Effect | Thuật toán / use case | Controls đề xuất | Guardrail |
|---|---|---|---|
| Saturation | Waveshaping mềm `tanh(kx)/tanh(k)` với k>0, hoặc profile tape/tube đã mô phỏng/kiểm chứng; oversampling chống alias | mode Clean/Soft/Tube/Tape/Exciter nếu thật sự triển khai, drive 0–24 dB, output trim, mix, oversampling 1/2/4/8x tùy backend | Không gọi soft clip là mô phỏng tape thật; no-op drive=0 theo thiết kế; loudness-match, không thêm khi nguồn méo |
| Reverb | Algorithmic/IR hợp lệ; FX send/return chung, filter wet, ducking theo vocal | type Room/Plate/Hall/Chamber, pre-delay 0–200 ms (auto 10–60), decay 0.1–10 s (auto 0.4–2.5), damping 0–100, HP/LP, send -60..0 dB, wet mix nếu insert, ducking | Không tự thêm reverb lên master; tail/crossfade, shared bus giảm CPU; không double dry |
| Delay | Delay line stateful, feedback stable; tempo sync `60000/BPM × note multiplier` | time 1–2000 ms hoặc note 1/4,1/8,dotted/triplet; feedback 0–90%, stereo mode, HP/LP, send/mix, ducking | Không sync nếu BPM không chắc; user nhập BPM hoặc free delay; giữ tail, feedback <1 |
| Stereo/Mid-Side | M=(L+R)/2, S=(L−R)/2; L=M+S, R=M−S; width theo side gain, balance/pan riêng | width 0–150% (100 giữ nguyên), mid/side EQ/gain, mono preview, correlation/L-R meters, low-band mono tùy chọn | Không mặc định mono bass nếu mất thông tin; đo mono compatibility, không stereoize mono bằng delay tùy tiện |
| Phase/polarity | Kiểm tra correlation/coherence, time lag trên nguồn liên quan, test polarity +/− | source/reference, offset sample/ms, polarity từng track/kênh, apply/undo, phase/correlation plot | Chỉ tự đề xuất nếu liên hệ vật lý hoặc cùng take; không đảo pha nhạc cụ độc lập để tăng meter |

Tất cả hiệu ứng spatial/harmonic cần latency/tail báo cho graph. Render tail: mặc định giữ timeline bài và tail trong phạm vi có ý đồ đã chọn; nếu kéo dài cuối bài vì reverb, cho tùy chọn giữ tail hoặc giới hạn bằng fade cuối, không cắt đột ngột. Không thay đổi cấu trúc ngoài chính sách xuất. Oversampling tăng CPU/RAM; chỉ áp dụng node cần, không oversample toàn project nếu không cần.

## 7.7 Vocal và nhạc cụ theo role

Chain khởi tạo vocal: restoration (nếu cần) → pitch/timing (consent) → corrective EQ → de-esser → gain riding/compression → tonal EQ/saturation (nếu cần) → send reverb/delay → group balance/automation. Có thể đổi thứ tự khi detector và QC chứng minh tốt hơn; không ép tất cả vocal giống nhau. Lead ở trung tâm theo prior, backing/harmony/double hỗ trợ và không tự tạo bản sao stereo; ad-lib giữ biểu diễn; vocal đã xử lý bypass hiệu ứng trùng. Beat stereo: ưu tiên gain/masking/dynamic EQ, giữ width và dynamics. Không tách beat nếu chưa cần.

| Role | Điều cần bảo vệ | Action có điều kiện |
|---|---|---|
| Kick/snare/percussion | Transient, rhythm | Corrective EQ, compressor attack phù hợp, transient, phase với mic cùng nguồn |
| Bass/sub | Fundamental, sustain, low-end | Gain/low-band EQ, dynamics, kick sidechain |
| Guitar | Harmonic/midrange, stereo gốc | Masking với vocal/keys, EQ, panning nếu mono |
| Piano/keys/synth | Transient hoặc pad texture, stereo | EQ/dynamics, panning/width có kiểm soát |
| Strings/brass/woodwind | Dynamics/texture | EQ nhẹ, group balance, room send nếu phù hợp |
| FX/ambience | Không gian, tail | Gain/HP nếu masking; tránh gate cứng |
| Other/unknown | Tín hiệu nguồn | Neutral gain và corrective processing có bằng chứng |

# 8. Mixing, routing, automation và optimizer

## 8.1 Processing graph và bus

Graph DAG có track input → effects → gain/pan → group bus (Vocal, Drums, Bass, Music, FX) → Mix Bus → Master Bus. User có thể route trực tiếp hoặc đổi group, không tự tạo bus không có nguồn. Send FX tách pre/post fader (mặc định post), wet-only return, không cộng dry hai lần. Detector edge không cộng vào audio; validate audio và detector dependency không tạo vòng lặp, không route Master về track. Feedback chỉ trong DSP delay node đã giới hạn. Sidechain nguồn mất → bypass rõ trạng thái, không dùng detector khác tùy tiện. Track mono→stereo theo pan; stereo giữ layout; bus chuẩn stereo trừ cấu hình mono rõ ràng. Compensate cumulative latency theo path max, kể cả dry/wet/sidechain; align signals trước sum. Meter trước/sau gain đúng scope. Solo/mute audition không làm thay export trừ render mute đã commit. Bus collapse UI không làm mất track bên trong. Remove track cập nhật routing, automation references, detector edges và cache; undo khôi phục đúng ID.

## 8.2 Spectral Masking

Tính energy E_i(t,b) trên cùng timeline và band, theo gain hiện tại, activity a_i(t); chồng lấn `Σ w_b*a_i*a_j*min(E_i,E_j)` chỉ là proxy, chuẩn hóa theo độ dài/energy và role; bổ sung asymmetry theo target/masker, ngưỡng hearing/masking hiệu chỉnh, transient/attention. Không dùng overlap thuần làm ground truth. Tạo sparse matrix chỉ cặp cạnh tranh có activity đáng kể, group trước để tránh O(N²) nặng; giới hạn cặp top-K theo role và band. Action: giảm band ở masker khi target hoạt động, hoặc gain/pan nhẹ nếu không phá stereo. Ví dụ beat cắt dynamic 1–3 dB tại band vocal cạnh tranh, kick duck bass 1–3 dB theo onset nếu có evidence. Duy trì tonal balance masker khi target nghỉ; attack/release smoothed; tránh xử lý đồng thời EQ/sidechain trùng mục tiêu. UI heatmap/overlap trước-sau, chọn target/source/dải, max reduction, attack/release, bus output, PDC, listen detector. Không hiển thị vùng masking nếu chưa phân tích. A/B cùng loudness, kiểm vocal clarity và instrument balance; bypass nếu chỉ số tốt nhưng bản mix nghe suy giảm.

## 8.3 Dynamic automation

Phân đoạn theo structure/activity; gain rider theo phrase/window 100 ms–1 s hoặc dài hơn, không phản ứng từng sample như compressor; automation curve knots theo sample frame, linear/smoothed interpolation, attack/release hoặc slew rate, default gain bound ±2–3 dB, thay đổi chậm tránh pumping. Với vocal, cân câu nhẹ; masking theo detector; reverb/delay send cuối câu khi phù hợp; bus gain theo đoạn; width/chorus chỉ nếu ý đồ cho phép. Không auto đổi toàn EQ/ratio mỗi block; tham số khó automate dùng safe transitions. Manual lane cho add/move/delete điểm, select region, smoothing 0–2000 ms (theo parameter), bounds, lock point/segment, reset region, undo. Precedence: lock/manual point > manual lane > auto curve > static base; không cộng dồn bất ngờ. Nếu effect Off, lane inactive nhưng lưu lại. Timeline zoom không thay frame. Test continuity, boundaries, loop, offline/realtime nhất quán.

## 8.4 Global Mix Optimization

Baseline cho multitrack là aligned gain-staged mix (không dùng raw sum clip); stereo baseline original với monitoring gain. Render candidate trên 3–5 đoạn đại diện (vocal active, low/high energy, verse/chorus/transient, quiet/noise nếu liên quan), 8–20 s/đoạn, có preroll/tail. Tạo candidate từ rule-based, bounded coordinate descent/parameter search theo nhóm ưu tiên (gain, masking, dynamics, tonal); không tối ưu hàng trăm tham số một lúc. Nhanh một plan; Smart 2–3 candidate/vòng giới hạn 2–3 vòng hoặc tổng budget 6 candidate; Chuyên sâu tối đa 5 candidate/vòng và 10 tổng mặc định, điều chỉnh bằng benchmark/resource. Candidate count gồm baseline theo policy thống nhất, log số thực. Không huấn luyện model khi chạy.

Hàm mục tiêu đề xuất `J=Σ w_k*normalized_cost_k` với masking, loudness balance theo role, dynamics, tonal, artifact proxy, preservation penalty. Normalize theo baseline/role và clamp; missing metric bỏ khỏi mẫu và renormalize weights, không coi thiếu là tốt. Technical gates (finite, sync, peak, permissions/locks, no new severe artifacts) loại candidate ngay. So sánh loudness matched, cân bằng lợi ích/rủi ro; nếu improvement nhỏ dưới uncertainty đã calibrate, ưu tiên baseline/ít can thiệp. Kiểm tra toàn bài sau chọn; nếu excerpt tốt nhưng full QC fail, rollback hoặc giảm action trong giới hạn retry 1–2 lần, không vòng lặp vô hạn. Không dùng score J làm “độ hay 100/100”; ghi proxy và listening requirement. Resource manager có quyền giảm candidate, nhưng không thay chất lượng file âm thầm.

```text
analyze(snapshot) -> issues
baseline = safe_baseline(snapshot)
plan = compile(issues, intent, locks, consent, capabilities, budget)
for candidate in bounded_search(plan, baseline):
    render_excerpt(candidate, preroll, selected_regions)
    if hard_gate_fail: reject
    else: compare_loudness_matched(candidate, baseline)
chosen = best_supported_or_baseline()
render_full(chosen)
qc = full_technical_and_proxy_qc()
if qc.invalid: bounded_repair_or_rollback()
commit_valid_version_or_report_failure()
```

# 9. Mastering và nhạc tham chiếu

## 9.1 Adaptive Mastering

Input là pre-master stereo hoặc bản hoàn chỉnh; không bắt buộc tham chiếu. Phân tích full-band, integrated loudness/LRA, true peak, crest, spectral tilt, M/S, correlation và lỗi nguồn. Xác định master intent và headroom; lập chain corrective EQ → dynamic EQ/multiband/bus compression nếu cần → tone/saturation nếu cần → stereo/M-S nếu cần → gain/loudness/true-peak limiter → full QC. Chain có thể bypass mọi effect, kể cả giữ nguyên file lossless khi nguồn đã đạt yêu cầu và định dạng không đổi; không tạo reverb/pitch/timing mới trên master mặc định. Khi đã dùng Matchering hay backend reference đầy đủ, không chạy thêm chuỗi master đầy đủ lần hai; chỉ bổ sung bước an toàn cần thiết.

| Style | Mục tiêu / ràng buộc |
|---|---|
| Balanced | Cân bằng tonal/dynamics, thay đổi vừa phải |
| Warm | Giảm harshness, tăng cảm giác ấm nhẹ, không làm đục |
| Bright | Chi tiết/presence, giới hạn sibilance và high boost |
| Punchy | Giữ transient và low-end, không đồng nghĩa loudness tối đa |
| Wide | Kiểm soát side/width, mono QC bắt buộc |
| Vocal Focus | Tăng khả năng nghe vocal, ưu tiên masking nếu có stem, không chỉ boost treble |
| Natural | Penalty preservation cao, giữ dynamics/space, ít effect |
| Reference Match | Mục tiêu từ reference tương thích, có strength |
| Custom | User chọn mục tiêu/limits, không bỏ hard gates |

Master Inspector (17): chuỗi effect auto/manual/off, EQ response và spectrum, loudness/true peak/LRA/GR thật, target style và loudness, reference picker, limiter editor (89). “Mastering tự động” dùng pre-master đã lưu hợp lệ; nếu pre-master stale, yêu cầu render lại hoặc chọn rõ version cũ. Không âm thầm mix lại tracks ở công việc chỉ Mastering.

## 9.2 Reference Mastering

Import reference local, validate như asset riêng, không trộn vào timeline hay export, lưu hash và metadata. Nghe A/B ở cùng loudness, chọn đoạn đại diện phù hợp, phân tích median band energy, spectral tilt, dynamics, stereo; so sánh genre/arrangement compatibility. Tạo EQ correction từ chênh lệch phổ làm mượt, giới hạn broad gain ±3 dB khởi tạo, không copy narrow peak/harmonic; weight theo độ tin cậy và strength 0–100%. Strength=0 bypass reference (còn adaptive mastering nếu chọn); 100% là mức correction đã giới hạn, không cam kết giống bản mẫu. Dynamics/stereo matching chỉ nếu không phá nguồn; preservation ưu tiên. Có thể dùng Matchering như adapter riêng nếu giấy phép phù hợp, sau đó QC và không master double. UI (34): chọn/đổi/xóa reference, waveform/player, độ mạnh, giữ độ động, Dùng tham chiếu/Hủy. Reference thiếu hoặc sai format: chọn lại hoặc master độc lập. Không bắt buộc tải nhạc tham chiếu hay internet.

## 9.3 Loudness và True Peak

| Profile | LUFS mục tiêu khởi tạo | Ceiling dBTP |
|---|---:|---:|
| Natural | -18..-16 | -1 |
| Streaming | -14 | -1 |
| Balanced Loud | -12 | -1 |
| Commercial Loud | -10 | -1 |
| High Energy | -9..-8 | -1 đến -2 |
| Custom | user nhập, validate backend/profile | user nhập, ≤0 |

Đây là preset ứng dụng, không phải yêu cầu bắt buộc chung của nền tảng phát hành. Auto xét genre/source/intent, không tăng loudness nếu user ưu tiên tự nhiên. Đo BS.1770 integrated, dùng `G=target-current` nếu phép đo hợp lệ; dự báo peak và limiting budget. Nếu silence hoặc quá ngắn khiến loudness undefined, không normalize lên noise; chỉ peak-safe và báo lý do. Limiter lookahead, linked stereo, oversampled true-peak detector phù hợp BS.1770; khởi tạo oversampling 4x ở 44.1/48k hoặc backend đã kiểm chứng, lookahead 1–10 ms, release 20–500 ms/adaptive, gain envelope liên tục, bù latency. Manual ceiling -6..-0.1 dBTP (default -1), input gain, release, lookahead, oversampling enum được hỗ trợ, GR meter. Khởi tạo ngân sách limiter GR nhẹ 1–3 dB; peak reduction kéo dài/mất transient → giảm target có ghi lý do. Không dùng sample peak meter thay true peak. Đo lại full render ở rate đích, FFmpeg loudnorm hoặc bộ đo độc lập đã verify; two-pass nếu dùng loudnorm, set output sample rate rõ vì dynamic mode có thể upsample. Nếu codec lossy overshoot, điều chỉnh ceiling/gain rồi mã hóa lại tối đa 1–2 lần; báo nếu không đạt. Target ±0.5 LU nếu khả thi; nếu không, thông báo mức an toàn và giữ ceiling. Không làm sai target bằng cách sửa số đo UI.

# 10. Quality Control, version, A/B và tinh chỉnh

## 10.1 QC ba lớp

| Gate / chỉ số | Phương pháp | Hành động |
|---|---|---|
| File integrity | Decode toàn file, format/channels/rate/frames/metadata phù hợp | Block publish khi lỗi |
| Finite | Không NaN/Inf; kiểm từng block và output | Abort, isolate node, rollback |
| Digital clipping | Kiểm PCM/sample peak và dấu hiệu mới, phân biệt source clipping | Không phát sinh clipping mới; không tuyên bố source đã sạch nếu vẫn còn |
| True Peak | Detector chuẩn + đo độc lập ở rate/codec đích | Block export final vi phạm ceiling đã chọn, repair hữu hạn |
| Loudness | Integrated LUFS và LRA/short-term | Target ±0.5 LU nếu khả thi; safe lower target ghi rõ |
| Duration/timing | Expected frames, timeline offsets, latency, encoder delay/padding, tail policy | Không sai lệch ngoài policy; WAV sample-accurate khi không đổi duration/rate |
| Continuity | Boundary derivative/transient outlier, null/signal test, overlap | Reject click/seam nghiêm trọng; không nhầm onset thật |
| Pitch/identity | F0/notes/structure/offset so với nguồn nếu relevant | Không thay đổi ngoài consent; metric chỉ proxy |
| Mono/stereo | L/R balance, correlation theo band, mono sum loss ở thành phần quan trọng | Cảnh báo/giảm width/rollback khi mới phát sinh vấn đề |
| Dynamics | Crest, active dynamics, GR distribution, LRA | Phù hợp intent, tránh overcompression/pumping |
| Tonal/masking | ERB energy, resonance, overlap, role loudness | Proxy theo mục tiêu; không ép phổ giống preset |
| Noise/artifact | Noise floor/proxy, clipping/aliasing/separation leakage | So sánh trước/sau; nghe kiểm tra với confidence thấp |
| Preservation | Original hash, recipe permissions/lock, delta magnitude | Hard gate với original, lock và permission |

QCReport phân biệt pass/warn/fail/not-applicable/not-measured, mỗi item value/unit/threshold/evidence/confidence/version. Technical pass không bảo đảm nghe hay. Các proxy có thể dùng trọng số nội bộ: vocal clarity 15%, tonal 15%, separation 15%, dynamics 10%, noise/distortion 10%, stereo/mono 10%, naturalness 10%, loudness 5%, continuity 5%, identity 5%; hiệu chỉnh theo mục tiêu, bỏ không áp dụng và renormalize. Không hiển thị tổng điểm như đánh giá khách quan. Với tách stem không có ground truth, ghi “ước lượng”, không dựng SDR giả. Listening review người dùng là quyết định nghệ thuật cuối cùng.

## 10.2 Results, báo cáo và version

Khi job đạt technical gate, commit immutable RenderVersion gồm snapshot/plan hash, loại công việc, output refs, QC report, model/backend versions, summary thay đổi, warnings/degraded scope, duration/tail. UI tự sang Kết quả của project nếu project đang active và user không chỉnh nơi khác; job hàng đợi khác chỉ toast có nút mở. Hiện waveform A/B, toggle A/B, loudness match (mặc định bật khi so sánh), sync, version selector, measured loudness/true peak/clipping/mono, change summary, QC report, “Tinh chỉnh”, “Xuất bài nhạc”. Không có kết quả → empty state; đã chỉnh thông số → stale banner, primary Xử lý lại; cho xuất version cũ chỉ khi chọn rõ, nhãn cũ và confirm không phải kết quả mới. Partial/degraded có nhãn và danh sách công đoạn thiếu; không gắn “đã hoàn thiện” nếu chưa đáp ứng phạm vi yêu cầu.

Version history: xem thời điểm, task, intent, model, QC, version parent, export record. Restore chọn version hợp lệ/recipe; không ghi đè source; tạo revision mới khi hoàn tác recipe; có thể nghe version cũ ngay. Undo/redo là command stack cho edit, không xóa file render đã xuất; không đảo ngược job đang chạy một cách không an toàn. Checkpoint chỉ lưu artifact hợp lệ; failed candidate cách ly hoặc dọn cache theo policy. QC fail → bounded repair hoặc rollback version hợp lệ trước; nếu không có, giữ source/baseline, không xuất dưới nhãn master đạt chuẩn. “Không có cải thiện rõ ràng” cho A/B, giữ gốc hoặc mix nhẹ; không bắt buộc người dùng chọn bản xử lý chỉ vì đã mất thời gian.

## 10.3 Tinh chỉnh theo cảm nhận và ngôn ngữ tự nhiên

Cấp 2 UI 29: slider độ rõ vocal, bass, không gian, lực/độ động (0–100, 50 neutral); có reset về neutral, preview, áp dụng, hủy, lock status. Slider điều khiển mục tiêu có dấu `intent=(value−50)/50`, không phải dry/wet hoặc EQ dB trực tiếp. Cường độ xử lý tổng thể 0–100 điều khiển budget can thiệp; 0 bỏ enhancement tự động tùy policy nhưng không bỏ QC/true peak safety, 50 balanced, 100 mạnh hơn trong guardrails, không override lock/consent. Không cho slider vocal nếu instrumental/không có căn cứ; hiển thị giải thích hoặc gợi ý tách.

Text instruction vi/en local parser: normalize Unicode, lowercase, từ đồng nghĩa và negation, từ chỉ mức độ (nhẹ/hơn một chút/mạnh/rất), target role và vùng nếu xác định; map vào allowlisted intent, không thực thi code. Ví dụ:

| Yêu cầu | Intent | Hành động được phép |
|---|---|---|
| “Vocal rõ hơn một chút” / clearer vocals | clarity + nhẹ | gain/masking/EQ/dynamics có điều kiện |
| “Bass mạnh hơn nhưng không ù” | bass +, constrain mud | low-end balance, dynamic EQ, kiểm kick |
| “Giảm tiếng chói” | harshness − | dynamic EQ/de-esser theo detector |
| “Ấm hơn” | warmth + | tonal EQ/saturation nhẹ nếu cần |
| “Rộng hơn, vẫn nghe mono tốt” | width +, mono guard | M/S có giới hạn |
| “Giữ giọng tự nhiên, không chỉnh cao độ” | preserve high, pitch off | khóa permission pitch false |
| “Âm lượng lớn hơn” | loudness intent + | target/limiter trong guardrails |
| “Chỉnh hết phô và lệch nhịp” | pitch/timing requested | xin consent riêng, preview, không tự apply |

Parser trả structured IntentSpec + matched spans + confidence + unsupported clauses. Nếu mơ hồ/xung đột (giọng rõ hơn nhưng giảm vocal), hỏi lựa chọn cụ thể (59), không âm thầm bỏ câu; unsupported (đổi lời, sáng tác, tạo giọng) báo ngoài phạm vi. Text và slider đồng bộ cùng intent, thay thế giá trị tương ứng, không cộng dồn effect trùng. Hiện “Sẽ điều chỉnh...” với plan tóm tắt trước preview; không cần LLM lớn. Preview dùng cùng graph/locks/QC nhưng phạm vi đoạn; Apply lưu revision và stale version, chạy full render khi user bấm xử lý lại. Không tự lưu draft chưa xác nhận. Preset cá nhân lưu mục tiêu, mode, policies, allowable manual params/locks theo role; không mặc định copy EQ frequency tuyệt đối sang nguồn khác. Tên preset, rename/delete/apply, collision xử lý rõ, version schema. Preset không lưu đường dẫn nguồn/permission pitch tự động cho project mới; consent phải xác nhận theo project.

# 11. Pipeline: ba đầu vào, năm công việc, ba chế độ

## 11.1 Hợp đồng công việc

| Công việc | Điều kiện | Pipeline | Đầu ra / fallback |
|---|---|---|---|
| Mix & Master | ≥2 track có thể phối, hoặc stereo được phép tách/remix | validate→analyze→optional restoration/consented pitch/timing→gain/EQ/dynamics/masking→bus/optimizer→master→QC | pre-master + master + processed tracks nếu có; stereo không tách chỉ mastering phải ghi scope fallback |
| Chỉ Mixing | Track riêng hoặc stereo có model tách và user đồng ý | đến pre-master/QC mix, bỏ loudness master chain | pre-master, processed tracks; không gọi master; nếu stereo không tách thì không hoàn thành mixing riêng |
| Chỉ Mastering | Stereo gốc hoặc pre-master version hợp lệ | analyze stereo→master→QC | master; không tự remix hoặc tách stem; nếu nhiều track chưa mix, chọn pre-master/đề nghị Mix & Master |
| Chỉ phục hồi | Chọn file/track có lỗi | analyze→restoration có điều kiện→QC | recovered file(s) cùng channel layout, không auto mix/master; bypass nếu không cải thiện |
| Chỉ tách nhạc | Compound track/full song + model ready | preflight→separate→align/QC/preview | stems; không auto remix/master; nếu model fail thì failed/cancelled, không giả stems bằng DSP |

## 11.2 Luồng theo đầu vào

**Beat + Vocal**: chọn beat/vocal, có thể nhiều lead/backing → đồng bộ offset nếu cần, giữ silence → đo beat/vocal activity, key/BPM confidence, quality → restoration/pitch/timing có consent → gain staging, vocal chain → giảm masking trên beat khi vocal hoạt động → group/FX, global optimize → pre-master → master nếu task cần → QC → A/B baseline/processed → export. Không mặc định tách beat, không time-stretch vocal theo BPM suy đoán. Nếu thiếu beat/vocal hoặc track thuộc bài khác, hỏi phân loại/nhập bổ sung hoặc đổi loại project.

**Đa track**: classify role/unknown → timeline alignment → per-track features và role profiles → individual processing → pan/gain → bus routing, phase liên quan → sparse masking/sidechain → dynamic automation → mix bus → bounded optimize → pre-master/master → QC. Track 4–32 là phạm vi benchmark chính; số lớn hơn có thể hỗ trợ streaming nhưng phải preflight, không cam kết tốc độ. Không giới hạn vào bốn stem FxNorm. Số track nhiều dùng list virtualized, group collapse; không ẩn mất track khi xuất. Nếu FxNorm experimental được bật và đúng 4 group, ghi scope và so sánh DSP; không áp model cho arbitrary tracks.

**Bản hoàn chỉnh**: analyze stereo → nếu mục tiêu chung chọn adaptive mastering; nếu có lỗi cụ thể restoration nhẹ hoặc chỉ mastering tùy task; nếu cần chỉnh riêng vocal/drums/bass thì lập plan cần model, user có thể tải/chọn DSP stereo thay thế (chấp thuận phạm vi) → separate → stem review → residual-preserving remix/processed stem → master nếu task yêu cầu → QC → so sánh A/B stereo gốc và master. Nếu đã tốt, giữ nguyên hoặc xử lý tối thiểu. Không bắt buộc separation cho mọi bài.

## 11.3 Profile xử lý và thời gian

| Thành phần | Nhanh | Thông minh (default) | Chuyên sâu |
|---|---|---|---|
| Analysis | Features cần thiết, representative | Full relevant features, structure | Sâu hơn, nhiều đoạn nếu budget |
| DSP | Rule-based một plan | Adaptive + bounded candidates | More detailed candidate search |
| AI | Không mặc định, explicit task nếu cần | Model nhẹ phù hợp khi cần | RoFormer/alternative khi chất lượng cần và đủ budget |
| Automation/masking | Cơ bản, vẫn có nếu cần | Full relevant | Detailed per-section |
| Master/reference | Có; reference tùy chọn | Có | Có, thêm kiểm thử |
| QC | Hard gates đầy đủ | Hard gates + proxy | Hard gates + proxy/so sánh sâu |
| Resource limits | Luôn có | Luôn có | Luôn có; không vượt RAM vì chọn chuyên sâu |

Progress stages hiển thị thực tế theo plan: Chuẩn bị → Đọc/phân tích → Tách nhạc nếu có → Phục hồi/track effects → Mixing/optimization nếu có → Mastering nếu có → QC → Lưu kết quả. Skip stage không cần, percent weighted bằng units thực (frames/segments/candidates/stages), indeterminate nếu không ước tính được; không random tăng progress. Khi retry/fallback, hiển thị phase/tiến trình mới có giải thích, không hứa ETA nếu chưa đo. Hủy ở safe boundary, preserve checkpoint, không publish partial như final.

# 12. Export và hàng đợi

## 12.1 Export engine và UI (35–38, 73, 104–105)

Default WAV 24-bit, same project sample rate, stereo master, filename dự án + loại/version, save location đã cấp quyền; nhớ thiết lập hợp lệ gần nhất, không nhớ quyết định ghi đè cho file khác. Các output có checkbox: Final Master, Pre-master, Processed Stems (track/group theo manifest), Instrumental, Vocal Only, Recovered Audio/Separated Stems khi task tương ứng. Chỉ enable output tồn tại và đúng version; nếu chưa tách không tạo Vocal Only giả; nếu user chọn cần stem thì đề nghị chạy task riêng. Processed stems aligned sample start, tùy chọn export bus/track và FX returns với metadata; không hứa tổng stems bằng master nếu master nonlinear hoặc residual/FX khác; ghi rõ pre-master vs stem sum policy. Instrumental giữ phần không vocal thật theo nguồn/stem set; không tự tạo nhạc nền mới.

| Định dạng | Lựa chọn |
|---|---|
| WAV | PCM 16/24-bit hoặc 32-bit float; dither TPDF khi giảm xuống integer nếu phù hợp |
| FLAC | Lossless 16/24-bit theo encoder, compression level có thể mặc định |
| MP3 | 320 kbps mặc định, 128/192/256/320 nếu encoder hỗ trợ; sample rate hợp lệ |
| AAC/M4A | Quality/bitrate ví dụ 128/192/256 kbps theo encoder; không giả hỗ trợ format |
| AIFF | Input hỗ trợ; output tùy chọn nếu adapter được kiểm thử, không bắt buộc |

Sample rate same/44.1/48/96 kHz nếu codec cho phép; unsupported tổ hợp disable + lý do. Kênh stereo/mono nếu user chọn, mono downmix có preview/true peak QC riêng, không ép stereo từ mono trừ yêu cầu. Tên file validate ký tự/path traversal, không ghi ngoài thư mục được chọn; native picker quyền ghi. Conflict có ba hành động: Lưu tên mới, Thay thế bản xuất (chỉ export cũ, không source hoặc asset managed), Hủy; nhiều file conflict xử lý từng file hoặc “áp dụng cho tất cả bản xuất” khi user chọn. File nguồn/managed asset luôn block overwrite kể cả symlink/hardlink/resolved inode.

Luồng: snapshot version + ExportSpec → preflight disk/permission/collision → render hoặc copy artifact hợp lệ → resample rate đích → peak check/limiting nếu policy cho phép (ghi biến đổi) → dither một lần tại lượng tử hóa PCM phù hợp → encode temp cùng filesystem → decode/verify format, length/codec delay, true peak, loudness nếu relevant, finite, size/hash → atomic publish → record export metadata/path/QC. Nếu xuất nhiều file, mỗi file atomic, kết quả partial báo danh sách thành công/lỗi và retry phần lỗi; không xóa file đã xuất hợp lệ khi hủy. File tạm dọn hoặc quarantine; replacement dùng atomic swap/backup an toàn, giữ bản cũ tới khi mới verify. Mở thư mục bằng Finder; không tự upload. Toast thành công chỉ sau publish; khi cancel giữ master cũ, thông báo file nào đã hoàn thành.

## 12.2 Queue & batch

UI 19: danh sách jobs active/waiting/paused/completed/failed/partial/cancelled, project, task, mode, revision, phase, progress, action. Add jobs từ project hiện tại, nhiều project hoặc nhiều bài độc lập; mỗi job snapshot intent, model pins, output requirements, optional auto-export default Off, save location/preset nếu user bật. Reorder chỉ waiting, không reorder job active/final; remove waiting không xóa project. Pause all ngăn job mới và yêu cầu active pause tại checkpoint; nếu backend không hỗ trợ pause giữa inference, đợi safe boundary hoặc cancel/restart phase, hiển thị rõ. Resume kiểm tra snapshot/source/model/permission/SSD. Retry failed dùng checkpoint tương thích hoặc tạo job mới, có giới hạn; retry không tự ghi đè output. Khi project sửa trong queue, job vẫn dùng snapshot cũ, UI báo version; user có thể cập nhật job pending bằng explicit action. Một audio heavy job toàn app, model smoke test cũng dùng slot; download có thể chạy song song mức giới hạn khi không ảnh hưởng disk/thermal. Tổng tiến trình batch dựa count+phase, không đánh đồng partial với complete. Khi app thoát, lưu pending/checkpoint và tiếp tục sau mở lại nếu user chọn; không hứa xử lý khi app đóng.

# 13. Settings, runtime và tối ưu M1

## 13.1 Sáu tab Cài đặt — full Workspace

| Tab | Control và mặc định | Hành vi |
|---|---|---|
| Chung (20,112,116) | ngôn ngữ vi/en (vi), giao diện sáng, default task theo input, chất lượng Smart, preserve on, autosave on, hints on, drag-drop new on, hành vi khi hoàn thành mở Results nếu active, phím tắt, reset | Áp dụng mặc định project mới; không retroactively đổi recipe đã render. Reset chỉ settings, không source/model/project/output; xác nhận |
| Model AI (21,39–45,63–64,110) | bộ khuyến nghị, search/filter theo task/ready/compatibility, tên/chức năng/version/size/backend/status, download/pause/resume/cancel/detail/update/uninstall, auto unload on | Data registry thật, kiểm thử trước ready; inline missing model ở Studio, không yêu cầu Terminal |
| Hiệu năng (22) | Eco/Balanced/Performance, memory budget 4–8 GB default 6, acceleration on nếu hỗ trợ, auto unload on, thermal protection luôn bật, actual CPU/RAM/GPU nếu đo được, memory pressure, workers=1 | Profile không override hard safety; GPU unavailable hiển thị “Không đo được”, không giả %. Nếu tắt acceleration, check CPU adapter; có thể không đủ tốc độ |
| Âm thanh & xuất file (23) | device, monitor volume, project sample rate Auto, default WAV24, codec bitrate, channels, true peak/loudness default, dither Auto, export preset/quick export, reset | Validate tổ hợp, nhớ config; project rate thay đổi cần revision/resample và invalidate; playback device không đổi export |
| Lưu trữ (24,57) | project/model/cache/export location và dung lượng thực từng nhóm, free space, cache quota, open folder/change folder, clear cache | Chuyển location theo migration có checksum/atomic update, không mất source; dọn chỉ cache recreatable không active/pinned; không tự xóa model/source/export |
| Chẩn đoán (25,111,113) | app build/OS/ARM64/runtime, MLX/Core ML, dependency status, license, logs, smoke test, resource report, update app, export diagnostics | Số liệu thật; user xem/redact log trước chia sẻ; runtime install tự động từ nguồn đã xác minh; app update ký/notarized nếu phân phối |

Settings save tự động theo schema; nút apply chỉ cho thay đổi cần consent/restart; nếu save fail giữ draft/giá trị trước và báo. Không dùng khung settings popup. Popup chỉ dành cho model detail/download/remove, cache clear, reset, quyền và update. Filter/search model không làm mất trạng thái download.

## 13.2 First-run và runtime setup

Mở lần đầu: detect OS, chip, RAM, SSD free, architecture, audio device, runtime dependencies → hiển thị ngôn ngữ và status → “Bắt đầu với DSP” hoặc “Tải bộ khuyến nghị”. Bundle runtime ARM64/FFmpeg/DSP được kiểm thử hoặc installer quản lý riêng trong app support; user không cài Python/pip/Terminal thủ công. Không ghi đè Python hệ thống, không sudo. Kiểm tra version cụ thể của macOS, Python, MLX, Core ML/LiteRT/ONNX, FFmpeg build codecs/filters và licenses; smoke test từng nhóm. Nếu DSP core thiếu, disable xử lý và cung cấp nút Cài thành phần tương thích/Thử lại; vẫn mở project hoặc xem nếu có. Nếu AI chưa tương thích, cho DSP-only hoặc model thay thế đã test; không block toàn app. Model update không tự đổi recipe cũ. App update lưu project và dừng jobs trước cài, kiểm signature/hash, migration versioned, backup/rollback nếu lỗi. Offline vẫn dùng runtime/model sẵn có, download/update có thông báo riêng.

## 13.3 Ngân sách tài nguyên

| Hạng mục | Mục tiêu thiết kế | Hành động |
|---|---|---|
| Tổng RAM | 16 GB unified, CPU/GPU chia sẻ | Không cộng VRAM như vùng độc lập |
| App DSP | 2–4 GB thông thường | Streaming/block, feature cache compact |
| App AI | 4–6 GB mục tiêu (gồm runtime/worker) | Một model nặng, batch 1, unload/cache limit |
| Soft budget | 6 GB mặc định, có thể 4–8 theo profile | Giảm candidate/parallelism/cache nếu gần budget |
| Hard design budget | 8 GB tối đa mục tiêu app, không phải OS guarantee | Không khởi chạy job nếu estimate vượt; pause/cancel/fallback nếu vượt hoặc pressure xấu |
| SSD | Cài đặt dự trù 5–15 GB tùy model; cache quota cấu hình, ví dụ 20 GB mặc định | Estimate nguồn+stems+temp+exports+unpack; giữ dự phòng free space đề xuất max(10 GB, 5% volume) hoặc user policy, báo trước |
| Threads | ARM64 native, BLAS/FFT thread cap theo profile, tránh oversubscription | Eco thấp, Balanced adaptive, Performance vẫn an toàn |
| Concurrency | 1 heavy audio job; 1 heavy AI model; batch 1 | Smoke test/inference cùng scheduler, playback/UI ưu tiên |

Giám sát process footprint gồm worker và MLX allocator/Metal memory nếu API báo được, system memory pressure và thermal state Apple; không cộng trùng unified memory. Poll ~1 Hz cho UI resource, event-driven pressure/thermal. Normal: chạy. Warning/soft budget: dừng load mới, trim cache, giảm batch (đã 1 thì không giảm dưới 1), giảm threads/candidate, giảm segment nếu model hỗ trợ; Critical: pause/cancel safe checkpoint, unload worker nếu cần, hỏi dùng nhẹ nếu đổi scope. Thermal fair: theo dõi; serious: giảm tải hoặc pause heavy; critical: pause, không bypass bảo vệ; resume sau điều kiện ổn định (hysteresis ví dụ 15–30 s, không hứa chính xác) hoặc user. Nếu không thể đo metric GPU/nhiệt độ °C, hiển thị thermal state và “Không khả dụng”, không fabricated. Không cho user tắt bảo vệ critical.

## 13.4 Streaming và cache

Dung lượng PCM = durationSeconds × sampleRate × channels × 4 × số track (float32); 32 stereo track 5 phút 48k ~3.43 GiB chỉ raw, chưa kể copies. DSP block 4096–16384 frames khởi tạo, giữ filter/delay/reverb/envelope state (`reset=False` nếu dùng Pedalboard khi xử lý cùng stream); graph compile PDC, flush tail, test chunk equivalence. Analysis STFT overlap giữ window; AI segmentation theo model, overlap-add và trim padding. Master two-pass/streaming, đo global stats trước gain; không load cả bài nhiều lần nếu file/mmap đủ. Buffer pool có cap, tránh copy NumPy/MLX, quản lý dtype theo model validated. Cache index key gồm asset hash, project rate, role/time region nếu liên quan, graph/model/backend/schema/version, intent. Dữ liệu trung gian lưu SSD temp; LRU cho cache recreatable, active/pinned/render outputs không bị dọn. Khi thiếu disk không xóa nguồn, dừng job an toàn và cho dọn cache/chọn folder. Không dùng cache cũ khi source/hash/version đổi. Preview waveforms compact; UI virtualization. Logs rotation giới hạn (ví dụ 50 MB), không ghi PCM/raw personal paths mặc định.

# 14. Dữ liệu, IPC, trạng thái và recovery

## 14.1 Data contract

SQLite lưu metadata/transaction, audio/cache/render là file. UUID stable, revision monotonic, timestamps ISO 8601 UTC, UI locale local. Frame integer theo project sample rate; duration derived, không dùng float seconds làm khóa alignment. JSON schema versioned, enum chuẩn, null + reason cho unavailable; không NaN/Infinity. Model artifact metadata xác minh tách khỏi user project. Các entity tối thiểu:

| Entity | Fields bắt buộc / quan hệ |
|---|---|
| Project | id, name, type, sampleRate, createdAt, updatedAt, revision, settingsRevision, currentVersionId?, status, sourcePolicy, schemaVersion |
| AudioAsset | id, projectId, locator/bookmark/managedPath, sha256/fingerprint, originalFormat, rate, channels, frames, decodeRef, availability, warnings |
| Track | id, assetId, role/roleConfidence/roleLocked, name, offsetFrames, gainDb, pan, renderMute, groupBusId, effectIds, automationIds |
| Bus | id, projectId, type, name, parentBusId, gain/pan, effectIds, sendIds |
| Effect | id, targetId, type, mode, params, paramLocks, enabled, schemaVersion, latencySamples, tailPolicy |
| RoutingEdge | id, sourceId, destId, type audio/send/detector, gain, prePost, enabled |
| AutomationLane | id, targetParam, interpolation, bounds, smoothing, points[{frame,value,locked}], mode |
| FeatureSet | id, asset/track/bus/version scope, cacheKey, methodVersion, measured/estimated values+units, confidence, regions, unavailableReasons |
| Issue/ProcessingPlan | issue id/type/severity/evidence/region; plan id, snapshotHash, intent, tasks/effects/params/order, constraints, requiredModels, fallback, estimated resources |
| IntentSpec | task, mode, styleContext/target, intensity, vocal/bass/space/punch goals, loudness/ceiling, referenceId/strength, permissions, overrides |
| ModelRecord | registry metadata mục 6, installed versions/status, install path, hash, smoke test result, active job refs |
| JobSpec | jobId, projectId, revision/snapshotHash, task, planHash?, intent, modelPins, resources, exportSpec?, createdAt, attempt/parentJob |
| JobEvent | jobId, seq, stage, progress?, state, messageKey, params, timestamp, checkpointId?, errorCode? |
| Checkpoint | id, jobId, snapshotHash, phase, artifactRefs/hashes, backend/model pins, replay strategy, valid flag |
| RenderVersion | id, parentVersionId?, projectRevision, snapshotHash, task, recipeHash, outputs, QCReportId, state valid/partial/rejected, model provenance |
| QCReport | id, version/job id, metrics array with value/unit/status/threshold/confidence/evidence, hardGateResult, warnings, A/B refs |
| ExportSpec/Record | versionId, outputTypes, format, rate, channels, bitrate/bitdepth, destination permission, collisionPolicy, actual paths/hash/QC/result |
| Preset | id, name, schema, intent/policies, allowed role params, created/updated, không chứa nguồn/permission cũ mặc định |
| AppSettings | locale, defaults, performance, model policy, storage locations, audio device/export config, notification prefs, schema |
| NotificationEvent | id, code, severity, presentation, project/job/model ref, params, actions, read/dismissed, dedupKey, timestamp |

Ví dụ snapshot hợp lệ được lưu trong `contracts/snapshot.example.json`, đã đối chiếu `domain.schema.json`. Sử dụng `project.type`, `track.groupBusId`, `effect.paramLocks`, `intent.mode`, `styleContext`, `styleTarget`, `intensity` integer 0–100. Không dùng alias cũ `projectType`, `busId`, `lockedParams`, `quality`, `style` hoặc intensity 0–1.

## 14.2 IPC và command contract

IPC local authenticated/private (Unix domain socket hoặc XPC/stdio framed protocol theo triển khai), không mở public port, schema validate và timeout/cancel. Requests `{requestId, method, projectId?, revision?, payload}`, response `{requestId, ok, result?, error:{code, messageKey, params, retryable, diagnosticId}}`; events `{jobId, seq, stage, state, progress, ...}`. Idempotency key cho enqueue/export/download/commit để double-click không tạo job trùng. Worker không tự mutate UI store, trả artifacts/events; coordinator atomic commit chỉ khi snapshot hợp lệ, revision hiện tại khác thì version cũ/stale, không ghi đè recipe mới. Không nhận đường dẫn tùy ý từ text intent.

| Command/API | Guard | Result / side effect |
|---|---|---|
| project.create/open/search/rename/delete/save/saveCopy | permission/revision, delete confirmation | project state, autosave/transaction |
| asset.import/validate/relink/remove/duplicate | file access, duplicate policy, job conflict | asset/track IDs, partial issues, invalidate cache |
| track.setRole/setOffset/setGain/setPan/setMute/setRouting | bounds, lock, DAG, revision | new revision, undo command |
| effect.setMode/setParams/lock/reset/automation.edit | schema, consent, stable ID | graph change, stale results, preview invalidation |
| analysis.run/cancel | valid sources, slot | features, issues, progress |
| processing.plan/preview/start/pause/resume/cancel/retry | snapshot, dependencies, resource, model | job/preview/version, events/checkpoint |
| model.list/install/pause/resume/cancel/verify/update/remove | registry compatibility/license/disk/active refs | model lifecycle events |
| queue.add/reorder/pauseAll/resume/remove | pending/active state | queue snapshot |
| playback.play/pause/seek/selectAB/setMonitorGain | valid playback asset/device | player state, không đổi render |
| version.list/select/restore | version integrity | selected result/new revision on restore |
| export.start/cancel/retry | valid version, output eligibility, permission/conflict | export records, atomic publish |
| settings.update/reset, runtime.check/install, diagnostics.export | schema, consent, signature | settings transaction/diagnostics |
| intent.parse/apply, preset.save/apply/delete | supported intent, no auto-consent | draft/recipe revision |

## 14.3 State machines

Tách các trục state, không dùng một enum duy nhất cho mọi tình huống. Project lifecycle: empty/importing/validating/ready/readOnly/missingSource/deleted; analysis: notStarted/running/ready/stale/failed/cancelled; save: clean/dirty/saving/failed; result: none/valid/stale/partial/rejected; playback: stopped/playing/paused/error; job: queued/preflight/waitingForConsent/waitingForModel/running/pausing/paused/cancelling/cancelled/completed/partial/failed; export: queued/rendering/encoding/verifying/publishing/completed/partial/failed/cancelled. UI derive primary action từ active job/task/result; không khóa cả project khi playback hoặc xem kết quả cũ. Snapshot đang chạy immutable; edit xung đột disabled hoặc tạo draft mới rõ ràng, không đổi input job.

Model: notInstalled→preflight→downloading↔downloadPaused→verifying→unpacking→installing→smokeTesting→ready; any relevant state→failed/cancelled; incompatible preflight; updateAvailable là flag trên installed version, updating tạo version mới song song trên disk; inUse flag refcount; uninstalling→notInstalled chỉ khi không active. Runtime dependency: unknown/checking/missing/installing/verifying/ready/incompatible/failed. Không chuyển ready chỉ vì download complete. Model installed không ready nếu smoke test fail. Permissions: source/read/write/pitch/timing tách riêng, không dùng consent chung.

## 14.4 Recovery và checkpoint

Checkpoint tại phase boundary, artifact hash + snapshot/model/runtime pins + graph hash, atomic metadata commit. DSP state không serialize được thì restart node từ valid input với preroll; AI segment cache chỉ reuse nếu model config/overlap identical, không ghép output segment cấu hình khác mà chưa verify. Crash khi publish: journal temp/output state, kiểm tra file trước đánh dấu thành công, giữ export cũ nếu swap chưa commit. Khi mở app: check DB integrity/migration, tìm orphan temp, show recovery nếu checkpoint hợp lệ; không tự chạy job nặng không hỏi nếu trước đó đã hủy. Missing source relink hoặc read-only. Retry mặc định tối đa 1 lần nhẹ hơn cho OOM/backend transient, 1–2 lần repair QC/export, 2 lần download lỗi transient theo backoff; explicit retry tạo attempt mới. Checksum mismatch không retry vô hạn, quarantine. Nếu fallback thay phạm vi (stem→stereo), phải được user chấp nhận hoặc báo partial rõ; “Chỉ tách nhạc” không có DSP fallback tương đương. Log error stable code + diagnostic id, nguyên nhân/thao tác, không stack trace trong toast, chi tiết trong diagnostics. Tắt app an toàn: persist queue/checkpoint, cancel hoặc chờ safe boundary theo lựa chọn, không kill giữa atomic commit.

# 15. Danh mục thông báo, popup và hành động

## 15.1 Quy tắc trình bày

- Toast: sự kiện hoàn tất không cần quyết định, khoảng 4–6 giây, có hành động như Mở kết quả/Mở thư mục nếu hữu ích; lưu Notification Center để xem lại. Không chiếm workspace hoặc giật focus. Thông báo job nền không chuyển trang ngoài ý muốn.
- Banner/inline: trạng thái kéo dài hoặc có thể sửa ngay, gắn đúng project/model/control; giữ đến khi nguyên nhân hết hoặc user dismiss nếu an toàn. Có nút khắc phục trực tiếp. Progress hiển thị tại transport/queue/model row, không tạo popup mới mỗi %.
- Dialog/sheet: chỉ cho quyết định phá hủy, consent nghệ thuật, quyền truy cập, conflict, lựa chọn phạm vi hoặc lỗi chặn. Hiển thị title/body/context, primary/secondary/cancel rõ, focus trap; destructive không phải mặc định khi Enter. Không xếp nhiều modal; queue quyết định theo priority, giữ underlying context.
- Popover: menu, tooltip, chọn task/style/quality, chỉnh nhanh, không dùng cho lỗi chặn. Inline validation tại trường, thông báo bằng chữ và icon.
- Message schema: `code`, `messageKey`, `severity` (info/success/warning/error), `presentation`, `title_vi`, `body_vi`, `params`, `actions[{id,labelKey,enabled,reason}]`, `contextId`, `dedupKey`, `timestamp`, `persistent`, `diagnosticId?`. EN resource tương ứng phải có trước release; bảng dưới là bản copy tiếng Việt chuẩn. Placeholder `{...}` lấy dữ liệu thật, escape text, không dùng số demo. Nếu không có giá trị, bỏ câu/hiện không đo được. Dedup theo code+context+state; cập nhật progress thay vì tạo hàng loạt toast. Severity không chỉ bằng màu. Notification history lọc theo dự án/mức độ, đánh dấu đã đọc; không ẩn cảnh báo critical bằng preference.

## 15.2 Catalog sự kiện — copy tiếng Việt và hành vi

| Mã / artboard | Kiểu | Trigger | Tiêu đề và nội dung | Nút / xử lý |
|---|---|---|---|---|
| APP_FIRST_RUN · 64 | Sheet | Chưa setup | Thiết lập lần đầu. Ứng dụng xử lý trên thiết bị. Có thể bắt đầu bằng DSP và tải model khi cần. | Bắt đầu với DSP; Tải bộ khuyến nghị |
| RUNTIME_CHECKING · 111 | Inline | Đang probe | Đang kiểm tra môi trường. Kiểm tra macOS, kiến trúc và các thành phần xử lý. | Xem chi tiết |
| RUNTIME_MISSING · 111 | Banner | Dependency thiếu | Thiếu thành phần xử lý. Cần {component} để thực hiện {task}. | Cài thành phần; Chi tiết |
| RUNTIME_INSTALLING · 111 | Progress | Đang cài runtime | Đang thiết lập {component}. Tải, xác minh và kiểm thử trước khi sử dụng. | Xem tiến trình |
| RUNTIME_FAILED · 111 | Banner/error | Install/smoke fail | Không thể thiết lập môi trường. {reason}. Dữ liệu dự án không bị thay đổi. | Thử lại; Chẩn đoán |
| RUNTIME_READY · 111 | Toast | Smoke test pass | Môi trường đã sẵn sàng. {component} đã vượt kiểm tra. | Mở cài đặt |
| PROJECT_CREATED · 1 | Inline | Tạo project | Dự án mới. Nhập âm thanh để bắt đầu. | Chọn file |
| IMPORT_SELECT · 30 | Sheet | Chọn file | Nhập âm thanh. Kiểm tra danh sách file trước khi thêm vào dự án. | Thêm file; Nhập {n} file hợp lệ; Hủy |
| IMPORT_INVALID · 54 | Dialog/inline | Decode/unsupported | File không thể đọc. {file}: {reason}. Các file hợp lệ khác vẫn được giữ. | Chọn file khác; Đóng |
| IMPORT_PARTIAL · 106 | Banner | Một phần import thành công | Đã nhập một phần. {okCount} file đã nhập, {failedCount} file chưa thể đọc. | Xem file lỗi; Thử lại phần lỗi |
| IMPORT_DUPLICATE · 109 | Inline/banner | Fingerprint trùng | File nguồn đã có trong dự án. Không tự thêm trùng track. | Thêm bản sao; Bỏ qua |
| INPUT_AMBIGUOUS · 31 | Sheet | Không rõ nhiều bài/track | Các file này thuộc cùng một bài nhạc? Chọn cách tạo dự án để tránh ghép nhầm bài. | Cùng bài; Nhiều bài riêng; Hủy |
| ROLE_UNCERTAIN · 31 | Sheet | Role ảnh hưởng plan, confidence thấp | Xác nhận vai trò track. Chỉ cần xác nhận các track chưa chắc chắn. | Xác nhận; Dùng trung tính |
| OFFSET_REVIEW · 32 | Sheet | Offset kỹ thuật chưa rõ | Đồng bộ vị trí track. Giữ khoảng lặng đầu file; chỉ chỉnh offset khi có căn cứ. | Giữ nguyên; Áp dụng; Nghe thử |
| SOURCE_MISSING · 53 | Dialog | File mất/không đọc | Không tìm thấy file nguồn. {file} không còn ở vị trí đã lưu. | Định vị file; Chỉ xem |
| SOURCE_CHANGED · 97 | Banner/dialog | Hash khác | File nguồn đã thay đổi. Kết quả phân tích và bản render cũ không đại diện cho nguồn mới. | Chấp nhận nguồn mới; Định vị file cũ; Hủy |
| PERMISSION_REQUIRED · 114 | Dialog | Thiếu quyền read/write | Cần quyền truy cập thư mục. Chọn lại {folder} bằng hộp thoại macOS để cấp quyền. | Chọn thư mục; Chỉ xem |
| PROJECT_READONLY · 101 | Banner | Không ghi được / mở read-only | Dự án chỉ đọc. Có thể nghe và lưu bản sao vào thư mục có quyền ghi. | Lưu bản sao; Cấp quyền |
| SAVE_RUNNING · 2 | Inline | Dirty→saving | Đang lưu… | Không có hành động; trạng thái tự cập nhật |
| SAVE_FAILED · 102 | Banner | Commit fail | Chưa lưu được dự án. Thay đổi hiện tại chưa được ghi vào ổ đĩa. | Thử lưu lại; Lưu bản sao; Chi tiết |
| SAVE_DONE · 2 | Inline | Commit pass | Đã lưu. | Không có hành động; trạng thái tự cập nhật |
| PROJECT_RENAME · 56 | Dialog | Rename | Đổi tên dự án. Tên hiển thị sẽ được cập nhật trong lịch sử. | Lưu tên; Hủy |
| PROJECT_DELETE · 55 | Dialog | Delete request | Xóa dự án? Dữ liệu dự án sẽ bị xóa; file nguồn và các bản xuất được bảo vệ. | Hủy; Xóa dự án |
| TRACK_REMOVE · 68 | Dialog | Remove track | Xóa track khỏi dự án? File âm thanh gốc không bị xóa. Routing liên quan sẽ được cập nhật. | Hủy; Xóa track |
| ANALYSIS_RUNNING · 95 | Progress | Analyze start | Đang phân tích. Đọc phổ tần, loudness, vai trò track và tương tác. | Hủy phân tích; Xem chi tiết |
| ANALYSIS_FAILED · 96 | Banner | Detector/decode/cache fail | Không thể hoàn tất phân tích. Nguồn còn nguyên; {reason}. | Phân tích lại; Chi tiết |
| ANALYSIS_STALE · 97 | Banner | Source/graph relevant changed | Cần phân tích lại. Dữ liệu cũ không còn đại diện cho cấu hình hiện tại. | Phân tích lại |
| ANALYSIS_CANCELLED · 76/95 | Inline | User cancel | Đã hủy phân tích. Các dữ liệu hợp lệ trước đó được giữ. | Phân tích lại |
| ANALYSIS_READY · 2/3/4 | Inline | Features committed | Phân tích hoàn tất. {issueCount} vấn đề cần xem xét. | Xem báo cáo; Xử lý tự động |
| TASK_UNAVAILABLE · 92 | Inline | Task thiếu input | Chưa thể thực hiện công việc này. {reason}. | Chọn công việc phù hợp; Thêm file/model |
| MISSING_MODEL · 5 | Banner | Plan cần model chưa ready | Cần model {model}. {task} cần xử lý riêng {component}. | Tải model; Dùng DSP; Hủy |
| MODEL_DOWNLOAD_CONFIRM · 39 | Sheet | Download selected | Tải model AI. {model}, {size}. Sẽ kiểm tra tương thích, giấy phép và tính toàn vẹn. | Tải xuống; Xem giấy phép; Hủy |
| MODEL_DOWNLOADING · 40/110 | Row/progress | Download | Đang tải {model}. {received}/{total}; {speed} nếu đo được. | Tạm dừng; Hủy tải |
| MODEL_PAUSED · 110 | Row | Pause/network | Đã tạm dừng tải. Có thể tiếp tục khi sẵn sàng. | Tiếp tục; Hủy tải |
| MODEL_VERIFYING · 110 | Row | Verify hash | Đang xác minh model. Kiểm tra checksum trước khi cài. | Hủy khi an toàn |
| MODEL_UNPACKING · 110 | Row | Unpack/install | Đang giải nén/cài đặt. Chưa thể sử dụng model. | Hủy khi an toàn |
| MODEL_SMOKE_TEST · 111 | Row/progress | Inference test | Đang kiểm thử model. Kiểm tra khả năng chạy trên thiết bị. | Hủy; Chi tiết |
| MODEL_READY · 110 | Toast/row | All checks pass | Model đã sẵn sàng. {model} đã được cài đặt và kiểm thử. | Chi tiết; Tiếp tục tác vụ |
| MODEL_IN_USE · 110 | Row | Loaded active | Đang sử dụng. Model đang phục vụ {job}. | Chi tiết |
| MODEL_INCOMPATIBLE · 41 | Banner/dialog | OS/runtime/license unsupported | Model chưa tương thích. {reason}. | Chọn model khác; Dùng DSP; Đóng |
| MODEL_FAILED · 42 | Banner | Download/hash/install/test fail | Tải hoặc xác minh thất bại. {reason}. Model chưa được kích hoạt. | Thử lại; Chi tiết; Chọn model khác |
| MODEL_DETAIL · 43/125 | Sheet | Detail action | Thông tin model. Phiên bản, backend, nguồn, checksum, giấy phép và kết quả kiểm thử thực tế. | Kiểm tra model; Đóng |
| MODEL_UPDATE_AVAILABLE · 44/110 | Row | Registry update verified | Có bản cập nhật. {model} có phiên bản {version}. | Cập nhật; Để sau; Chi tiết |
| MODEL_UPDATE_CONFIRM · 44 | Dialog | Update | Cập nhật model. Giữ phiên bản cũ nếu bản mới không vượt kiểm tra. | Cập nhật; Để sau |
| MODEL_REMOVE_CONFIRM · 45 | Dialog | Remove installed inactive | Gỡ cài đặt model? Giải phóng {size}; không xóa dự án hay file đã xuất. | Hủy; Gỡ model |
| MODEL_REMOVING · 110 | Row | Uninstalling | Đang gỡ model… | Không có hành động; trạng thái tự cập nhật |
| MODEL_REMOVED · 110 | Toast | Uninstall pass | Đã gỡ model. Có thể tải lại khi cần. | Tải lại |
| LICENSE_REVIEW · 63 | Sheet | View/consent license | Giấy phép model. Mã nguồn, checkpoint và dependency có điều khoản riêng. | Xem điều khoản; Chấp nhận nếu cần; Hủy |
| LICENSE_UNVERIFIED · 63 | Banner | License/provenance unknown | Chưa xác minh quyền sử dụng. Model này chưa đủ điều kiện kích hoạt/phân phối trong cấu hình hiện tại. | Xem nguyên nhân; Chọn model khác |
| OFFLINE · 66 | Banner | Network required unavailable | Không có kết nối mạng. Xử lý local vẫn hoạt động với thành phần đã cài. | Tiếp tục offline; Thử tải lại |
| PITCH_CONSENT · 13/60 | Dialog | First artistic pitch request | Cho phép chỉnh cao độ? Có thể thay đổi nốt/vibrato của {track}. Nghe thử trước khi áp dụng. | Giữ nguyên; Cho phép chỉnh cao độ |
| TIMING_CONSENT · 88/123 | Dialog | First artistic timing request | Cho phép chỉnh nhịp biểu diễn? Có thể thay đổi thời điểm âm tiết/nốt trong vùng đã chọn. | Giữ nguyên; Cho phép chỉnh timing |
| EFFECT_RESET · 69 | Dialog | Reset manual effect | Khôi phục thông số hiệu ứng? Thay đổi thủ công của {effect} sẽ được bỏ. Có thể hoàn tác. | Hủy; Khôi phục |
| PARAM_LOCKED · 70 | Inline/dialog | Auto/manual conflict | Thông số đang được khóa. Auto Mix không ghi đè {parameter}. | Giữ khóa; Mở khóa |
| PARAM_INVALID · 117 | Inline | Invalid value | Giá trị ngoài phạm vi. Nhập {min}–{max} {unit}. | Sửa giá trị |
| ROUTING_CYCLE · 15/91 | Inline/error | Edge creates cycle | Không thể kết nối routing. Kết nối này tạo vòng lặp hoặc nguồn detector không hợp lệ. | Chọn nguồn/đích khác; Hủy |
| REFERENCE_SELECT · 34 | Sheet | Reference mode | Nhạc tham chiếu. So sánh ở cùng loudness, không thay đổi giai điệu/cấu trúc bài nhạc. | Chọn file; Nghe thử; Dùng tham chiếu; Hủy |
| REFERENCE_INVALID · 34 | Inline | Missing/bad/incompatible reference | Không thể dùng nhạc tham chiếu. {reason}. | Chọn file khác; Mastering độc lập |
| INTENT_PARSE · 58 | Sheet/inline | Text interpreted | Yêu cầu tinh chỉnh. Sẽ điều chỉnh {recognizedGoals}; giữ các giới hạn đã chọn. | Nghe thử; Áp dụng; Hủy |
| INTENT_AMBIGUOUS · 59 | Sheet | Conflicting/uncertain text | Cần làm rõ yêu cầu. {question} | Chọn mục tiêu; Sửa yêu cầu; Hủy |
| INTENT_UNSUPPORTED · 59 | Inline | Unsupported clauses | Yêu cầu ngoài phạm vi. Chưa hỗ trợ {unsupported}. | Sửa yêu cầu; Dùng phần đã hiểu |
| PRESET_SAVE · 115/133 | Dialog | Save preset | Lưu cấu hình xử lý. Lưu mục tiêu và chính sách, không ghi đè bài nhạc. | Lưu cấu hình; Hủy |
| PRESET_SAVED · 93 | Toast | Preset committed | Đã lưu cấu hình. {name}. | Mở cấu hình |
| PREVIEW_RUNNING · 98 | Progress | Render excerpt | Đang tạo bản nghe thử. Chỉ xử lý vùng chọn, không ghi đè bản master. | Hủy nghe thử |
| PREVIEW_READY · 29/98 | Inline | Preview passed | Bản nghe thử đã sẵn sàng. | Phát A/B; Áp dụng; Bỏ preview |
| PREVIEW_CANCELLED · 99 | Inline | Cancel | Đã hủy bản nghe thử. Bản kết quả cũ không thay đổi. | Nghe thử lại |
| PLAYBACK_FAILED · 65/131 | Banner/dialog | Audio device fail | Không thể nghe thử. Kiểm tra thiết bị âm thanh; kết quả xử lý vẫn được lưu. | Chọn thiết bị; Thử lại; Đóng |
| JOB_RUNNING · 6 | Progress | Processing | Đang {stage}. {progress} nếu đo được; nguồn/thông số của tác vụ hiện tại đã khóa. | Hủy xử lý; Xem tiến trình |
| JOB_CANCEL_CONFIRM · 46 | Dialog | Cancel active | Dừng xử lý bài nhạc? Lưu checkpoint hợp lệ; không thay thế kết quả trước đó. | Tiếp tục; Dừng xử lý |
| JOB_CANCELLED · 46/107 | Banner | Cancel committed | Đã dừng xử lý. Kết quả hợp lệ trước được giữ. | Xử lý lại; Khôi phục checkpoint |
| JOB_PAUSED · 107 | Banner | Pause safe | Đã tạm dừng xử lý. Checkpoint hợp lệ được lưu. | Tiếp tục; Hủy |
| JOB_RETRY · 67 | Dialog | Retry failed | Thử lại tác vụ. Chọn cấu hình nhẹ hơn hoặc dùng checkpoint tương thích. | Thử lại; Hủy |
| JOB_FAILED · 67/76 | Banner/error | Nonrecoverable job | Không thể hoàn tất xử lý. {reason}. Kiểm tra chẩn đoán để xác nhận các dữ liệu còn hợp lệ. | Thử lại; Xem chi tiết |
| MEMORY_PRESSURE · 47 | Banner | Pressure warning/critical | Bộ nhớ đang chịu áp lực. Đã giảm tải hoặc tạm dừng AI; không thay đổi chất lượng file. | Tiếp tục khi an toàn; Dùng DSP; Hủy |
| THERMAL_PROTECT · 48 | Banner | Serious/critical | Đang bảo vệ nhiệt độ. Tác vụ nặng được giảm tải/tạm dừng. | Tiếp tục khi an toàn; Dừng tác vụ |
| DISK_INSUFFICIENT · 49 | Dialog/banner | Preflight hoặc write fail | Không đủ dung lượng trống. Cần thêm {required}; hiện còn {free}. Không tự xóa nguồn. | Quản lý lưu trữ; Đổi thư mục; Hủy |
| MODEL_FALLBACK · 108 | Banner | Adapter failed | Đang dùng phương án nhẹ. {skippedScope} không được thực hiện. | Xem phương án; Chấp nhận; Chọn model khác |
| JOB_PARTIAL · 100 | Banner | Degraded output committed | Hoàn thành một phần. Đã thực hiện {doneScope}; chưa thực hiện {missingScope}. | Nghe bản hiện có; Hoàn tất phần thiếu; Chi tiết |
| STEM_REVIEW · 71 | Sheet | Uncertain separation | Chất lượng stem cần kiểm tra. Nghe từng stem và stereo gốc trước khi sử dụng. | Chấp nhận stem; Thử model khác; Giữ stereo gốc |
| QC_FAILED · 50 | Banner/dialog | Hard gate failed | Kết quả chưa đạt kiểm tra. {metric}: {actual}, giới hạn {target}. Giữ bản hợp lệ trước nếu có. | Xem chi tiết; Sửa/xử lý lại; Dùng bản hợp lệ |
| QC_NO_IMPROVE · 51 | Sheet/banner | Improvement uncertain | Không có cải thiện rõ ràng. Ưu tiên giữ bản gốc hoặc bản mix ít can thiệp. | Nghe A/B; Giữ baseline |
| LOUDNESS_LIMIT · 62 | Sheet/banner | Excessive limiting | Không thể đạt loudness an toàn. Mục tiêu {target} cần limiting quá mạnh; đề xuất {safeTarget}. | Dùng mức an toàn; Tự chỉnh; Hủy |
| NO_RESULT · 103 | Empty | No render | Chưa có kết quả. Chạy công việc đã chọn để tạo bản kết quả đầu tiên. | Xử lý tự động |
| RESULT_STALE · 94 | Banner | Revision changed | Kết quả đã lỗi thời. Bản đang xem là phiên bản cũ. | Xử lý lại; Xem phiên bản; Xuất bản cũ |
| RESULT_READY · 18 | Inline/toast | Final technical pass | Đã hoàn tất xử lý. Kiểm tra kỹ thuật đạt yêu cầu; nghe A/B trước khi xuất. | Mở kết quả; Xuất bài nhạc |
| VERSION_RESTORE · 27 | Dialog | Restore recipe/version | Khôi phục phiên bản? Thay đổi hiện tại được giữ trong lịch sử. | Khôi phục; Hủy |
| RECOVERY_AVAILABLE · 52 | Dialog | Valid checkpoint found | Khôi phục dự án. Tìm thấy checkpoint hợp lệ của {project} tại {time}. | Khôi phục; Mở bản đã lưu |
| QUEUE_ADD · 61 | Sheet | Add batch | Thêm vào hàng đợi. Các dự án xử lý tuần tự theo cấu hình đã chọn. | Thêm hàng đợi; Hủy |
| QUEUE_PAUSED · 19 | Inline/banner | Pause all | Hàng đợi đã tạm dừng. Không bắt đầu tác vụ mới. | Tiếp tục hàng đợi |
| QUEUE_DONE · 72 | Toast | Queue finished | Đã kết thúc hàng đợi. {completed} hoàn thành, {partial} một phần, {failed} lỗi, {cancelled} đã hủy. | Mở kết quả; Thử lại lỗi |
| EXPORT_SELECT · 35/73/139 | Sheet | Export valid output | Xuất bài nhạc. Chọn đầu ra, định dạng và thư mục lưu. | Xuất đã chọn; Hủy |
| EXPORT_CONFLICT · 36 | Dialog | Destination exists | File đã tồn tại. Chọn tên mới hoặc thay thế bản xuất cũ. Không ghi đè file nguồn. | Lưu tên mới; Thay thế bản xuất; Hủy |
| EXPORT_SOURCE_PROTECTED · 36 | Inline/error | Target resolves source/managed asset | Không thể ghi đè file nguồn. Hãy chọn tên hoặc thư mục khác. | Chọn tên khác; Đổi thư mục |
| EXPORT_RUNNING · 104 | Progress | Render/encode/verify | Đang xuất file. {stage}; {fileIndex}/{fileCount}. | Hủy xuất; Chi tiết |
| EXPORT_CANCELLED · 105 | Banner/toast | Cancel | Đã hủy xuất file. Bản master đã lưu không thay đổi; {completedCount} file đã xuất hợp lệ được giữ. | Xuất lại phần còn thiếu |
| EXPORT_FAILED · 38 | Banner/dialog | Write/encode/QC fail | Không thể xuất file. {reason}. Bản master hợp lệ vẫn được lưu trong dự án. | Chọn thư mục khác; Thử lại; Chi tiết |
| EXPORT_PARTIAL · 38/105 | Banner | Multi-export partial | Đã xuất một phần. {okCount} file thành công, {failedCount} file chưa hoàn tất. | Mở thư mục; Thử lại phần lỗi |
| EXPORT_DONE · 37 | Toast | Verified atomic publish | Đã xuất bài nhạc. {format}; {fileCount} file đã được kiểm tra. | Mở thư mục |
| CACHE_CLEAR · 57 | Dialog | Clear cache | Dọn bộ nhớ đệm? Chỉ xóa dữ liệu có thể tạo lại; không xóa nguồn, model hoặc kết quả. | Dọn cache; Hủy |
| CACHE_CLEARED · 24 | Toast | Clear success | Đã dọn bộ nhớ đệm. Giải phóng {size}. | Mở lưu trữ |
| STORAGE_MOVE_FAILED · 24 | Banner | Migration fail | Không thể chuyển vị trí lưu trữ. Dữ liệu cũ vẫn được giữ. | Thử lại; Chọn thư mục khác |
| SETTINGS_RESET · 112 | Dialog | Reset | Khôi phục cài đặt? Chỉ đặt lại cấu hình ứng dụng; không xóa dự án, model hoặc kết quả. | Hủy; Khôi phục |
| SETTINGS_SAVE_FAILED · 20/21/22/23/24/25 | Inline/banner | Settings write fail | Chưa lưu được cài đặt. {reason}. | Thử lại; Khôi phục giá trị trước |
| APP_UPDATE · 113 | Sheet | Update check | Cập nhật ứng dụng. Kiểm tra tương thích và chữ ký trước khi cài. | Kiểm tra cập nhật; Cài bản đã xác minh; Để sau |
| APP_UPDATE_FAILED · 113 | Banner | Update/migration fail | Không thể cập nhật ứng dụng. Phiên bản và dữ liệu hợp lệ trước được giữ khi có thể. | Thử lại; Chẩn đoán |
| APP_QUIT_ACTIVE · 6/19 | Dialog | Quit with active jobs/dirty state | Đang có tác vụ chưa hoàn tất. Lưu tiến trình trước khi thoát. | Quay lại; Lưu và thoát an toàn |
| DIAGNOSTICS_EXPORT · 25 | Sheet/toast | User exports diagnostics | Xuất báo cáo chẩn đoán. Xem và loại bỏ thông tin riêng tư trước khi chia sẻ. | Xem trước; Xuất báo cáo; Hủy |
| ANALYSIS_NO_ISSUES · 134 | Inline | No supported issue above threshold | Không phát hiện vấn đề đáng kể. Có thể giữ nguyên hoặc xử lý nhẹ theo mục tiêu. | Xem báo cáo |
| MODEL_FILES_MISSING · 125 | Banner | Installed file missing or hash mismatch | File model bị thiếu hoặc thay đổi. Cần sửa cài đặt trước khi dùng. | Sửa cài đặt; Chi tiết |
| CHECKPOINT_INVALID · 52 | Dialog | Checkpoint hash or runtime differs | Không thể khôi phục checkpoint. Có thể bắt đầu lại từ nguồn hợp lệ. | Bắt đầu lại; Hủy |
| DEVICE_DISCONNECTED · 131 | Banner | Playback device disconnected | Thiết bị phát đã ngắt. Chọn thiết bị khác để tiếp tục nghe. | Chọn thiết bị; Đóng |
| DEPENDENCY_IN_USE · 125 | Inline | Runtime has active references | Thành phần đang được sử dụng. Hãy đợi tác vụ kết thúc trước khi cập nhật hoặc gỡ. | Xem tác vụ |
| PRESET_CONFLICT · 133 | Dialog | Normalized preset name already exists | Tên cấu hình đã tồn tại. Đổi tên hoặc xác nhận thay thế. | Đổi tên; Thay thế; Hủy |
| MODEL_VERSION_UNAVAILABLE · 125 | Banner | Pinned release unavailable | Phiên bản model cũ không còn khả dụng. Không thể bảo đảm tái lập bản render cũ. | Chọn phiên bản khác; Giữ bản cũ |
| NOTIFICATION_UNREAD · 124 | Inline | Unread notification count positive | Có {count} thông báo chưa đọc. | Mở thông báo; Đánh dấu đã đọc |
| BACKUP_FAILED · 132 | Banner | Backup write or verify fails | Không thể sao lưu dự án. {reason}. | Thử lại; Chi tiết |
| BACKUP_RESTORE · 132 | Dialog | User selects verified backup | Khôi phục bản sao? Tạo revision mới; giữ lịch sử và nguồn. | Khôi phục; Hủy |
| UNEXPECTED_ERROR · 124 | Banner | Unclassified error | Đã xảy ra lỗi. {reason}. Xem chẩn đoán để kiểm tra dữ liệu. | Chẩn đoán; Đóng |

Các trường hợp bổ sung chưa có SVG riêng (ví dụ APP_QUIT_ACTIVE, routing lỗi, export partial) sử dụng component tương ứng trong 74–77/117, cùng layout và quy tắc trên. Không biến toàn bộ danh mục thành 100 popup. Các artboard 58/59 có copy minh họa; nội dung runtime sử dụng catalog này. Các lỗi không nhận diện mã cụ thể dùng `UNEXPECTED_ERROR` với “Đã xảy ra lỗi. Dữ liệu hợp lệ trước được giữ; xem chẩn đoán.”, chỉ khẳng định dữ liệu an toàn khi kiểm chứng được, nút Thử lại/Chẩn đoán/Đóng tùy retryability. Không lộ stack trace hoặc đường dẫn nhạy cảm.

# 16. Bảo mật, giấy phép và phân phối

- Local-first; sandbox/quyền file native macOS, security-scoped bookmarks nếu áp dụng, chỉ truy cập thư mục user chọn. Không yêu cầu quyền microphone/network rộng nếu không dùng. Không gửi âm thanh lên cloud, telemetry mặc định tắt; log redact file names/path/token nếu xuất; chỉ user chủ động chia sẻ. Network allowlist tải artifact/update/giấy phép, TLS; không tải executable/checkpoint không rõ provenance.
- Package native ARM64; code sign/notarize theo kênh phân phối, verify signature và checksum của app/runtime/registry/model. Không dùng deserialization pickle không tin cậy; ưu tiên định dạng trọng số an toàn đã xác minh; model conversion provenance và hash. Giải nén chống symlink/path traversal, giới hạn kích thước; không chạy script tùy ý từ metadata. Không yêu cầu sudo, không vô hiệu hóa Gatekeeper. IPC private, input validation, giới hạn payload, cancellation/timeouts. Không thực thi text command như code.
- Giấy phép phải audit từng version: Pedalboard GPLv3, Matchering GPLv3, Rubber Band GPL hoặc commercial license, FFmpeg tùy build LGPL/GPL và codecs, Basic Pitch Apache 2.0 theo project, FxNorm-Automix code MIT nhưng weights/IR/dataset cần kiểm tra riêng. Kiểm tra NumPy/SciPy/Librosa/SoundFile/MLX, dependencies native và checkpoint cụ thể; không suy ra license model từ framework. Sản xuất nội dung thương mại và phân phối app mã nguồn đóng là hai vấn đề khác nhau. Nếu phân phối closed-source, cần legal review/alternative DSP/native license, không coi tách process tự động giải quyết GPL. License manifest phải ghi SPDX/NOTICE/source obligations, upstream link, version, hash, allow install/use/distribute policy. Model chưa xác minh không tự đóng gói hoặc kích hoạt theo policy. User chịu trách nhiệm quyền sử dụng audio/reference; không tự lấy nhạc từ Internet.
- Cập nhật có release channel stable, kiểm chữ ký, compatibility, migration, version pins; không update runtime/model khi job active. Không tự xóa bản model cũ đang được project pin; user có thể quản lý storage và tải lại nếu phiên bản còn khả dụng. Không cam kết tái lập bit-exact qua backend/OS khác; lưu provenance và tolerance.

# 17. Kiểm thử và nghiệm thu

## 17.1 Phạm vi dữ liệu kiểm thử

Tối thiểu đề xuất 120 project độc lập, có quyền sử dụng: 20 beat+vocal, 20 multi 4–8, 20 multi 9–16, 10 multi 17–32, 20 stereo, 15 nguồn lỗi/nhiễu, 15 nguồn đã tốt. Các nhóm có thể chứa đa thể loại/chất giọng/sample rate, nhưng tổng bộ benchmark phải có 120 case phân biệt, tách tập hiệu chỉnh ngưỡng khỏi held-out evaluation; bổ sung synthetic signals. Có mono, stereo, file ngắn/dài, silence, tempo thay đổi, vocal nhiều take, tracks lệch offset, codec lossy, source clipping, mix đã master, stem ground truth. Không dùng nhạc không có quyền phân phối trong app smoke test.

## 17.2 Test matrix kỹ thuật và UI

| ID | Nhóm | Tiêu chí nghiệm thu |
|---|---|---|
| T-01 | Import | WAV/FLAC/AIFF/MP3/AAC hợp lệ decode đúng; unsupported/DRM/malformed xử lý lỗi từng file; không ghi nguồn; partial/duplicate/relink đúng |
| T-02 | Timeline | Offset/sample rate conversion đúng, giữ silence; PDC impulse chính xác; waveform zoom/seek không làm trôi audio |
| T-03 | Gain/pan/bypass | Gain response đúng tolerance (ví dụ 0.1 dB), mono equal-power, stereo identity, bypass null test (float32 tolerance đặt theo graph, ví dụ residual dưới -100 dBFS khi không resample) |
| T-04 | EQ/dynamics | Sine/sweep/step/impulse xác nhận response, threshold/ratio, attack/release, crossover sum, stable filters, no NaN, no seam |
| T-05 | Tone/space | Oversampling alias test, reverb/delay tail, feedback ổn định, dry/wet PDC, M/S reconstruct, phase only related sources |
| T-06 | Restoration | Synthetic noise/hum/click/clip + nhạc thật; giảm lỗi mà không làm mất harmonic/transient đáng kể; A/B; không tuyên bố khôi phục mất dữ liệu |
| T-07 | Pitch/timing | Off/consent/lock đúng, unvoiced/vibrato/formant, duration/offset; no unauthorized change; test vùng chọn |
| T-08 | Separation | Model smoke, labels, length/sync/finite, overlap boundaries; SDR/SI-SDR trên ground truth; residual bypass gần identity; nghe stem; fallback đúng |
| T-09 | Mixing | 3 input types × applicable 5 tasks × 3 quality modes; role unknown, 32 tracks, masking, routing cycle, bus, automation locks, FX sends |
| T-10 | Master | Reference/independent, source already good bypass, target unattainable safe target, true peak verify độc lập, silence undefined |
| T-11 | Export | Tổ hợp định dạng/rate/channels hợp lệ, dithering một lần, lossy decoded QC, conflict không ghi nguồn, partial/cancel/retry atomic |
| T-12 | Version/cache | Undo/redo/lock, stale results, snapshot immutable, cache invalidation theo dependency, preset, restore không mất file |
| T-13 | UI mapping | 145 artboard đều có route/component/state tương ứng; tất cả action có command/guard/feedback; không nút giả, không mock data |
| T-14 | Responsive | 1024×700,1280×800,1440×900,1920×1080; sidebar, settings full workspace, drawer, dialog scroll/footer, tiếng Việt dài, không clipping |
| T-15 | Accessibility | Tab order, focus, VoiceOver, icon labels, contrast 4.5:1, keyboard slider, shortcut, modal escape, zoom/cỡ chữ |
| T-16 | Notification | Mỗi code catalog test trigger/action/visibility/dedup; severity rõ; no false success; localized vi/en; không dialog spam |
| T-17 | Model/runtime | First-run không Terminal, download pause/resume, checksum wrong, unpack fail, disk, offline, incompatible, license, update rollback, remove in use |
| T-18 | Recovery | Kill worker/app ở phase/checkpoint, DB save fail, source missing, permission revoked, disk full, OOM, thermal, retry limit; giữ source/output hợp lệ |
| T-19 | Security | Path traversal/symlink/hardlink collision, bad artifact/registry signature, IPC invalid payload, no network audio, diagnostics redaction |
| T-20 | Performance | M1 16 GB, native ARM64, real workload, UI responsive, memory pressure, swap delta, thermal, sustained queue, no cumulative RAM leak |
| T-21 | Listening | Blind A/B loudness matched, multiple genres, compare baseline/manual mix where available; assess naturalness, clarity, balance, artifacts, identity |

Listening acceptance đề xuất: tập held-out, ít nhất 3 người nghe có kinh nghiệm khi có thể, random A/B ở cùng loudness, rating preference/artefact riêng; aim ≥80% case bản xử lý được đánh giá không kém baseline và không có lỗi nghiêm trọng mới trong bộ release test; đây là mục tiêu sản phẩm cần calibrate, không phải bằng chứng đã đạt. Nguồn đã tốt phải ưu tiên bypass nếu không có cải thiện. Không đạt → phân tích failure theo genre/role, chỉnh weights/limits, retest held-out; không tối ưu theo test final để tạo điểm giả.

## 17.3 M1 benchmark target

Đo trên M1 16 GB thực tế, ghi macOS, app/runtime/model hash, chế độ nguồn điện, nhiệt độ/thermal state, số track, duration, rate, codec, cold/warm model load, median/P95, peak footprint app + system pressure/swap delta. Các mục tiêu sau là **đề xuất cần đo**, không phải thời gian cam kết; báo riêng compute và thời gian end-to-end, không chọn lần nhanh nhất.

| Tác vụ (3–5 phút, 44.1/48 kHz) | Mục tiêu khởi tạo | Phạm vi |
|---|---:|---|
| Phân tích thông thường | ≤10 s | Nguồn đại diện, không tính tải model |
| Beat + Vocal | ≤30 s | DSP Smart cơ bản, ghi rõ có master/QC hay không; benchmark end-to-end riêng |
| 8 track | ≤60 s | DSP mix, cùng profile |
| 16 track | ≤120 s | DSP mix |
| 32 track | ≤240 s | DSP mix |
| Stereo mastering | ≤30 s | Không tách AI |
| HTDemucs | ≤120 s | Checkpoint cụ thể, batch 1 |
| RoFormer | ≤240 s | Checkpoint/segment cụ thể |
| Preview DSP | ≤3 s | Vùng ngắn 10–20 s từ cache hợp lệ, không AI mới |
| UI response | ≤100 ms mục tiêu | Input/menu/seek phản hồi trong workload, đo P95 |
| App RAM | 2–4 GB DSP; 4–6 GB AI; 8 GB budget max | Theo footprint tổng app/worker, không đếm trùng Metal |

Test sustained: queue ít nhất 10 bài liên tục, thay model, hủy/resume, playback khi render; không treo UI, không tăng RAM không giới hạn, pressure critical phải giảm tải/pause. Nếu model không đạt budget, đánh dấu không khuyến nghị trên M1, không kích hoạt mặc định; DSP-only vẫn hoạt động khi phù hợp. Nếu speed target không đạt, profiling và điều chỉnh profile/budget minh bạch; không hạ chất lượng output âm thầm. Không kết luận “chạy mượt” trước benchmark.

## 17.4 Thứ tự triển khai và release gate

| Giai đoạn | Deliverable | Gate |
|---|---|---|
| 0 | Repo/module boundaries, schema, license audit, pinned toolchain, native build | Runtime/core compile ARM64, unit tests, CI |
| 1 | Project/asset/timeline/player, storage/recovery, UI shell/settings full workspace | Import, playback, save, permission, no source mutation |
| 2 | Analysis, role classifier rules, effect registry, DSP gain/EQ/dynamics/restoration/space | Signal tests, stateful chunk/PDC, controls thật |
| 3 | Mixing, routing, masking, automation, decision engine, optimizer | Beat+vocal/multi real output, locks, QC |
| 4 | Mastering/reference/QC/A-B/export/version | Full stereo pipeline, export atomic, listening review |
| 5 | AI adapters/Model Manager/runtime install, separation/pitch, resource manager | Model ready smoke, license, M1 benchmark, fallback đúng |
| 6 | Queue, refinement, preset, all notifications, localization/accessibility/responsive | 145 mapping, end-to-end, state/error tests |
| 7 | Full regression, listening held-out, M1 sustained tests, signing/package | Tất cả gate bắt buộc pass; known limitations documented |

Resource manager, preservation, QC, recovery và localization phải được thiết kế ngay từ đầu, không chờ đến giai đoạn cuối. Không phát hành chức năng “chưa làm” dưới nhãn đã hoàn thành. Experimental bị ẩn khỏi default/recommended, có cảnh báo và chỉ bật nếu đủ license/compatibility. Định nghĩa hoàn thành: tất cả yêu cầu BẮT BUỘC có implementation + test evidence; 145 artboard có mapping và state thật; no critical/high issue chưa xử lý; runtime/model registry verified; benchmark M1 đạt mục tiêu đã chốt hoặc scope điều chỉnh được người dùng chấp thuận; nghe thử chất lượng đạt tiêu chí; release có docs, license, rollback. Điểm 10/10 chỉ xác nhận sau nghiệm thu, không dựa trên số lượng mục hoặc SVG hợp lệ.

# 18. Phụ lục A — Ánh xạ toàn bộ 145 artboard UI Kit V4.0

Bảng được đối chiếu với `manifest.json` thực tế. Mỗi ID giữ nguyên để lập trình và kiểm thử đối chiếu SVG. “Action” là chức năng phải thực thi thật; không phải nút tĩnh trong SVG. Các trang effect dùng cùng schema, các thông báo dùng catalog mục 15. Khi mockup có số demo hoặc layout mâu thuẫn, ưu tiên quy tắc tài liệu này.

| ID / file SVG | Tên theo manifest | Ngữ cảnh, action chính và kết quả mong đợi |
|---|---|---|
| `01-home.svg` | Dự án mới | Khởi tạo trống; chọn/kéo thả file → import, phân loại, tạo dự án; sidebar history/search/settings. |
| `02-beat-vocal.svg` | Tổng quan · Beat + Vocal | Beat + Vocal; đổi công việc/mode/style/loudness; chọn track, phân tích lại, preview, xử lý; gain/pan/M/S đúng scope. |
| `03-multitrack.svg` | Tổng quan · Đa track | Đa track; danh sách/group, waveform, role, mixer/timeline; phân tích tương tác và chạy plan đa track. |
| `04-full-song.svg` | Tổng quan · Bản stereo | Stereo; waveform lớn, spectrum, master độc lập; đề xuất tách nếu cần chỉnh riêng; không mặc định tách. |
| `05-missing-model.svg` | Thiếu model tại chỗ | Banner thiếu model trong project; Tải model → registry preflight; Dùng DSP → consent phạm vi stereo thay thế. |
| `06-processing.svg` | Đang xử lý | Job đang chạy; phase/progress thật, khóa mutation xung đột; Hủy → 46; điều hướng/nghe output cũ vẫn được. |
| `07-timeline.svg` | Timeline mở rộng | Timeline mở rộng; zoom, selection, offset, chiều cao track, automation, nghe vùng chọn; lưu frame positions. |
| `08-mixer.svg` | Mixer · Track và bus | Mixer track/bus/master; gain/pan, FX, mute/solo, group routing, meter; phân biệt audition và render. |
| `09-track-inspector.svg` | Thông số track | Inspector theo track chọn; mở nhóm hiệu ứng, mode/lock; chỉ hiển thị khả dụng theo role/backend. |
| `10-eq.svg` | EQ tham số | EQ tĩnh: CRUD band, filter type/frequency/gain/Q/slope; response, bypass/lock/reset/save, preview. |
| `11-dynamics.svg` | Compressor | Compressor: transfer curve, threshold/ratio/attack/release/knee/makeup/detector/lookahead, GR meter. Stereo link, Dry/Wet, gain reduction, detector mode. |
| `12-restoration.svg` | Phục hồi âm thanh | Restoration: noise/hum/click/clip/DC/plosive/breath/dereverb; bật khi có evidence, A/B, disabled nếu backend thiếu. |
| `13-pitch-timing.svg` | Chỉnh cao độ | Pitch editor: permission riêng, F0/note graph, key/scale/strength/retune/formant/vibrato; save draft, preview. |
| `14-space-stereo.svg` | Reverb | Reverb: type/pre-delay/decay/damping/filter/send/duck; shared FX bus, graph tail. |
| `15-routing-masking.svg` | Spectral Masking & Sidechain | Masking và routing: detector/target/band/range/attack/release/bus/PDC; validate cycle, heatmap thật. |
| `16-automation.svg` | Automation | Automation: lane/points/region/smoothing/bounds/lock/reset; thời gian theo frames, undo. |
| `17-mastering.svg` | Mastering · Điều khiển tổng thể | Master Inspector: chain, loudness/ceiling, reference, true peak/LRA; mastering chỉ nguồn/pre-master được chọn. |
| `18-results.svg` | Kết quả · A/B và QC | Kết quả: A/B sync+loudness match, version, measured QC, thay đổi, tinh chỉnh, export; không data demo. |
| `19-queue.svg` | Hàng đợi & xử lý hàng loạt | Hàng đợi: add/reorder pending/pause all/resume/cancel/retry/open result; một heavy job. |
| `20-settings-general.svg` | Cài đặt · Chung | Cài đặt chung toàn workspace; locale/defaults/autosave/preserve/hints/reset/shortcuts; lưu thật. |
| `21-settings-models.svg` | Cài đặt · Model AI | Model AI toàn workspace; search/filter/size/backend/status; download lẻ/bộ khuyến nghị, detail/update/remove. |
| `22-settings-performance.svg` | Cài đặt · Hiệu năng | Hiệu năng toàn workspace; memory budget/profiles/acceleration/actual pressure; bảo vệ critical bắt buộc. |
| `23-settings-audio.svg` | Cài đặt · Âm thanh & xuất file | Âm thanh/xuất file toàn workspace; device/rate/format/bitrate/kênh/quick export; validation. |
| `24-settings-storage.svg` | Cài đặt · Lưu trữ | Lưu trữ toàn workspace; size thật, location/permission, migration, clear recreatable cache. |
| `25-settings-diagnostics.svg` | Cài đặt · Chẩn đoán | Chẩn đoán toàn workspace; runtime/compatibility/license/logs/smoke/report/update. |
| `26-qc-report.svg` | Báo cáo QC chi tiết | QC report chi tiết; pass/warn/fail/not measured, measured vs proxy, evidence/threshold; không điểm giả. |
| `27-versions.svg` | Lịch sử phiên bản & hoàn tác | Version history; select A/B/restore recipe, version immutable, không ghi đè source. |
| `28-search.svg` | Tìm kiếm dự án | Tìm kiếm project; query/filter, open/clear, empty no results; không tạo project trùng do search. |
| `29-refine.svg` | Tinh chỉnh cảm nhận & ngôn ngữ | Tinh chỉnh theo intent; nghe preview, Áp dụng & xử lý lại; chỉ lưu phiên bản khi render/QC pass. |
| `30-import.svg` | Nhập âm thanh | Import sheet; danh sách file, validation, thêm/bỏ, nhập phần hợp lệ/hủy. |
| `31-track-classify.svg` | Xác nhận vai trò track | Role/type ambiguity; xác nhận các track chưa chắc, neutral fallback, hỏi nhiều bài hay cùng bài khi cần. |
| `32-timeline-offset.svg` | Đồng bộ vị trí track | Offset sheet; select track, offset/source time, giữ nguyên hoặc apply; không chỉnh timing nghệ thuật tự động. |
| `33-advanced-processing.svg` | Cài đặt xử lý nâng cao | Advanced processing; per-effect Auto/On/Off, intensity, permissions, preserve locks, save draft. |
| `34-reference.svg` | Nhạc tham chiếu | Reference sheet; pick/replace/remove, playback, matching strength, preserve dynamics, apply/cancel. |
| `35-export.svg` | Xuất bài nhạc | Export sheet; eligible output types, filename/format/rate/channels/dir/quick preset, export selected. |
| `36-export-conflict.svg` | File đã tồn tại | Collision dialog; new name/replace export/cancel; hard block source overwrite. |
| `37-export-success.svg` | Đã xuất bài nhạc | Toast xuất thành công sau verify+publish, Mở thư mục. |
| `38-export-error.svg` | Không thể xuất file | Export error; nguyên nhân/quyền/disk/codec, đổi thư mục/retry, giữ version. |
| `39-model-download.svg` | Tải model AI | Download confirmation; model size/OS/license/requirements, xác nhận/hủy. |
| `40-model-progress.svg` | Đang tải model | Download progress; bytes/percent/speed, pause/cancel, verify/install sau tải, không load RAM. |
| `41-model-incompatible.svg` | Model chưa tương thích | Incompatible; reason, model nhẹ/DSP nếu phù hợp, close, không kích hoạt. |
| `42-model-failed.svg` | Tải hoặc xác minh thất bại | Download/verify fail; quarantine, retry hữu hạn, diagnostics. |
| `43-model-detail.svg` | Thông tin model | Model detail; version/backend/hash/source/license/smoke/benchmark; kiểm tra model dùng slot. |
| `44-model-update.svg` | Cập nhật model | Update confirm; install version riêng, giữ old/pin, rollback nếu fail. |
| `45-model-remove.svg` | Gỡ cài đặt model? | Uninstall confirm; check active refs, giữ project/output, cảnh báo dependency; free storage thật. |
| `46-cancel-job.svg` | Dừng xử lý bài nhạc? | Cancel job confirm; continue hoặc cancel safe, checkpoint, không overwrite version. |
| `47-memory-pressure.svg` | Bộ nhớ đang chịu áp lực | Memory pressure banner; giảm tải/tạm dừng, resume safe hoặc consent DSP fallback, cancel. |
| `48-thermal.svg` | Đang bảo vệ nhiệt độ | Thermal banner; giảm tải/tạm dừng, resume khi an toàn, stop, không override critical. |
| `49-disk-space.svg` | Không đủ dung lượng trống | Disk insufficient; required/free, manage storage/change location, không tự xóa nguồn. |
| `50-qc-fail.svg` | Kết quả chưa đạt kiểm tra | QC fail; metric thật, xem báo cáo, bounded repair/restore valid version; block invalid export. |
| `51-qc-no-improve.svg` | Không có cải thiện rõ ràng | Không cải thiện rõ; A/B matched, giữ original/baseline hoặc mix nhẹ. |
| `52-recovery.svg` | Khôi phục dự án | Recovery dialog; checkpoint verified, restore hoặc saved project, không auto-run canceled job. |
| `53-source-missing.svg` | Không tìm thấy file nguồn | Missing source; relink/fingerprint check, read-only, không thay cùng tên mù. |
| `54-file-invalid.svg` | File không thể đọc | Invalid file; reason, replace/skip, giữ valid files. |
| `55-delete-project.svg` | Xóa dự án? | Delete project confirm; stop conflict job, giữ source và exports, transaction. |
| `56-rename-project.svg` | Đổi tên dự án | Rename dialog; validate name, save/cancel, stable ID. |
| `57-clear-cache.svg` | Dọn bộ nhớ đệm | Cache clear confirm; chỉ recreatable/inactive, báo size freed; giữ model/source/output. |
| `58-natural-language.svg` | Xác nhận yêu cầu tinh chỉnh | Natural language interpreted; recognized intent summary, preview/apply/cancel; không arbitrary execution. |
| `59-unsupported-intent.svg` | Chưa hiểu yêu cầu | Intent ambiguous/unsupported; hỏi đúng clause, edit/select/confirm supported subset. |
| `60-pitch-permission.svg` | Cho phép chỉnh cao độ và timing? | Chỉ xin quyền pitch theo track/vùng; timing ở 123. |
| `61-batch-add.svg` | Thêm vào hàng đợi | Queue add; chọn projects/mode/task, auto-export opt-in, snapshot, cancel. |
| `62-loudness-limit.svg` | Không thể đạt loudness an toàn | Loudness target unsafe; đề xuất target khả thi, use safe/custom, ceiling giữ. |
| `63-license.svg` | Giấy phép model | License detail; code/weights/IR provenance, link, consent nếu cần, unknown blocked. |
| `64-first-run.svg` | Thiết lập lần đầu | First-run; locale/device, start DSP hoặc recommended pack; check runtime trước. |
| `65-preview-failure.svg` | Không thể nghe thử | Preview/playback fail; device picker/retry, giữ render. |
| `66-offline.svg` | Không có kết nối mạng | Offline notice; dùng local có sẵn, tải model cần mạng; fallback rõ phạm vi. |
| `67-retry-job.svg` | Thử lại tác vụ | Retry job; snapshot/checkpoint compatibility, lighter profile, bounded attempts. |
| `68-remove-track.svg` | Xóa track khỏi dự án? | Remove track; confirm đúng track đang chọn, routing/cache update, undo, giữ asset. |
| `69-reset-effect.svg` | Khôi phục thông số hiệu ứng? | Reset effect; bỏ manual edits đúng scope, undo, preserve unrelated locks. |
| `70-undo-lock.svg` | Thông số đang được khóa | Locked param; giữ khóa hoặc mở khóa explicit, Auto không override. |
| `71-stem-preview.svg` | Chất lượng stem cần kiểm tra | Nghe stem theo danh sách labels thực của model; 2/4/6 hoặc nhãn khác đã kiểm chứng, không hard-code bốn stem. |
| `72-job-done.svg` | Đã hoàn tất hàng đợi | Queue completion toast; counts completed/partial/failed/cancelled, open results/retry. |
| `73-export-stems.svg` | Xuất stem và bản trung gian | Export stems/pre-master; cùng export engine, only existing valid outputs, alignment metadata. |
| `74-notifications.svg` | Thông báo · Toast / Banner | Notification component library; toast/banner severity, actionable errors, dedup/history. |
| `75-menus.svg` | Menu ngữ cảnh & Popover | Context menu/popover; project/track/FX actions, enabled/disabled by state, keyboard/focus. |
| `76-states.svg` | Trạng thái trống / tải / lỗi | Empty/loading/error states; skeleton/progress thật, retry và reason, không mock thành công. |
| `77-design-system.svg` | Design System · Tokens & Controls | Design tokens và controls; light/vi, contrast, spacing, typography, interaction states. |
| `78-compact-sidebar.svg` | Sidebar thu gọn · Tận dụng chiều ngang | Compact sidebar; giữ đủ create/search/queue/history/settings bằng rail/drawer, tooltip/VoiceOver. |
| `79-dynamic-eq.svg` | Dynamic EQ | Dynamic EQ; detector/range/ratio/threshold/attack/release, spectrum/GR, lock. |
| `80-multiband.svg` | Multiband Compressor | Multiband; crossover ordered, per-band controls, solo, GR, recombination test. |
| `81-deesser.svg` | De-esser | De-esser; detector band, threshold, range, attack/release/listen, bypass. |
| `82-gate-expander.svg` | Gate & Expander | Gate/expander; threshold/ratio/range/hold/attack/release, envelope. |
| `83-transient.svg` | Transient Shaper | Transient shaper; attack/sustain/mix/sensitivity, waveform/transient QC. |
| `84-saturation.svg` | Saturation | Saturation; type/drive/output/mix/oversampling, gain-match, guard aliasing. |
| `85-delay.svg` | Delay | Delay; free/sync time, feedback/filter/send/mix/duck, BPM confidence. |
| `86-stereo.svg` | Stereo & Mid/Side | Stereo/Mid-Side; width/balance/M-S gain, correlation/mono check, no forced mono. |
| `87-phase.svg` | Phase & Polarity | Phase/polarity; source/reference, delay/polarity, related sources only, apply/undo. |
| `88-timing.svg` | Timing & Offset | Timing/offset; permission, offset/region/stretch/keep pitch, waveform comparison. |
| `89-limiter.svg` | True Peak Limiter | True Peak limiter; ceiling/target/GR/lookahead/release/oversampling, independent QC. Tắt limiter không tắt gate True Peak cuối. |
| `90-parallel.svg` | Parallel Compression | Parallel compression; dry/wet/comp controls, PDC/gain match. |
| `91-sidechain.svg` | Sidechain Compression | Sidechain; source/target/detector/params/range, no routing cycle, disable if missing source. |
| `92-processing-modes.svg` | Chọn công việc | Task selector 5 jobs; validate input/output, apply selected task, primary action changes. |
| `93-presets.svg` | Cấu hình xử lý cá nhân | Personal presets; choose/use/save/rename/delete with schema version, no imported consent. |
| `94-stale-result.svg` | Kết quả đã lỗi thời | Stale result banner; reprocess or explicit select/export saved old version, no silent stale export. |
| `95-analyzing.svg` | Đang phân tích | Analyzing progress; cancel, actual features/phase, no fake percent. |
| `96-analysis-failed.svg` | Không thể hoàn tất phân tích | Analysis failed; reason, retry/cache invalidation, preserve source. |
| `97-analysis-stale.svg` | Cần phân tích lại | Analysis stale; show changed dependency, reanalyze. |
| `98-preview-running.svg` | Đang tạo bản nghe thử | Preview running; region only, cancel, no overwrite master. |
| `99-preview-cancelled.svg` | Đã hủy bản nghe thử | Preview cancelled; prior output remains, retry. |
| `100-processing-partial.svg` | Hoàn thành một phần | Partial processing; done vs missing scope, hear available stereo, finish missing if possible. |
| `101-project-readonly.svg` | Dự án chỉ đọc | Read-only project; view/listen, save copy, grant access. |
| `102-save-failed.svg` | Chưa lưu được dự án | Save failed; dirty state retained, retry/save copy, no false saved. |
| `103-no-result.svg` | Chưa có kết quả | No result; listen source, run selected task. |
| `104-export-rendering.svg` | Đang xuất file | Export progress; render/encode/verify/publish actual stage, cancel. |
| `105-export-cancelled.svg` | Đã hủy xuất file | Export cancelled; keep valid published files and master, cleanup temp/retry remainder. |
| `106-import-partial.svg` | Đã nhập một phần | Partial import; counts and invalid file details, retry failed only. |
| `107-job-paused.svg` | Đã tạm dừng xử lý | Paused job; checkpoint verified, resume/cancel, preflight resource. |
| `108-model-fallback.svg` | Đang dùng phương án nhẹ | Model fallback; reason, scope change, consent or partial label, choose alternative. |
| `109-duplicate-source.svg` | File nguồn đã có trong dự án | Duplicate source; skip or add intentional track reference, no duplicate file by default. |
| `110-model-lifecycle.svg` | Vòng đời model · mọi trạng thái | Model lifecycle examples; render true states from one registry, update/in-use independent flags. |
| `111-runtime-setup.svg` | Thiết lập môi trường & dependency | Runtime setup; check/install/verify dependencies, smoke test, native ARM64, no Terminal. |
| `112-reset-settings.svg` | Khôi phục cài đặt? | Reset settings; reset config only, preserve data, confirm/cancel. |
| `113-app-update.svg` | Cập nhật ứng dụng | App update; verify signature/version, save/stop jobs/migrate, rollback. |
| `114-permission.svg` | Cần quyền truy cập thư mục | Permission dialog; native folder picker, read-only/cancel; no broad rights. |
| `115-save-preset.svg` | Lưu cấu hình xử lý | Save preset; name/intent/policies, validation, save/cancel. |
| `116-shortcuts.svg` | Phím tắt | Shortcut sheet; localized shortcuts, focus rules, close. |
| `117-control-states.svg` | Control states · Focus / Disabled / Invalid | Control states; focus/selected/loading/disabled/invalid/lock + banner/toast/tooltip, actual behavior. |
| `118-responsive-1024.svg` | Workspace · 1024 × 700 | 1024×700 workspace; rail, compact row/tab, footer, inspector drawer; test actual resize. |
| `119-responsive-1024-settings.svg` | Cài đặt · 1024 × 700 | 1024×700 settings; full workspace, scroll tabs/list, metadata wrap, download visible. |
| `120-responsive-1280.svg` | Workspace · 1280 × 800 | 1280×800 workspace; sidebar 220, adaptable waveform/analysis, footer. |
| `121-responsive-1280-settings.svg` | Cài đặt · 1280 × 800 | 1280×800 settings; full workspace, tabs and list adapt, actions accessible. |
| `122-responsive-1920.svg` | Workspace · 1920 × 1080 | 1920×1080 workspace; waveform expands, controls capped width, no excessive whitespace/scale fonts. |
| `123-timing-permission.svg` | Quyền chỉnh timing | Thiết kế tĩnh · dữ liệu minh họa. |
| `124-notification-center.svg` | Thông báo | Tất cả · Chưa đọc · Lỗi / Cảnh báo · Dự án hiện tại |
| `125-model-dependencies.svg` | Chi tiết model & dependency | Chỉ cho phép cài khi release đã được xác minh. |
| `126-download-history.svg` | Lịch sử tải model | Theo dõi phiên bản, dung lượng, retry và tình trạng xác minh. |
| `127-effect-locks.svg` | Khóa từng thông số | Auto chỉ điều chỉnh các thông số không khóa. |
| `128-automation-point.svg` | Chỉnh điểm automation | Thiết kế tĩnh · dữ liệu minh họa. |
| `129-routing-editor.svg` | Routing · bus / send / detector | Chọn nguồn và đích. Không cho tạo vòng lặp. |
| `130-export-codec.svg` | Thông số codec | Thiết kế tĩnh · dữ liệu minh họa. |
| `131-device-error.svg` | Lỗi thiết bị âm thanh | Thiết kế tĩnh · dữ liệu minh họa. |
| `132-backup-restore.svg` | Sao lưu & khôi phục dự án | Sao lưu metadata và recipe; không xóa file nguồn hay bản xuất. |
| `133-presets.svg` | Cấu hình cá nhân | Preset chỉ lưu intent, policy và thông số được phép. |
| `134-processing-plan.svg` | Kế hoạch xử lý | Các action có bằng chứng, giới hạn, dependencies và dự phòng. |
| `135-qc-metric.svg` | Chi tiết chỉ số QC | Số đo minh họa; backend cung cấp giá trị và ngưỡng. |
| `136-batch-job.svg` | Chỉnh tác vụ hàng đợi | Thiết kế tĩnh · dữ liệu minh họa. |
| `137-tooltip-focus.svg` | Tooltip & điều hướng bàn phím | Focus rõ · mô tả tiếng Việt · VoiceOver · phím Tab/Shift+Tab. |
| `138-localization.svg` | Ngôn ngữ & hiển thị | Ví dụ bản song ngữ. Không cắt chữ; cho phép xuống dòng. |
| `139-export-restored.svg` | Xuất bản phục hồi | Thiết kế tĩnh · dữ liệu minh họa. |
| `140-noise.svg` | Giảm nhiễu | Phục hồi · đồ thị và điều khiển chuyên biệt. |
| `141-dehum.svg` | De-hum | Phục hồi · đồ thị và điều khiển chuyên biệt. |
| `142-declick.svg` | De-click / De-crackle | Phục hồi · đồ thị và điều khiển chuyên biệt. |
| `143-declip.svg` | De-clip | Phục hồi · đồ thị và điều khiển chuyên biệt. |
| `144-plosive-breath.svg` | De-plosive & Breath | Phục hồi · đồ thị và điều khiển chuyên biệt. |
| `145-dereverb.svg` | De-reverb / DC offset | Phục hồi · đồ thị và điều khiển chuyên biệt. |

## Phụ lục B — Nguồn tham khảo kỹ thuật và điều kiện xác minh

Nguồn nội bộ: `UI_Kit/manifest.json`, `UI_Kit/interaction-spec.md` và 145 SVG đã nâng cấp từ UI Kit V3.0; đặc tả Auto Mixing & Mastering V3.0 trong quá trình thiết kế. Các nguyên lý/giới hạn mới được ghi là đề xuất triển khai, cần test. Các tài liệu kỹ thuật đối chiếu ngày 08/12/2026:

- [MLX Audio Separator](https://github.com/ssmall256/mlx-audio-separator) — backend MLX cho nhiều kiến trúc separation; kiểm tra release/model card và phiên bản macOS cụ thể.
- [Demucs MLX](https://github.com/ssmall256/demucs-mlx) — port Apple Silicon; lựa chọn checkpoint và xác minh digest theo phiên bản.
- [Pedalboard API](https://spotify.github.io/pedalboard/reference/pedalboard.html) và [Audio I/O](https://spotify.github.io/pedalboard/reference/pedalboard.io.html) — API DSP, giữ trạng thái khi xử lý liên tục theo block.
- [FFmpeg filters](https://ffmpeg.org/ffmpeg-filters.html) — loudnorm, afftdn, adeclick, adeclip; cần xác minh filter/codec thực tế trong build và sample rate đầu ra.
- [Apple DispatchSourceMemoryPressure](https://developer.apple.com/documentation/dispatch/dispatchsourcememorypressure), [ProcessInfo](https://developer.apple.com/documentation/foundation/processinfo) — theo dõi memory pressure và thermal state.
- Tài liệu tham chiếu cần kiểm tra khi khóa dependency: [ITU-R BS.1770](https://www.itu.int/rec/R-REC-BS.1770), [Librosa](https://librosa.org/doc/latest/index.html), [Basic Pitch](https://github.com/spotify/basic-pitch), [CREPE](https://github.com/marl/crepe), [YAMNet](https://github.com/tensorflow/models/tree/master/research/audioset/yamnet), [DeepFilterNet](https://github.com/Rikorose/DeepFilterNet), [FxNorm-Automix](https://github.com/sony/fxnorm-automix), [Matchering](https://github.com/sergree/matchering), [Rubber Band](https://breakfastquay.com/rubberband/), [PyLoudNorm](https://github.com/csteinmetz1/pyloudnorm). Các link này là điểm xuất phát kiểm tra, không xác nhận mọi release/weights hiện tương thích hay có quyền thương mại.

## Kết luận và các quyết định cần khóa khi triển khai

Tài liệu chọn native SwiftUI/AppKit + ARM64 worker, Adaptive DSP làm đường chính, model AI chuyên biệt khi cần; một workspace, giao diện sáng, vi/en, settings full workspace và tải model một nút. Các điểm chủ động đặc tả thêm: snapshot immutable, schema/IPC, catalog thông báo có mã, phân biệt task/mode/resource, permission pitch/timing riêng, render stale, atomic export, residual remix, cache dependency và test gates. Những trạng thái chưa có SVG riêng dùng component chung.

Chưa khóa macOS tối thiểu, bản runtime/checkpoint, model URL/hash/giấy phép, ngưỡng DSP cuối, thông số benchmark và mức chất lượng nghệ thuật vì chưa có môi trường kiểm thử M1 thực tế. Các mục này là release gate, không phải công việc đã hoàn thành. Không cần huấn luyện model mới để bắt đầu; không được bỏ qua kiểm thử bằng tai, an toàn file, tài nguyên hay UI khi phát triển. Mọi nút và thông báo phải nối tới hành vi đã định nghĩa; không dựng mock như app thật.

# 19. Hợp đồng V5 và tiêu chuẩn nguồn duy nhất

Bộ này có 2 lớp: tài liệu tổng thể (file này) và hợp đồng thực thi được đóng gói. Không phát triển theo SVG độc lập. Các file trong ZIP là bộ đồng bộ; nếu chỉ đọc Markdown, quy tắc chi tiết và registry vẫn phải được đọc để triển khai.

| File | Vai trò |
|---|---|
| `01_EXECUTION_RULES.md` | Detector, rule, định lượng, DSP/QC, profile, data, runtime và UX |
| `registries/dsp_parameters.json` | 32 nhóm xử lý / 189 tham số, đơn vị, range/default/lock/automation, bilingual labels |
| `registries/role_profiles.json` | 31 role priors/caps |
| `registries/genre_profiles.json`, `mastering_profiles.json` | 11 context profile / 9 mastering style |
| `registries/model_registry.json` | Danh mục model ứng viên, chỉ enable download khi release đã xác minh |
| `registries/notifications.json` | 118 sự kiện, copy vi/en, severity, dismissal, action ID, UI refs |
| `registries/ui_actions.json` | Ánh xạ 145 artboard, tham số và command/action; dynamic inspector từ registry |
| `registries/state_transitions.json` | 9 trục state và transitions hợp lệ |
| `contracts/domain.schema.json`, `snapshot.example.json` | DTO JSON và fixture hợp lệ |
| `contracts/ipc_commands.json`, `ipc_request.schema.json`, `ipc_response.schema.json`, `ipc_event.schema.json` | Lệnh/payload, request/response/event; adapter-specific result schemas phải kiểm thử khi triển khai |
| `contracts/database_v1.sql` | SQLite bootstrap, FK/index/transactions |
| `TEST_CASES.md`, `validate_bundle.py`, `VALIDATION_REPORT.md` | Test kế hoạch và kiểm tra package thực tế |
| `UI_Kit/` | 145 SVG, manifest, preview, source generator |

Tên tham số và unit quy định trong registry; các range cũ trong phần mô tả là mô tả khởi tạo, registry là authoritative. Tần số clamp theo Fs ở Auto, reject Manual. Cường độ 0–100 integer xuyên suốt. Dữ liệu runtime validation phải kiểm chứng quan hệ ID, lock, capability và DAG ngoài JSON schema. Mỗi model phải có release metadata thật trước download; các model chưa verified không được coi là thiếu tính năng DSP core và không báo sẵn sàng. Chi tiết hoạt động, tiêu chuẩn nghiệm thu và giới hạn xem `01_EXECUTION_RULES.md`.

**HẾT TÀI LIỆU.**


---

# AUDIO STUDIO — ĐẶC TẢ PLUGIN ENGINE V6.1

**Phiên bản:** 6.1-plugin.2 | **Ngôn ngữ:** Tiếng Việt (mặc định), English tùy chọn | **Đích:** macOS Apple Silicon, MacBook Pro M1 16 GB RAM, SSD 1 TB.

**Trạng thái:** Đặc tả bổ sung để lập trình, chưa phải phần mềm đã triển khai. Đọc cùng Master Specification V5.0 + Execution Rules + registries/contracts + UI Kit V4.0. Phần này thay thế những đề xuất Plugin trước đó, không thay thế DSP/AI/Project/QC của V5.0. Thiết kế UI chuẩn là phương án bốn cột, popup chi tiết nhỏ, tiến trình ngay trên danh sách đã được duyệt sau các SVG thử nghiệm; các SVG thử nghiệm cũ không còn là chuẩn về bố cục; dùng UI Kit V5.0 đã hợp nhất. Không tự ý dùng lại Inspector quản lý kiến thức hoặc thanh tiến trình đáy lớn.

**Nguồn chuẩn:** an toàn và quyền người dùng > hợp đồng V6 Plugin trong tài liệu này cho phần mở rộng > registry/schema V5 đối với phần không thay đổi > hình minh họa. Giá trị thời gian, ngưỡng đo và ngân sách dưới đây là mặc định kỹ thuật đề xuất v1 cần nghiệm thu; không phải số liệu đo thật, không bảo đảm tương thích toàn thị trường. Mọi số liệu chưa đo là null kèm lý do, không phát sinh phần trăm mức độ hiểu plugin.

## 01. Phạm vi và nguyên tắc sản phẩm

- Tự động phát hiện plugin hiệu ứng âm thanh đã cài đặt, cho người dùng chọn Quét riêng hoặc Quét hàng loạt. Quét sâu chỉ khi người dùng yêu cầu; không tự chạy quét sâu trong lúc trộn nhạc. Kiến thức hợp lệ được tái sử dụng, không quét lặp lại vô ích.
- Tự động = engine có thể chọn và chỉnh các capability đã xác minh. Kết hợp = người dùng chỉ định/ưu tiên hoặc khóa slot/tham số, engine chỉ chỉnh phần được phép. Thủ công = người dùng quyết định chuỗi và giá trị, phần mềm không tự sửa. Đây là policy plugin, không thay thế task mix_master/mix_only/master_only/restore_only/separate_only hay quality mode fast/smart/professional.
- VST3 và AUv2 audio effect native ARM64/universal có ARM64 là phạm vi release đầu; AUv3 phát hiện qua registry nếu có nhưng cấp hỗ trợ thực tế chỉ sau khi host/định danh/test xác minh. Không mặc định Rosetta, VST2, AAX, CLAP, LV2, instrument/MIDI generator, ARA, standalone, xử lý đa kênh >2, audio-to-MIDI. Plugin chứa cả instrument và effect chỉ nhận effect class tương thích. Không coi bất kỳ thương hiệu nào đương nhiên đạt.
- Native DSP vẫn hoạt động đầy đủ nếu không có plugin, pluginval chưa được cài, hoặc plugin bị vô hiệu hóa. Tách nhạc vẫn sử dụng pipeline model V5; không thay bằng effect plugin không tương ứng. Không yêu cầu thêm model AI, LLM, vector DB, surrogate, active learning phức tạp, server hoặc dịch vụ online.
- Không tự cài, cập nhật, xóa, kích hoạt, crack hoặc vượt cơ chế bảo vệ plugin; không chỉnh preset của nhà cung cấp; không tự tải audio/project/log lên mạng. Không tự động bật tính năng pitch/timing hoặc thay đổi độ dài bài nếu chưa có consent riêng theo V5. Không thay đổi audio gốc.

## 02. Kiến trúc đúng 5 module

| Module | Input | Output | Trách nhiệm và biên giới |
|---|---|---|---|
| Scanner | Đường dẫn được phép, AU registry, cache | Plugin candidate, inventory delta | Phát hiện, class enumeration, đọc metadata/parameter API qua host worker; không cấp quyền auto |
| Interpreter | Candidate, API descriptors, knowledge pack | Giả thuyết capability, mapping, cấu hình test | Đối chiếu định danh/version; từ điển tên, đơn vị, nhóm; không xác nhận bằng suy đoán |
| Validator | Mapping, host contract, tín hiệu test | Evidence, compatibility, allowed domain | Pluginval CLI, smoke/integration tests, acoustic probes; không lựa chọn bản mix |
| Registry | Inventory, evidence, profile, policy | Hồ sơ versioned, hiệu lực và eligibility | SQLite hiện có, duy nhất coordinator ghi, atomic commit; không render |
| Host | Plugin pin, state, config, buffers | Audio, latency/tail, state, errors | JUCE worker độc lập, load/process/parameter/state/editor; không quyết định thẩm mỹ |

Tái sử dụng Smart Decision Engine (đề xuất nhiệm vụ), Global Optimizer (candidate), DSP Parameter Registry (canonical IDs), Quality Control (đo và reject), Resource Manager (scheduler), Recovery Engine, UI notification, SQLite, cache, project/version/export. Pluginval là công cụ của Validator, không là module thứ sáu hoặc host chính. Các module là trách nhiệm logic, không bắt buộc mỗi module một service/process. Tối thiểu: SwiftUI coordinator/main; JUCE plugin worker riêng; executable pluginval riêng chỉ sống khi validation; Python/DSP worker hiện có. Scanner có thể gọi worker ngắn hạn. Không duy trì nhiều plugin validation worker.

## 03. Scanner — phát hiện, định danh và cập nhật

### 3.1. Nguồn phát hiện

- VST3: `/Library/Audio/Plug-Ins/VST3/`, `~/Library/Audio/Plug-Ins/VST3/`; thư mục tùy chỉnh do user chọn trong dialog hệ thống, token quyền truy cập lưu cục bộ. AUv2: `/Library/Audio/Plug-Ins/Components/`, `~/Library/Audio/Plug-Ins/Components/`, ưu tiên enumeration AudioComponent registry; AUv3 qua registry chứ không tìm bừa app bundle. Không scan toàn ổ đĩa, không theo symlink ra ngoài root được cấp quyền, không load thư mục/network path chưa được phép.
- Lần đầu: thông báo ngắn cho phép phát hiện và dùng plugin bên thứ ba (load code bên thứ ba trong worker, không là sandbox tuyệt đối); người dùng có thể bỏ qua, DSP vẫn chạy. Sau khi đồng ý, quét inventory tự động khi mở ứng dụng, khi trở lại foreground có debounce 2s, và khi bấm Tìm plugin mới; không full validation ở startup. Chỉ xử lý root có thay đổi, không treo UI. Có nút thêm/bỏ thư mục tìm plugin trong menu phụ; bỏ thư mục không gỡ plugin khỏi máy.
- Discovery metadata tĩnh trước, chỉ khởi tạo/enumerate class trong worker nếu API cần. Một bundle có nhiều class; kết quả một record/class. Không ghi đè một class bằng tên trùng. Đọc và cache metadata thô (vendor, name, version, categories, architecture, signature status, file location, capabilities reported), lỗi thiếu field lưu null. Không suy ra bản quyền từ tên thư mục.

### 3.2. Identity & fingerprint

`pluginId`: ID nội bộ bất biến UUID; identity key = format + native ID (VST3 class ID, AU component type/subtype/manufacturer; AUv3 thêm bundle identifier khi xác định) + vendor/bundle identity để phát hiện collision. `installationId`: record từng vị trí cài; canonical locator token và fingerprint. Cùng class có hai bản ở hai đường dẫn => không tự chọn bản khác; ưu tiên installation đã xác minh/được user chọn; nếu ambiguity chưa giải quyết thì hỏi chọn tại chi tiết. Không lấy filename/tên hiển thị làm khóa duy nhất. UI có thể nhóm AU/VST3 của cùng sản phẩm khi vendor/name/bundle mapping có căn cứ, nhưng phải có lựa chọn định dạng cụ thể; mỗi format/installation/profile kiểm thử độc lập. Mặc định chọn VST3 nếu cả hai verified tương đương, nếu chỉ AU verified thì AU. Không tự chuyển format khi khôi phục project.

`binaryFingerprint`: SHA256 manifest của executable và resources/binaries liên quan trong bundle theo relative path, content hash, sort ổn định; không theo symlink ngoài scope. Fast fingerprint = stat path, size, mtime, fileID, version; chỉ dùng để bỏ qua deep hash trong inventory nhanh, không làm chứng cứ cuối cùng. Trước cấp quyền auto/khôi phục snapshot cần xác minh deep fingerprint hoặc cache đáng tin cậy theo filesystem change token; khi không đảm bảo thì hash lại. AUv3 nếu không truy cập được binary, dùng identity/version/package signature + OS registry token nếu đủ xác minh; không cấp auto nếu không tạo được pin đáng tin cậy. Dependency do vendor quản lý có thể thay đổi ngoài bundle; ghi fingerprint khi xác định được, nếu không đánh dấu uncertainty và smoke lại khi load. Không thể bảo đảm phát hiện mọi thay đổi ẩn của plugin đóng.

`environmentKey`: macOS version/build, arch, host build/JUCE revision, pluginval binary/version/test policy, acoustic test version, ontology/registry version, process mode, sample rate, channel/bus layout, block size, tempo/transport support, capability mode. Thay đổi chỉ invalidate evidence liên quan nếu quy tắc migration đã kiểm thử; mặc định conservative invalidate. Không TTL tùy tiện với hồ sơ bất biến; lịch sử lỗi mới, license/availability hoặc môi trường đổi có thể thu hồi quyền bất kỳ lúc nào.

Discovery delta: new -> unscanned; unchanged -> giữ hồ sơ; changed -> stale và chặn auto nếu pin khác; missing -> giữ hồ sơ/history/project pins, availability missing; reappeared -> compare fingerprint & smoke, không tự phục hồi nếu quarantine hoặc mismatch. Root bị từ chối quyền => inaccessible/unknown, không đánh dấu toàn bộ missing; chỉ xác nhận missing sau scan root hoàn tất có quyền. Không xóa history khi rescan.

## 04. Interpreter — đọc hiểu có bằng chứng

### 4.1. Dữ liệu API

Lấy nativeParamId ổn định (không dùng index làm ID lâu dài), title, unit, group/unitId, normalized current/default (nếu có), plain value conversion/text, step count, readOnly, automatable, hidden/meter, program/mode, bus/sidechain, supported layouts, latency, tail, state support. VST3 thường normalized [0,1] với API chuyển đổi plain; AU có tree/địa chỉ/range riêng; adapter đưa ra normalized giao tiếp nhưng lưu raw native IDs/format. Không giả tuyến tính, Hz/dB/ms hoặc Q↔bandwidth nếu không có chuyển đổi xác minh. Mọi value finite, round trip đúng với tolerance của precision plugin. Param readonly/meter/hidden không tự set. API metadata chỉ là báo cáo của plugin, không chứng minh đúng hành vi.

### 4.2. Mapping tối giản

Nguồn bằng chứng theo thứ tự: hồ sơ version đúng đã verified > tài liệu chính thức/preset mô tả có nguồn > native descriptors và dictionary > phép đo để xác nhận. Không tự truy cập web/manual khi quét mặc định; knowledge pack local có thể nhập/cập nhật đã ký và kiểm tra version, không chạy code từ pack. Tài liệu và tên là giả thuyết, chỉ `verified` sau test; nguồn mâu thuẫn => `unknown/conflict`. Không LLM. Không map `Gain`, `Amount`, `Style`, `Analog`, `Magic`, `Mix` khi thiếu group/mode/units và phép đo phân biệt. Không tự bấm giao diện gốc/Assistant của plugin.

Định danh canonical phải dùng IDs V5 có thật: `parametric_eq.frequency`, `.gain`, `.q`, `.filterType`; `dynamic_eq.frequency`, `.threshold`, `.range`, `.direction`; `compressor.threshold`, `.ratio`, `.attack`, `.release`, `.makeup`, `.dryWet`, `.stereoLink`; `limiter.ceiling`, `.inputGain`; `reverb.preDelay`, `.decay`; `delay.time`, `.feedback`; `stereo.width`; và registry V5 còn lại. `dynamic_eq.range` là độ lớn dB không âm, cut/boost ở direction; không đảo dấu tùy tiện. `parametric_eq` mỗi band có slot/bandId, không ánh xạ cùng một canonical key của nhiều band vào một nativeParamId. Kiểm tra phạm vi theo V5 (manual/autoRange, đơn vị, scale, Fs cap) giao với phạm vi đo của plugin; nếu empty thì không chọn. Các semantics không có canonical tương ứng được phép manual nếu ổn định, không mở rộng V5 tùy tiện.

Mapping algorithm: (1) xác định category/effect scope và mode theo hồ sơ/metadata; (2) tìm aliases theo token chuẩn hóa NFC, lower case, bỏ punctuation, giữ band index/group; (3) lọc theo unit, domain, readonly, discrete flag và required bus; (4) nếu đúng một candidate, tạo tentative mapping với conversion provider; nếu nhiều/không có, chỉ test có khả năng phân biệt hoặc unknown; (5) validate native roundtrip, set/readback, acoustic effect direction/scale, mode/band controls; (6) chỉ publish mapping đã có evidence và domain. Không tự tạo điểm confidence %. Mapping status `reported|verified|unknown|conflict` (reported gồm dữ liệu đọc/giả thuyết có nguồn, không cấp quyền).

Conversion types: `native` (host API plain↔normalized đã kiểm tra), `enum` (bảng canonical enum→native value), `table` (nội suy đơn điệu trong khoảng đã đo, không extrapolate; nếu hành vi phi tuyến không chắc thì dùng discrete tested points), `identity` (chỉ nếu đơn vị/thang thật sự giống). Chuẩn hóa canonical input trước; reject ngoài domain; không clamp âm thầm manual; optimizer được tạo candidate trong giới hạn. Set mode/band enable trước, sau đó read descriptors rồi set values, xác nhận trạng thái và effect output; khi descriptor/latency/state thay đổi, rebuild map và revalidate. Giữ group dependencies dưới dạng điều kiện `requires` hữu hạn (mode=value, enabled=true, bus present) và các pair cần thử; không xây knowledge graph hay exhaust tổ hợp.

### 4.3. Plugin phức tạp

Hồ sơ capability ở cấp chức năng/band/mode, không cấp auto toàn suite chỉ vì một module đạt. Được auto một phần nếu inactive modules bypass thực sự được kiểm tra bằng state và tín hiệu; nếu không thể kiểm soát hidden mode/module, plugin chỉ manual. Preset có thể làm baseline cố định đã verified, không coi preset là hiểu tham số. Khi host nhận parameter change/restart/structure event, đánh dấu generation mới, ngừng candidate, đọc lại và invalidate phần bị ảnh hưởng. Với chức năng tự học nội bộ của vendor cần editor hoặc side-data không công khai, manual only trừ khi có API và kiểm thử cụ thể. Không cố suy ngược thuật toán nội bộ.

## 05. Validator — Pluginval + kiểm thử tích hợp + acoustic test

### 5.1. Pipeline một nút Quét

1. Snapshot installation/fingerprint, environment, test policy; đặt scan state queued. Scheduler chỉ dispatch khi không có AI/render/export nặng, không có phiên plugin editor/test tranh chấp.
2. Instantiate trong worker, kiểm tra đúng class và bus, đọc descriptors/state, xác định license nếu vendor trả lỗi rõ ràng; smoke finite, reset/state restoration, process ở context cần dùng. Không xuất âm thanh test ra loa.
3. Nếu hồ sơ mới/cần cấp auto, chạy pluginval Level 5 theo policy. Nếu chỉ manual, smoke host đủ khi an toàn; người dùng có thể yêu cầu kiểm tra sâu. Dùng kết quả hợp lệ đã cache cho cùng fingerprint/environment và scope thay vì chạy lại. Pluginval unavailable -> vẫn manual/native DSP; không cấp auto mới theo policy v1 cho class chưa có evidence Level 5. Có thể ghi trạng thái pending và quét lại sau khi dependency sẵn sàng.
4. Interpreter tạo mapping thử. Validator kiểm tra đúng capability cần hỗ trợ, không bắt buộc nghiên cứu toàn bộ plugin. Dùng baseline reset state, single param và pair quan trọng; giữ phần không được kiểm soát cố định. Không chạy toàn tổ hợp.
5. Integration test trong chính JUCE Host, không chỉ pluginval; xác minh bus, sample rate/block, offline, latency/tail, state, tempo/sidechain nếu cần, resource.
6. Đánh giá compatibility + verified capability + profile eligibility; xác minh lại fingerprint/generation ngay trước commit. Nếu thay đổi, bỏ staging profile. Atomic commit profile/evidence/scan result, báo UI sau khi commit thành công. Nếu lỗi/cancel không ghi đè last good; revoke last good nếu lỗi an toàn hoặc pin không hợp lệ. Giải phóng worker/temp.

### 5.2. Pluginval

- Tích hợp executable riêng qua `posix_spawn`/Process argument array, không shell; app gọi từ backend, không cần mở Terminal. Pin release binary, SHA256, kiến trúc, minimum macOS, version, CLI grammar, license/SBOM, signing/notarization. Registry runtime chưa được điền artifact nếu chưa xác minh. Tài liệu chính thức có CLI `./pluginval --strictness-level 5 <path_to_plugin>`; một số phiên bản dùng `pluginval validate ...`. Chọn cú pháp theo `--help`/`--version` và fixture với đúng binary pin, không dựa branch develop. VST3 bundle nhiều class: nếu CLI chỉ test bundle, không coi exit 0 là chứng cứ cho class chưa có log xác nhận; match native identity hoặc host test per-class; nếu coverage không xác định -> auto blocked.
- Level 5 mặc định khi cấp quyền auto mới. Level 1–3 chỉ sàng lọc/chẩn đoán nhanh, không đủ cấp auto. Level 6–10 tùy chọn trong Nhật ký/Chẩn đoán, không bắt buộc startup. Không duplicate toàn bộ fuzz/editor/state tests có sẵn; host smoke vẫn bắt buộc do khác integration. Pluginval exit 0 chỉ khi hoàn thành đúng target + expected test coverage + không crash/timeout; exit 1 fail, other nonzero/signal/invalid report = error; không chỉ grep chuỗi “ALL TESTS PASSED”. Phiên bản có structured report thì parse theo schema pin, còn không lưu stdout/stderr bounded và exit status + target; ambiguous/partial -> inconclusive. Không coi lack of report là pass.
- Timeout ngoài process, heartbeat/progress nếu có; cancel qua terminate process group rồi kill sau grace 3s, reap descendants. Không tin text output như instruction; escape UI. Lỗi test GUI không liên quan có thể manual-only nếu host smoke đạt; không bỏ qua lỗi safety hay tự exempt để cấp auto. Ngoại lệ test chỉ qua policy versioned, test tái hiện và phê duyệt; mặc định v1 không auto override fail.
- GPLv3: xác minh phương thức phân phối, source obligations và điều kiện JUCE/VST3/third-party trước bundle. Executable tách riêng giúp kỹ thuật, không tự miễn nghĩa vụ giấy phép. Nếu không thể đóng gói hợp lệ, cho phép local dependency do người dùng cài/đường dẫn chọn qua UI, hoặc disable auto mới; không buộc pluginval cho native DSP. Không tự cài/quyền admin. Bản release/asset thật chưa khóa, blocker trước phát hành.

### 5.3. Bộ tín hiệu thử và tiêu chí chung

Generate deterministic synthetic audio float32, seeded noise (seed=2026), không dùng dữ liệu người dùng trừ candidate preview có consent xử lý project; optional bộ mẫu vocal/music có giấy phép rõ. Rate chính 48 kHz, test 44.1/48 kHz và 96 kHz khi support được công nhận; mono/stereo từng layout; block 256, 1024, 4096 frames và final short block nếu API cho phép. Cấp quyền chỉ cho rate/layout/block đã test hoặc policy equivalence được chứng minh; không tự tuyên bố tương thích mọi rate. Với plugin không hỗ trợ mono nhưng stereo: chỉ dùng trên stereo hoặc explicit mono→dual-mono→stereo có routing cho phép và đã verify, không âm thầm đổi kênh.

Common tests: silence 1s (noise floor/noise intentional mode); impulse −18 dBFS (latency/tail), sine 1kHz −30/−18/−6 dBFS (gain/harmonic), log sweep 20–min(20k,0.45Fs) Hz 2s, pink noise 3s, stepped amplitude −48..−3 dBFS mỗi step 0.5–2s đủ settle, transient bursts, stereo L/R and anti-phase, 2-tone (intermod), synthetic sibilance/hum/noise, voiced sample khi cần. State reset/preroll theo release/decay/latency, test đủ dài khi đặc tính đòi hỏi; vượt ngân sách -> inconclusive, không cắt ngắn và pass giả. Không dùng impulse để suy luận đầy đủ hệ phi tuyến/time-variant. Mỗi mapping thử baseline + min/mid/max của *safe auto domain* hoặc 3 điểm phân biệt, enum từng mode cần cấp quyền; test các cặp dependency có ảnh hưởng. Có độc lập held-out signal và repeat ít nhất 2 lần với state/reset giống nhau. Không áp full-range cực đoan ngoài test pluginval đã kiểm soát.

Hard reject: crash, hang, nonfinite, buffer lỗi, output length/kênh sai không giải thích, state không restore khi yêu cầu, latency/sidechain mismatch, clipping/feedback nguy hiểm, uncontrolled hidden processing, unsupported consent. Đo peak và energy trong giới hạn; test worker không audio device, kill nếu sample abs > 16 (24 dBFS) hoặc RMS tăng bất thường >24 dB trong 3 block liên tiếp khi không phải effect được test có chủ đích; log safety stop, không tự đánh giá sound quality từ hard guard. Tolerance khởi tạo cho deterministic measurement: magnitude ±0.5 dB, latency ±1 sample, parameter roundtrip ≤ nửa bước hoặc 1e−4 normalized với continuous, time constant tolerance max(20%, 5 ms) chỉ khi semantics/definition tương đương; nondeterministic effect dùng metric distribution qua repeats, không đòi waveform bit identical. Nếu không đủ đo hoặc definition khác thì mapping chỉ cấp tested discrete setting hoặc manual, không nới ngưỡng tùy tiện. Thresholds dưới đây kiểm chứng **tác dụng** chứ không chứng minh plugin nghe hay.

### 5.4. Ma trận kiểm thử capability (v1)

| Capability (V5 ID) | Tín hiệu, thao tác và điều kiện xác minh | Giới hạn tự động |
|---|---|---|
| gain | Sine và pink noise, đổi gain 3 điểm, mức đầu ra đúng ±0.5 dB; pan/balance đo L/R | Gain/pan verified, không làm clipping |
| parametric_eq | Sweep/sine low-level; thay frequency/gain/Q/filter; peak hoặc cut center lệch ≤ max(5%, bin resolution); gain ±0.5 dB, độ rộng/slope đúng hướng và definition; phase/latency đo riêng | Chỉ band/type/range đã đo, Fs cap V5 |
| dynamic_eq | Sweep/tone ở ≥2 mức, tone bursts; xác nhận band, threshold/relative curve, direction/range, thời gian; giữ vùng ngoài band | Không map range âm; sidechain chỉ khi test bus |
| compressor/parallel_compression | Stepped sine đủ settle, transfer curve slopes, knee, makeup, wet mix; burst envelope attack/release; threshold test ở mode verified | Không giả cùng ratio/time definition; kiểm tra detector/stereo link nếu chỉnh |
| multiband | Tones quanh crossover và từng band, compression tại band active, interaction/crossover order; reconstruction khi neutral | Chỉ band/mode đủ bằng chứng; không auto nếu crossover không rõ |
| gate/expander | Level steps trên/dưới threshold; decay envelope, hysteresis, hold, ratio; no unintended cut of loud active segment | Range cap V5, không tự hard mute ngoài mục tiêu |
| deesser | Noise band 4–10 kHz kết hợp voiced signal; sibilant reduction, giữ non-sibilant energy; attack/release | So sánh held-out vocal, không dùng như EQ full-band nếu chưa verify |
| limiter | Sine/transient near full scale, input gain/ceiling; measured output peak/true peak với meter độc lập; overshoot/distortion | Không tin ceiling label là true peak; final QC V5 luôn bắt buộc |
| saturation | Multi-level sine + two-tone; harmonic/THD/intermod/aliasing, gain-match và wet mix | Drive/mode đã test; không coi harmonic tăng là chất lượng tăng |
| transient | Short burst vs steady segment; thay đổi onset/sustain đúng hướng | Không tăng peak quá safety; normalize loudness khi so sánh |
| reverb/delay | Impulse + silence, pre-delay, decay/taps/feedback, wet/dry; finite tail; tempo sync theo host | Tail budget; feedback < phạm vi ổn định, chỉ sync nếu host test |
| stereo/offset_phase | L-only/R-only/mono/anti-phase; width/balance/M/S, correlation, delay compensation | Không ép stereo/đổi polarity không có evidence, mono QC |
| sidechain/spectral_masking/gain_rider | Main+key độc lập, trigger và envelope/target band; kiểm tra bus isolation và delay | Chỉ cấp nếu routing/sidechain thực được xác minh |
| noise_reduction/dehum | Clean reference + known additive noise/hum; đo noise attenuation và distortion trên clean signal; held-out | Giảm nhiễu không đồng nghĩa giữ chất lượng; không dùng ngẫu nhiên |
| declick/decrackle/declip | Clean reference + injected click/clipping, error ở vùng artifact và ngoài vùng; so sánh original clean | Không cấp auto nếu artifact detection không đủ; restoration QC |
| dc_offset/deplosive/breath/dereverb | Tín hiệu tổng hợp DC, plosive, breath, known reverb + dry; kiểm tra attenuation và bảo toàn target | Chỉ task/scope đã xác minh; không suy diễn từ tên |
| pitch/timing | Voiced/music sample có F0/time reference, đo target, latency, formant/artifact, output duration | Manual-only release đầu nếu chưa có adapter + test riêng + consent V5; không tự sửa pitch/timing |
| loudness/reference | Loudness match/tonal metrics trên sample, độc lập meter, bảo toàn dynamics | Dùng core V5 điều khiển mục tiêu, không tin assistant opaque |
| Suite/unknown | Isolate mode/module, bypass phần khác và đo lại; unknown mapping không cấp auto | Manual nếu smoke đạt; không thử exhaustive |

Đối với từng mapping, evidence phải ghi actual stimuli, measured values, expected range, tolerance, sample rate/layout/mode, version, outcome `pass|fail|inconclusive|not_run`. Numeric threshold theo mục tiêu từng effect không áp một universal sound score. Ví dụ EQ test 1kHz gain −3/0/+3 dB ở safe band: nếu đo được −3.2/0.1/+2.9 dB, pass gain ở domain đó (min/max có thể không đủ cho arbitrary plugin; cần mode & held-out). Đây chỉ là ví dụ dữ liệu, không phải phép đo thật.

## 06. Registry, tự học và quyền sử dụng

Dùng SQLite hiện tại, không thêm vector DB. Hồ sơ có 3 nhóm dữ liệu riêng: reported (raw metadata/nguồn), verified (mapping/capability/evidence), observations (runtime, lỗi, preference, candidate kết quả). Observations không tự nâng eligibility. Hồ sơ mới staging, chỉ coordinator commit; version immutable, active pointer atomic; last good giữ để audit. Khi failure không tạo hồ sơ auto; nếu rescan chủ động trên pin cũ vẫn hợp lệ và failure không liên quan safety thì giữ last good và hiển thị warning; crash/state/identity/resource critical revoke auto tương ứng, không giữ sai quyền. Profile superseded không được tự tái sử dụng cho bản plugin khác.

Axes độc lập: availability=`present|missing|inaccessible|unsupported`; scanState=`unscanned|queued|scanning|paused|completed|failed|cancelled|stale`; support=`unverified|auto|partial|manual|incompatible`; policy=`auto|prefer|manual_only|disabled`; quarantine boolean + reason. `auto` nghĩa các capability **được công nhận trong hồ sơ**, không phải hiểu 100% plugin. `partial` nếu có một số capability đủ evidence và isolation của phần còn lại; nếu không đủ isolation -> manual. `manual` vẫn đòi host smoke và state/format phù hợp; `incompatible` khi safety/architecture/license blocker/host không chạy; license `unknown` không suy diễn “chưa mua”. Bắt buộc plugin (required) là thuộc tính slot trong project, không là policy global để tránh ép vào mọi bài.

Hard gate cho mỗi candidate capability: present + not quarantined + policy allows + environment/fingerprint/profile active valid + required Level5 evidence + host smoke + acoustic evidence pass + mode/domain/context đúng + user consent + locks + resource. Nếu thiếu một điều kiện => không auto (có thể manual nếu safe). Manual choice không vượt qua safety guard. Auto policy toggle off chỉ không tự đề xuất/chọn plugin mới hoặc tự chỉnh plugin; chuỗi project đã lưu không bị đổi, replay vẫn dùng pin hợp lệ, user-owned config giữ. Nếu muốn không dùng bất kỳ plugin nào, policy disabled/explicit bypass; pin cũ bị chặn và yêu cầu xử lý rõ ràng. Khi thay đổi policy global giữa render, snapshot không mutate; safety revoke dừng tại safe boundary, policy bình thường áp dụng job sau.

Lưu học qua runtime: ghi context keys (effect task, role V5, style, sample rate/layout, profile fingerprint, tested settings, issue metric before/after, QC outcome, CPU/RAM, user accepted/rejected nếu explicit). Không lưu audio/đặc điểm nhận dạng giọng người vào hồ sơ plugin; không upload. Chỉ dùng observation cùng context và pin làm ưu tiên candidate/preset khởi tạo, không mở rộng verified domain. Không tự biến 1 lần tốt thành kết luận chung. User preference tách khỏi evidence. Giới hạn 100 observations gần nhất/plugin/context (default), gộp thống kê đơn giản count/median, không ML. Xóa log/observations không xóa project pins; xóa verified profile phải confirm, khóa auto và đánh dấu cần quét, giữ immutable evidence nếu project/history phụ thuộc. Không xóa plugin khỏi máy.

## 07. Plugin Host — xử lý thực tế, state, latency và audio routing

### 7.1. Instance lifecycle

`resolve pin → launch/reuse isolated worker → instantiate class → negotiate buses/rate/block → prepare → restore state → verify parameters → process → flush tail → release → close`. Host worker native ARM64, UI message thread cho editor/lifecycle; audio thread không cấp phát, không block disk/IPC, không call GUI. Main app không load plugin code. Worker process isolation là fault containment, không phải security sandbox toàn diện: plugin chạy với quyền user/worker được cấp; sandbox restrictive nếu compatible, không cấp quyền rộng mặc định. Không tự bỏ code signing/Gatekeeper. Untrusted/quarantined plugin không load tự động. Mỗi instance có id, owner project/target/job, pin, layout, state generation và refcount; không chia state giữa track/bus/master hoặc giữa candidates. Có thể tái dùng worker nhưng reset/restore sạch và unload khi idle; worker sau crash không tái dùng.

- Offline render dùng chunk streaming float32, shared memory hoặc temp artifacts có token, không gửi PCM base64 qua JSON, giới hạn block 4.096 mặc định cho plugin (256/1024/4096 đã test; DSP khác vẫn V5 4096–16384). Không nạp toàn track; internal state giữ giữa blocks, preroll đúng theo V5. End block xử lý số frames đúng, nếu plugin cần full block thì zero pad và cắt theo timeline đã khai báo. Không được thay đổi output length trừ tail/consent.
- Playback mặc định nghe preview đã render qua CoreAudio/AVFoundation của V5, không mặc định live hosting toàn chuỗi. Editor có thể điều khiển instance audition trong worker, sau commit render preview. Nếu cung cấp realtime monitoring plugin sau này phải pass latency/underrun benchmarks, không là điều kiện để phát hành offline V6. Không phát âm thanh probe ra device. Khi mở native editor không embed code vào main process; dùng window riêng do worker quản lý nếu vendor hỗ trợ. Nếu không thể mở, generic parameter UI vẫn dùng được; không quảng cáo native UI cho tất cả plugin. Đóng editor không tự commit; thông số draft, Apply hoặc Cancel. Bắt buộc kiểm soát quyền thay đổi, state readback và locks; với opaque state không bảo đảm khóa riêng, lock toàn plugin thay vì hứa khóa giả.

### 7.2. Latency, tail, sidechain

Query plugin latency sau prepare, restore, mode/oversampling change; đo impulse nếu phù hợp, đối chiếu known latency. Latency samples tại Fs project, PDC theo DAG V5: mỗi đường tới summing node delay `maxPathLatency − pathLatency`; sidechain main/key align theo timebase và detector semantics; bù latency ở dry/wet, bypass, A/B và preview. Không cộng tail vào latency. Nếu plugin báo latency thay đổi khi đang render, stop candidate tại boundary, rebuild graph và render lại từ checkpoint upstream; không đổi offset giữa bài. Nếu latency không xác định/không thể bù, không auto; manual preview cảnh báo/không export lệch timeline. Default max auto latency 0,5 s/node, 2s/path (engineering limit; lớn hơn chỉ explicit manual và benchmark). Pre-roll ≥ max latency + warmup context; crop đúng project frame, bỏ sample padding, không mất transient đầu.

Reverb/delay tail: query reported tail và đo decaying signal; no tail nếu effect finite/zero; V5 tailPolicy `none|keep|truncate_with_fade`. Auto budget tail 10s/node, tổng extension ≤30s và project limit 60 phút. Nếu tail vô hạn/feedback không ổn định => không auto. Nếu tail vượt ngân sách, user quyết định giữ trong giới hạn hoặc fade (default 100ms cuối, explicit render plan), không cắt âm thầm. Nếu silence output intentional analog noise, phân biệt với tail. `none` không có nghĩa cắt tail của effect đã bật; plan phải ghi policy và actual frames. Sidechain chỉ khi plugin có bus/route đã test, sourceId thuộc cùng project, DAG không cycle, channels phù hợp; không tạo đường routing ngầm. Tempo sync/transport context gồm bpm, time signature, sample position, play state, automation offsets; nếu BPM chưa biết hoặc plugin không nhận tempo đúng thì không auto sync. Không đưa MIDI instruments vào release đầu.

### 7.3. State, automation, lưu project

Lưu opaque state blob (max 16 MiB/instance mặc định, vượt => reject hoặc explicit support policy), native param normalized values và mapping IDs, format, installation pin, profile hash, host compatibility, state SHA256. Blob lưu trong artifact store V5, metadata trong SQLite; không inline blob lớn hoặc parse binary tùy tiện. Restore chỉ đúng fingerprint/format; test save/restore roundtrip output metric trên deterministic signals hoặc bounded distribution. Không tự convert AU↔VST3 hay preset giữa phiên bản. Nếu thiếu plugin/state lỗi, project mở được read-only đối với slot lỗi, phát bản render cũ nếu có, hiện placeholder Missing; người dùng chọn relink phiên bản đúng, replace hoặc bypass; không render/export âm thầm với chuỗi khác.

Automation: lưu time frame theo V5, parameterId native bền + mapping nếu canonical; nếu host API hỗ trợ sample-accurate thì gửi sample offsets trong block; nếu chỉ block-boundary, UI ghi hạn chế và chỉ cấp automation khi resolution đủ. Smoothing theo V5 và test không zipper, không interpolate enum; lock áp cho whole plugin/mode/parameter; state restore không vô hiệu hóa lock. UI change/preset làm thay đổi generation và snapshot revision; chỉnh sau khi có render => result stale. Editor state change phải đọc lại toàn bộ relevant values trước commit; nếu locked param thay đổi gián tiếp, reject/restore draft; không khẳng định enforce granular lock nếu state opaque.

### 7.4. Error handling và fallback

Crash/hang/nonfinite: coordinator hủy worker instance và job candidate, ghi error, quarantine nếu lỗi safety; discard partial audio, giữ artifact upstream immutable, không phát buffer lỗi. Auto slot: thử lại tối đa 1 lần chỉ khi lỗi transient không phải crash/safety, cùng pin/state; nếu fail chọn Native DSP tương đương trong verified plan hoặc bypass nếu nhiệm vụ không bắt buộc và QC đạt. Required/user locked slot hoặc thay đổi có ảnh hưởng đáng kể: pause job và đưa popup lựa chọn (Thử lại, Thay bằng DSP nếu khả dụng, Bỏ qua nếu hợp lệ, Hủy); không tự bỏ lock. Nếu không có fallback an toàn hoặc task mất chức năng cốt lõi, fail job; không báo thành công. Ghi plugin thực tế đã dùng, fallback reason, output recipe mới và QC. Không âm thầm sửa preset/project gốc; fallback candidate và render snapshot là version mới, cần user consent theo V5 nếu required. Quarantine re-enable chỉ qua user request + full rescan pass; không xóa lịch sử crash.

## 08. Decision Engine & Optimizer — tái sử dụng V5

### 8.1. Eligibility và thứ tự lựa chọn

1. Smart Decision Engine phát hiện issue và canonical effect task (không tạo plugin task dựa trên plugin có sẵn). Nếu không có issue/cải thiện mục tiêu thì bypass, ngoại trừ hiệu ứng nghệ thuật được user yêu cầu hoặc safety.
2. Lấy Native DSP candidate và verified plugin capabilities phù hợp exact scope/role/context/rate/layout/mode, domain, consent, policy, resource. Lọc hard gates trước tính score. User locked hoặc required plugin nằm ở slot, không tự thay; nếu không eligible => resolve prompt, không auto fallback. User preferred plugin chỉ tie-break/đề xuất, không vượt QC. Manual mode không tạo candidate thay thế/tối ưu tham số ngoài yêu cầu.
3. Shortlist deterministic: ưu tiên exact capability + context verified, user preferred, median observation cùng context, estimated cost, stable tie-break pluginId. Không có observation không coi plugin kém hay tốt, dùng test evidence; không ưu tiên thương hiệu. Fast: native DSP mặc định, chỉ chạy plugin explicit/locked nếu host safe; Smart: native + tối đa 1 plugin candidate; Professional: native + tối đa 2 plugin candidates. Số là *backend ứng viên* trên mỗi slot/issue, không nhân số trial của V5, tổng candidate budget theo V5 nhỏ hơn hoặc bằng. Chỉ một heavy job; không load toàn bộ plugin để so sánh.
4. Map canonical proposal V5 vào verified domain, roundtrip verify, tạo candidate state từ immutable baseline; giữ manual values/locks, dependency order, no hidden auto module. Nếu proposal ngoài domain, thử domain intersection nếu mục tiêu còn phù hợp; nếu không bỏ candidate. Không auto đổi pitch/timing khi không consent. Không đặt parameter ngẫu nhiên toàn range.
5. Render đoạn đại diện V5 (tối đa 5×12s, preroll/context đầy đủ), cùng time range, cùng input, cùng previous graph, delay alignment. So sánh loudness-matched (gain chỉ evaluation, không sửa output) và nghe preview; QC metrics trước/sau, hard gate peak/mono/clipping/duration/lock. Optimizer V5 là duy nhất, dùng bounded coordinate search trên 1–3 tham số có tác động trực tiếp, step theo V5 và tested mapping; không add optimizer/ML riêng. Default giới hạn 4 trial/plugin Smart, 8 Professional, hoặc budget V5 thấp hơn; baseline counts as trial, dừng sớm nếu không còn cải thiện hoặc resource limit. Bypass là candidate nếu task optional; no improvement -> giữ baseline.
6. Chọn theo objective/constraints V5. Chỉ chọn plugin nếu đo được improvement trên mục tiêu với mức vượt deadband V5; tie nếu difference nhỏ hơn measurement repeatability/tolerance và không có lợi ích rõ -> native hoặc candidate nhẹ/ổn định hơn. Không tạo score chất lượng 0–100 tùy ý. Nếu V5 không có objective hợp lệ cho đặc tính thẩm mỹ, không tự khẳng định plugin tốt hơn; giữ native, hoặc user audition chọn. Candidate đã pass trên excerpt vẫn phải pass final full-song QC; fail => rollback, thử phương án đã pass tiếp theo trong budget hoặc native; không ghi nhận "tốt hơn" nếu chỉ pass compatibility.
7. Lưu actual recipe/version (pluginId, installationId, fingerprint, profileId, params/state hash, context, latency/tail, source of choice, metric before/after, fallback), không ghi đè dự án nếu job stale revision. Observation chỉ sau final QC và explicit preference nếu có, không tự nâng knowledge status.

### 8.2. Phạm vi sử dụng

Track, bus, master, sends/returns theo V5. Plugin replace một processing node canonical, không mặc định thêm song song EQ/Compressor trùng tác dụng. Chỉ stack nếu hai nhiệm vụ khác nhau có evidence và QC. Không dùng metering-only plugin thay core loudness/true peak measurement. Plugin limiter không thay safety final output verification, encode QC luôn chạy. Plugin không được tự mở ra giao diện licensing khi auto render; nếu yêu cầu interactive activation thì block và báo user. Bypass phải latency-aware. Project với manual chain khi auto toggle off vẫn render theo chain đã chốt nếu pin valid; nếu user chọn task auto mà không muốn sửa manual chain, treat locked slots, chỉ thêm/sửa vùng được phép. `separate_only` không tự chèn hiệu ứng ngoài scope. Master-only không bắt buộc stem separation.

## 09. Resource Manager, hàng đợi và hủy

Reuse Resource Manager V5: scheduler global heavy slot (1), plugin scan jobs là application-scoped, không tạo project giả. UI Hàng đợi hiển thị union audio jobs + plugin scan jobs, group filter `all/audio/plugin`. Audio processing được ưu tiên trước scan chờ; nếu scan active và audio job được submit, yêu cầu pause ở safe boundary (không suspend OS process đang giữ state; có thể kill/restart current test khi safe checkpoint không có). Không preempt giữa plugin process call trừ timeout/cancel/safety. Scan hàng loạt tuần tự một plugin, không parallel. User có thể đổi tab trong app; đóng app -> safe cancel current test, persist queue & committed results; khi mở lại hỏi tiếp tục hàng đợi, không tự load plugin bất ngờ. Không hứa scan tiếp khi app đã thoát.

| Chính sách | Mặc định v1 đề xuất |
|---|---|
| Inventory | incremental, debounce 2s, không tạo instance tất cả ở startup |
| Worker | 1 scan active; không đồng thời heavy AI/render; audio playback preview nhẹ nếu resource an toàn |
| Scan deadline | smoke/init 30s; pluginval Level 5 180s; acoustic 120s; tổng 330s/plugin kể cả overhead; deep diagnostic user request 600s, không pass nếu vượt |
| Watchdog | heartbeat 1s khi khả thi; host call no-return timeout 15s cho render/probe block, plugin init 30s; progress silent không tự coi treo nếu chưa deadline; kill grace 3s |
| CPU | background utility QoS, 1 worker; DSP threads theo V5; không ép CPU usage tuyệt đối của plugin đóng |
| RAM | tổng budget V5 ≤8GB mục tiêu; scan worker dự kiến 0.5–2GB, threshold 2GB stop/mark resource restricted (không phải cgroup guarantee); aggregate >85% 3 samples giảm tải, >100% hoặc OS critical pause/stop |
| Resume | aggregate <70% budget 20s + memory pressure normal; thermal serious throttle/pause, critical pause; user pause không tự resume |
| Disk | check reserve V5 max(10GB,5% volume) khi có thể; artifacts temp/log capped, không xóa file user; test log max 2MiB/run (truncate đầu/cuối và flag), evidence metrics small |
| Retry | 1 retry transient internal; timeout/crash quarantine theo policy, không auto lặp vô hạn; user retry explicit |
| History | 100 observations/context, log scan 30 ngày hoặc giới hạn 200MiB toàn bộ (LRU log không dùng làm evidence); giữ evidence summary/hash và project pin immutable |

Batch scope `selected|unscanned|stale|all`: default unscanned; `all` đưa cả verified vào revalidation chỉ sau explicit chọn, skip missing/unsupported/quarantined trừ user retry explicit; snapshot eligible IDs+installationId+fingerprint tại enqueue. UI hiển thị số eligible/skip trước khi bắt đầu. Duplicate request idempotency và unique active scan per installation; single scan nếu cùng plugin đã queued/running trả jobId có sẵn; batch mới bỏ qua các installation đang có job active và trả skippedIds, không nhập một job vào hai batch hoặc double count. Fingerprint chưa xác định thì resolve trong discovery worker trước enqueue; không tạo hash giả. Batch counts: ready trong notification = counts.auto; outcomeSupport của succeeded thuộc auto/partial/manual/incompatible/unverified; failed/cancelled/skipped đếm riêng, tổng các nhóm bằng terminal. Batch progress = terminal count / total admitted, terminal gồm completed/failed/cancelled/skipped; successful breakdown phân loại auto/partial/manual/incompatible, không tính manual là auto. Không dùng percent hiểu; nếu 0 eligible báo không có plugin cần quét. Pause all: ngừng dispatch, active current dừng tại boundary, lưu checkpoint stage; continue: resume queued/pending (restart stage nếu không thể phục hồi); cancel item queued: terminal ngay; cancel active: requested → stop worker → terminal; cancel all: cancel pending và active, giữ completed; nếu batch user hủy, summary canceled khác completed. Crash app: running/pause_requested → paused(interrupted) trên startup qua recovery transaction (ngoại lệ transition thường); cancel_requested được reconcile thành cancelled sau khi worker đã dừng trừ terminal đã commit; check DB+journal cleanup; resume mới đọc lại fingerprint. Không cập nhật progress 100% trước terminal persisted.

## 10. State machine, quy tắc hiển thị và trạng thái hàng đợi

Scan job là nguồn chuẩn progress; installation `scanState` derived/last result, support và availability riêng. Một installation có một active scan; state transition guard cùng fingerprint/revision. State machine máy đọc ở `registries/plugin_states.json`.

| Job state | Chuyển hợp lệ / điều kiện |
|---|---|
| queued | running khi scheduler cấp slot; paused nếu batch pause; cancelled/skipped nếu user hủy hoặc pin missing/changed |
| running | pause_requested, cancel_requested, succeeded (atomic commit), failed (error), skipped (target invalidated) |
| pause_requested | paused sau safe stop/checkpoint; cancel_requested; succeeded/failed nếu stage đã terminal trước request; skipped nếu target invalidated |
| paused | queued khi resume hợp lệ, cancelled, skipped |
| cancel_requested | cancelled khi worker stop, succeeded/failed nếu terminal đã commit trước cancel CAS, skipped nếu target invalidated |
| succeeded/failed/cancelled/skipped | terminal immutable; retry tạo jobId mới |

UI derivation priority: availability missing/inaccessible/unsupported > quarantine/incompatible > active scan (queued/running/paused/request) > stale > last failure > support readiness > unscanned. Nếu active scan while old valid, UI row có trạng thái Đang quét; policy chỉ được dùng instance cũ theo pin hợp lệ và scheduler guard, không dùng instance thử nghiệm. Nếu availability đổi giữa scan thì active job bị skip/cancel, không hidden running. Failure + old valid: hiển thị "Quét lại thất bại" với chi tiết hồ sơ cũ còn dùng được nếu safety cho phép. `completed` khi scan pipeline hoàn tất có evidence, support có thể manual/partial, không đồng nghĩa ready. `failed` khi pipeline lỗi, `incompatible` khi có bằng chứng không tương thích; timeout có thể inconclusive, không luôn suy ra incompatible.

## 11. UI/UX — bản đã duyệt, không làm rối giao diện

### 11.1. Một tab, một bảng

Settings tab ngang: Chung / Model AI / **Plugin** / Hiệu năng / Âm thanh / Lưu trữ / Chẩn đoán. Sidebar chính giữ nguyên, full Workspace, không nested settings shell. Header Plugin, một dòng `N plugin · K sẵn sàng` (K chỉ auto; partial riêng trong filter/detail nếu cần), toggle `Tự động sử dụng` mặc định on sau consent; disabled nếu plugin host unavailable, tooltip giải thích. Thanh công cụ một hàng: tìm kiếm, filter gọn (có thể menu trong search), nút icon refresh có tooltip/accessible label `Tìm plugin mới`, CTA `Quét hàng loạt` (nếu selected >0: `Quét N plugin`). Không thẻ KPI, không icon riêng từng plugin, không cột format/function riêng, không Inspector quản lý kiến thức, không footer progress lớn. Bảng đúng 4 cột: checkbox / Plugin / Trạng thái / Thao tác. Plugin name một dòng ellipsis có tooltip full; dòng phụ category + format (chưa biết: `Chưa xác minh · VST3`), duplicate group format menu trong popup/row name. State text ngắn không dùng nhiều badge; button width đồng đều. Các hành động phụ trong popup/detail hoặc context menu, không thêm cột.

Design geometry (đề xuất khởi tạo, fit V4): canvas 1440×900, sidebar hiện có 220–240pt, workspace padding 24pt, table grid checkbox 32pt, name flex min 180pt, status 168pt, action 100pt; gap 12pt, row 48pt (2 lines 14/12pt), header 34pt; text body 13–14pt, controls 30–32pt, min interactive area 32pt desktop, SF Pro/fallback. Header/body dùng cùng grid widths, status text left, action center, no changing row height while scan; progress above table pushes table in one controlled layout, not overlay. At 1024×700 sidebar icon-only, workspace padding 16pt, name flex min 160, status 138–168, action 88–100, toolbars wrap if necessary; horizontal scroll only when minimum cannot fit, no whole-screen scaling. Sticky header and scroll list, virtualization with stable row IDs for large list; no claim exactly 12 rows at every screen. Resize test 1024/1280/1440/1920, VI/EN, long names and keyboard. Search case/accent insensitive, matches name/vendor/category/format; 150ms debounce; filter `all|ready|unscanned|limited|errors|stale`; counts inventory not filtered unless labeled. Select all applies to filtered visible dataset (all matches, not only viewport), indeterminate state, selecting other filters preserves selection and shows count, batch confirms scope if all. Clear selection after successful enqueue only for admitted IDs; skipped remain visible. Sorting default name ascending with stable IDs; optional sort by status via header; active rows do not jump during scan unless user chooses sort.

| Hiển thị trạng thái | Nút chính | Hành vi |
|---|---|---|
| Chưa quét | Quét | enqueue single |
| Đang chờ | Hủy | cancel queued |
| Đang quét | Dừng | request cancel current, confirm only if destructive none (không cần mặc định) |
| Đang tạm dừng/Đang dừng | disabled `Đang dừng…` | wait acknowledgement, no duplicate click |
| Tạm dừng | Tiếp tục | resume item/batch per guard |
| Sẵn sàng | Chi tiết | popup, auto permission still gate by current policy |
| Hỗ trợ một phần | Chi tiết | popup verified subset |
| Chỉ thủ công | Chi tiết | popup manual reason |
| Cần quét lại | Quét lại | enqueue with current pin |
| Quét thất bại | Thử lại | enqueue new job; tooltip reason; click name opens detail |
| Đã hủy | Quét | enqueue new job |
| Không tương thích / Bị cách ly | Xem lỗi | detail, explicit recheck if eligible |
| Không tìm thấy / Không có quyền | Chi tiết | relink or permission, not auto scan unavailable |

If policy disabled, row readiness remains technical status; show `Đã tắt sử dụng` as secondary label/tooltip, not mistake disabled for incompatible. When toggle off, UI explains auto off globally, not all plugins broken. Error not represented only by color. Loading discovery empty state skeleton 3 rows; empty inventory `Chưa tìm thấy plugin âm thanh. Bạn vẫn có thể dùng các hiệu ứng tích hợp.` + Tìm lại/Thêm thư mục; no search result `Không có plugin phù hợp` + Xóa bộ lọc. If dependency unavailable, small banner `Chưa thể xác minh tự động. Hiệu ứng tích hợp vẫn sử dụng được.` + Xem chi tiết; no modal on startup.

### 11.2. Popup chi tiết kiến thức

400–440pt wide, max height viewport − 64pt, no full screen. Title plugin, vendor/format/version line (truncate safe), X close; one status line `Sẵn sàng sử dụng tự động` or partial/manual/error. Verified capabilities summary 1–2 lines, `Kiến thức: Đã lưu cục bộ / Chưa xác minh / Cần quét lại`, dropdown policy `Tự động / Ưu tiên / Chỉ thủ công / Vô hiệu hóa` (auto/prefer disabled if not eligible with reason). For partial add `Chỉ dùng: [verified scope]; phần còn lại không tự điều khiển`; if error one reason + recovery action. When multiple formats selected, small format dropdown, status updates per installation; do not imply readiness across formats. Footer text link `Xem nhật ký`, outline `Quét lại`, primary `Đóng`. Policy change applies immediately through CAS with inline saving/error; popup close doesn't undo committed policy. No giant technical table, no CPU/RAM/latency charts/Pluginval module names in default popup. Technical details under log view existing Chẩn đoán (modal can open log detail as replacement, not nested modal stack): date, pinned versions, input/output measured values, mapping evidence, tests failed, resource, paths redacted by default, Copy sanitized log, export local with consent. `Quét lại` closes popup after enqueue ack, focus original row. For error, primary button is Đóng; recovery optional link `Thử lại`/`Kiểm tra lại`/`Chọn plugin` appropriate.

### 11.3. Quét hàng loạt

One compact confirmation popup only when scope ambiguous or forced all revalidation; radio scope selected/unscanned/stale/all, show `N sẽ quét · M bỏ qua`, buttons Hủy/Bắt đầu. When selected IDs known and user presses Quét N plugin, enqueue directly; no modal per plugin. While active show compact strip above same four-column table: `Đã xử lý 4/8 · Đang quét LoudMax`, progress line 4pt based terminal count, pause/resume and cancel all icons with tooltip (buttons text at desktop if room). No separate dashboard, no footer counts, no repeated module phases. Same checkbox column still present; active rows checkbox disabled, others selectable to queue next batch (v1 one active batch; append selected to next batch or explicit queue, don't alter denominator of active batch). Single plugin scan also row status; strip optional for 1 task, no redundant popup. While paused strip `Tạm dừng · 4/8`, `Tiếp tục`, `Dừng tất cả`. If no active scan hide strip; toast once batch summary `Đã hoàn tất quét: 6 sẵn sàng · 1 một phần · 1 thất bại` (include manual/cancel/skipped only nonzero). Example numbers are illustrative. If app closed/changed tab, Notification Center history & queue remain. No toast per successful batch item; errors persistent in row/log, severe blocking only for action needed. User can navigate while scanning; queue coordination §09.

### 11.4. Changes to existing UI V4.0

| Existing artboard ID/group | Required delta |
|---|---|
| 20–25, 119 (settings and small settings) | Add Plugin tab to common tab strip; no change native settings panels beyond tab navigation; at narrow window horizontal tab scroll |
| 08 Mixer, 09 Track Inspector, 10–16 effect views | Existing add effect menu adds Plugin source; native DSP remains default, filter by verified capability/manual compatibility; generic params editor with native IDs and locks; open native editor if supported; remove/replace/bypass/reorder, required slot flag in project, undo |
| 17 Mastering, 29 refine | Use same effect picker and chain UI; no duplicate plugin dashboard |
| 33 Advanced Processing | Global/plugin per project override: Auto / Hybrid / Manual or inherit; effective policy explained; no extra quality mode |
| 134 processing plan | Show planned backend per node, plugin name/version, auto/manual/locked, reason and fallback allowed; not claim final use |
| 18 results, 26 QC, 135 QC detail, 27 versions | Actual backend/pin, fallback reason, QC impact and stale state, restore missing placeholder |
| 19 queue, 107 paused, 136 batch job editor | Union scan/audio, compact type, progress/cancel/pause/resume/retry; scan jobs no project snapshot |
| 47 memory/48 thermal/49 disk, 22 performance | reuse resource banners, global controls |
| 124 Notification Center, 74 notifications, 25 diagnostics | Plugin events, sanitized log, pluginval dependency details/recheck |
| 133 presets, 127 locks, 128 automation, 129 routing | plugin state pins and compatibility, lock and automation guard, no hidden sidechain |
| 53 missing source/52 recovery existing patterns | plugin missing/restore variants (separate text/actions, not mislabel source audio) |

New view IDs (symbolic until UI Kit V5 generated): `plugin.library`, `plugin.library.empty`, `plugin.library.search_empty`, `plugin.detail`, `plugin.batch_scope`, `plugin.batch_active`, `plugin.log`, `plugin.picker`, `plugin.generic_editor`, `plugin.resolve_required`, `plugin.missing`, `plugin.discovery_consent`. State variants reuse components, not 12 permanent pages. Exact visual source is approved design prose; old compact SVGs deprecated. No new SVG in this specification task; update UI Kit in implementation, use action registry and tests to audit each component. Do not present mockups as real plugin inventory.

### 11.5. Accessibility and controls

Tab order header/toggle/search/filter/refresh/batch/select header/row actions; Space checkbox, Return button, Esc close popup without pending draft mutation, focus restore to originating row. VoiceOver reads plugin name/category/format, technical readiness/policy, action; announce batch count at most every 2s or terminal, no noisy per-probe event. Focus ring, text contrast 4.5:1 normal text target, icons label; row state never color-only. Long plugin name/version and Vietnamese/English labels must not overlap; text truncation tooltip available with keyboard. A11y, localization, responsive verified only in actual UI tests.

## 12. Hợp đồng dữ liệu và lưu trữ

Mọi ID string 1–128 ký tự, opaque UUID nội bộ (native IDs có thể dài hơn, encode string max 512). Hash SHA256 lowercase hex 64; timestamp UTC ISO-8601; số hữu hạn; boolean strict; enum case sensitive. Các record dùng `additionalProperties:false` khi schema đóng; reject unknown fields, không tự sửa sai key. `revision` CAS integer ≥0; V5 snapshot frame/timebase giữ nguyên. Large artifacts dùng token và hash; không đặt đường dẫn raw vào UI IPC.

| DTO | Trường bắt buộc và ý nghĩa |
|---|---|
| Plugin | pluginId, format, nativeId, vendor, name, identityKey (unique), productGroupId nullable |
| Installation | installationId, pluginId, locatorToken, fingerprint nullable, version nullable, architecture, availability, support, policy, scanState, quarantined, reason nullable, activeProfileId nullable, revision, updatedAt |
| PluginProfile | profileId, installationId, fingerprint, environmentHash, profileHash, schemaVersion=1, capability list, evidenceIds, testPolicyVersion, createdAt; immutable |
| PluginCapability | capabilityId, effectType canonical V5, state, scope list, contexts, mappings, isolationVerified, evidenceIds, modeConditions |
| ParamMapping | canonicalId, bandId nullable, nativeParamId, status, conversion, min/max hoặc enum domain, requires, evidenceIds; nguyên tắc §04 |
| Evidence | evidenceId, installationId, fingerprint, environmentHash, testId, outcome, context, expected, actual (null nếu không đo), reason nullable, logArtifactId nullable, createdAt |
| PluginPin | installationId, pluginId, fingerprint, environmentHash, profileId nullable (manual), profileHash nullable, format, stateArtifactId nullable, stateHash nullable, nativeParams, required, locked, nativeParamLocks, capabilityId nullable |
| ScanJob | jobId, batchId nullable, installationId, fingerprint, state, stage, reason nullable, revision, queueOrder, seq, outcomeSupport nullable, createdAt, updatedAt |
| ScanBatch | batchId, scope, state, immutable job IDs; counts computed từ job rows, revision |
| Observation | id, installationId, profileId, contextKey, measured objective delta nullable, QC outcome, cost, userPreference nullable, createdAt |
| PluginSettings | enabled (auto), discoveryConsent, customRootTokens, revision, optional user preferences; mặc định consent false, enabled true chỉ có hiệu lực sau consent |

`contracts/plugin_domain.schema.json` định nghĩa DTO cốt lõi. Các object `context`, `expected`, `actual` là map phép đo chuyên biệt theo testId, không là quyền auto nếu chỉ có object rỗng. Điều kiện semantic (pin cross-ref, domain range min≤max, required evidence pass, enum requires, project DAG, profile hash, CAS) phải kiểm ở coordinator, JSON Schema không thay thế.

### 12.1. Mở rộng V5 không phá tương thích

Đã đối chiếu `contracts/domain.schema.json`, `ipc_request.schema.json`, `ipc_commands.json`, `database_v1.sql`, `registries/dsp_parameters.json` của gói V5. Effect V5 đang có `type, mode, params, paramLocks, schemaVersion, latencySamples, tailPolicy`, Snapshot có `modelPins` và schema đóng. Cần patch schema V6, không chèn trường ngoài schema V5 rồi coi hợp lệ:

- `effect.type="external_plugin"` (special type, không phải hiệu ứng DSP native); `params={}` chỉ là placeholder legacy, `pluginPin` (DTO trên) bắt buộc khi type external_plugin; native types không được có pluginPin. Giữ `targetId, mode, paramLocks, latencySamples, tailPolicy`; external `paramLocks` phải trùng nativeParamLocks hoặc canonical lock mapping đã verified, coordinator dùng native IDs làm nguồn chuẩn; toàn instance lock ở pluginPin.locked. `pluginPin.required` giữ khi thay/disable; off là bypass có latency compensation. Generic manual external không bắt buộc canonical capability, auto external phải có capabilityId & profile pin.
- Snapshot V6 `schemaVersion=2`, effects chứa pins (không duplicate mảng pin nếu không cần); thêm `pluginPolicy` enum inherit/auto/hybrid/manual, `effectivePluginAutoEnabled` boolean và `pluginSettingsRevision` integer. Hash canonical theo V5 gồm toàn bộ pins, plugin policy, artifact hashes; hash cũ không đổi. Project/Intent V5 giữ schemaVersion1 trừ nơi đã migrate có explicit schema version; pluginPolicy nằm ở extension settings/project keyed ID, snapshot mới copy policy vào. PlanAction V6 thêm `backend` enum native/plugin/ai, `pluginPin` nullable (bắt buộc nếu plugin) và `fallbackAllowed` bool; `effectType` vẫn canonical task, không nhầm external_plugin với nhiệm vụ xử lý. Result metadata thêm `pluginUsage[]` với planned/actual pin, fallbackReason, latency/tail, QC refs.
- Snapshot V5 immutable vẫn đọc qua decoder v1; render version cũ không rewrite/hash lại. New snapshot v2 chỉ khi user chỉnh/lập job mới, defaults native, inherit. Preset chứa pluginPin/state ref; nếu missing pin do old preset không tự gán bản mới. Cache dependency: plugin fingerprint/profile/state/param/host change -> affected target DSP -> downstream mix/master/QC, export cũ immutable; thay global preference không tự stale render đã lưu, chỉ invalidate future auto plan. Display toggle/log/selection không invalidate DSP.
- DB migration `contracts/database_v2_plugin.sql` chạy *sau* v1, backup first, single transaction, schema_migrations version 2; tables plugin registry, installs, immutable profiles/evidence, batches/jobs/events, observations, settings, project extensions, effect/snapshot pins. Không sửa `jobs.snapshot_hash NOT NULL` của V5 bằng project giả; plugin_scan_jobs riêng trong DB, scheduler/UI chung. State blobs dùng `artifacts` V5 FK; không xóa artifact đang pinned. Referential integrity, `PRAGMA foreign_keys=ON`, WAL, FULL sync; no delete cascade vào project/history. SQL migration chỉ bootstrap schema, không tạo fake evidence. Kiểm tra foreign_key_check/integrity_check, rollback nếu lỗi; startup schema newer => read-only. SQL chỉ một phần migration, phần patch domain/IPC và backfill adapter được implement theo hợp đồng này.

### 12.2. Transaction và hiệu lực

Scan begin store exact fingerprint and environment; staging evidence có jobId ngoài active registry. Final commit trong một transaction: check job running and not cancelled CAS, installation present+fingerprint matches, artifacts verified, write immutable evidence + profile, update activeProfileId/support/scanState/revision + terminal job/event. Nếu cancel/safety/invalidated race xảy ra trước commit, reject profile activation; nếu terminal commit trước cancel, trả terminal result, không rollback pass hợp lệ. Files temp write→fsync→atomic rename→DB commit/journal; cleanup unreferenced staged data sau crash. Không active profile trỏ evidence thiếu. Profile write lỗi không báo success. Quarantine/availability changes phải publish event và update eligibility ngay; old render history immutable. User policy update CAS không mutate active job snapshots.

## 13. IPC/API — liên kết với UI và engine

Giữ envelope V5 `requestId, method, payload`, `projectId,revision` bắt buộc đối với command mutate project; `idempotencyKey` bắt buộc mọi mutation. App-scoped plugin commands không yêu cầu projectId; `expectedRevision` trong payload cho installation/job/settings/batch CAS. Request JSON framed ≤1MiB, authenticated local session; no public network port, no shell path in payload. Response V5 `{requestId,ok,result}` hoặc `{requestId,ok:false,error:{code,messageKey,params,retryable,diagnosticId}}` (strict exactly one result/error). Ack long job ≤5s mục tiêu, xử lý thật qua job/events; UI chỉ chuyển queued khi ack, không báo thành công trước persisted terminal. Error invalid schema `INVALID_ARGUMENT`, stale `REVISION_CONFLICT`, missing `NOT_FOUND`, busy `RESOURCE_BUSY`, unavailable `PLUGIN_UNAVAILABLE`, invalid policy `PLUGIN_NOT_ELIGIBLE`, cancelled `CANCELLED`, timeout `PLUGIN_TIMEOUT`, state restore `PLUGIN_STATE_RESTORE_FAILED`, security `PERMISSION_DENIED`, unknown `UNSUPPORTED_COMMAND`, storage `SAVE_FAILED`. Reuse V5 request_dedup, hash payload + method/project/revision; same key same request returns same response, different -> conflict. No network callbacks. Domain errors map localized event or inline error (no stack trace).

Events: `plugin.inventoryChanged` {seq, changedInstallationIds, inventoryRevision}; `plugin.jobChanged` {jobId, seq, state, stage, reason, outcomeSupport, revision}; `plugin.batchChanged` {batchId, seq, counts, state}; `plugin.profileChanged` {installationId, activeProfileId, support, revision}; `plugin.policyChanged` {scope, id, revision}; `plugin.notification` dùng envelope notification V5 + typed variables. Seq monotonic theo stream/job, drop duplicate/out-of-order; gap -> refresh list/job snapshot (không tự cộng counters). UI thread không block scanner. Coordinator kiểm scope token/owner project/slot trước command; worker chỉ nhận resolved internal IDs, state/buffer token. Cancellation signals có idempotency, không gửi raw user data cho executable.

Machine-readable command catalog, request schema, result schemas, state and notification registries kèm gói. Bảng command/action được sinh ở phụ lục phía dưới. Các command dùng `plugin.*` namespace để tránh va chạm V5, không đổi command V5 hiện có. Domain/schema và migration là **bộ mở rộng**: bản mở rộng độc lập vẫn giữ namespace; Master Package V6.0 đã update `$defs`, `oneOf`, command catalogs, UI actions, notification schemas và rerun base validator. Không tự claim base V5 validator hiểu V6.

## 14. Bảo mật, quyền, giấy phép và chẩn đoán

- Local-only mặc định, không yêu cầu tài khoản online của Audio Studio. Vendor plugin có thể yêu cầu activation/network hoặc telemetry riêng; không thể cam kết plugin đóng không network. Hỏi/hiển thị yêu cầu activation nếu nhận được tín hiệu rõ, không cố bypass, không tự gửi credentials. Untrusted code có thể truy cập dữ liệu theo quyền user; process isolation không là malware sandbox. Chỉ load plugin user cho phép, không tự tải binary. Kiểm tra file signature/quarantine/architecture, hiển thị unknown/unsigned theo chính sách macOS, không tự xóa extended attributes. Chạy worker với quyền tối thiểu, không admin, token scoped, không truyền cả thư mục dự án nếu chỉ cần test signals; nếu sandbox không compatible, báo giới hạn và không mặc định nới quyền.
- Pluginval/JUCE/VST3 SDK/dependencies cần SBOM, license review, pinned release/hash, notarized/signing build test; commercial closed source chưa quyết định. Không ghi URL/hash giả. Phần mềm có chế độ core DSP khi dependency thiếu; no auto eligibility mới khi validation requirement chưa đáp ứng. Dependency checks khi mở plugin settings/scan, không network auto update, no forced installer. Chẩn đoán nêu đúng unsupported/activation/permission/timeout, unknown reason nếu không biết.
- Log bounded và redacted path/token/credentials; stdout/stderr từ plugin không tin cậy, không chạy như lệnh, escape HTML, cắt length. Export sanitized diagnostic local explicit, user có thể xem raw local với cảnh báo nếu cần, không auto upload. No personal audio in pluginval/test log. `diagnosticId` liên kết event; log deletion không thay đổi evidence active nếu summary/hash còn đủ, nếu evidence bị thiếu thì stale. Quarantine per installation+fingerprint; plugin cập nhật có thể recheck, không tự bỏ quarantine trước pass. No delete original plugin, no restore unsafe state. 

## 15. Tiêu chuẩn nghiệm thu và thứ tự triển khai

### 15.1. Gates trước release

A. Discovery & identity: tất cả fixture VST3/AUv2 supported phát hiện đúng class, không duplicate/missing false positive, AUv3 chỉ promote nếu host test. B. Mapping: mọi mapping auto trong corpus có expected native ID/semantic/units/domain do người hiểu audio xác nhận; không có mapping sai hoặc hidden control auto, unknown manual acceptable; báo coverage (verified/eligible) riêng, không ép 100% plugin unknown. C. Host/validator: run pluginval pinned + own integration fixtures, pass actual render/state/PDC/tail/cancel; crash containment trong fault injection, không claim tuyệt đối. D. Quality: A/B matched and blind listening against Native DSP trên corpus representative beat+vocal/multitrack/full-song, actual full song QC; metrics improvement theo V5, không ép plugin phải hơn native. E. Performance: benchmark trên đúng MacBook M1 16GB và macOS mục tiêu, cold/warm discovery, 1/10/50/100 installed effects (có fixture), scan durations, memory pressure, UI responsiveness, render-time ratio, CPU, disk; budget §09/V5 và report peak/p50/p95, không kết luận nếu chưa đo. F. UX: bốn cột consistent, popup gọn, batch progress correct, keyboard/VoiceOver, VI/EN at 1024–1920 widths. G. Distribution: license/SBOM, dependency/host version pin, signed build, no hidden online requirement của core. H. Backward compatibility: V5 DB/snapshot projects load, migration rollback, native-only output unchanged within V5 tolerance. Test list chi tiết ở phụ lục. Mọi gate chưa chạy = PENDING, không 10/10 product claim.

Benchmark proposed corpus: ít nhất 20 plugin version/format cụ thể gồm ≥2 EQ, compressor, limiter, delay/reverb, saturation, stereo, restoration; ≥5 unknown/custom fixtures không có knowledge pack, ≥3 failure fixtures (crash/hang/nonfinite), multi-class/multi-format/stateful. Mở rộng 50–100 khi library thực tế có đủ, không buộc user mua plugin. Ghi exact version and license, macOS build, worker/host versions, rate/block, test seed; nếu category không có plugin verified, giữ native. Test listening ít nhất 12 projects đại diện 3 input types, ≥2 independent listeners nếu có, randomized A/B loudness-matched, ghi preference/no difference và artifact; không gọi số lượng này là nghiên cứu thống kê tổng quát. Quy mô corpus là đề xuất, tăng theo risk.

### 15.2. Implementation plan — không mở rộng module

1. Pin JUCE/pluginval, license/ARM64 smoke; implement migration + domain/IPC/states + tests. Nếu blocker legal, native & manual path ưu tiên.
2. Discovery worker + Registry + list UI four columns, permission/availability/identity tests.
3. Validator pluginval CLI adapter + host smoke + acoustic probes for EQ/Compressor/Limiter first; mapping and immutable profile. Manual-only fallback cho nhóm chưa test. Mở rộng các capability theo §05 chỉ khi có evidence/test, không stub pass.
4. Host state/artifact/PDC/tail/routing & offline render, editor and manual/hybrid chain, fault containment.
5. Reuse V5 Decision/Optimizer/QC for auto backend selection; consent/locks/resource/fallback, exact snapshot and result metadata.
6. Batch queue, popup detail, logs, notification catalog, responsive/localization/a11y. Build UI Kit V5 views theo §11; update base registries and UI manifest.
7. Run migration, schema, integration, fault injection, listening and M1 benchmarks; gate release by actual evidence. Native-only regression mandatory.

## 16. Nguồn kỹ thuật và các quyết định chưa khóa

Tài liệu chính thức được đối chiếu cho API/validator, không phải cam kết mọi plugin hoạt động:
- Tracktion pluginval README: https://github.com/Tracktion/pluginval/blob/develop/README.md — CLI/headless, mức strictness 1–10, Level 5, GPLv3; CMake option là build integration, không là yêu cầu runtime.
- Releases: https://github.com/Tracktion/pluginval/releases — phải pin artifact thật, không dùng latest cho production.
- Pluginval tests: https://github.com/Tracktion/pluginval/tree/develop/source/tests và CI guide https://github.com/Tracktion/pluginval/blob/develop/docs/Adding%20pluginval%20to%20CI.md — CLI/report phụ thuộc version.
- JUCE AudioPluginInstance: https://docs.juce.com/master/classjuce_1_1AudioPluginInstance.html — lifecycle, parameter, state, bus/latency API; host implementation vẫn cần test.
- Steinberg VST3 parameter/automation: https://steinbergmedia.github.io/vst3_dev_portal/pages/Technical%2BDocumentation/Parameters%2BAutomation/Index.html — normalized/plain, param ID và change notifications.
- Apple Audio Components: https://developer.apple.com/documentation/audiotoolbox/audio-components và https://developer.apple.com/documentation/audiotoolbox/auaudiounit — component registry/AU architecture.
- Base local: Audio_Studio_Master_Package_V5.0.zip, 00_MASTER_SPEC.md, 01_EXECUTION_RULES.md, 145 artboards V4.0, registry/contract; approved compact UI proposal (4 columns/modal/strip).

**Chưa khóa:** macOS build chính xác của máy, JUCE revision, pluginval release binary+hash+CLI grammar, license distribution, verified local plugin list, per-plugin evidence, real M1 benchmark, kiểm thử tương tác thực tế UI V5. Không tạo dữ liệu giả để lấp các chỗ này. Mặc định kỹ thuật đã chọn (time budgets, candidate limits, layout, release-first AUv2/VST3, no realtime plugin monitoring default) là quyết định thiết kế đề xuất nhằm giữ tối giản; có thể điều chỉnh qua benchmark và versioned policy. Các điểm này không cần thêm module. 

## 17. Phụ lục A — Command và action registry

Các schema JSON kèm theo là nguồn chuẩn kiểu dữ liệu. Mọi mutation dùng idempotency key; project scope bắt buộc projectId/revision. Guard của notification actions phải resolve context mới, thiếu context thì ẩn action.

| Method | Payload fields | Result | Scope | Guard |
|---|---|---|---|---|
| `plugin.list` | query, filter, cursor, limit | `inventoryPage` | application | read local inventory |
| `plugin.discover` | ∅ | `ack` | application | discovery consent; allowed roots; coalesce requests |
| `plugin.settingsGet` | ∅ | `settings` | application | local app session |
| `plugin.setDiscoveryConsent` | allowed, expectedRevision | `settings` | application | CAS; disabling cancels new scans safely |
| `plugin.setAutoEnabled` | enabled, expectedRevision | `settings` | application | CAS; no mutation of running snapshots |
| `plugin.addRoot` | locatorToken, expectedRevision | `settings` | application | token from system picker, local allowed root |
| `plugin.removeRoot` | locatorToken, expectedRevision | `settings` | application | CAS; only remove search root, not installed file |
| `plugin.detail` | installationId | `detail` | application | installation exists including missing history |
| `plugin.scan` | installationId, expectedRevision | `jobAck` | application | consent; present; fingerprint valid; explicit scan; deduplicate; quarantine retry permitted only explicit with safe worker |
| `plugin.batchStart` | scope, installationIds, inventoryRevision | `batchAck` | application | scope selected requires nonempty IDs; otherwise empty IDs; CAS inventory; exclude unavailable; freeze denominator |
| `plugin.jobCancel` | jobId, expectedRevision | `jobAck` | application | nonterminal; wait for worker ack |
| `plugin.jobPause` | jobId, expectedRevision | `jobAck` | application | queued/running; safe boundary |
| `plugin.jobResume` | jobId, expectedRevision | `jobAck` | application | paused; pin still valid; scheduler guard |
| `plugin.batchPause` | batchId, expectedRevision | `batchAck` | application | nonterminal; suspend dispatch and request active safe stop |
| `plugin.batchResume` | batchId, expectedRevision | `batchAck` | application | paused; validate pins |
| `plugin.batchCancel` | batchId, expectedRevision | `batchAck` | application | nonterminal; cancel remaining only |
| `plugin.jobs` | cursor, limit | `jobPage` | application | local read |
| `plugin.batchGet` | batchId | `batch` | application | local read |
| `plugin.setPolicy` | installationId, policy, expectedRevision | `detail` | application | CAS; auto/prefer only for verified allowed support; disabled always permitted |
| `plugin.log` | installationId, diagnosticId | `log` | application | local read; sanitize output |
| `plugin.exportLog` | diagnosticId, destinationToken | `artifact` | application | explicit system picker; sanitized local export |
| `plugin.diagnose` | installationId, expectedRevision, strictness | `jobAck` | application | explicit diagnostics; resource safe; cannot promote without acoustic tests |
| `plugin.forgetProfile` | installationId, expectedRevision, confirmationToken | `detail` | application | confirmed; deactivate profile only; retain pinned evidence |
| `plugin.setProjectPolicy` | policy | `projectAck` | project | project revision CAS; existing locked/manual unchanged |
| `plugin.picker` | targetId, effectType, mode | `inventoryPage` | project | authorized project/target; auto only eligible; manual safe |
| `plugin.addEffect` | targetId, installationId, capabilityId, mode, required, insertIndex | `projectAck` | project | CAS; valid target and pin, consent, resource; resolve actual state in host |
| `plugin.replaceEffect` | effectId, installationId, capabilityId, confirmationToken | `projectAck` | project | CAS; if locked/required prompt and validate token; safe pin and preserve routing |
| `plugin.removeEffect` | effectId, confirmationToken | `projectAck` | project | CAS; locked/required explicit confirmation; preserve source and undo |
| `plugin.reorderEffect` | effectId, insertIndex | `projectAck` | project | CAS; chain scope, DAG, locks |
| `plugin.setEffectMode` | effectId, mode | `projectAck` | project | CAS; locks, verified capability for auto, latency-aware bypass |
| `plugin.setParams` | effectId, values | `projectAck` | project | CAS; normalized values, native readback, range, locks, consent, mapping domain for auto |
| `plugin.setLocks` | effectId, locked, nativeParamLocks, required | `projectAck` | project | CAS; user explicit; enforceability of locks |
| `plugin.editorOpen` | effectId | `editorAck` | project | project revision checked; worker isolated; no competing render |
| `plugin.editorClose` | editorSessionId, apply | `projectAck` | project | CAS; apply verifies state+locks, cancel discards draft |
| `plugin.resolveRequired` | resolutionId, choice | `ack` | project | resolution token bound to paused render; choice allowed; explicit snapshot branch |
| `plugin.relink` | effectId, installationId | `projectAck` | project | exact pin match only; replacement uses replaceEffect |

Action registry lưu `id, command, label.vi/en, view, payloadSource, guard`; local actions đóng popup/chọn hàng/copy log không gọi backend. Các lệnh thao tác effect dùng đúng project CAS, giữ Undo/Redo V5. Các action từ notification revalidate state; không tự tạo ID.

## 18. Phụ lục B — Toàn bộ mã thông báo bổ sung

Mỗi record có trigger, severity, presentation, nội dung VI/EN, typed variables, actionIds, autoDismissMs, dedup, batchPolicy, persist. Success/info toast 5s; lỗi/cảnh báo lưu lịch sử, row status không biến mất khi đóng toast. Batch terminal có thể warning, không nói mọi plugin thành công. 0-valued categories có thể ẩn bằng formatter có kiểm thử. Không show popup mỗi item.

| Mã | Kiểu / mức | Điều kiện | Tiếng Việt | Action |
|---|---|---|---|---|
| `PLUGIN_DISCOVERED` | Toast / info | Discovery commit new >0 | Đã phát hiện {count} plugin mới. | list |
| `PLUGIN_DISCOVERY_FAILED` | Banner / warning | Discovery root or enumeration error | Không thể tìm plugin: {reason}. | discover, log |
| `PLUGIN_DISCOVERY_DENIED` | Inline / warning | Consent false / inaccessible root | Chưa được phép tìm plugin. | setDiscoveryConsent, addRoot |
| `PLUGIN_NOTHING_TO_SCAN` | Toast / info | No admitted batch items | Không có plugin cần quét. | — |
| `PLUGIN_SCAN_QUEUED` | InlineProgress / info | Job queued | {name} đang chờ quét. | jobCancel |
| `PLUGIN_SCAN_STARTED` | InlineProgress / info | Worker starts | Đang quét {name}. | jobCancel |
| `PLUGIN_SCAN_PAUSED` | InlineProgress / info | User pause acknowledged | Đã tạm dừng quét. | jobResume |
| `PLUGIN_SCAN_SUCCESS` | Toast / success | Profile atomic commit auto | Đã xác minh và lưu kiến thức {name}. | detail |
| `PLUGIN_SCAN_PARTIAL` | Inline / warning | Profile committed partial | {name} chỉ hỗ trợ một số chức năng tự động. | detail |
| `PLUGIN_MANUAL_ONLY` | Inline / info | Manual safe; insufficient auto evidence | {name} chỉ hỗ trợ sử dụng thủ công. | detail |
| `PLUGIN_SCAN_FAILED` | Inline / error | Failed scan terminal | Không thể hoàn thành quét {name}: {reason}. | scan, log |
| `PLUGIN_SCAN_CANCELLED` | Toast / info | Job cancelled persisted | Đã hủy quét {name}. | scan |
| `PLUGIN_BATCH_COMPLETED` | Toast / success | Batch terminal; success severity only all auto/partial/manual safe, otherwise warning override | Đã hoàn tất quét: {ready} sẵn sàng · {partial} một phần · {manual} thủ công · {incompatible} không tương thích · {unverified} chưa xác minh · {failed} lỗi · {cancelled} đã hủy · {skipped} bỏ qua. | batchGet |
| `PLUGIN_BATCH_CANCELLED` | Toast / info | Batch cancelled terminal | Đã dừng quét hàng loạt; kết quả hoàn tất đã được giữ lại. | batchGet |
| `PLUGIN_PROFILE_OUTDATED` | Inline / warning | Fingerprint/environment/evidence invalidated | {name} cần được quét lại. | scan, detail |
| `PLUGIN_MISSING` | Inline / warning | Confirmed missing installation | Không tìm thấy {name} trên máy. | discover, detail |
| `PLUGIN_INCOMPATIBLE` | Inline / warning | Confirmed incompatible architecture/host/layout | {name} không tương thích: {reason}. | detail, log |
| `PLUGIN_TIMEOUT` | Inline / warning | Watchdog/deadline | {name} không phản hồi trong giới hạn kiểm tra. | log, scan |
| `PLUGIN_CRASHED` | Inline / error | Crash/safety fault | {name} gặp lỗi và đã được cách ly. | log, detail |
| `PLUGIN_LICENSE_REQUIRED` | Inline / warning | Explicit vendor license signal only | {name} yêu cầu kích hoạt bản quyền. | detail, scan |
| `PLUGIN_RESOURCE_PAUSED` | Banner / warning | Resource manager pause | Đã tạm dừng quét để bảo vệ hiệu năng hệ thống. | jobs |
| `PLUGIN_VALIDATOR_UNAVAILABLE` | Banner / warning | Missing/unverified pluginval runtime | Chưa thể xác minh tự động. Hiệu ứng tích hợp vẫn sử dụng được. | log |
| `PLUGIN_PROFILE_SAVE_FAILED` | Inline / error | Atomic commit failure | Không lưu được kiến thức {name}. Hồ sơ cũ được giữ nếu còn hợp lệ. | scan, log |
| `PLUGIN_PARAM_INVALID` | Inline / warning | Parameter guard rejects draft | Thông số không hợp lệ hoặc nằm ngoài phạm vi đã xác minh. | — |
| `PLUGIN_STATE_RESTORE_FAILED` | Inline / error | Restore failure; required prompt separately | Không thể khôi phục cấu hình {name}. | log |
| `PLUGIN_FALLBACK` | Toast / warning | Optional fallback actually rendered and QC passed | Đã dùng bộ xử lý thay thế cho {name}: {reason}. | log |
| `PLUGIN_REQUIRED_BLOCKED` | Modal / error | Render paused for explicit resolution | Không thể sử dụng plugin bắt buộc {name}. Chọn cách xử lý. | resolveRequired |
| `PLUGIN_EDITOR_UNAVAILABLE` | Inline / info | Editor unsupported/fails | Không mở được giao diện gốc. Có thể chỉnh thông số được công khai nếu hỗ trợ. | log |
| `PLUGIN_AUTO_DISABLED` | Toast / info | Settings auto off committed | Đã tắt tự động lựa chọn plugin; chuỗi đã lưu không thay đổi. | — |
| `PLUGIN_RECOVERY_PENDING` | Banner / warning | Startup reconcile interrupted jobs | Có tác vụ quét chưa hoàn tất. | jobs |
| `PLUGIN_REVISION_CONFLICT` | Inline / warning | CAS conflict | Dữ liệu đã thay đổi. Hãy tải lại trước khi tiếp tục. | list |
| `PLUGIN_RENDER_REJECTED` | Inline / warning | QC rejects candidate; no claim of fallback unless used | Kết quả plugin không đạt kiểm tra chất lượng; đã loại bỏ phương án này. | log |
| `PLUGIN_DISCOVERY_EMPTY` | Inline / info | Inventory empty after scan | Chưa tìm thấy plugin âm thanh. Bạn vẫn có thể dùng hiệu ứng tích hợp. | discover, addRoot |

Bản tiếng Anh và payload variables chuẩn ở `registries/plugin_notifications.json`. UI không đọc raw log để quyết định quyền sử dụng. Lỗi không xác định dùng reason localized “Chưa xác định nguyên nhân”, không đoán license.

## 19. Phụ lục C — Bộ kiểm thử chức năng và lỗi (kế hoạch nghiệm thu)

Mỗi test có input/steps/expected. Các test dưới đây chưa chạy trên plugin thật. Không dùng JSON/schema pass để thay thế test audio. Các fixture giả lập dùng plugin test có source, không dùng kết quả giả cho inventory thật. Test bổ sung regression V5 và corpus §15.

| ID | Kịch bản / dữ liệu đầu vào | Kết quả bắt buộc |
|---|---|---|
| P01 | Fresh app, chưa consent | Không load code plugin; DSP chạy; đồng ý/bỏ qua rõ |
| P02 | Quét 2 roots hệ thống/user, bundle nhiều class | Mỗi effect class đúng ID, không trùng |
| P03 | Cùng product VST3/AU; 2 versions ở 2 path | Nhóm UI nếu căn cứ; pins riêng, không chọn nhầm |
| P04 | Plugin AU registry/AUv3 hoặc Intel-only | Phát hiện khả dụng theo API; không claim auto nếu host/arch chưa test |
| P05 | Root mất quyền, sau đó có lại | Inaccessible, không missing giả, history giữ |
| P06 | Plugin bị xóa/thay version/restore old | Missing/stale; chặn auto; old render phát được; recheck đúng pin |
| P07 | Unchanged inventory 100 items, reopen | Không khởi tạo toàn bộ hoặc full test; UI responsive |
| P08 | Tên plugin trùng/đường dẫn symlink ngoài root | Không merge theo tên, reject unauthorized path |
| P09 | API param normalized logarithmic Hz và enum | Conversion đúng, readback, không tuyến tính hóa |
| P10 | Gain/Amount/Analog mơ hồ hoặc read-only meter | Unknown; không auto map/set |
| P11 | EQ nhiều band/mode đổi param availability | Band IDs riêng; dependency checked; invalidates generation |
| P12 | Unknown simple EQ không có knowledge pack | Chỉ promote khi mapping + acoustic + held-out đạt; nếu không manual |
| P13 | Suite module verified + module ẩn không thể bypass | Không auto toàn suite; manual |
| P14 | Pluginval executable missing/wrong arch/hash | Không tự cấp auto mới; core DSP hoạt động; banner |
| P15 | Pluginval exit 0 nhưng target class không xác nhận | Inconclusive, không promote |
| P16 | Pluginval fail/timeout/signal; log có text “PASS” | Không pass; kill worker group, diagnostics đúng |
| P17 | Pluginval pass, host integration fails | Không auto; compatibility/inconclusive đúng |
| P18 | Pluginval pass, EQ direction sai acoustic probe | Mapping unknown/conflict, no auto |
| P19 | Compressor tested mode/rate; thay ratio/attack pair | Domain đúng, chỉ cấp quyền context đã test |
| P20 | Limiter reports ceiling nhưng overshoots true peak | QC độc lập reject; không trust label |
| P21 | Reverb tail dài, latency changes, bypass | PDC aligns, rerender on change, tail user policy |
| P22 | Sidechain two inputs, unsupported routing | No hidden route; correct alignment or block |
| P23 | State blob save/restore wrong fingerprint, oversized | Reject, placeholder/diagnostic; state gốc được giữ |
| P24 | Crash/hang/nonfinite during render | Main survives fault injection, quarantine, discard invalid output |
| P25 | User locked required plugin crashes | Pause, prompt explicit resolution; no silent replacement |
| P26 | Optional plugin fails QC after full song | Rollback/native if permitted; actual result metadata |
| P27 | Auto toggle off while existing chain saved | No new auto plugin; manual chain/pins unchanged |
| P28 | Native and plugin same QC within tolerance | Native/light candidate chosen; no invented score |
| P29 | Preferred plugin inferior or exceeds resource | Preference cannot override QC/safety |
| P30 | Fast/Smart/Professional candidate limits | Native + 0/1/2 automatic plugins respectively; total V5 budget |
| P31 | Pitch/timing plugin without consent | No auto adjustment; manual consent guard per V5 |
| P32 | Batch 8 selected; duplicate request | Immutable denominator; same idempotency result, no double queue |
| P33 | Batch partial, manual, incompatible, failure, cancel, skip | Terminal counts sum total; ready count only auto; accurate summary |
| P34 | Pause batch during active long pluginval | Stop safe boundary or restart stage; no process suspend/ghost worker |
| P35 | User cancel queued, active, all; race terminal commit | Idempotent terminal states; prior completed profiles kept |
| P36 | App crash during staging/commit then reopen | Atomic old/new profile, reconcile queue, no fake success |
| P37 | Plugin version changes while scanning | CAS/fingerprint guard prevents publish; stale/skipped |
| P38 | Database full/permission failure while committing | Fail, old good retained unless invalid; no success toast |
| P39 | Memory pressure warning/critical; audio job arrives | Scan pause/scheduler no simultaneous heavy tasks; resume guards |
| P40 | User deletes knowledge for pinned plugin | Confirm, deactivate active pointer; immutable history/state retained |
| P41 | Observe one good render then unknown parameter | Observation does not promote mapping/domain |
| P42 | Invalid IPC payload, enum, normalized=1.2, missing CAS | Reject; no mutation; typed error |
| P43 | Same idempotency key different request | Conflict; no duplicate mutation |
| P44 | Out-of-order/duplicate/gap job events | Drop/refresh snapshot, no fake progress |
| P45 | V5 DB migrate v2, open existing native-only project | FK/integrity pass; no existing project rewrite; native regression |
| P46 | Migration interrupted / newer schema | Rollback or read-only; backup retained |
| P47 | 1024×700 / 1280×800 / 1440×900 / 1920×1080, VI/EN long names | Four columns header/body aligned; no overlap, scroll & sticky header |
| P48 | Detail open/close while row status changes | Popup compact, list unchanged, focus returns, no duplicate control |
| P49 | Batch progress 4/8, filter/search while running | Actual terminal count, stable denominator, 4 columns remain |
| P50 | Batch complete with 1 error | One summary toast + persistent row/history; no false all-success |
| P51 | Keyboard & VoiceOver, disabled/error | Labeled controls, focus, non-color status, throttled progress |
| P52 | Log with path/token/control characters or fake instructions | Redacted escaped output; no shell execution/network upload |
| P53 | Open native editor unsupported/changes locked value | Generic fallback, reject locked changes; no main process load |
| P54 | Export with pinned external plugin and encode QC | Correct sample length/rate, state and actual backend metadata, final QC |
| P55 | Restart with missing saved plugin/preset | Native project still open, missing placeholder, relink exact or explicit replace |
| P56 | M1 cold/warm, 20+ actual plugins and 12 representative projects | Report actual p50/p95 scan/CPU/RAM/render, QC and listening; gates §15 |

Test report per case: buildHash, OS/arch, fixture exact plugin pin/version, expected vs actual, status PASS/FAIL/BLOCKED/NOT_RUN, diagnostic refs and reviewer. Release blocker: any hard safety, data loss, incorrect auto eligibility or failed native-only regression. Not supported capability stays manual/blocked, not counted as verified success. 

## 20. Phụ lục D — Kiểm tra hợp nhất V5 → V6

Checklist trước khi merge: (1) dùng đúng schema V5 keys, patch effect/snapshot/planAction và decoder; (2) import registry command/event/action, tránh duplicate IDs; (3) merge notification catalog, resolve required fields; (4) migration SQLite chạy với DB backup; (5) update scheduler union; (6) add seven-tab Settings navigation và các view §11 theo approved compact layout; (7) update UI action manifest, state projection, localization; (8) run base validator + extension validator + all integration tests; (9) pin dependency/license; (10) benchmark/listening on Mac. Không phát hành bản UI V5 như đã hoàn tất trước khi SVG/interaction được thực hiện.

**Kết luận:** Các yêu cầu còn thiếu được quy định trong tài liệu ở cấp kiến trúc, thuật toán, lifecycle, dữ liệu, giao diện, thông báo và nghiệm thu. Gói hợp đồng bổ sung có thể dùng để tích hợp vào V5, không phải một master package V6 đã merge hay ứng dụng có chức năng quét thật.


---

# V6.1 — Hợp đồng thực thi và điều kiện cấp quyền (ưu tiên hơn V6.0)

**Phạm vi:** bản nâng cấp đặc tả, không phải engine đã xây dựng. Giữ 5 module, 3 chế độ, Native DSP, UI tối giản. Phần này là normative nếu có mâu thuẫn với các chương trước. Không dùng điểm tự chấm thay cho test.

## 1. Luồng và cấp quyền an toàn
- Discovery chỉ đọc inventory sau consent; scan khi user yêu cầu, một worker. Trạng thái UI lấy từ availability, quarantine, active job, stale, failure, support theo thứ tự registry. Hoàn tất scan có thể là auto, partial, manual, incompatible; fail/cancel/skip không được phát outcomeSupport mới. `auto` nghĩa ít nhất một capability đã được cấp quyền, tất cả capability mục tiêu được công bố trong hồ sơ đều verified; `partial` có ít nhất một capability verified và phần khác chưa verified. `manual` smoke đạt nhưng không có quyền auto. `incompatible` chỉ khi lỗi host có bằng chứng, không suy đoán license. Không hiển thị phần trăm hiểu biết. Batch progress = terminal/total; cancelled và skipped tính là đã xử lý, tổng kết phân loại riêng. Hủy thắng trước commit CAS; nếu commit đã thắng, trả terminal result, không đảo ngược.
- `parameter_aliases.json` lập chỉ mục 189 canonical IDs từ V5. Normalize Unicode NFKC, casefold, thay `_-/` bằng dấu cách, tách camel case, collapse whitespace. So khớp title + unit + group + mode. Alias chỉ là giả thuyết; nếu nhiều kết quả hoặc khác unit thì unknown. Không suy ra Q từ bandwidth, auto gain từ gain, peak từ true peak. API descriptors typed, raw ID + generation, descriptor thiếu => null. Plugin thương mại chưa đo thật không có verified factory profile. Knowledge pack rỗng là chủ ý; cập nhật local từ scan, không cần tạo adapter cho từng plugin. Tài liệu vendor chỉ thêm reported hypothesis có provenance. Không tải mạng tự động.
- Với `verified` mapping, phải có readback, miền an toàn V5 ∩ miền đã đo, thông tin nhóm, baseline có state blob/hash, tham số phụ thuộc theo condition eq/in/between (native normalized), isolation. Chỉ dùng native conversion khi API xác thực roundtrip; table plain strictly increasing, normalized strictly monotone (tăng hoặc giảm), không extrapolate, enum exact labels và distinct normalized. Identity chỉ khi plain normalized thật. Mọi mapping thiếu bằng chứng => reported/unknown. Không set readOnly/hidden/meter. Step count được kiểm tra khi prepare; roundtrip giới hạn 1e-4 normalized hoặc nửa bước nếu stricter recipe mới được version hóa.
- Release đầu có numerical recipe cho gain, parametric EQ (bell đơn), compressor (hard knee, peak detector, wet=100%, makeup neutral, không auto gain) và limiter (ceiling cố định mặc định V5, input gain đã xác minh). Những nhóm còn lại được phát hiện, lưu kiến thức reported, dùng thủ công nếu tương thích; Native DSP vẫn đầy đủ. Mở thêm automatic recipe sau khi có fixture âm thanh và nghiệm thu. Không ghi tất cả 32 nhóm đã auto. Đây là gate phát hành, không loại bỏ phạm vi sản phẩm.
- Mỗi profile khóa installation/fingerprint/environment/recipe/baseline; evidence phải cùng pin và context, đo bằng independent meter, đủ 2 lần lặp, không fail/inconclusive ở scope được cấp quyền. `semantic_validator.py` là reference gate cho dữ liệu; coordinator phải gọi tương đương trước commit, kiểm tra artifact hash thực tế, quyền sở hữu và provenance, không nhận evidence do UI cung cấp. Mọi candidate vector phải có `configurationEvidence` cùng configurationHash = digest(profileHash, capabilityId, context, toàn bộ canonical values kể cả fixed). Nếu chưa có, chạy bounded targeted probe trong ngân sách optimizer; không đủ thời gian → DSP. Không tự ghép hai giá trị đã test thành tổ hợp đã verified. Không tự suy diễn interval ngoài tested combinations. Fixed settings phải đúng default/auto range và được kiểm chứng cùng baseline. Native processor fallback không phụ thuộc pluginval.
- Environment gồm OS build, architecture, host build, JUCE revision, pluginval version/hash, ontology/recipe, external dependencies, process isolation; context gồm Fs, frame size, main/key/output channels, transport, tempo, mode conditions. Không đủ fingerprint dependency hoặc baseline => không auto. Tắt global auto chỉ ảnh hưởng plan mới; manual chain/locks và project snapshots không đổi. Khi policy required/locked gặp lỗi, dừng stage, cho lựa chọn rõ ràng; không silent fallback. Nếu plugin automation không sample-accurate đã xác minh, dùng block boundary và chỉ cấp cho block-based scope; không quảng cáo sample-accurate.

## 2. Công thức đo và recipe khởi tạo
Tất cả là đề xuất nghiệm thu; chưa có benchmark thật. Mọi tín hiệu chuẩn ghi seed, length, Fs, SHA256 PCM, pre-roll và window index. RMS = sqrt(mean(x²)); dB = 20log10(max(RMS,1e-12)); gain = dB(y)−dB(x) trên cùng window đã PDC. Sai số gain = abs(gain đo−gain target). Không normalize trước phép đo tác dụng. Held-out = tín hiệu khác tần số/mức và seed chưa dùng khi tạo mapping. Hard guard nonfinite/overflow/invalid length/timeout là fail; silence không làm mẫu tính gain. Output clip safety độc lập với metric, QC full song luôn dùng V5. Mỗi test báo metric ID, expected interval từ registry, actual numeric value+unit, repeat index và stimulus hash. Mỗi mapping kiểm min/mid/max (hoặc enum từng giá trị); kết quả roundtrip normalized absolute difference, không dùng readback làm bằng chứng âm học. Cấu hình combination probe kiểm tất cả metric được yêu cầu cho vector; hai repeat đủ điều kiện, không chỉ một lần. Khi không đủ signal length hoặc meter resolution, trả inconclusive.

| Metric | Công thức/quy tắc |
|---|---|
| gain_error_db | Đo gain sine 1kHz −30/−18 dBFS steady, trừ target gain; abs error. Với limiter đo dưới vùng giới hạn. |
| unintended_channel_delta_db | abs(gain L − gain R) với input đồng nhất stereo; mono = 0 chỉ khi layout mono xác nhận. |
| center_error_ratio | Dùng low-level sweep/FFT calibrated, tìm center peak hoặc trough của bell, abs(f_meas/f_target−1); bin resolution ≤1% center. |
| q_error_ratio | Đo bề rộng bell theo định nghĩa đã đối chiếu vendor (không giả định mọi EQ giống nhau); abs(Q_meas/Q_target−1); nếu định nghĩa không biết thì inconclusive. |
| outside_band_delta_db | Max abs(gain) tại các tần số control nằm ngoài dải tác động theo bell model đã xác nhận, trừ expected filter response; ≤0.5 dB. |
| threshold_error_db | Stepped sine, fit đường dưới/trên threshold, giao điểm x_dB; abs(x_dB−target threshold). Không có hai vùng linear/settled thì inconclusive. |
| ratio_slope_error | abs(slope fit vùng trên threshold−1/R). Ít nhất 3 điểm settled mỗi vùng; không extrapolate khỏi dải kích thích. |
| time_error_fraction | max(abs(t_attack_meas−target)/target, abs(t_release_meas−target)/target); định nghĩa rise/settle phải được vendor xác nhận hoặc phép đo tương ứng; nếu khác thì không cấp time mapping. |
| below_threshold_delta_db | max abs(gain below threshold) khi makeup/auto gain tắt; kiểm cả held-out. |
| ceiling_overshoot_db | max(0, independent true peak dBTP−ceiling target) với sine và transient đủ biên; dùng meter V5, không tin label. |
| nonfinite_count | Số sample NaN/Inf trên toàn output + tail. |
| latency_error_samples | abs(impulse alignment delay−reported latency), kiểm cả bypass, parallel branch, dry/wet. Không dùng impulse để đo hệ time-varying nếu response không xác định. |
| pluginval_exit | exit code 0 đúng phiên bản + log kết thúc thành công + đúng class/format; kill/timeout/parse ambiguous = inconclusive, không pass. |
| host_smoke/state_roundtrip/isolation/heldout | 1 chỉ khi tất cả subchecks trong §3–5 đạt; 0 nếu fail; không đo = inconclusive. Không dùng trị số 1 mặc định. |

Recipe mặc định 2 repeat; sample rate/layout/block/transport/tempo phải đúng context. Gain recipe chỉ gain.db; EQ chỉ bell; compressor chỉ mode đã xác minh; limiter chỉ ceiling default V5 (không ép −1 dBTP nếu V5 default khác), final QC target user vẫn ưu tiên. Không dùng các recipe trên như universal test cho multiband/dynamic EQ/opaque suite. Đối với 28 nhóm chưa auto-enabled, ma trận §5.4 là thiết kế mở rộng; trước cấp auto phải thêm metric định lượng, safe domain, test vectors và semantic checks versioned. Không mất chức năng Native DSP. Plugin có bất kỳ module ẩn không kiểm soát được chỉ manual.

## 3. Worker protocol & buffers
`contracts/plugin_worker_request.schema.json` và response schema là hợp đồng nội bộ, không công khai cho UI. IPC cục bộ authenticated bằng random launch token qua inherited pipe, length-prefixed UTF-8 JSON 32-bit little endian (max 1 MiB control message); reject frame length invalid, unknown op, duplicate request, wrong generation. Không shell interpolation. Worker chỉ nhận opaque token đã resolve, không đường dẫn do plugin cung cấp; mọi message thuộc instanceId/generation. `hello` phiên bản không khớp => đóng worker. Coordinator giữ process ID/group, watchdog monotonic; timeout → terminate rồi kill cả process group, reap, free buffer; không giả định process isolation là security sandbox. Native editor ở worker window, message thread; UI state CAS. Plugin không cần microphone/audio-device trong validation.

Instance states theo `plugin_instance_states.json`: new→loaded→prepared↔processing→released; error từ mọi nonterminal → failed → released; editor là orthogonal, không process khi editor giữ quyền sửa. `load` verify pin/arch và class; `prepare` negotiate bus, set sample rate/max frames, prepareToPlay; `setState` sau prepare (adapter có thể preroll zeros nếu plugin cần, test readback sau warmup); đọc lại native param IDs và state hash, kiểm baseline; `setParams` atomic logical batch tại safe boundary, không set từng phần trong render; readback + generation; fail partial write => discard instance, restart from state. `reset` clears processing history (không phải preset reset), `release` close editor, releaseResources, destroy, no use after release; shutdown worker. `process` only prepared, one block outstanding per instance. Release idempotent ở coordinator, không gửi vào instance đã chết.

Audio shared-memory segment duy nhất/instance cho block: planar IEEE754 float32 LE, contiguous `[main channels][key channels][output channels]`, mỗi channel stride maxFrames (max 4096), bytes = 4×maxFrames×(main+key+out); max 98,304 bytes. Offset c = 4×maxFrames×c. Coordinator cấp segment token riêng, zero cả segment trước dùng, ghi input và key, output zero; memory barrier trước dispatch; worker chỉ ghi output, đọc input bất biến; return seq+frames+generation và finite count; coordinator verify response, đọc output, giải phóng quyền sở hữu; không tái sử dụng segment khi worker chưa ack/đã chết chưa reap. `frames` ∈ [1,maxFrames]; validate size chính xác, channel layout theo prepare, monotonic seq/startFrame (seek/reset tạo generation mới). Final short block test riêng; plugin không support short block thì padding zeros và trim theo verified policy, nếu không thì reject. Không shared-memory control pointer hoặc raw path. Use POSIX shm/mmap or local equivalent, OS permissions 0600, unlink on release/crash, verify sizes; reference transport tests trên macOS trước release. Không real-time guarantee.

Generation: mọi thay đổi state/params/bus/latency/parameter-list/native editor invalidates generation; render snapshot immutable, editor changes staged -> CAS on project revision; khi conflict không ghi đè, UI refresh hoặc user apply. Event generation mismatch => stop & rebuild affected graph. Delay compensation: compute longest path in DAG with actual latency, compensate each merge, sidechain sync, dry/wet delay dry by plugin latency, bypass keeps graph latency for same snapshot; if latency changes during render stop/rebuild (no live discontinuity). Tail flush zeros until verified tail policy or bounded max, never append unlimited feedback; V5 export length rules. Unknown tail/latency => manual with explicit constraint or fail. Render recovery checkpoint before affected target; opaque state history cannot be restored bit-perfect without explicit test, so restart target from time 0 with preroll; never splice corrupted output. Rate/layout not verified => native fallback; no implicit resample or mono conversion. User locked => pause resolution. Sample accurate automation is opt-in after host adapter tests; block-based uses deterministic schedule at block boundary, no assumption VST3 normalized API alone guarantees it.

## 4. Registry/transaction and observations
Profile v2 schema stores native descriptors, environment object/hash, context and baseline; immutable evidence and profile. Hash reference uses sorted UTF-8 keys, compact JSON and finite values; before cross-language use freeze golden fixtures covering floating values, Unicode, signed zero, canonical numeric normalization. Never rewrite V5 hash. Coordinator canonical serializer shared by all v2 writers; if not matching fixture no publish. Exact configuration hash includes profileHash, capability ID, context and values. `configurationEvidence` is persisted keyed by profile/config/metric/repeat; UI cannot write. Verify raw state artifacts via V5 artifact store before commit. SQLite guards pin mismatch; semantic validator additionally checks data beyond JSON Schema. Installation indexed support/document and active pointer are updated within same transaction; active pointer removed when fingerprint/availability/quarantine changes; derive eligibility from live pointer and pins, never trust denormalized support alone. Backup and migrate once from v1→2, no fake project for scan. Jobs `running` reconciled to paused after process restart; cancel_requested reconciled to cancelled after worker reaped. Event seq monotonic; duplicate drop; gap refresh; `plugin.notification` typed per code and variables; V5 notification store adapter maps eventId, text key and context to generic notification DTO without emitting duplicate toast. Batch suppress per-plugin success toasts; errors inline and persist; one final toast.

Observation context: task, role, sourceHash, metricVersion, processing context, profileId/capabilityId, measured wallMs/peakBytes and QC outcome. Aggregate only same recipe/context/role/task and distinct source hashes, do not count repeated candidate on same clip as independent. Median cost of passed candidates can break ties, failures reduce eligibility until rescan; userPreference personal tie-breaker only. No promotion of reported→verified from observation, no implicit global parameter learning. Keep consent, version, local delete/reset per profile (never delete pinned artifacts). Only use QC on actual project after loudness match; metrics no subjective guarantee.

## 5. Release gate and test requirements
Pin stable JUCE revision and pluginval binary/sha256 after testing ARM64 on target macOS. Adapter probes pinned `--help` once (no latest runtime), CLI argv typed, test exact class and format; if executable cannot select the class accurately, result inconclusive and no auto. Stable candidate pluginval 1.0.4 (not a certified dependency); development CLI differs; do not assume new JSON flags in old binary. GPLv3 and JUCE distribution terms reviewed before packaging. Third-party activation unknown if cannot verify; don't auto-click auth or bypass. All resource budgets (1 worker, 8 GB total target etc.) proposed; measure process RSS, memory pressure, disk, thermal, completion latency on actual M1; pause before pressure, fail safely. Candidate budget 1/2 plus native per task; no unbounded optimizer. No fabricated benchmark.

Acceptance extends P01–P56: P57 outcome pass with null actual rejected; P58 inverted expected/domain rejected; P59 empty/nonmonotone table rejected; P60 succeeded without classification rejected; P61 profile pin mismatch rejected; P62 missing required mapping/hidden writable rejected; P63 unsupported recipe cannot auto; P64 exact vector without evidence rejected; P65 invalid notification variable rejected; P66 worker wrong size/sequence/generation rejected; P67 unsupported context rejects auto; P68 snapshot v1 unchanged and v2 external pin required; P69 failed/cancelled scan cannot publish new profile; P70 batch counts after skips/cancels; P71 settings tab navigation and stable 4-column layout at 1024/1280/1440/1920; P72 native-only regression; P73 golden canonical hash cross-language; P74 opaque plugin editor race and latency change; P75 pluginval missing/ambiguous class fallback; P76 license/architecture gate; P77 crash/restart queue and cleanup; P78 listening A/B and M1 budget. Static reference tests exercise data guards only; P66/P69–P78 require actual coordinator/worker/UI or hardware. Do not report them as executed.
