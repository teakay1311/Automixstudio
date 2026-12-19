Khôi phục đúng ngưỡng bỏ qua noise/breath để dự án đang lưu cho kết quả tương thích, đồng thời giữ các sửa F1–F4 và automation liên tục đã hợp lệ. Đây là kế hoạch sửa riêng R1; chưa sửa mã, chạy test/probe, build hoặc thay dữ liệu dự án.

# 1. Căn cứ và kết quả cần đạt

Review `docs/REVIEW_F1F4_2026-12-18.md` và `docs/evidence/f1f4-review-2026-12-18/findings.json` xác nhận hai guard trong `AudioEngine/dsp.py` so nhầm đơn vị. Giá trị phần trăm trước đây được chia 100 trước khi so với 1e−3; bản hiện tại so trực tiếp nên hạ ngưỡng từ 0,1% xuống 0,001%.

Các bằng chứng đã có: noise strength=0,05% lệch PCM 0,0003371238708496094; breath amount=0,05% lệch 0,00003452599048614502; noise profile selection với region null chuyển từ bỏ qua thành `effect.regionSelectionRequired`. Đây là số đo của lượt review trước, chưa chạy lại trong lúc lập kế hoạch.

| Trường hợp | Hành vi cần giữ sau sửa |
|---|---|
| Strength/amount tĩnh nhỏ hơn 0,1% | Trả PCM bằng chính xác đầu vào, latency=0; không vào bước học profile/detector. |
| Tĩnh bằng hoặc lớn hơn 0,1% | Tiếp tục thuật toán hiện tại và validation vùng khi cần xử lý; không đổi `<` thành `<=`. |
| Lane hằng điều khiển strength/amount | Tương đương scalar cùng giá trị, kể cả số sát ngưỡng. |
| Lane biến thiên điều khiển chính strength/amount | Giữ xử lý liên tục hiện tại; scalar=0 không được chặn lane. Không thêm ngưỡng bật/tắt tại từng sample/hop. |
| Chỉ lane khác hoạt động, còn scalar strength/amount dưới 0,1% | Vẫn bỏ qua; ví dụ noise có lane smoothing hoặc breath có lane range. |

# 2. Phạm vi được yêu cầu và đề xuất kỹ thuật

Yêu cầu đã xác định: sửa R1, giữ chỉnh sửa hợp lệ và dữ liệu liên kết, không thêm tính năng. Cách triển khai dưới đây là đề xuất để người dùng duyệt cùng kế hoạch.

**Đề xuất A — sửa đúng hai guard phần trăm.** Tại `AudioEngine/dsp.py:746` và `:875`, khôi phục phép so sánh theo đơn vị chuẩn hóa `value / 100 < 1e−3`; giữ điều kiện không có control tương ứng. Giữ nguyên guard `noise_reduction.reduction` tính bằng dB ở dòng 745, vì đại lượng đó không phải phần trăm.

**Đề xuất B — bảo vệ lane hằng sát ngưỡng khi kiểm chứng cho thấy cần.** `AudioEngine/graph.py:503–507` đang lấy mẫu envelope Float32 để thu lane hằng thành scalar. Số Float64 ngay dưới 0,1 có thể bị làm tròn vượt ngưỡng; đây là rủi ro từ đọc mã, chưa được chạy probe xác nhận trong lượt lập kế hoạch.

Khi triển khai, kiểm tra giá trị ngay dưới/đúng/ngay trên 0,1 cho scalar và lane hằng. Nếu có sai khác, chỉ chỉnh cách lấy giá trị scalar hằng của hai key `noise_reduction.strength` và `breath.amount`: vẫn thực hiện validation hiện có đối với points, bounds, interpolation và smoothing, rồi dùng giá trị gốc hợp lệ thay cho bản đã lượng tử Float32. Không đổi helper envelope, nhánh động hoặc cách thu lane của pitch/hiệu ứng khác.

**Đề xuất C — đồng bộ DSP revision 3→4.** Sửa R1 thay đổi kết quả của cùng recipe. Nếu giữ revision 3, guard stamp hiện có không phân biệt được worker/job trước và sau sửa. Tăng revision theo cơ chế sẵn có giúp giữ liên kết giữa frozen snapshot và lần xử lý thực tế; không cần đổi chính sách job hoặc hỏi lại lựa chọn Resume/Retry đã chốt.

# 3. Tệp cần sửa, phần chỉ cần kiểm chứng

| Tệp/thành phần | Điều chỉnh đề xuất | Ranh giới |
|---|---|---|
| `AudioEngine/dsp.py` | Hai guard phần trăm. | Không đổi STFT, detector, smoothing, fade, vùng, consent hoặc thứ tự chain. |
| `AudioEngine/graph.py` | Chỉ chỉnh scalar lane hằng của hai key nếu ca sát ngưỡng xác nhận mismatch. | Giữ validation và mọi đường automation khác. |
| `AudioEngine/pitch_time.py`, `AudioStudioUI/Sources/StudioBackend/Core/RuntimeLocator.swift`, `NativeWorkers/build_pitch_time.py` | Đồng bộ giá trị revision hiện hành 3→4. | Giữ native version, binary/library hash khi byte artifact không đổi. |
| Metadata `NativeWorkers/build_pitch_time/bin/backend.json` và runtime QA | Ghi revision 4 tương ứng với source/checker, xác minh hash artifact thực. | Không biên dịch lại native chỉ để đổi metadata, không sửa metadata của output lịch sử. |
| `AudioEngine/tests/test_f1f4_regressions.py` | Thêm ca R1 và cập nhật kỳ vọng stamp, tái dùng fixture/helper hiện có. | Test tự chứa, không phụ thuộc đường backup tạm `/private/tmp` để chạy lâu dài. |
| `AudioStudioUI/Tests/StudioBackendTests/AntigravityRemediationTests.swift` | Thêm revision 3 vào dữ liệu legacy, kỳ vọng kết quả Resume/Retry là revision 4. | Giữ các ca revision 2/thiếu stamp và các assertion frozen input. |

`ProcessingJobs.swift`, `Storage/RenderJobs.swift`, worker protocol và snapshot/preset reader chỉ cần kiểm chứng theo thiết kế hiện có; chưa có bằng chứng cần sửa logic ở đó. UI, registry, schema, routing, A/B, role, plugin/model và export giữ nguyên mã trừ khi có lỗi trực tiếp được tái hiện và báo rõ trước khi mở rộng.

# 4. Bất biến dữ liệu và công việc cũ

Luồng dữ liệu vẫn là IPC/preset → effect và automation lưu bằng ID/giá trị gốc → snapshot đóng băng → graph → DSP tạm thời → preview/render → QC/export. Thay guard không được ghi ngược giá trị tính toán vào DB.

- Giữ ID asset/track/effect/lane/target, giá trị phân số, frame, points/locks, mode, offset, interpolation/smoothing và thứ tự chain. Không làm tròn 0,05 thành 0 để che lỗi.

- Giữ byte/SHA256 nguồn, sourceHash/consent/region, snapshot cũ, preset, routing và plugin/model binding. Không migration hoặc thay validator để loại dữ liệu hợp lệ.

- Giữ hash, đường dẫn, QC và lịch sử của completed output/version/export. Chỉ lần xử lý mới dùng DSP revision 4.

- Job chưa hoàn tất có revision 3, revision 2 hoặc thiếu stamp tiếp tục theo policy giữ việc cũ; không tự chạy chỉ vì nâng DSP. Resume/Retry/queue.resume rõ ràng mới chạy lại từ frozen input bằng DSP hiện hành, không dùng intermediate cũ.

- Không coi mọi mismatch phải nằm paused: cơ chế hiện có có thể đưa job sang failed. Điều kiện bắt buộc là mismatch không dispatch xử lý sai stamp hoặc publish kết quả sai; frozen input và đường khôi phục hiện có vẫn còn.

# 5. Ma trận kiểm chứng tập trung

| Nhóm | Ca cần có | Điều kiện đạt |
|---|---|---|
| Guard scalar | Cả hai hiệu ứng với 0; 0,0005; 0,001; 0,05; 0,099; 0,1; 0,101. | Dưới 0,1 trả PCM chính xác và latency=0. Từ 0,1 dùng fixture có thể hiện tác dụng để chứng minh không bypass nhầm. |
| Lane hằng và độ chính xác | Cùng bộ giá trị, thêm số biểu diễn được ngay dưới/ngay trên 0,1; scalar so lane hằng, kể cả lane bắt đầu sau frame 0 theo quy tắc hiện có. | Phân loại bypass cùng phía ngưỡng; scalar/hằng maxAbs≤1e−6; trường hợp no-op bằng chính xác đầu vào. Không bỏ validation khi sửa độ chính xác. |
| Lane biến thiên và lane khác | Strength/amount từ 0 lên mức có tác dụng, tham số tĩnh=0; đường động gần 0 giữ hành vi hiện tại; chỉ smoothing/range có lane còn scalar thấp. | Lane biến thiên đúng key vẫn tác động; lane khác không vô hiệu guard scalar; không tạo cổng bật/tắt mới từng sample/hop. |
| Guard reduction độc lập | Noise reduction tĩnh=0, không có lane reduction, strength có lane. Đồng thời giữ ca reduction có lane từ 0 lên mức có tác dụng. | Ca đầu vẫn bỏ qua; ca sau không bị scalar reduction=0 chặn. Không đổi đơn vị dB. |
| Profile/vùng và mode | Noise profile selection, region null/sai/quá ngắn, strength 0,05 so 0,1; breath vùng hợp lệ và biên; mode off/bypass, lane off/rỗng. | Noise 0,05 bỏ qua trước bước profile; khi cần xử lý vẫn lỗi miền hiện có với vùng không hợp lệ. Breath ngoài vùng bằng chính xác; off/bypass giữ nguyên. |
| Tương thích F1–F4 | Ca hiện có cho pitch/noise/breath, offset, preview bằng crop full render, consent và downmix. Phân bổ mono/stereo, 44,1/48/96 kHz, không nhân mọi tổ hợp. | Không tái phát bốn lỗi gốc; trường hợp vốn xử lý từ 0,1 trở lên giữ output trong maxAbs≤1e−6 so bản trước đợt sửa R1. |
| Stamp/job/publish | Job missing/revision2/revision3, job mới4; Resume/Retry/queue.resume; request hoặc result sai stamp. | Không tự chạy job cũ; thao tác rõ ràng dùng4, giữ snapshotHash/sources; mismatch không publish; completed output giữ hash. |
| Dữ liệu round-trip | Một fixture giá trị phân số qua IPC → snapshot/preset → reopen, có điểm/lock/region; dùng DB QA riêng. | Giá trị, ID, binding và hash giữ nguyên; integrity_check=ok, foreign_key_check rỗng; CAS/replay không tạo bản trùng. |

Không dùng riêng exit code 0 của probe review làm tiêu chí đạt: probe cũ được viết để quan sát lỗi và có thể trả 0 khi tìm thấy lỗi. Test mới phải có assertion hành vi đúng, thất bại trước sửa và đạt sau sửa. Giữ evidence review cũ nguyên trạng; kết quả sửa mới lưu ở thư mục riêng.

Chạy đúng bộ kiểm tra tối thiểu dưới đây một lượt sau sửa. Chỉ mở rộng hoặc chạy lại nhóm bị ảnh hưởng khi có failure, assertion chưa được chứng minh, thay đổi mới hoặc hash ngoài dự kiến; không lấy số lượng ca đạt thay cho hành vi cần nghiệm thu.

## 5.1. Lệnh, selector và assertion bắt buộc

Các lệnh sau chỉ được chạy khi người dùng yêu cầu triển khai. `qa_root`, `evidence_root` và `qa_runtime` là các đường dẫn tuyệt đối được ghi lại trong manifest của lượt thực thi: QA root mới dưới `/private/tmp`, evidence mới dưới `docs/evidence/r1-bypass-fixes/<run-id>`, runtime trong bundle QA. Không dùng lại DB thật hoặc ghi đè evidence review cũ.

**R1 trước sửa:** thêm các ca `test_r1_*` vào `AudioEngine/tests/test_f1f4_regressions.py`, rồi chạy từ repo:

```sh
AudioEngine/.venv/bin/python -m pytest AudioEngine/tests/test_f1f4_regressions.py -k r1 -q
```

Phải có test được chọn và thất bại đúng hành vi R1, không nhận lỗi import/runtime làm bằng chứng tái hiện. Kiểm tra sát ngưỡng của lane hằng quyết định có cần sửa graph; nếu không tái hiện thì không sửa graph.

**Python sau sửa:** từ repo, chạy một lượt:

```sh
AudioEngine/.venv/bin/python -m pytest \
  AudioEngine/tests/test_f1f4_regressions.py \
  AudioEngine/tests/test_registered_dsp_controls.py \
  AudioEngine/tests/test_preview_region.py \
  AudioEngine/tests/test_snapshot_graph.py \
  AudioEngine/tests/test_export_publication.py -q
```

Bộ này bao phủ R1, F1–F4, envelope/region/consent, preview và publish/export. Giữ nguyên ngưỡng assertion: no-op bằng PCM chính xác, scalar/hằng và preview/crop maxAbs≤1e−6, shape/frame/latency đúng, nguồn/snapshot không đổi. Ca bằng/lớn hơn 0,1 chỉ đòi có tác dụng trên fixture đủ điều kiện, không bị guard reduction=0, mode off hoặc thiếu tín hiệu mục tiêu chặn.

**Swift sau sửa:** từ `AudioStudioUI`, dùng QA root riêng và cache Clang/Swift dưới `/private/tmp`. Chạy một lệnh có filter xác định:

```sh
env AUTOMIX_QA_ROOT="$qa_root" \
  CLANG_MODULE_CACHE_PATH="$qa_root/clang-cache" \
  SWIFT_MODULECACHE_PATH="$qa_root/clang-cache" \
  swift test --disable-sandbox --filter \
  'testLegacyUnfinishedJobsWaitForExplicitResumeAndKeepFrozenInputs|testR21FailedAndCancelledCheckpointsCreateNewAttemptWhilePausedResumesInPlace|testF18QueuePersistsReorderEditAndResumeAcrossManagers|testF11RenderPublicationAndInjectedDatabaseFailurePreservePreviousVersion|testF01CoordinatorProtectsSourceOfAnotherProject|testSchedulerRecoveryFailureReleasesOwnershipAndCanRetry|testF42PresetRoundTripAppliesNativeEffectsAndIntentAtomically|testAutomationScopeBoundsDuplicateAndLockedPoints|SnapshotDependencyTests|PlaybackLoudnessPairTests|PreviewPairTests|testR1Bypass'
```

Mở rộng ca legacy hiện có để bao phủ bảng trạng thái ở mục5.2 bằng fixture DB/coordinator gọn. Bổ sung trong `AntigravityRemediationTests.swift` các ca dự kiến mang tiền tố `testR1Bypass` cho round-trip giá trị phân số và worker-result sai stamp; đây là test dự kiến thêm, chưa phải ca đã có hoặc đã chạy. Không mô tả result mismatch là đã được test sẵn.

Selector Swift trên giữ các ca preset/automation/locks, nguồn liên dự án, publication thất bại, scheduler recovery, A/B và snapshot phụ thuộc. Các kiểm tra trạng thái dùng tự động hóa ở mức DB/coordinator; không dựng một smoke GUI cho từng state. Lỗi môi trường phải tách riêng, sửa cấu hình QA tối thiểu rồi chạy lại đúng nhóm bị chặn; skip/blocked không được tính pass.

## 5.2. Bảng trạng thái job và nâng DSP 3→4

Đây là hành vi hiện có từ `Storage/RenderJobs.swift` và `Core/ProcessingJobs.swift`, không phải thiết kế scheduler mới. Reconcile diễn ra sau khi giữ scheduler lock. Nó không tự đổi stamp của job cũ thành4.

| Trạng thái trước restart do gián đoạn | Sau reconcile | Điều kiện chạy tiếp bằng DSP4 |
|---|---|---|
| queued | Giữ queued; recoveryHold=true, resumeRequested=false | `queue.resume` rõ ràng tiếp tục toàn hàng đợi queued/paused. Không dùng `processing.resume` cho queued. |
| paused | Giữ paused; hold=true, resume=false | `processing.resume` hoặc `queue.resume`; giữ cùng job ID. |
| preflight / running | failed, message=`processing.interrupted`; hold=true | `processing.retry` tạo job con mới. |
| pausing | paused, message=`processing.interruptedRestartPhase`; hold=true | Resume hoặc queue.resume; giữ cùng ID. |
| cancelling | cancelled; hold=true | Chỉ Retry rõ ràng mới tạo job con. |
| failed / cancelled | Giữ nguyên; không thuộc tập reconcile, không được claim theo state | Retry tạo job con; không tự đặt lại kết quả. |
| partial | Giữ version/QC/output hiện có | Nếu Retry được yêu cầu thì tạo job con, không ghi đè version partial. |
| completed | Giữ version/QC/output hoàn tất | Resume/Retry không hợp lệ; không tự tính lại. |

Shutdown QA bình thường khác crash: dừng coordinator có thể đưa job hoạt động về paused với thông báo `processing.pausedRestartPhase`. Do đó kiểm tra riêng một lần shutdown có kiểm soát và fixture trạng thái tồn lại sau crash; không ép mọi job về paused. Chỉ dừng scheduler/worker QA do lượt triển khai sở hữu trước khi thay source/metadata/bundle QA, không thay nóng runtime đang chạy và không tự dừng ứng dụng thật của người dùng.

Resume chỉ nhận paused, nếu sai trả `processing.notPaused`; giữ ID/snapshotHash/sources và cập nhật stamp4, hold=false, resumeRequested=true. Retry chỉ nhận failed/cancelled/partial, giữ giới hạn attempt≤3 và lỗi `processing.notRetryable` / `processing.retryLimit`; tạo ID và parent link mới, giữ sources/pluginSources/modelSources/outputRequirements/job_models, không copy result/version cũ. `queue.resume` tác động mọi job queued/paused theo hàng đợi hiện có, không phải lệnh cho riêng một ID.

Trước thao tác rõ ràng, assert không claim/dispatch job cũ. Sau Resume/Retry/queue.resume, assert đúng state/flags/stamp/ID và snapshotHash/source bindings. Với completed/partial, so hash artifact/version/QC trước/sau; dữ liệu export đã hoàn tất giữ nguyên. Export chưa hoàn tất vẫn theo `recoverInterruptedExports()` hiện có, không hứa lịch sử công việc chưa xong tuyệt đối bất biến.

| Điểm chặn | Kết quả phải kiểm chứng |
|---|---|
| Job stamp3 lọt đến coordinator DSP4 | `processing.backendReviewRequired` trước gọi worker; có thể chuyển failed vì guard nằm sau transition running; không publish. |
| Request sai stamp tới worker | `processing.pitchBackendMismatch`, không tạo output chính thức. |
| Worker-result sai stamp | Coordinator từ chối trước publish; thông thường `processing.invalidWorkerResult` khi worker không cung cấp lỗi khác. Không tạo version/artifact chính thức, giữ bản trước. |
| Staging/journal khôi phục | Giữ kiểm tra journal jobId và `processing.directoryContainsLinkedSource`; không tái dùng intermediate, không nới guard để test qua. |

Không nhân mọi tổ hợp state×stamp. Bao phủ mọi nhánh state bằng một matrix revision3; dùng ca paused/failed hiện có cho missing/revision2; kiểm tra dữ liệu job mới4. Một integration thật ở mục5.3 chứng minh đường thành công; negative mismatch được phép dùng worker fixture có kiểm soát để kiểm tra guard, không dùng fixture đó làm bằng chứng smoke thành công.

## 5.3. Runtime QA và một smoke duy nhất

Chuẩn bị đúng một bundle QA riêng sau khi sửa, tái sử dụng cách đóng gói/harness QA hiện có. Swift module/binary phải build từ source mới, runtime Python và metadata phải khớp source đã kiểm tra; không chỉ đổi backend.json bên cạnh executable Swift còn hardcode revision3. Không thêm cờ self-test hoặc API vào sản phẩm chỉ để phục vụ kiểm chứng.

Kiểm tra manifest và lưu đường dẫn thực của Bundle resources, Python executable, module `dsp.py` / `pitch_time.py` đã import, backend.json và binary/library. Cả Swift `RuntimeLocator.processingBackend` lẫn Python `backend_stamp()` phải trả cùng stamp revision4; không vô tình fallback sang repo/Homebrew. Mọi source được đóng gói phải khớp hash workspace; native version/hash chỉ giữ nguyên khi byte thực sự không đổi. Chạy `codesign --verify --deep --strict` cho bundle QA sau khi đóng gói/ký theo quy trình QA đang có.

Probe Python runtime là artifact kiểm chứng dự kiến lưu trong evidence mới, không phải tính năng sản phẩm. Lệnh cụ thể sau khi probe được viết lúc triển khai:

```sh
env PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$qa_runtime" \
  "$qa_runtime/AudioEngine/.venv/bin/python" \
  "$evidence_root/probe_r1_runtime.py"
```

Probe phải assert module thực sự nạp từ bundle, kiểm tra no-op0,05 và mốc0,1, in stamp/path/hash và exit khác0 khi assertion sai. Không chạy lại nguyên probe review cũ vốn mong tìm thấy lỗi; không sửa evidence cũ để làm xanh kết quả.

Một bản sao runtime/metadata dùng riêng cho negative tests lần lượt chứa revision3 hoặc hash sai: cả checker Swift/Python phải từ chối theo lỗi mismatch hiện có; bản thiếu backend ở mọi đường candidate được cấu hình báo unavailable; backend có mặt nhưng sai revision/hash phải báo mismatch. Không đổi metadata của runtime QA chính hay source để làm negative test. Các lỗi này được ghi rõ là kết quả từ chối mong đợi.

**Một smoke tự động duy nhất trên QA riêng:** import fixture có giá trị phân số qua IPC → snapshot/preset → preview → render bằng worker thực → QC/export → reopen. Tái sử dụng ca queue/export và harness hiện có, không chạy lại ca queue/export như một smoke thứ hai. Với hai effect manual strength/amount0,05, noise profile selection/region null phải đi qua guard đúng; so với bản đối chứng cùng graph không áp hai effect. Các test DSP riêng vẫn chịu trách nhiệm assertion PCM bằng chính xác ở ngưỡng thấp.

Trong smoke, ghi stamp4 từ Swift, request và response worker; nguồn/hash/snapshot/ID/lock/region/offset và binding trước/sau; frame/alignment preview; version thực được export; DB integrity_check=ok và foreign_key_check rỗng sau reopen. Baseline A và gain monitor A/B không được ghi vào recipe/output. Giữ completed output đối chứng nguyên hash. QC phản ánh fixture/hợp đồng thực tế, không ép PASS bằng thay tham số hoặc nới gate.

Không mở picker M7, chạy lại23 native hay smoke toàn GUI khi security/native code giữ nguyên. Nếu môi trường không chạy được bundle/CoreAudio hoặc không hoàn tất ca bắt buộc, báo blocked với lệnh/lỗi thật và dừng nghiệm thu; không thay bằng kết quả working-tree rồi gọi đó là kiểm chứng bundle.

## 5.4. Evidence và giới hạn mở rộng

Tại `evidence_root`, lưu baseline/diff riêng R1, source/runtime/native manifest, Python/Swift log kèm selector/exit code/số ca được chọn, kết quả runtime JSON, bảng state trước/sau và DB/source/output hash. Giữ log red trước sửa riêng với green sau sửa; không nhận test đã pass chỉ vì runner chọn0 ca. Kiểm tra hash cả tệp untracked và chứng minh các sửa F1–F4, A/B/role/Routing/plugin/model ngoài allowlist không bị thay đổi.

Chỉ mở rộng test khi có failure chưa giải thích, file/hành vi mới bị tác động hoặc hash artifact thay đổi. Native/security source đổi ngoài dự kiến phải báo và chốt phạm vi trước; không tự nhận được phép sửa ngoài R1. Đầu ra bàn giao phải chỉ rõ điều đã chạy, evidence được tái dùng và giới hạn nền tảng.

# 6. Trình tự triển khai sau khi được duyệt

1. **Chụp baseline và tạo ca thất bại — 10–15 phút.** Lưu diff/hash gồm cả tệp untracked đang có, chuẩn bị QA root mới và fixture đối chứng. Thêm test R1 theo mục5.1 và tái hiện biên lane hằng; giữ số đo/hash trước sửa, không dùng DB sản xuất.

2. **Sửa guard và phần lane hằng cần thiết — 10–15 phút.** Sửa đúng hai guard; chỉ điều chỉnh độ chính xác hằng nếu test chứng minh cần. Hoàn tất khi ca R1 đạt và lane động/lane khác không bị chặn sai; giữ STFT, detector và guard reduction dB.

3. **Đồng bộ revision và job — 15–20 phút.** Dừng riêng scheduler/worker QA đang sở hữu trước khi cập nhật runtime; đồng bộ source/checker/metadata revision4, xác minh native hash. Mở rộng test legacy3 theo bảng state và bổ sung result-mismatch; giữ scheduler, schema và lịch sử hoàn tất.

4. **Kiểm chứng tích hợp gọn — 20–30 phút.** Chạy đúng các lệnh/filter ở mục5.1, kiểm tra bundle/runtime theo5.3 và một smoke tự động preview→render→QC/export→reopen. Matrix state là ca DB/coordinator tự động, không tạo thêm smoke GUI. Test blocked/fail chưa giải thích làm dừng nghiệm thu.

5. **Review diff và bàn giao — 5–10 phút.** Đối chiếu allowlist tệp, hash, kết quả và giới hạn. Bàn giao patch trong phạm vi, bảng trước/sau, lệnh/cwd/runtime/exit code, kiểm tra DB và mọi failure/skip chưa giải thích.

Ước lượng tổng **60–90 phút** khi runtime và QA có sẵn. Phần tăng so bản nháp dành cho xác minh runtime đóng gói và matrix job rõ ràng, không tăng số smoke. Đây là ước lượng cho thực thi sau khi được duyệt; chưa chạy các bước này.

# 7. Điều kiện hoàn tất, dừng và rollback

Hoàn tất khi: guard và mốc0,1 đúng; scalar/lane hằng tương đương; lane động giữ tác dụng; F1–F4 không tái phát; matrix state/job và request/result mismatch đạt; bundle Swift/Python/metadata cùng revision4; dữ liệu round-trip, nguồn và completed output giữ bất biến. Mọi ca bắt buộc phải chạy và đạt; blocked/skip hoặc runner chọn0 ca không được tính pass. Diff chỉ thuộc allowlist và phần phụ thuộc đã nêu; tối đa một smoke.

Dừng nghiệm thu nếu nguồn/output completed đổi hash, mất ID/lock/consent/snapshot, mismatch vẫn publish, hoặc ca sát ngưỡng còn lệch. Lỗi trực tiếp của R1 được xử lý trong phạm vi kế hoạch; phát hiện độc lập phải báo bằng chứng trước khi mở rộng.

Rollback chỉ phần diff của đợt R1 theo baseline vừa chụp, giữ các sửa hợp lệ cũ và tệp untracked. Không reset/clean cả workspace. Nếu QA đã tạo job revision4, giữ job/frozen input/output và không hạ stamp để chạy lại bằng DSP cũ.

Không nằm trong đợt này: tính năng mới, giao diện mới, thay ngưỡng/cơ chế DSP khác, dependency/migration, sửa A/B/role/Routing, build DMG, thay app đang cài, commit/merge/push/release.

# 8. Quyết định chờ duyệt

Không còn câu hỏi nghiệp vụ bắt buộc: ngưỡng cũ, quy tắc automation và policy job đều đã có căn cứ trong mã hoặc các quyết định trước. Đề xuất duyệt cùng kế hoạch: hai guard phần trăm, phần lane hằng chỉ khi có tái hiện, và đồng bộ revision3→4 bằng cơ chế job hiện có.

Chưa triển khai; người dùng cần yêu cầu thực hiện rõ ràng sau khi duyệt. Các kết quả 212 Python/150 Swift và số đo R1 được trích từ lượt review trước; lượt lập kế hoạch này chỉ đọc mã/tài liệu và hoàn thiện brief.

# 9. Tự đánh giá bản kế hoạch

**Tự đánh giá bản hoàn thiện: 10/10 về độ đầy đủ thông tin và khả năng triển khai trong phạm vi R1.** Ba khoảng thiếu của bản9,3 đã được đưa vào yêu cầu kiểm chứng cụ thể ở mục5.1–5.4; điểm này không phải xác nhận ứng dụng đã được sửa hoặc đã qua nghiệm thu.

| Tiêu chí | Điểm | Căn cứ của bản hoàn thiện |
|---|---:|---|
| Nguyên nhân và cách sửa | 2/2 | Hai guard phần trăm, giữ reduction dB/dynamic; graph chỉ chỉnh khi có tái hiện. |
| Phạm vi và sửa hợp lệ | 2/2 | Allowlist, không feature/dependency/migration, giữ diff cũ và rollback riêng R1. |
| Dữ liệu và job | 2/2 | Bảng state/restart/shutdown, Resume/Retry/queue.resume, frozen input, completed history và guard nguồn. |
| Nghiệm thu có bằng chứng | 2/2 | Lệnh/filter bắt buộc, assertion PCM, mismatch, bundle Swift/Python4 và manifest/hash/DB. |
| Hiệu quả và bàn giao | 2/2 | Một smoke, matrix tự động, chỉ mở rộng khi có căn cứ, 60–90 phút và báo blocked trung thực. |

Các khoảng thiếu đã được xử lý trong nội dung chính:

1. Mục5.1 chốt lệnh/selector, assertion và điều kiện mở rộng; mục5.4 chốt evidence và không nhận runner chọn0 ca.

2. Mục5.2 mô tả từng state job và thao tác đúng theo mã hiện có, kể cả shutdown bình thường khác crash; không đổi chính sách scheduler.

3. Mục5.3 xác minh Swift/Python/metadata revision4 từ bundle QA, negative mismatch trên bản sao và một smoke tích hợp duy nhất.

Không còn lựa chọn nghiệp vụ bắt buộc cần chốt. Kế hoạch vẫn chờ người dùng yêu cầu triển khai rõ ràng; việc đồng ý cập nhật tài liệu không phải phê duyệt sửa code. Mọi phát hiện ngoài phạm vi R1 phải báo bằng chứng trước khi mở rộng.
