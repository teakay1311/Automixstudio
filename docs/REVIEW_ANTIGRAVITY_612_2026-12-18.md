# Kiểm tra lại bản sửa Antigravity 6.1.2 — 18/12/2026

**Kết luận: chưa đạt nghiệm thu toàn bộ.** Có triển khai thay đổi cho 35 nhóm của đợt này, nhưng xác nhận được **4 lỗi: 2 cao, 2 trung bình**. Các nhóm H5, M10, M11 và M15 còn vấn đề. M7 còn giới hạn kiểm chứng quyền truy cập thực tế của macOS.

Lượt này chỉ review và tạo bằng chứng, **không sửa mã ứng dụng**. Cả 64 tệp mã/contract/build script trong phạm vi OCR cho phép giữ nguyên hash so với bản chụp workspace trước review: [kiểm tra toàn vẹn](evidence/antigravity-612-review-round2/source-integrity.json).

## 1. Lỗi cần sửa

### F1 · Cao — Có automation thì chỉnh cao độ không còn tác dụng

- **Vị trí:** [dsp.py:917](../AudioEngine/dsp.py#L917), liên quan `_process_blocks` và `correction_map`.
- **Tái hiện:** âm 2 giây, 48 kHz, nốt A lệch +35 cent; cấp quyền pitch; strength=100, maxShift=100, key=A, scale=major. So sánh không có automation với một lane strength cố định 100, smoothing 50 ms.
- **Mong đợi:** cùng giá trị điều khiển phải tiếp tục chỉnh về gần 220 Hz.
- **Thực tế:** bản tĩnh đạt **219,998 Hz**; bản có automation vẫn **224,507 Hz**, bằng đầu vào. Sai khác PCM với đầu vào chỉ **7,45×10⁻⁹**.
- **Nguyên nhân:** graph gửi pitch theo block 1.024 frame cộng overlap, khoảng 22,7 ms. Bộ YIN mới cần cửa sổ 60 ms và ít nhất 8 hop có cao độ; mọi block đều trả pitch map bằng 0.
- **Ảnh hưởng:** xử lý/preview dùng chuỗi hiệu ứng lưu sẵn có lane pitch; có thể báo xử lý thành công dù không sửa cao độ.
- **Hướng sửa:** phân tích cao độ trên ngữ cảnh liên tục đủ dài, áp dụng envelope automation mà không khởi tạo lại detector trên từng block. Giữ nguyên quyền xử lý, vùng chọn và snapshot.
- **Bằng chứng:** [số đo](evidence/antigravity-612-review-round2/dsp-repro.json), [probe độc lập](evidence/antigravity-612-review-round2/probe_dsp.py). Thuộc M10.

### F2 · Cao — Automation làm sai tọa độ vùng noise/breath

- **Vị trí:** [dsp.py:745](../AudioEngine/dsp.py#L745), [nhánh breath:880](../AudioEngine/dsp.py#L880), [graph:278](../AudioEngine/graph.py#L278).
- **Tái hiện noise:** tín hiệu 2 giây, 48 kHz; profile=selection, vùng frame 24.000–48.000, strength=80. Chỉ thêm lane strength cố định 80.
- **Thực tế:** bản tĩnh chạy được; bản automation ném **`effect.regionSelectionRequired`**, dù vùng đã hợp lệ.
- **Tái hiện breath:** cùng vùng, amount=100, range=12 dB, tín hiệu nhiễu cao tần nhẹ. Bản tĩnh thay đổi PCM tối đa **0,094506** trong vùng; bản automation chỉ **7,45×10⁻⁹**, tức không xử lý. PCM trước vùng của bản tĩnh giữ nguyên.
- **Nguyên nhân:** tọa độ frame toàn dự án được áp vào PCM của từng block nhỏ mà không đổi gốc tọa độ. Noise mất vùng học profile; breath nhìn vùng nằm ngoài block.
- **Ảnh hưởng:** noise có thể làm hỏng cả job render/preview; breath bỏ qua vùng cần xử lý. Không phải bằng chứng mất liên kết trong database.
- **Hướng sửa:** học profile từ đầy đủ vùng noise trước khi chia block; truyền gốc frame khi xử lý và giữ trạng thái envelope breath liên tục, đồng thời bảo toàn PCM ngoài vùng.
- **Bằng chứng:** [kết quả noise/breath](evidence/antigravity-612-review-round2/dsp-repro.json). Thuộc M10/M11.

### F3 · Trung bình — Không lưu được điểm automation hợp lệ sau vị trí offset

- **Vị trí:** [CustomDialogsPartB.swift:165](../AudioStudioUI/Sources/StudioScreens/Dialogs/CustomDialogsPartB.swift#L165).
- **Tái hiện:** track dài 10 giây, đặt bắt đầu ở giây 20; timeline kết thúc ở giây 30. Nhập điểm tại giây 25, gain −3 dB.
- **Thực tế:** dialog lấy giới hạn `max(durationSec)=10`, từ chối điểm trước khi gửi backend. Parser thật trả `nil` với giới hạn 10, nhưng nhận đúng frame **1.200.000** với giới hạn 30.
- **Nguyên nhân:** kiểm tra mới không cộng `offsetFrames / projectSampleRate`, khác đồng hồ mà timeline đang sử dụng.
- **Ảnh hưởng:** không thể thêm/sửa điểm trong phần cuối hợp lệ của dự án có track lệch thời gian. Điểm cũ trong DB không bị xóa bởi thao tác bị từ chối này.
- **Hướng sửa:** dùng thống nhất thời điểm kết thúc dự án bằng offset cộng duration; giữ kiểm tra số hữu hạn, gain và input lỗi hiện có.
- **Bằng chứng:** [kết quả](evidence/antigravity-612-review-round2/automation-repro.json), [probe Swift gọi module sản phẩm thật](evidence/antigravity-612-review-round2/probe_automation.swift). Đây là kiểm chứng parser và đường gọi; không giả nhận đã click dialog bằng GUI. Thuộc M15, liên quan đồng hồ timeline H7.

### F4 · Trung bình — Downmix nhiều kênh đổi âm lượng/vị trí theo định dạng file

- **Vị trí:** [io_engine.py:132](../AudioEngine/io_engine.py#L132).
- **Tái hiện:** tạo cùng PCM lossless 6 kênh, chỉ kênh 1 có sine 440 Hz; lưu WAV và remux thành MKA. Decode với `allow_multichannel_downmix=True`; chạy cả mã HEAD trước sửa và workspace hiện tại.
- **Trước sửa:** hai định dạng cho cùng dual mono, RMS L/R đều **0,011785**.
- **Sau sửa:** WAV giữ kết quả cũ; MKA thành **L=0,070711, R=0**. Sai khác PCM giữa hai container là **0,083333**.
- **Nguyên nhân:** `ffmpeg -ac 2` đã trộn theo speaker layout, khiến nhánh lấy trung bình các kênh dùng chung phía sau không còn chạy.
- **Ảnh hưởng:** cùng nguồn âm thanh có thể đổi độ to và vị trí stereo khi đi qua decoder khác, ảnh hưởng phân tích/mix tiếp theo. Đây là hồi quy có so sánh trước/sau, không phải đề xuất đổi cách downmix.
- **Hướng sửa:** giữ một quy tắc downmix tường minh thống nhất giữa hai backend; bảo toàn các giới hạn thời lượng, chọn stream và tài nguyên mới thêm.
- **Bằng chứng:** [kết quả trước/sau](evidence/antigravity-612-review-round2/downmix-repro.json), [probe](evidence/antigravity-612-review-round2/probe_downmix.py), [mã HEAD dùng đối chứng](evidence/antigravity-612-review-round2/io_before.py). Thuộc H5.

## 2. Kiểm chứng trong lượt review này

| Kiểm tra | Kết quả |
|---|---|
| Swift toàn bộ, dữ liệu QA riêng | **373 đạt:** 326 XCTest + 47 Swift Testing; không thất bại. Có snapshot/render, A/B, role FIFO, routing draft, queue/export, plugin/model/storage và dữ liệu lịch sử. [Log](evidence/antigravity-612-review-round2/swift-native.log) |
| Build Swift hiện tại | **Đạt**, exit 0. [Log](evidence/antigravity-612-review-round2/swift-build.log) |
| Python toàn bộ trong virtualenv dự án | **1.168 đạt; 4 bị sandbox chặn POSIX shared memory; 23 skip** vì chưa cung cấp đường dẫn QA plugin. [Log](evidence/antigravity-612-review-round2/python-venv.log) |
| Chạy lại đúng 4 ca shared memory ngoài sandbox | **4/4 đạt**, gồm probe/schema, passthrough guard, sidechain và plugin native thực tế. Tổng ca Python phân biệt đã đạt: **1.172**, còn 23 chưa chạy. [Log](evidence/antigravity-612-review-round2/python-shm-rerun.log) |
| Probe độc lập bổ sung | Xác nhận F1–F4, gồm hai biểu hiện noise và breath của F2. Các probe không thuộc bộ test ứng dụng có sẵn. |
| Toàn vẹn mã ứng dụng | 64/64 tệp giữ nguyên hash. Chỉ thêm tài liệu và bằng chứng review. |

Các lượt đầu dùng Python hệ thống thiếu `soundfile`, hoặc Swift trong sandbox không khởi tạo được CoreAudio. Đây là lỗi môi trường chạy kiểm thử; đã đổi sang virtualenv và chạy Swift với quyền hệ thống, không sửa code để né lỗi. Nhật ký các lượt thất bại được giữ trong thư mục bằng chứng.

Các test hiện có đạt **không phủ định** lỗi mới: chúng chưa bắt được tổ hợp automation + detector/region, thời gian có offset và downmix khác backend. Không dùng số 1.195 đạt của lượt triển khai trước làm kết quả mới. [23 ca chưa chạy](evidence/antigravity-612-review-round2/native-availability.log).

## 3. Đối chiếu 35 nhóm trong phạm vi đã duyệt

“Chưa thấy lỗi mới” chỉ áp dụng phần mã và ca kiểm chứng đã rà, không khẳng định mọi thiết bị/plugin đều được thử. Những số liệu của lượt triển khai trước được phân biệt với lượt chạy mới ở trên.

| Mã | Phần cần đối chiếu | Kết luận review |
|---|---|---|
| H1 | Khởi tạo/recovery scheduler, lock và retry | Chưa thấy lỗi mới; kiểm thử scheduler đạt. |
| H2 | Meter dùng thời gian đơn điệu, frame tap thực | Chưa thấy lỗi mới; meter/playback đạt. |
| H3 | Cập nhật inventory/fingerprint/missing | Chưa thấy lỗi mới; persistence, phân trang và root context đạt. |
| H4 | Relink giữ pin, state, locks và chain | Chưa thấy lỗi mới; relink/CAS/rollback đạt. |
| H5 | Decode giới hạn, stream và metadata | **Chưa đạt: F4 làm thay đổi downmix.** |
| H6 | Undo/Redo tên và sidebar/header | Chưa thấy lỗi mới; ca rename/Undo/Redo đạt. |
| H7 | Context editor, timeline và selection | Chưa thấy lỗi mới trong thay đổi timeline; F3 là validation dialog chưa dùng cùng đồng hồ. |
| M1 | Cursor tổng hợp, tương thích schema/IPC | Chưa thấy lỗi mới; pagination/cursor đạt. |
| M2 | LRU và bảo vệ source/pin khi dọn cache | Chưa thấy lỗi mới; cache/recovery đạt. |
| M3 | Move storage, ownership journal và recovery | Chưa thấy lỗi mới; collision/CAS/recovery đạt. |
| M4 | pluginval ngoài actor, timeout/cancel | Chưa thấy lỗi mới; execution/cancellation đạt. |
| M5 | Model verify, lỗi tạm và CAS | Chưa thấy lỗi mới; malformed/transient/context đạt. |
| M6 | Một chủ xử lý các lệnh queue | Chưa thấy lỗi mới; queue/auto-export đạt. |
| M7 | Vòng đời security scope và bookmark stale | Mã đã bổ sung; **chưa đủ bằng chứng Powerbox/sandbox stale thực tế** để xác nhận toàn bộ. |
| M8 | Allowlist sample rate trước I/O | Chưa thấy lỗi mới; Python liên quan đạt. |
| M9 | Buffer rỗng trong DSP | Chưa thấy lỗi mới; Python liên quan đạt. |
| M10 | Các tham số DSP, nguồn, region, formant/vibrato | **Chưa đạt: F1/F2.** Backend/provenance và liên kết nguồn đã có; không thể kết luận mọi tham số hoạt động đầy đủ khi automation. |
| M11 | Breath mượt và giữ ranh giới | **Chưa đạt đầy đủ: F2 làm bỏ xử lý vùng khi có automation.** |
| M12 | Writer output nguyên tử và bảo vệ nguồn | Chưa thấy lỗi mới; publication/failure injection đạt. |
| M13 | Checkbox A/B và Limiter Safety | Chưa thấy lỗi mới; bindings và A/B regression đạt. |
| M14 | EQ nhiều dải, ID và bandEnabled | Chưa thấy lỗi mới; UI boundary/render/persistence đạt. |
| M15 | Chặn tên/input automation lỗi | **Chưa đạt: F3 từ chối cả thời điểm hợp lệ.** |
| M16 | Modal dismissal và Space | Chưa thấy lỗi mới; guard/FIFO đạt, đã rà event monitor. |
| M17 | Phân trang UI, menu model, license, progress | Chưa thấy lỗi mới trong phần mã/projection đã rà và bộ Swift đạt. |
| M18 | RAII và index native | Chưa thấy lỗi mới qua mã; 23 ca QA native chuyên biệt chưa chạy lại trong lượt này. |
| M19 | Schema metadata/load và tên dự phòng | Chưa thấy lỗi mới qua mã và probe/schema chạy lại; QA plugin tên rỗng chưa chạy lại trong lượt này. |
| L1 | Worker chịu OSError setpgid | Chưa thấy lỗi mới; worker tests đạt. |
| L2 | Nonfinite JSON và cleanup process group | Chưa thấy lỗi mới; protocol/worker tests đạt. |
| L3 | Graph/preview rỗng | Chưa thấy lỗi mới; Python liên quan đạt. |
| L4 | Role guitar chuẩn | Chưa thấy lỗi mới; registry/decision đạt. |
| L5 | Model symlink root | Chưa thấy lỗi mới; integrity tests đạt. |
| L6 | Kiểu/base64 setState | Chưa thấy lỗi mới qua mã; các ca QA native sai payload chưa chạy lại trong lượt này. |
| L7 | Sắp xếp plugin theo vị trí chain thật | Chưa thấy lỗi mới qua mã và regression liên quan. |
| L8 | Menu thêm plugin đúng track đích | Chưa thấy lỗi mới qua đường gọi và UI tests. |
| L9 | Chuỗi hiển thị/ngôn ngữ | Các ca localization hiện có đạt; không nhận đây là audit dịch thuật toàn ứng dụng. |

Các chỉnh sửa liên kết dữ liệu đáng giữ: relink không xóa state/locks, preset ánh xạ nguồn bằng ID, chặn xóa track đang làm nguồn DSP, queue giữ snapshot/input đã đóng băng và bảo vệ source/pin trong cache/storage. Chưa thấy lỗi liên kết dữ liệu mới trong các ca đã chạy; bốn lỗi trên là lỗi hành vi xử lý/validation.

## 4. Thay đổi hành vi có chủ đích, không tính là lỗi

1. **Job cũ chưa hoàn tất được giữ lại:** Resume/Retry hiện có chạy lại bằng DSP hiện tại; không dùng dữ liệu trung gian cũ. Các ca legacy/frozen inputs đạt. [RenderJobs.swift](../AudioStudioUI/Sources/StudioBackend/Storage/RenderJobs.swift).
2. **DSP mới trở thành dependency của xử lý:** enqueue/preview/render cần backend pin hợp lệ, kể cả dự án không dùng pitch. Thiếu hoặc sai hash thì từ chối thay vì tiếp tục. [RuntimeLocator.swift:35](../AudioStudioUI/Sources/StudioBackend/Core/RuntimeLocator.swift#L35), [snapshot_renderer.py:125](../AudioEngine/snapshot_renderer.py#L125).
3. **Nguồn DSP thiếu/mơ hồ/cycle bị từ chối:** không tự chuyển sang track khác; việc xóa track đang được hiệu ứng khác dùng làm nguồn cũng bị chặn. Đây là bảo vệ liên kết dữ liệu. [RoutingGraph.swift:50](../AudioStudioUI/Sources/StudioBackend/Core/RoutingGraph.swift#L50), [AssetMutations.swift:44](../AudioStudioUI/Sources/StudioBackend/Storage/AssetMutations.swift#L44).

## 5. Phạm vi và coverage

Review dùng **[Open Code Review — delegation](</Users/teakay/.codex/plugins/cache/open-code-review/open-code-review-codex/1.0.0/skills/open-code-review-delegate/SKILL.md>)**, chọn workspace so với HEAD `df350f6455a731b41e4f4770eb135464eef04b0e`; không chạy OCR native provider review.

- `total_files=147`; `reviewed_files=65`; `skipped_files=82`; `coverage_rate=44,2177%` tính trên toàn bộ preview.
- Trong **76 tệp OCR cho phép**, đã rà **65**, bỏ qua có lý do **11** artifact/metadata/giấy phép; tỷ lệ **85,5263%**. Bao gồm **64/64 tệp mã/contract/build script sản phẩm** và 1 script probe gói QA.
- **71 tệp còn lại do OCR loại**, gồm test/docs/build configuration theo rule mặc định; không tính là đã review mã. Test có thể được chạy để lấy bằng chứng nhưng không được tính thành source coverage.
- Mỗi cặp `(path,status)` đều có kết luận/lý do: [coverage đầy đủ](evidence/antigravity-612-review-round2/coverage.json), [preview](evidence/antigravity-612-review-round2/preview.json), [rules](evidence/antigravity-612-review-round2/rules.json).

Chưa audit mọi plugin bên thứ ba, chưa thử đủ Powerbox/sandbox stale, và không mở rộng sang các tính năng ngoài thay đổi đợt này. Không commit, merge hay phát hành trong lượt review.

[Findings có cấu trúc](evidence/antigravity-612-review-round2/findings.json) · [Tổng hợp kiểm chứng](evidence/antigravity-612-review-round2/summary.json).
