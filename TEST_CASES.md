# Bộ kiểm thử nghiệm thu — V5.0 / UI V4.0

Trạng thái mặc định của mọi case dưới đây: NOT_RUN. `validate_bundle.py` chỉ kiểm thử cấu trúc bộ đặc tả. Release phải lưu fixture, log, expected/actual, phiên bản build/model, thiết bị/macOS, screenshot khi liên quan UI. Test không được đánh dấu PASS khi backend mock hoặc chức năng disabled ngoài phạm vi đã duyệt.

| ID | Fixture / bước thực hiện | Expected (điều kiện pass) |
|---|---|---|
| T01-01 | Import WAV mono, FLAC stereo, MP3, AAC hợp lệ; so sample counts với decoder chuẩn | Các asset hợp lệ, hash nguồn không đổi, waveform và role đúng scope. |
| T01-02 | Import 2 file hợp lệ + file corrupt + duplicate | Partial report đúng từng file; skip mặc định, explicit copy không ghi nguồn. |
| T01-03 | 33 tracks, >30 phút một track, >2 channels, nhiều bài riêng | Preflight từ chối ngoài scope hoặc lựa chọn downmix rõ; không ghép nhầm bài. |
| T01-04 | Mất source hoặc nguồn bị thay từ ngoài | SOURCE_MISSING/CHANGED; chọn lại đúng hash hoặc xác nhận source mới, cache stale. |
| T02-01 | 44.1/48 kHz impulse cùng vị trí, 2 source offsets, resample | Đồng bộ ≤1 project sample theo rounding; không cắt silence. |
| T02-02 | Zoom/seek/loop vùng 1–2s, device ngắt | Không trôi timeline; DEVICE_DISCONNECTED, đổi device và resume ở vị trí hợp lệ. |
| T03-01 | Sine −18 dBFS, gain +6 dB | Gain đo ±0.1 dB; no clip nếu expected headroom. |
| T03-02 | Bypass, pan mono center, stereo no-op | Null ≤−100 dBFS khi không resample; equal-power; stereo giữ nguyên. |
| T04-01 | Sweep 20–20k, EQ bell/shelf/HP/LP/notch và từng slope hỗ trợ | Response trong tolerance adapter documented; stable poles; unsupported disabled. |
| T04-02 | Compressor hard knee threshold −18 ratio 3:1, input −6 | −14 dB trước makeup; GR 8 dB; stereo link giữ image; dry/wet và PDC đúng. |
| T04-03 | Dynamic EQ detector event, attack/release, range 4 dB, cut/boost | Reduction magnitude ≤4 dB, hướng đúng, detector silent không duck; không click. |
| T04-04 | Multiband crossover và solo từng band | Sum/phase đúng topology; band solo audition only; band params independent. |
| T04-05 | Gate/expander, transient shaper, parallel/sidechain | Envelope đúng, hold/hysteresis, no duplicate dry; sidechain source mất→bypass/warning. |
| T05-01 | Saturation sweep oversampling; compare alias energy | Đúng gain match, alias giảm theo oversampling; drive=0 no-op theo policy. |
| T05-02 | Reverb/delay impulse across blocks, long tail | Tail không mất, dry/wet PDC, feedback stable; end fade/tail đúng policy. |
| T05-03 | Stereo M/S reconstruct; independent instruments and linked microphones | Identity ở width=100, không căn phase vô căn cứ, mono QC phát hiện vấn đề. |
| T06-01 | Singing+noise-only clip, noise floor known | NR giảm noise và giữ harmonic, artifact review, thiếu profile bypass. |
| T06-02 | Hum+fundamental trùng, clicks vs drum onset, clipped source | Không cắt fundamental hoặc drum onset tùy tiện; restoration không khẳng định phục hồi hoàn toàn. |
| T06-03 | De-reverb backend chưa verified | Disabled reason; DC offset vẫn độc lập; không fake output. |
| T07-01 | Pitch OFF, request “giọng rõ hơn”, locked manual values | Không chỉnh pitch/timing; khóa giữ nguyên, chỉ mục tiêu clarity. |
| T07-02 | Consent pitch riêng track/region, timing không consent | Pitch nếu valid, timing không đổi; nguồn/hash/region đổi làm consent không còn hiệu lực. |
| T07-03 | Unvoiced, vibrato, key ambiguity; artistic stretch | Bỏ unvoiced/confidence thấp; formant capability rõ; không lệch duration ngoài policy. |
| T08-01 | Ground truth mixture 2/4/6 stems (từng checkpoint hỗ trợ) | Exact labels, length, finite, alignment; measure SI-SDR with declared comparator; listening review. |
| T08-02 | Separation artifact, missing model, OOM | STEM_REVIEW hoặc fallback đúng scope; task separate_only không báo success nếu chỉ DSP. |
| T09-01 | Beat+vocal, multitrack 8/16/32, stereo; valid task combinations | Task đúng output manifest, no unrelated DSP, user intent/locks respected. |
| T09-02 | Two mutually masking tracks, external sidechain, cycle request | Sparse masking detector và bounded cut; routing cycle reject no mutation. |
| T09-03 | 2 automation points cùng frame, locked point, changing curve | Reject duplicate; preserve lock; smooth interpolation, PDC/chunk continuity. |
| T09-04 | Optimizer missing metrics, no improvement, failed candidate | No missing-as-zero, hard reject, choose baseline or safe plan, candidate budget enforced. |
| T10-01 | Already mastered song, silence, very short clip | Bypass/valid target, no silence gain, null metric with reason. |
| T10-02 | Reference incompatible, reference strength 0/50/100 | Compatibility warning; 0 bypass reference, bounded gain, no double master. |
| T10-03 | Target −8 LUFS would exceed GR/TP budget, limiter Off | Safe target proposal or block; independent TP gate always on. |
| T11-01 | WAV 24/16/32f, FLAC, MP3/AAC, invalid 96k MP3 | Only valid options; dither once, decode full output, true peak verified. |
| T11-02 | Destination existing export, symlink to source, disk full during temp | Confirm replacement only registered export, source protected, old output intact. |
| T11-03 | Export 3 files, cancel after 1 verified publish | Partial report + retry missing, not whole result success. |
| T12-01 | Edit while job running, change parameters after render, version restore | Immutable snapshot, stale result badge, undo/redo/cache correct; no old commit replacing new draft. |
| T12-02 | Cache cleanup, backup/restore, app migration | Only recreatable files removed, verified metadata backup, restore creates revision; rollback on migration fail. |
| T12-03 | Preset name conflict, apply preset with old consent | Explicit replace/rename; no inherited pitch/timing consent or source paths. |
| T13-01 | 145 artboards/controls, task selector, missing model, master limiter | Correct state/command/guard, one primary CTA, no duplicate refine, separate consent and output-specific choices. |
| T13-02 | Settings six tabs at each viewport; detail/model history/backup | Entire workspace, no nested panel for primary view; only confirmations modal; no clipping. |
| T14-01 | 1024×700, 1280×800, 1440×900, 1920×1080; resize with inspector/dialog | Reflow, scroll, focus preservation, readable text; no scaling whole UI. |
| T15-01 | Keyboard only, VoiceOver, Vietnamese diacritics, English long labels, 125/150% | Focus/labels/slider keyboard, accessible status, no truncation or lost action. |
| T16-01 | Every 118 event trigger + valid/invalid action context, multi-error concurrent | Correct localized text/variables, action guard, severity priority, one modal, dedup, no success before verified commit. |
| T17-01 | First run no internet; runtime ready vs missing; unsupported OS/model | Offline DSP when core ready, proper install UI, no Terminal/sudo; block unverified releases. |
| T17-02 | Download interrupted/resume, wrong SHA, invalid archive, update fail, in-use remove | Valid resume only exact artifact; quarantine corrupt, verify smoke before ready, preserve old release. |
| T18-01 | Kill worker during block, DB transaction, export rename, checkpoint replay | Reconcile journal, previous verified outputs safe, no duplicate job, safe recovery. |
| T18-02 | Model missing after install, old checkpoint unavailable, readonly project | Repair or fallback explicit; no fabricated success/reproducibility; save copy. |
| T19-01 | IPC wrong schema, duplicate idempotency key/different payload, wrong revision, traversal | Reject and no mutation; duplicate same hash returns previous response; logs redacted. |
| T19-02 | Untrusted archive/model URL/license/update signature, network traffic audit | No activation until verified, no audio/project/log upload default. |
| T20-01 | 3–5min M1 runs cold/warm, 8/16/32 tracks, DSP/AI variants | Record median/P95 time, peak footprint, pressure, swap delta, UI latency; meet approved targets or mark unsupported. |
| T20-02 | Queue 10 jobs, one heavy model, playback simultaneously, induce warning/critical | Limits enforced, checkpoint/pause/resume hysteresis; no memory growth or output-quality downgrade. |
| T21-01 | 120 distinct held-out projects, blinded A/B matched loudness | ≥80% non-inferior proposed target, no severe new artifacts, raw scores logged; separate calibration set. |

## Registry-generated tests (bắt buộc)

- Mỗi 189 parameter: min/default/max, ngoài range hai phía, NaN/Inf rejection, unit conversion, autoRange cap, conditional control disabled khi không hỗ trợ, manual lock, reset/undo, automation nếu supported, cache invalidation. Với enum test từng lựa chọn và giá trị invalid; với ref test cross-project/missing/cycle. Các band/instance có stable ID. Parameter-specific signal test theo group. 
- Mỗi command trong `ipc_commands.json`: payload hợp lệ, thiếu required, field dư, sai kiểu/enum, permission/revision/lock guard, idempotency retry, event/response state, failure recovery. Result DTO adapter-specific cần test schema thật, không trả generic success giả.
- Mỗi transition hợp lệ trong 9 axes: đúng guard + event sequence; mỗi transition không có trong matrix phải reject/no mutation; flags model in-use/version separate. Race cancel vs publish, pause/resume checkpoint, retry parent new job, stale result commit.
- Mỗi event 118 và action ID: trigger fixture, text VI/EN/placeholder escape, correct fixed choice and context, unavailable action hidden/disabled, cancel leaves state, successful transition, failure event; do not infer payload from translated text.
- Mỗi 145 artboard: map route/state/component, capture actual screenshot on all supported sizes with representative data and long labels; check focus, tab, modality, scrolling, action routing, model states and keyboard. SVG preview not runtime test. Shared dynamic controls render all fields from registry; verify all actions including not shown in single state example.

## Gate

Code/registry validation ≠ runtime acceptance. Release blocked until all mandatory tests pass on real M1, model/runtime/weight licenses + hashes pinned, UX localization/accessibility and listening tests accepted. Technical defaults calibrated and versioned. Any intentionally deferred experimental capability stays unavailable, not mocked. No 10/10 claim without evidence.


## Plugin acceptance
P01–P56 trong Plugin_Engine/PLUGIN_SPEC.md; P57–P78 trong IMPLEMENTATION_CONTRACT.md. Chạy 19 fixture tests tách riêng; không thay thế nghiệm thu thực tế.
