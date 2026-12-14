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
