# Kế hoạch đã duyệt

Người dùng duyệt kế hoạch và đề xuất A: sửa F1–F4, bổ sung kiểm chứng M7 và 23 ca native; không tự sửa thêm lỗi ngoài phạm vi.

Nguồn: https://chatgpt.com/space/page_604dbbef626081918dfcdc9a10577670

Kế hoạch đề xuất sửa đủ F1–F4 đã được kiểm chứng trong review ngày 18/12/2026. Mục tiêu là pitch/region/automation/downmix hoạt động đúng trên cùng dữ liệu dự án, giữ các chỉnh sửa hợp lệ và không mở rộng tính năng. Chưa triển khai code, chạy kiểm thử, build hoặc thay dữ liệu trong giai đoạn lập kế hoạch.

Cơ sở đã đối chiếu: docs/REVIEW_ANTIGRAVITY_612_2026-12-18.md và docs/evidence/antigravity-612-review-round2/findings.json, trên HEAD df350f6455a731b41e4f4770eb135464eef04b0e. Kiểm tra đọc hash trong lúc hoàn thiện kế hoạch xác nhận 64/64 tệp mã/contract vẫn khớp bản review; chưa chạy lại test hoặc probe.

# 1. Phạm vi và hành vi cần đạt

| Lỗi | Hiện tại | Sau sửa phải đạt |
|---|---|---|
| F1 · Pitch có automation | Nốt A lệch +35 cent giữ ở 224,507 Hz khi thêm lane strength cố định, trong khi bản tĩnh về gần 220 Hz. | Lane hằng tương đương tham số tĩnh; lane biến thiên thực sự điều khiển strength, retune và maxShift theo thời gian. |
| F2 · Vùng noise/breath | Noise báo effect.regionSelectionRequired với vùng hợp lệ; breath bỏ qua xử lý khi chia block. | Noise học đúng vùng profile; breath xử lý đúng vùng và liên tục qua biên block; automation không làm sai tọa độ dự án. |
| F3 · Thời gian automation | Track dài 10 giây, offset +20 giây bị từ chối điểm ở giây 25. | Nhận điểm 25 giây thành frame 1.200.000 ở project rate 48 kHz; dùng cùng thời điểm kết thúc dữ liệu với timeline. |
| F4 · Downmix | Cùng PCM 6 kênh, WAV cho dual mono còn MKA đổi độ to/stereo. | Cả hai decoder giữ quy tắc hiện có: trung bình mọi kênh, chép sang L/R; mono/stereo giữ hành vi hiện tại. |

Chỉ sửa bốn lỗi và phần phụ thuộc trực tiếp cần để chúng hoạt động đúng. Giữ cơ chế bảo vệ EQ/limiter, xác nhận lead/beat, A/B reason=range, routing draft, plugin/model policy và các luồng export đã sửa. Không thêm nút/màn hình, hiệu ứng, tham số, dependency, schema migration hoặc cách downmix mới.

**Ranh giới quan trọng:** pitch.a4 hiện có automatable=false. A4 vẫn là tham số tĩnh; không bật automation cho A4. Đoạn nghiên cứu trước đã gộp A4 vào tham số automation là chưa chính xác; kế hoạch này thay thế nhận định đó.

# 2. Luồng xử lý và chủ sở hữu dữ liệu

Dữ liệu lưu gồm ID nguồn, hash, offset, effect/automation và consent → snapshot đóng băng → graph dựng PCM theo thời gian dự án → DSP đọc envelope → render đầy đủ → crop preview hoặc QC/publish output. Chỉ các giá trị điều khiển tạm thời được thu gọn về lưới phân tích; không ghi tọa độ block/envelope sinh ra ngược vào DB hoặc preset.

| Thành phần | Trách nhiệm giữ nguyên | Điều chỉnh đề xuất |
|---|---|---|
| UI / parser | Kiểm tra input, giữ dialog khi lỗi, không tự sửa điểm đã lưu. | F3 tính giới hạn theo offset cộng duration. |
| DB / IPC / snapshot / preset | ID, CAS, idempotency, locks, consent/sourceHash và recipe đang lưu. | Không đổi định dạng; kiểm chứng round-trip và liên kết. |
| Graph / automation | Chọn effect và lane đúng ID; interpolation, smoothing và mode hiện có. | Riêng pitch/noise/breath dùng detector liên tục; hiệu ứng khác giữ cách xử lý hiện tại. |
| DSP | Tham số, quyền, region, số frame/kênh, latency và lỗi miền. | Dùng chung thuật toán cho scalar và envelope để tránh hai kết quả khác nhau. |
| Job / preview / publish | Frozen input, stamp, QC, bảo vệ source, output nguyên tử. | Đồng bộ DSP revision; giữ policy Resume/Retry hiện có. |

Vùng vẫn dùng frame dự án, theo khoảng nửa mở [startFrame,endFrame). Track có offset được đặt vào đồng hồ dự án trước khi xử lý. Pitch dùng giao của track bounds, effect region và consent; breath dùng track bounds và effect region hiện có, không thêm yêu cầu consent mới. Fade phải nằm hoàn toàn trong vùng được phép.

**Noise selection có nghĩa khác:** đây là vùng lấy mẫu nhiễu để học profile, không phải mặt nạ giới hạn nơi noise reduction tác động. Sau khi học, hiệu ứng tiếp tục xử lý toàn target như hiện tại. Không đặt điều kiện “PCM ngoài noise selection phải giữ nguyên”.

# 3. Thiết kế sửa F1 và F2

## 3.1. Điểm sửa chung trong graph

Tệp chính: AudioEngine/graph.py, AudioEngine/dsp.py và AudioEngine/pitch_time.py. Tái sử dụng resolve_parameters, automation_envelope và processing_region; mở rộng helper đang có bằng envelope tùy chọn thay vì tạo một framework DSP mới.

Trong apply_persisted_chain, đưa ba loại pitch/noise_reduction/breath có lane hoạt động sang xử lý liên tục trên PCM của node. Lane off hoặc không có điểm không được kích hoạt nhánh automation. Không thay BLOCK_SIZE/CROSSFADE chung để chữa triệu chứng và không lấy một giá trị midpoint cho cả bài.

Scalar và lane hằng đi qua cùng phép tính; tham số không có lane vẫn dùng giá trị đã lưu. Không dùng guard dựa trên strength/maxShift/reduction tĩnh để bỏ qua effect nếu envelope sau đó có giá trị khác 0. Giữ mode off/bypass, param locks, thứ tự chain, sidechain và trace hiện có; không lưu vector envelope vào recipe hay trace.

## 3.2. Pitch

Tệp/hàm chính: graph.apply_persisted_chain; dsp.apply_effect nhánh pitch; pitch_time.correction_map. Phân tích YIN một lần trên đoạn được phép đủ dài và tạo pitch map trên lưới hop hiện có, rồi gọi stretch một lần cho đoạn đó.

Ba tham số automation hiện có là pitch.strength, pitch.retune và pitch.maxShift. Lấy điều khiển từ envelope đã interpolation/smoothing đúng chính sách; quy đổi vị trí hop trong đoạn về đúng frame dự án trước khi đọc điều khiển. Giữ key/scale/A4 tĩnh, formant/vibrato, ngưỡng voiced và quy tắc nốt không ổn định.

Giữ thứ tự xử lý giới hạn maxShift, strength và retune hiện có. Retune biến thiên cần giữ trạng thái lọc qua các hop; không áp một envelope gain lên kết quả pitch đã xử lý xong. Vùng im lặng, quá ngắn, quyền bị từ chối hoặc toàn bộ mức xử lý bằng 0 giữ hành vi không can thiệp; không phát sinh quyền hay nốt mục tiêu mới.

## 3.3. Noise reduction

Tệp/hàm chính: dsp.apply_effect nhánh noise_reduction và điểm truyền envelope trong graph. Học profile selection từ đầy đủ vùng hợp lệ một lần; profile auto giữ cơ chế ước lượng hiện tại.

Giữ STFT/ISTFT và trạng thái smoothing liên tục; ba envelope reduction, strength, smoothing được đọc theo đúng thời điểm của frame STFT, kể cả biên padding. Không học lại profile trên từng block 1.024 frame. Lane smoothing đi qua các giá trị nhỏ vẫn không được làm mất lịch sử cần thiết khi tăng trở lại.

Vùng selection thiếu/sai/quá ngắn tiếp tục trả lỗi miền phù hợp khi cần xử lý; giữ các biểu diễn region string/null đã được registry hỗ trợ, không tự xóa hoặc ép dữ liệu cũ thành object. Không nới validation để che lỗi.

## 3.4. Breath

Tệp/hàm chính: dsp.apply_effect nhánh breath và điểm truyền envelope trong graph. Chạy highpass, detector tổng/cao tần và envelope attenuation liên tục; amount/range lấy từ lane hoặc scalar cùng công thức.

Tính giao vùng một lần trong đồng hồ dự án; fade chỉ ở hai ranh giới vùng thực, không lặp lại ở từng block. PCM ngoài vùng phải bằng chính xác đầu vào, gồm sample ngay sát biên. Không thay tiêu chí nhận diện breath hay thêm tham số attack/release mới.

# 4. Thiết kế sửa F3 và F4

## 4.1. F3 — Giới hạn thời gian dùng chung

Tệp chính: AudioStudioUI/Sources/StudioScreens/Dialogs/CustomDialogsPartB.swift. Các phần đối chiếu: StudioFixtures/FollowupInput.swift và StudioScreens/CoreFlows/TimelineWorkspaceView.swift.

Giới hạn dữ liệu là max(0,max(offsetFrames/projectSampleRate + durationSec)); dùng sample rate dự án để đổi offset và thời gian thành frame. Tái sử dụng trực tiếp công thức timeline đang có; chỉ tách một helper nhỏ tại lớp state/fixtures nếu cần để dialog và các điểm tính project end không lệch nhau. Không viết lại parser hoặc thay mô hình track.

Không lấy độ dài hiển thị tối thiểu 8 giây, fallback minh họa hoặc mức zoom làm thời lượng dự án. Giữ quy tắc parser hiện tại nhận đúng mốc kết thúc; mốc kết thúc cộng 1 sample phải bị từ chối. Dự án không có track vẫn không nhận điểm.

Giữ kiểm tra số hữu hạn, định dạng mm:ss/dấu phẩy thập phân, gain −24…24, Int64, khóa điểm, CAS và phản hồi lỗi. Khi bị từ chối, giữ nội dung nhập và dialog; khi lưu hợp lệ, đọc lại đúng điểm từ DB sau reopen.

## 4.2. F4 — Downmix tường minh, vẫn giới hạn tài nguyên

Tệp chính: AudioEngine/io_engine.py, hàm decode_float32_pcm. Nhánh SoundFile tiếp tục lấy mean float32 khi nhiều hơn hai kênh. Nhánh FFmpeg nhiều kênh thêm matrix tường minh theo chỉ số kênh: mỗi output L/R bằng (c0+…+cN−1)/N.

Giữ đầu ra FFmpeg tối đa hai kênh và file tạm có giới hạn; không khôi phục việc gom toàn bộ PCM mọi kênh vào stdout. Mono/stereo không áp matrix mới. Chỉ downmix sau khi có xác nhận hiện có.

Giữ -map 0:a:0, -vn, giới hạn thời gian/frame, timeout, finite validation, cleanup khi lỗi, target sample-rate allowlist và resample sau downmix. Không dùng speaker-layout matrix mặc định; không thay hash/file nguồn, metadata nguồn hoặc cách liên kết asset.

# 5. Các phần liên quan phải điều chỉnh hoặc kiểm chứng

| Phần | Cần sửa code? | Nội dung |
|---|---|---|
| DSP stamp | Có, trực tiếp cần thiết | Tăng dspRevision 2→3 đồng bộ trong pitch_time.py, RuntimeLocator.swift, build_pitch_time.py và backend.json sinh ra/bản QA. Version và hash binary/library chỉ đổi khi artifact thực thay đổi; không bịa hash. |
| Job và worker protocol | Kiểm chứng; chỉ sửa nếu test chứng minh chưa đáp ứng policy hiện có | Request, current backend và result cùng stamp trước publish. Job cũ/thiếu stamp không tự dispatch; Resume/Retry/queue.resume rõ ràng mới chạy lại từ frozen input bằng revision mới. |
| Preview và baseline A | Kiểm chứng | _needs_preview_context đã giữ full context cho ba hiệu ứng; tiếp tục render trước, crop sau. Baseline A khô và gain monitor không đi vào recipe/output. |
| Snapshot/preset/consent/routing | Kiểm chứng | Không migrate hoặc đổi ID/frame lưu; round-trip không mất điểm/lock/region, sourceHash và pin không đổi. |
| Test và gói QA | Có, trong phạm vi kiểm chứng | Bổ sung ca bắt F1–F4 và cập nhật kỳ vọng stamp. Đồng bộ runtime của bản QA cách ly; không build DMG, thay app đang cài, commit/merge/push hoặc release. |

Không hứa job sai stamp luôn nằm paused: hệ thống hiện có thể chuyển failed trước khi phát hiện mismatch. Bất biến bắt buộc là không dispatch worker hoặc publish bằng stamp không hợp lệ, giữ snapshot/source và cho phép quy trình khôi phục hiện có. Output/version đã hoàn tất không bị viết lại.

# 6. Bất biến dữ liệu và tương thích

| Nhóm | Phải giữ nguyên | Bằng chứng sau sửa |
|---|---|---|
| Nguồn / asset / track | Byte và SHA-256 nguồn, ID, offset, sample-rate metadata, token locator. | Manifest hash trước/sau; không ghi vào file nguồn. |
| Effect / automation | ID/target, thứ tự chain, mode, tham số hợp lệ, điểm/frame/value, locks, interpolation/smoothing. | So sánh JSON chuẩn hóa và đọc lại sau reopen; không sinh lane/point phụ. |
| Consent / snapshot / preset | Binding trackId/sourceHash, vùng cấp quyền, snapshot hash/recipe cũ và mapping preset. | No-consent cho kết quả nguyên trạng; export/import preset và compiled snapshot không đổi dữ liệu lưu. |
| Job / history / output | Frozen inputs, completed artifact/version/QC/export và lịch sử. | So sánh hash; job cũ chỉ restart khi thao tác rõ ràng; lỗi worker không publish một phần. |
| Liên kết khác | Routing, plugin/model pin/state/policy và revision/idempotency của thao tác không liên quan. | integrity_check=ok, foreign_key_check rỗng trên DB QA; replay/CAS không tạo điểm hoặc phiên bản trùng. |

Chỉ metadata backend của job được Resume/Retry và output của lần xử lý mới được thay đổi theo hành vi đã chốt. Không cập nhật lại toàn bộ dự án, reset tham số, sửa snapshot đóng băng hoặc chạy migration để đồng bộ giả.

# 7. Ma trận kiểm chứng có mục tiêu

Khoảng 25–30 tình huống mới hoặc mở rộng ca sẵn có; số test runner đếm có thể khác do tham số hóa. Không nhân mọi tổ hợp sample rate × kênh × mode. Dùng fixture xác định và seed cố định, kiểm tra bằng số đo/DB thay vì chỉ xác nhận “không crash”.

| Nhóm | Ca bắt buộc | Điều kiện đạt |
|---|---|---|
| Pitch hằng | Sine A+35 cent, static so lane hằng; mono/stereo, 44,1/48/96 kHz phân bổ gọn. | Tâm đoạn voiced gần 220 Hz trong ±5 cent; sai khác static/constant maxAbs≤1e−6; cùng shape/frame/latency. Dùng đo phase/FFT độc lập với YIN đang sửa. |
| Pitch biến thiên | Từng lane strength, retune, maxShift riêng; hai plateau đủ dài; static=0 nhưng lane tăng; lane off, toàn 0, silence/ngắn; A4 tĩnh vẫn có tác dụng. | Strength/maxShift đổi mức correction, retune đổi tốc độ hội tụ đúng chiều sau độ trễ hiện có; đối chiếu plateau với static tương ứng. Không biến A4 thành automatable. |
| Noise | Vùng học sau frame 24.000, qua biên block, offset dương/âm; profile auto; từng lane reduction/strength/smoothing. | Không báo thiếu vùng giả; static/constant maxAbs≤1e−6; đầu ra hữu hạn/đúng frame; dynamic có tác dụng đúng hướng. Noise có thể thay PCM ngoài vùng học như hợp đồng hiện có. |
| Breath | Region qua biên 1.024; lane amount/range hằng và biến thiên; offset và vùng rỗng/không giao. | Static/constant maxAbs≤1e−6; ngoài vùng bằng chính xác; gain envelope trên fixture noise giữ bước tối đa≤0,005 như ngưỡng đã dùng, không fade lặp theo block. |
| Consent và biên | Pitch không được phép, sourceHash không khớp, vùng consent hẹp hơn effect, sample ngay trước/sau biên; breath theo vùng hiện có. | Không can thiệp ngoài quyền/vùng; fade nằm trong giao, không mở rộng consent; không mất token hay region hợp lệ. |
| Preview/render | Mỗi hiệu ứng một snapshot restore_only có offset, lane và vùng ở sau đầu preview. | Preview B bằng crop full render maxAbs≤1e−6, cùng frame/alignment; baseline A giữ nguyên. Không dùng so sánh peak đơn lẻ. |
| F3 | 10 s + offset20 s; nhập25 s,30 s,30 s+1sample; nhiều track, offset âm, không track; input NaN/Inf/âm/gain lỗi. | 25 s→1.200.000 frame tại48 kHz; nhận30, từ chối30+1sample; lỗi giữ dialog/nội dung và DB; reopen giữ điểm/lock. |
| F4 | Cùng PCM lossless WAV/MKA; 3/6 kênh, kích lần lượt từng kênh; mono/stereo, không consent. | L=R chính xác; cross-backend maxAbs≤1e−6; fixture 6 kênh RMS≈0,011785113 mỗi bên, sai số tuyệt đối≤1e−6; không consent bị từ chối. Không dùng codec lossy làm oracle PCM. |
| Guard decoder | Stream đầu, target rate sai, metadata thiếu duration, vượt giới hạn thực, timeout/FFmpeg lỗi và cleanup. | Giữ lỗi và giới hạn đã sửa ở H5/M8; không để output/file tạm sai hoặc ghi đè nguồn. |
| Job/stamp/dữ liệu | Stamp2/thiếu/sai; restart, Resume/Retry/queue.resume; worker trả stamp sai; reopen/preset/CAS. | Chỉ xử lý mới stamp3 sau thao tác rõ ràng; output completed không đổi; mismatch không publish; DB và nguồn giữ bất biến ở mục6. |
| Bộ nhớ và chất lượng | Một fixture stereo60 s/96 kHz, cùng static và lane hằng; kiểm tra formant/vibrato/timing có sẵn. | Giữ ngưỡng chất lượng hiện có: pitch center±5cent, formant<5%, vibrato depth trong±15% khi giữ; không tăng/giảm frame ngoài hợp đồng. Ghi peak RSS/runtime và áp ngân sách dưới đây. |

Ngân sách bộ nhớ: xử lý full context không đồng nghĩa tạo toàn bộ vector điều khiển cho mọi tham số cùng lúc. Giảm điều khiển xuống grid YIN/STFT khi phù hợp, xử lý/lược bỏ vector tạm sớm, dùng buffer float32 hợp lý. Trên fixture tài nguyên, mục tiêu phần tăng peak RSS so static không vượt hai vector float32 theo chiều dài tín hiệu cộng 64 MiB; nếu vượt phải giải thích bằng allocation và sửa quản lý buffer trong phạm vi ba hiệu ứng, không nới giới hạn input hay thêm hệ thống streaming mới.

Với nhánh không có automation, so với baseline trước đợt vá: pitch/noise/breath phải giữ kết quả trong maxAbs≤1e−6; mode off/bypass và vùng không được phép phải giữ chính xác. Không chữa test bằng cách nới ngưỡng hoặc giảm quality.

Chạy các nhóm Python liên quan pitch/time, graph/snapshot, preview, decoder/followup và output publication một lượt sau sửa; Swift chọn UI boundary/time, backend job/stamp, snapshot, A/B, role FIFO, routing draft và export/relink liên quan. Chỉ chạy rộng/lặp khi có sửa shared helper, failure hoặc rủi ro chưa được giải thích. Các số 373 Swift/1.172 Python là baseline của review trước, không dùng làm kết quả sau sửa.

# 8. Smoke tối đa hai luồng

1. Trên DB QA mới, tạo/import fixture có offset → mở dialog → lưu điểm hợp lệ → nhập điểm lỗi → reopen. Xác nhận UI, điểm/lock và DB cùng một dữ liệu; không nhân smoke theo mọi rate/format.

2. Một dự án QA với ba hiệu ứng → preview vùng → A/B → xử lý job → export → kiểm tra source/output/history. Chèn kiểm tra job legacy và stamp trong tự động hóa; không làm lại toàn bộ thao tác GUI cho từng ca.

Dùng AUTOMIX_QA_ROOT riêng và output tạm; không mở DB sản xuất, không thay bookmark/nguồn thật. Kết quả phải ghi command, cwd, runtime, môi trường cần thiết, exit code, assertion, hash và ảnh trạng thái UI ở hai luồng trên. Log lỗi môi trường được giữ và phân biệt với lỗi sản phẩm; ca skip không tính pass.

# 9. Trình tự triển khai và điều kiện hoàn tất

| Bước | Công việc khi được duyệt triển khai | Thời lượng dự kiến | Hoàn tất khi |
|---|---|---:|---|
| 1 | Chụp diff/hash gồm cả file untracked đang có; chuẩn bị DB/fixture QA; biến F1–F4 thành kiểm tra thất bại rõ ràng. | 30–45 phút | Có baseline tái hiện và danh sách tệp dự kiến; không ghi dữ liệu thật. |
| 2 | Sửa graph/DSP/pitch map liên tục và đồng bộ revision3; dùng chung scalar/envelope. | 2–4 giờ | Pitch/noise/breath hằng/biến thiên, consent/region và stamp đạt; không đổi hiệu ứng khác. |
| 3 | Sửa F3 project end và F4 matrix downmix; thêm kiểm tra UI/decoder tương ứng. | 45–75 phút | Cả bốn ca tái hiện chuyển đạt; input validation và decoder guards giữ nguyên. |
| 4 | Chạy ma trận tập trung, build QA đúng runtime và tối đa hai smoke; đo dữ liệu/âm thanh/tài nguyên. | 45–60 phút | Không failure chưa giải thích trong phạm vi; hash và DB integrity đạt; log đầy đủ. |
| 5 | Review diff cuối, đối chiếu toàn bộ F1–F4 và lập báo cáo nghiệm thu/giới hạn. | 20–30 phút | Mỗi lỗi có before/after và ca liên quan; không có tệp/tính năng ngoài phạm vi. |

Tổng dự kiến khoảng 4,5–7,5 giờ khi venv/native backend và công cụ QA đã sẵn. Đây là ước lượng thực thi, không phải thời gian đã chạy. Gói F1/F2 và stamp cần đi cùng nhau; F3/F4 là hai sửa nhỏ độc lập, có thể đổi thứ tự nếu giúp kiểm chứng sớm, không cần tách kiến trúc hay mở rộng chức năng.

# 10. Dừng, khôi phục và bàn giao

**Dừng nghiệm thu** nếu sai consent, nguồn đổi byte, recipe/snapshot cũ bị viết lại, mất khóa/điểm/liên kết, mismatch stamp vẫn publish, lỗi/skip bị gán pass, hoặc ca constant/preview/downmix vượt ngưỡng. Sửa trong phạm vi lỗi tương ứng; phát hiện ngoài phạm vi phải có bằng chứng và báo riêng trước khi mở rộng.

**Rollback có giới hạn:** dùng patch và bản chụp từng tệp của bước đang làm để hoàn tác đúng phần vừa thêm, kể cả helper untracked có từ trước. Không git reset/clean hoặc phục hồi toàn bộ file về HEAD vì workspace đang chứa nhiều sửa hợp lệ chưa commit.

Nếu phải quay lại runtime cũ sau khi đã tạo job revision3, dừng scheduler QA và giữ các job đó để xem xét; không ép stamp3 xuống2 hoặc tái sử dụng intermediate. Giữ mọi nguồn, output hoàn tất và lịch sử; chỉ dọn artifact QA do đúng lượt này sở hữu sau khi đã giữ bằng chứng cần thiết.

Bàn giao gồm diff trong phạm vi, manifest hash, bảng F1–F4 before/after, kết quả kiểm thử/đo âm thanh/DB và các mục chưa xác minh. Không tuyên bố “mọi chức năng luôn đúng”; chỉ nghiệm thu những bất biến và luồng đã được kiểm chứng sau sửa.

# 11. Phần kiểm chứng bổ sung còn chờ chốt

Câu hỏi trước về M7 và 23 ca native chưa được trả lời; kế hoạch không coi im lặng là đồng ý. Hai lựa chọn không thay đổi cách sửa F1–F4, chỉ thay phạm vi bằng chứng nghiệm thu.

**Đề xuất A — Khép cả hai phần bằng chứng, không thêm sửa code ngoài F1–F4.** Chạy đúng23 ca native bằng bundle QA và worker hiện có qua AUTOMIX_NATIVE_QA_PLUGIN/AUTOMIX_NATIVE_QA_WORKER; xác minh build/hash phù hợp trước khi dùng. Bundle nằm ở NativeWorkers/build_followup/AutoMixQAPlugin_artefacts/Release/VST3/AutoMix QA.vst3; worker ở NativeWorkers/build_followup/PluginWorker_artefacts/Release/PluginWorker. Không cần cài QA plugin vào thư mục plugin người dùng nếu harness nhận đường dẫn trực tiếp. Mục tiêu23 passed,0 skipped, thêm khoảng10–20 phút.

M7 chỉ dùng một app QA sandboxed/Powerbox thật trên dữ liệu riêng: picker nguồn/đích → đăng ký lặp → restart/đổi DB/deinit → tạo bookmark stale hợp lệ rồi reopen. Ghi signing/entitlement thực, lifecycle start/stop, stale flag, bản bookmark refresh trong DB và khả năng đọc/ghi; giữ hash nguồn. Dự kiến45–90 phút nếu môi trường có sẵn. Nếu chưa có môi trường phù hợp thì ghi blocked, không thay bằng mock/CLI unsandboxed, không sửa entitlement hoặc security flow của bản sản phẩm để làm test qua.

**Lựa chọn B — Nghiệm thu trong phạm vi F1–F4 và hồi quy trực tiếp.** Giữ M7/23 ca là giới hạn bằng chứng được công khai; không tuyên bố đã khép toàn bộ review trước. Với cả hai lựa chọn, lỗi mới ngoài phạm vi phải báo riêng, không tự sửa.

# 12. Kiểm tra độ đầy đủ của kế hoạch

| Tiêu chí 2 điểm | Phần đã bổ sung |
|---|---|
| Đủ bốn lỗi và ranh giới | Mục1, phạm vi tham số theo registry và phần không được mở rộng. |
| Cách sửa, tệp/hàm và phụ thuộc | Mục2–5, dùng chung thuật toán, đồng hồ vùng và DSP stamp. |
| Bảo toàn dữ liệu và tính năng | Mục5–6, quyền, ID/hash, job cũ, A/B, recipe và output. |
| Nghiệm thu có số đo | Mục7–8, oracle, dung sai, UI/DB và smoke giới hạn. |
| Triển khai, rollback và minh bạch | Mục9–11, thời lượng, điều kiện dừng, rollback giữ sửa cũ và scope kiểm chứng còn mở. |

Năm khoảng thiếu của bản nháp 6,5/10 đã được xử lý ở mức nội dung kỹ thuật. Để chốt kế hoạch hoàn chỉnh ở mức10/10 còn một lựa chọn về phạm vi bằng chứng ở mục11; đây không phải xác nhận ứng dụng đã đạt10/10. Việc triển khai chỉ bắt đầu khi người dùng yêu cầu rõ ràng sau khi kế hoạch được chốt.

