# Sửa R1 — ngưỡng bypass noise/breath

**Đã sửa R1 và phần phụ thuộc trực tiếp theo kế hoạch được duyệt.** Hai guard phần trăm giữ phép so sánh của bản cũ; lane hằng không bị đổi phía ngưỡng do Float32; DSP revision 4 đồng bộ trong Swift, Python và metadata QA.

Kiểm chứng: **144 ca Python, 22 ca Swift đạt**, không skip/failure trong bộ nghiệm thu cuối. Một smoke QA duy nhất dùng module Swift và worker Python đóng gói thật đã hoàn tất preview → render → QC/export → reopen. QC 10/10 gate PASS; không sửa ứng dụng đang cài hoặc DB sản xuất. Chưa commit/merge/push hoặc phát hành DMG.

Kế hoạch được duyệt: [Sửa ngưỡng bypass noise/breath](https://chatgpt.com/space/page_7c5d14db5030819199c6a44cf2c67717), [bản chụp](evidence/r1-bypass-fixes/20261218/approved-plan.md). HEAD trước/sau vẫn `df350f6455a731b41e4f4770eb135464eef04b0e`; các sửa nằm trong workspace `codex/antigravity-612-followup`.

## Vấn đề, môi trường và nguyên nhân

Trước sửa, `noise_reduction.strength` và `breath.amount` được so trực tiếp với `1e−3` dù đang dùng đơn vị phần trăm. Bản trước F1–F4 chia 100 trước khi so, tương đương ngưỡng danh nghĩa 0,1%. Vì sai đơn vị, giá trị hợp lệ 0,05% vẫn làm đổi PCM; noise profile selection với region null còn ném `effect.regionSelectionRequired`.

Môi trường kiểm tra: macOS 27.3 arm64, venv Python hiện có, Swift/Xcode và native Rubber Band `4.0.0+automix.1` hiện có. Không thêm dependency hoặc biên dịch lại native để thay metadata.

Giả thuyết chính là sai đơn vị guard; giả thuyết phụ là lane hằng làm tròn qua Float32 tại biên. Cả hai đều được tái hiện bằng assertion hành vi, không sửa validator/recipe để làm test qua.

## Tái hiện và sửa

1. Chụp baseline gồm **1.084 tệp** đang có, kể cả source untracked, và backup riêng các tệp dự kiến sửa. Không reset workspace về HEAD vì đang có nhiều sửa hợp lệ chưa commit.
2. Thêm test R1 trước khi sửa: **11 failed, 21 passed** ở các ca ngưỡng thấp/profile/lane khác. [Log red](evidence/r1-bypass-fixes/20261218/python-red.log).
3. Sau khi chỉ sửa guard, ca số sát ngưỡng xác nhận **2 failure** riêng lane hằng. Float64 `0.09999999999999998` bị Float32 làm tròn thành `0.10000000149011612`. [Log guard-only](evidence/r1-bypass-fixes/20261218/python-guard-only.log).
4. Chỉnh riêng cách lấy scalar của lane hằng cho hai key liên quan, vẫn gọi helper kiểm tra points/bounds/interpolation/smoothing. Sau đó **34 ca R1 đạt**. [Log green](evidence/r1-bypass-fixes/20261218/python-r1-green.log).

| Tệp | Thay đổi cuối |
|---|---|
| `AudioEngine/dsp.py` | Hai guard dùng `value / 100 < 1e-3`, giữ điều kiện không có control tương ứng; guard reduction dB không đổi. |
| `AudioEngine/graph.py` | Hai tham số phần trăm của lane hằng giữ giá trị gốc sau validation, tránh lượng tử Float32; nhánh động và lane của hiệu ứng khác giữ nguyên. |
| `AudioEngine/pitch_time.py`, `StudioBackend/Core/RuntimeLocator.swift`, `NativeWorkers/build_pitch_time.py` | Đồng bộ checker/metadata generator sang revision 4. |
| `NativeWorkers/build_pitch_time/bin/backend.json` và runtime QA | Metadata 4 với hash binary/library thực đã xác minh, không bịa hash hoặc sửa output lịch sử. |
| Hai tệp test hiện có | Mở rộng R1 và legacy/job/preset/mismatch, không tạo framework kiểm thử mới. |

Giữ đúng biểu thức chia 100 của bản cũ, kể cả quy tắc làm tròn Float64. Test bao gồm hai số biểu diễn được liền trước 0,1, đúng 0,1 và số liền sau; không thêm epsilon hoặc nới dung sai để che sai khác.

[Diff riêng R1](evidence/r1-bypass-fixes/20261218/implementation.diff) và [baseline](evidence/r1-bypass-fixes/20261218/baseline.json) phân biệt thay đổi đợt này với các sửa cũ.

## Bằng chứng hành vi và hồi quy

| Kiểm chứng | Kết quả |
|---|---|
| Noise/breath 0,05% | PCM sau sửa bằng chính xác đầu vào. Chênh lệch trước/sau trong fixture lần lượt 0,0003371238708496094 và 0,00003452599048614502, đúng phần xử lý ngoài ý muốn đã loại bỏ. |
| Tĩnh 0,1% và 50% | Vẫn xử lý trên fixture đủ điều kiện; khác biệt trước/sau R1 maxAbs=0. |
| Dynamic và lane khác | Scalar=0 không chặn lane strength/amount biến thiên; lane smoothing/range không vô hiệu guard scalar thấp; reduction dB vẫn độc lập. |
| Profile selection / vùng | Noise 0,05% và region null trả identity; khi cần xử lý, vùng thiếu/sai/quá ngắn vẫn trả lỗi miền hiện có. |
| Python tập trung | **144 passed**, 27,93 giây. Gồm R1, F1–F4, DSP controls, preview, snapshot graph và export publication. [Log](evidence/r1-bypass-fixes/20261218/python-focused.log) |
| Swift tập trung | **22 ca riêng biệt đạt = 11 XCTest + 11 Swift Testing**. Bao gồm 3 test R1 mới, legacy2/3/missing, queue, preset/automation/locks, publication, snapshot và A/B. [Log](evidence/r1-bypass-fixes/20261218/swift-focused.log) |
| Matrix sau assertion cuối | Chạy lại đúng một ca matrix để xác nhận queue.resume không đổi stamp các job failed/cancelled/partial; không cộng lần chạy lặp vào 22 ca. [Log](evidence/r1-bypass-fixes/20261218/swift-matrix-final.log) |

[Probe Python đóng gói](evidence/r1-bypass-fixes/20261218/probe_r1_runtime.py), [kết quả](evidence/r1-bypass-fixes/20261218/runtime-python.json). Probe mới assert hành vi đúng và exit khác 0 nếu sai; không dùng exit code của probe review cũ làm bằng chứng đã sửa.

## Job, dữ liệu liên kết và publish

Matrix tự động đã chạy cho **queued, paused, preflight, running, pausing, cancelling, failed, cancelled, partial, completed**. Reconcile giữ hold và stamp cũ; queued cần queue.resume, paused dùng Resume, failed/cancelled/partial dùng Retry tạo job con. Preflight/running gián đoạn thành failed; pausing thành paused; cancelling thành cancelled. Không sửa scheduler hoặc schema.

Ca từ chối kết quả worker cố ý trả stamp3 xác nhận request thực là4, job failed với `processing.invalidWorkerResult` và không tạo version/artifact/QC chính thức. Job stamp3 đến coordinator4 bị `processing.backendReviewRequired` trước gọi worker. Fixture này chỉ chứng minh nhánh lỗi, không dùng làm bằng chứng smoke thành công.

Ca shutdown có kiểm soát giữ snapshot/sources và chuyển active job về paused; khởi động coordinator mới giữ recoveryHold. Ca Retry giữ parent/snapshot/source bindings, không copy result cũ; queue.resume chỉ thay queued/paused. Frozen snapshot và artifact hoàn tất không được viết lại.

Round-trip thật qua IPC → snapshot/preset apply → DB connection mới giữ giá trị 0,05, ID/target, automation point/lock, region và hash nguồn. `integrity_check=ok`, `foreign_key_check` rỗng. Các guard param lock/IPC schema được giữ: fixture ban đầu đã sai thứ tự khóa và thiếu trường intent, sau đó được sửa ở test; không nới bảo vệ sản phẩm để làm xanh.

## Runtime QA và một smoke tích hợp

Bundle QA: `/private/tmp/automix-r1-bypass-20261218/AutoMixStudio R1 QA.app`. **216/216 tệp runtime khớp workspace**, checker Swift và Python đều trả revision4. Native binary/library giữ nguyên hash trước sửa. Python chạy bằng executable đóng gói, PATH chỉ `/usr/bin:/bin:/usr/sbin:/sbin`, không dùng Homebrew/repo fallback.

Cả Swift/Python từ chối revision3 và hash sai bằng mismatch, từ chối thiếu backend bằng unavailable trên bản sao cách ly. [Swift check](evidence/r1-bypass-fixes/20261218/runtime-swift-check.log), [Swift negative](evidence/r1-bypass-fixes/20261218/runtime-swift-negative.json), [Python runtime](evidence/r1-bypass-fixes/20261218/runtime-python.json).

Smoke dùng harness QA liên kết **module Swift sản phẩm vừa build**, cùng runtime đóng gói; thực hiện import qua token/IPC, effect manual 0,05, lane hằng locked, preset, preview, queue, worker thật, QC, xuất WAV và reopen. **Không nhận đã smoke toàn bộ điều hướng GUI.** Trong lúc chạy harness, bundle tạm chọn executable QA; sau đó khôi phục main `AudioStudioApp` vừa build và ký lại đúng thứ tự. Kiểm tra cuối `codesign --verify --deep --strict` exit0. [Manifest/signature](evidence/r1-bypass-fixes/20261218/package-verification.json).

Kết quả luồng duy nhất:

- QC **10/10 gate PASS**, integrated loudness **−14,0000003 LUFS**; export completed và trỏ đúng version đã render.
- Preview bằng crop full render, **maxAbs=0**; bản đối chứng cùng graph tắt hai effect cũng bằng full output, **maxAbs=0**. Đây là phép đối chứng trên cùng fixture, không chạy thêm luồng người dùng thứ hai.
- Nguồn và completed export giữ SHA256; completed version không đổi sau reopen; snapshot/preset/automation còn dữ liệu phân số, DB integrity/FK đạt.

[Log smoke thật](evidence/r1-bypass-fixes/20261218/runtime-smoke.log), [postconditions và QC có cấu trúc](evidence/r1-bypass-fixes/20261218/smoke-postconditions.json), [harness](evidence/r1-bypass-fixes/20261218/R1RuntimeProbe.swift).

## Phạm vi, ngăn tái phát và giới hạn

Chỉ **5 tệp mã sản phẩm và 2 tệp test có sẵn** đổi trong baseline, cộng metadata runtime sinh ra và báo cáo/evidence mới. **1.077 tệp baseline khác giữ nguyên hash**; không có tệp sửa ngoài allowlist. UI, schema/registry, A/B, role, Routing, plugin/model policy và SecurityBookmarkStore giữ nguyên mã. [Scope/hash](evidence/r1-bypass-fixes/20261218/scope-verification.json).

Không chạy lại23 native/M7 hoặc toàn bộ GUI vì native/security code không đổi; không nhận kết quả cũ là ca chạy mới. Lỗi compile/fixture ban đầu và việc ký lại bundle sau thay Info.plist được tách khỏi kết quả nghiệm thu cuối. Không còn failure/skip/blocked chưa giải thích trong phạm vi R1.

Đây là kiểm chứng trên macOS27.3 arm64 và fixture QA, không phải chứng nhận mọi thiết bị/plugin. Gói QA ký ad hoc, chưa tạo DMG hoặc notarize. [Lệnh và exit code](evidence/r1-bypass-fixes/20261218/execution.json), [tổng hợp](evidence/r1-bypass-fixes/20261218/summary.json).
