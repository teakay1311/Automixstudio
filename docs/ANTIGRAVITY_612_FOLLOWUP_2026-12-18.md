# Bản sửa Antigravity 6.1.2 — 18/12/2026

Đã triển khai **35 nhóm vấn đề: H1–H7, M1–M19, L1–L9** trên nhánh `codex/antigravity-612-followup`, dựa trên `df350f6455a731b41e4f4770eb135464eef04b0e`. Báo cáo Antigravity ghi tổng 36 ở phần đầu nhưng danh sách thực tế có 35 nhóm cần sửa. Mười nhận xét được phân loại không cần sửa giữ nguyên phạm vi.

Thay đổi hiện nằm trong workspace, chưa commit hoặc phát hành. Bản QA là bản Debug riêng, ký ad hoc; không thay thế ứng dụng đang cài.

## Các quyết định đã áp dụng

1. Hoàn thiện các tham số thuộc M10: nguồn detector/phase, vùng noise/breath, formant và vibrato. Giữ nguyên cơ chế bảo vệ EQ/limiter và nguyên tắc không tự nâng plugin lên auto chỉ nhờ tên tham số.
2. Job cũ chưa hoàn tất không tự chạy sau khi khởi động. Resume/Retry hiện có chạy lại từ đầu bằng DSP mới, giữ snapshot và nguồn đã đóng băng; không dùng dữ liệu xử lý trung gian cũ. Output của job đã hoàn tất được giữ nguyên.
3. Các nguồn DSP dùng ID thật. Không tự đoán track bằng tên, không tự đổi nguồn khi dữ liệu mất. Preset nội bộ dùng quy tắc ánh xạ đích hiện có; từ chối trường hợp thiếu hoặc mơ hồ và rollback toàn bộ.
4. Kiểm tra hồi quy tập trung; ba luồng nghiệm thu chính gồm xử lý/xuất, hàng đợi và gói QA độc lập. Không triển khai chức năng sản phẩm ngoài danh sách được duyệt.

## Kết quả kiểm chứng

| Kiểm tra | Kết quả và bằng chứng |
| --- | --- |
| Python toàn bộ, có QA plugin native | **1.195/1.195 đạt, không skip** — [log](evidence/antigravity-612-followup/python-acceptance.log) |
| Swift toàn bộ | **373 ca đạt**: 326 XCTest + 47 Swift Testing; bao gồm render 150 artboard — [log](evidence/antigravity-612-followup/swift-acceptance.log) |
| Sau tối ưu cấp phát mono trong DSP | **56/56 ca liên quan đạt** — [log](evidence/antigravity-612-followup/python-dsp-postcheck.log). Không tạo thêm bản sao Float64 của toàn bộ PCM stereo. |
| Cursor dài qua IPC thật | Phân trang đủ **208 installation**, không trùng/mất bản ghi; cursor dài hơn 128 ký tự được chấp nhận ở trang kế tiếp — [log](evidence/antigravity-612-followup/swift-long-cursor.log). Đã đồng bộ registry, request, response và domain schema ở cả hai tầng. |
| Native worker và chất lượng DSP | **26/26 đạt**: 23 ca native + 3 ca âm thanh theo sample rate — [log](evidence/antigravity-612-followup/native-dsp-final.log) |
| Native identity | **11 kiểm tra + negative control exit=73 đạt** — [log](evidence/antigravity-612-followup/native-identity.log) |
| Schema/bundle | **26 kiểm tra bundle + 12 merge đạt** — [bundle](evidence/antigravity-612-followup/validate_bundle.py.log), [merge](evidence/antigravity-612-followup/validate_plugin_merge.py.log) |
| Giao diện EQ thật | Cửa sổ AppKit hiển thị **Band 5**, nhận dạng chữ kiểm chứng tự động; đọc lại trạng thái dải tắt không biến thành bật — [log](evidence/antigravity-612-followup/swift-live-render.log), [ảnh](evidence/antigravity-612-followup/eq-live-en.png) |
| Gói QA | 216 file runtime khớp mã nguồn; Python/native hello, DSP mới, A/B `reason=range`, hash nguồn và mix đạt khi PATH không chứa Homebrew — [kết quả](evidence/antigravity-612-followup/package-probe.json), [manifest](evidence/antigravity-612-followup/package-manifest.json) |
| Khởi động QA | Database riêng: `integrity_check=ok`, không lỗi khóa ngoại — [kết quả](evidence/antigravity-612-followup/package-startup.json). Gói đã qua `codesign --verify --deep --strict`. |

Lượt Swift dùng lại thư mục QA cũ từng gặp trùng dữ liệu fixture FIFO. Lượt toàn bộ cuối dùng thư mục mới và đạt. Các lỗi kỳ vọng cũ/fixture Queue, bố trí tab EQ và schema cursor được kiểm tra lại sau khi sửa. Nhật ký trung gian được giữ để truy vết, không dùng thay kết quả cuối.

## Đối chiếu đủ 35 nhóm

Bảng dưới phân biệt bằng chứng chạy được với phần kiểm chứng bằng mã nguồn; “đã sửa” không đồng nghĩa đã thử trên mọi thiết bị hoặc mọi plugin bên thứ ba.

| Mã | Điều chỉnh đã thực hiện | Bằng chứng chính |
| --- | --- | --- |
| H1 | Đồng sở hữu một task khởi tạo scheduler; mọi lỗi recovery đóng FD/lock, cho phép retry; shutdown luôn nhả tài nguyên. | `Followup612Tests`: cố ý làm recovery lỗi, retry, hai owner và shutdown. |
| H2 | Dùng đồng hồ đơn điệu và số frame thực tế của meter tap; bỏ mẫu đầu, bỏ tính underrun khi offline. | `MeterTapBoundaryTests`: callback thật, PCM không đổi; không còn suy khoảng tap từ buffer cấu hình. |
| H3 | Upsert inventory khi fingerprint/path/availability đổi; vô hiệu profile qua trigger hiện có; giữ policy/quarantine. Chỉ đánh dấu missing trong root đã liệt kê thành công. | `PluginScanPersistenceTests`: fingerprint đổi, lặp không tăng revision, root không đọc được, bundle biến mất, rollback. |
| H4 | Relink chỉ nhận đúng plugin/format/fingerprint và profile tương ứng; giữ state, tham số, required/locked, mode và thứ tự chain; CAS và transaction. | `FollowupRelinkTests`: khớp, sai pin, stale revision, toàn bộ dữ liệu sau rollback và khóa ngoại. |
| H5 | Parse duration N/A, dùng format duration, không dùng số packet làm frame; FFmpeg chọn audio stream đầu, bỏ video, giới hạn thời gian; đọc PCM có giới hạn và kiểm tra thời lượng thực tế. | `test_followup_612.py`: MKV hai audio stream thật chọn 440 Hz, metadata giấu thời lượng vẫn bị chặn; nguồn giữ hash. |
| H6 | Undo/Redo rename tải lại danh sách dự án và tên từ DB, có guard ngữ cảnh sau await. | `SaveCompletionTests.testUndoRedoRenameRefreshesSidebarHeaderAndSelectedNameFromDatabase`. |
| H7 | Identity editor theo dự án/đích/effect/route; hydrate theo context. Timeline lấy selection từ state, overlay theo khoảng thực và zoom waveform theo offset/thời gian. | `FollowupUIBoundaryTests`, các test hydration/region và 150 artboard; `TimelineProjection` kiểm tra offset, zoom, clipping. |
| M1 | Cursor gồm plugin ID + installation ID; có phiên bản, giới hạn độ dài đúng ở mọi schema, đọc được cursor cũ. | Test 208 installation và cursor dài qua router thật, `Followup612Tests` kiểm tra token lỗi/Unicode. |
| M2 | LRU lấy lần truy cập mới nhất của artifact dùng chung; auto eviction dùng cùng pending-unlink journal và guard source/pin với clear cache. | `FollowupStorageTests` và 6 `CacheCleanupRegressionTests`: refcount, source, rollback, unlink gián đoạn, file tái tạo. |
| M3 | Stage riêng, journal ownership theo device/inode/hash trước publish; rename độc quyền, fsync file/thư mục, CAS root; recovery chỉ xóa file thuộc operation chưa commit. | `FollowupStorageTests`: publish một phần, CAS lỗi, reopen/retry, file người dùng thay đổi được giữ, root đã commit thắng journal cũ. |
| M4 | pluginval chạy việc chờ/đọc ngoài actor executor; giới hạn timeout/log; truyền cancellation và từ chối đường dẫn không tuyệt đối. | `PluginvalExecutionTests`, scan persistence với validator fixture thực thi. |
| M5 | Kết luận verify phải có boolean/state hợp lệ; chỉ ghi hash mismatch đã xác nhận; lỗi tạm/malformed giữ DB. Recheck hash/state/document trước ghi. | Test model verify với timeout-like reply, state lạ, số thay boolean, thiếu digest, digest mâu thuẫn và mismatch thật. |
| M6 | Processing coordinator là chủ duy nhất của sáu lệnh queue; QueueManager giữ projection và playback. | Queue registration, reorder/pause/resume và queued auto-export trong bộ Swift toàn bộ. |
| M7 | Giữ danh sách scope đã start thành công, không start lặp; stop khi thay DB/deinit; bookmark stale được mã hóa/lưu lại. | Kiểm tra mã vòng đời trực tiếp, build và các test bookmark/import hiện có. Chưa giả lập đầy đủ Powerbox/sandbox stale trên hệ điều hành. |
| M8 | Kiểm tra kiểu và allowlist target sample rate trước I/O/resample; chặn 0, 48001, bool, float và NaN. | Các ca `test_bad_target_is_rejected_before_reading_file`. |
| M9 | Guard buffer rỗng dùng chung trước DSP. | Parametrize đủ 32 nhóm: `(2,0)` trả bản sao rỗng và latency 0. |
| M10 | Nối profile/vùng noise, vùng breath, nguồn compressor, auto phase. Thay xử lý cao độ/thời gian bằng backend được pin, có formant/vibrato; lưu provenance trong job/result, kiểm tra cả request và response. | Đo âm thanh 3 sample rate; test graph nguồn detector, thiếu nguồn/cycle; test preset/asset liên quan; test job legacy Resume/Retry. |
| M11 | Breath dùng attack/release và fade trong ranh giới vùng, không chạm PCM ngoài vùng. | Gain step tối đa **0,000773**, thấp hơn ngưỡng 0,005 — [log](evidence/antigravity-612-followup/python-linked-final.log). |
| M12 | Mix/master dùng chung writer WAV Float32 nguyên tử: finite/format/frame check, fsync, bảo vệ nguồn trước replace, dọn file tạm khi lỗi. | Inject lỗi readback/fsync/replace: output cũ giữ byte, nguồn không bị ghi đè — `test_followup_612.py`. |
| M13 | Hai checkbox A/B nối state/playback thật; Limiter Safety luôn bật, không cho thay đổi giả. | Biên dịch view, các test A/B/PCM/regression và kiểm tra binding cùng command hiện có. |
| M14 | Tab và bộ chọn EQ dùng số dải thật và ID ổn định; chọn/xóa/hydrate đúng dải; giữ bandEnabled; giới hạn chiều cao vùng cuộn. | EQ persistence/CAS/lock, ảnh AppKit thấy Band 5 và test đọc lại dải tắt. |
| M15 | Tên rỗng và automation time/value lỗi bị từ chối trước khi đóng dialog, không tự ép thành frame 0/gain mặc định. | `FollowupUIBoundaryTests`: abc/xyz/NaN, thời gian âm/quá dài, giây 60, gain ngoài biên; parse hợp lệ 1,5 giây. |
| M16 | Scrim/Esc dùng cùng guard intent đang lưu; Space trả sự kiện cho modal/text focus. | Test guard không mất dialog; kiểm tra local event monitor và bộ controller/role FIFO. |
| M17 | UI đọc đủ các trang plugin, bỏ response cũ; model menu nối lệnh hiện có; giấy phép lấy từ model và notices đóng gói; progress theo job ID, empty/held state, các danh sách có cuộn. | Pagination, queue auto-export, controller/UI tests và build/render; không bịa tiến độ mặc định cho job. |
| M18 | DynamicObject dùng RAII; chỉ nhận index nguyên hợp lệ trước khi lập batch cập nhật. | Native build và ca IPC với index sai, giữ tham số 0; nhánh giải phóng khi metadata NaN được kiểm chứng bằng ownership trong mã. |
| M19 | Schema load khớp nativeId/version thực tế; tham số không tên có title dự phòng. | QA VST3 tên tham số rỗng sinh profile qua JSON Schema thật, load response qua schema nghiêm ngặt. |
| L1 | Khởi động worker chịu được OSError của setpgid. | Worker hello/processing trong bộ Python và gói độc lập. |
| L2 | JSON native từ chối NaN/Inf; timeout shutdown dùng cleanup process group hiện có. | Các test protocol/probe hiện có và kiểm tra nhánh `_stop`. |
| L3 | Graph/preview không track trả lỗi miền `mix.noAudioInRegion`. | Hai ca graph/preview rỗng; không còn `max(empty)`. |
| L4 | Phát hiện rumble dùng các role guitar chuẩn. | Registry/decision regression và mã mapping bốn role hiện có. |
| L5 | Từ chối model có thư mục/file gốc là symlink trước đọc. | Test root symlink và hash không được xác minh. |
| L6 | setState yêu cầu trường string/base64 hợp lệ. | Năm payload sai trên native worker thật; state trước/sau không đổi. |
| L7 | Sắp xếp plugin bằng Lên/Xuống theo chain hiện tại, giữ effect ID và guard đang khóa/editor bận. | Build, kiểm tra command insertIndex và các regression reorder/lock. |
| L8 | Picker nhận ID track thực đang hiển thị; role menu/subtitle dùng roleTitle. | UI mapping và role translation hiện có; không đổi role lưu trong DB. |
| L9 | Dịch toast/NSAlert và các nhãn thuộc Timeline/Mastering/Refine/Plugin Modals; format động giữ nguyên tên file/ID. Primitive hiển thị dịch label, callback vẫn giữ giá trị canonical. | Locale regressions, lỗi mới VI/EN, formatter tên file tiếng Việt và 150 artboard. |

## Liên kết dữ liệu được bảo vệ

- Mọi relink/preset/routing mutation vẫn đi qua revision CAS và transaction; lỗi kiểm chứng rollback thay đổi và history receipt.
- Detector/phase reference chỉ bổ sung dependency lập lịch, không biến thành send âm thanh. Chặn cycle, nguồn khác dự án/đã xóa. Xóa một track đang làm nguồn DSP hoạt động bị từ chối rõ ràng để người dùng bỏ liên kết trước.
- Các region mới lưu frame thật; giá trị string/null lịch sử vẫn đọc và giữ nguyên. Không đoán vùng từ nhãn cũ. Vùng object được kiểm tra giới hạn track khi mutation và snapshot/preset.
- Snapshot, phiên bản, nguồn và output hoàn tất không bị viết lại để nâng DSP. Kết quả render mới ghi `processingBackend` gồm phiên bản và SHA-256 binary/library.
- [Đối chiếu phạm vi](evidence/antigravity-612-followup/scope-verification.json): **910 file baseline, 839 giữ nguyên, 71 file có sửa, không xóa file baseline**. Tệp mới phục vụ đúng bản sửa, kiểm thử, license và bằng chứng. Không động tới bộ cài cũ.

## DSP và cách build

Backend mới là Rubber Band **4.0.0+automix.1**, upstream commit và SHA-256 source được khóa trong `NativeWorkers/build_pitch_time.py`. Binary chạy bằng subprocess trong cùng process group của worker để cancellation dừng cả cây tiến trình; không phụ thuộc Homebrew khi chạy.

| Sample rate | Vibrato giữ nguyên / giảm khi tắt | Formant giữ lại F1 / F2 | Timing 110% |
| --- | --- | --- | --- |
| 44.100 Hz | 24,82 / 9,01 cent, đầu vào 25 cent | 715,90 / 1760,50 Hz | 291.060 frame |
| 48.000 Hz | 24,80 / 8,69 cent | 716,50 / 1760,56 Hz | 316.800 frame |
| 96.000 Hz | 24,80 / 8,82 cent | 695,19 / 1754,24 Hz | 633.600 frame |

Các ca giữ formant lệch dưới 5%; tâm cao độ lệch dưới 5 cent, giữ frame/channel/rate, finite và Float32 headroom. Test độc lập đo bằng Hilbert/FFT, không dùng lại bộ ước lượng YIN để tự chấm kết quả. `maxShift` là giới hạn sửa cao độ, không phải lệnh ép chuyển tông; test cũ tương ứng được sửa kỳ vọng và bổ sung kiểm tra chất lượng riêng.

Build bằng `python3 NativeWorkers/build_pitch_time.py` sau khi chuẩn bị venv. Đóng gói cả `bin` vào `Runtime/PitchTime/bin` và giữ legal/source tương ứng theo [hướng dẫn build](BUILD.md) và [thông báo thành phần](../THIRD_PARTY_NOTICES.md). Chưa phát hành gói nguồn/bộ cài mới trong lượt triển khai này.

## Giới hạn nghiệm thu

Đã kiểm tra tự động, PCM offline, native VST3 QA và giao diện AppKit trên máy hiện tại. Chưa thay thế việc nghe đánh giá trên bản thu giọng thật, thử thiết bị âm thanh ngoài/M1, mọi plugin của người dùng hoặc vòng đời security bookmark trong app sandbox thực. Không dùng các kết quả trên để khẳng định chất lượng nghe tuyệt đối hay không còn lỗi trên mọi cấu hình.
