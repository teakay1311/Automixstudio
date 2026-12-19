# Sửa các tồn đọng Antigravity — 19/12/2026

Đã triển khai 9 nhóm tồn đọng và xóa đúng 1 nhánh preview dư theo [kế hoạch được duyệt](https://chatgpt.com/space/page_5cd8a04a6de081918db25b0da4360c71). Kiểm chứng có **193 ca Python và 70 ca Swift riêng biệt đạt**, gồm kiểm thử tích hợp dữ liệu và 2 lần smoke render (lần cuối đạt). Không thêm tính năng, dependency, migration hoặc thay thuật toán DSP; giữ revision 4 và backend `4.0.0+automix.1`.

Các sửa nằm trên `codex/antigravity-612-followup`, HEAD vẫn `df350f6455a731b41e4f4770eb135464eef04b0e`. Chưa commit, merge, phát hành hoặc tạo DMG. Baseline gồm cả công việc chưa commit/untracked trước đợt này; không dùng HEAD để ghi đè các sửa đó.

## Thay đổi và bằng chứng theo từng mục

| Mục | Điều chỉnh | Kiểm chứng |
|---|---|---|
| 1. Routing legacy | `RoutingGraph.validateDSPBindings` dùng `NativeEffectState.read` để lấy source của offset/parallel, giữ modern precedence, mode off và strictEffects. | Hai loại effect, legacy hợp lệ/mất/self/cycle/null/off, modern null/string ghi đè legacy; preset remap, string-region snapshot và validation liên quan đạt. |
| 2. Null source | `LiveEffectItem.nullParameterKeys` giữ thông tin JSON null thật. Editor lưu lựa chọn có kiểu, serialize ID/null thay vì nhãn dịch; đổi ngôn ngữ chỉ đổi nhãn. | Null round-trip qua builder thật → IPC đúng schema → DB connection mới → snapshot; ID chuỗi `null`, None↔node, tên trùng/rename/missing và hydrate context được kiểm tra. |
| 3. Timeline | Handler chấp nhận một cặp frame rồi cập nhật loop và UI cùng lúc. Khóa có mặt nhưng sai bị từ chối; khóa vắng mới được fallback. Các nút không tự ghi UI trước dispatch; vùng mặc định dùng thời lượng thật. | Player loop bằng chính xác UI bounds; NaN/Inf/rỗng/overflow/âm/zero-length không thay state/preview token; nil-player set bị từ chối, clear idempotent; preview trả muộn không ghi đè selection/notice mới. |
| 4. Queue dialog | Preflight project ID/revision trước dismiss; lỗi giữ dialog/context. Backend CAS và notice ownership hiện có giữ nguyên. | Đường `confirmPrimary` thực: invalid=0 dispatch, valid=1 đúng payload. Barrier ép race sau dispatch: không job/snapshot, không retry, không ghi đè notice mới; DB integrity/FK đạt. |
| 5. Locale | Thống nhất literal lỗi automation; dịch các nhãn Queue/license/sort/Track Inspector/checkbox và các trường tĩnh của StructuredDialog. Bổ sung 124 ánh xạ còn thiếu, gồm None; giữ model-download formatter riêng. | Tập literal tĩnh hữu hạn, placeholder/dữ liệu động và 25 ca model dialog đạt. Render phase/parallel có None; queue dialog có Add to queue bằng OCR và ảnh. Không nhận đã dịch toàn bộ ứng dụng. |
| 6. Mix rỗng | Trả `mix.noAudioInRegion` tại entrypoint mixer còn sót. | Regression ban đầu đỏ rồi xanh; graph/preview/mixer rỗng dùng lỗi miền. Không thay đường mix hợp lệ. |
| 7. Backend thiếu/hỏng | Python và Swift chuẩn hóa lỗi file/JSON/hash tại bước kiểm tra stamp. Có manifest nhưng bundle hỏng trả Mismatch; không có ứng viên trả Unavailable. Giữ đường tìm hợp lệ và hash pinning. | Missing library/binary, malformed/wrong-type JSON, missing id, wrong hash/revision, valid stamp và unavailable. Ca job cũ/Resume/Retry và từ chối kết quả worker lệch stamp đạt. |
| 8. Graph source sai kiểu | Kiểm tra string trước tra membership; không ép kiểu dữ liệu hỏng. | Dict/list/number/bool/empty/unknown ID trả `effect.sourceUnavailable`; None, valid source và mode off giữ PCM chính xác trên fixture đối chứng. |
| 9. Cache count | Đếm cache records như trước; orphan artifact đã xóa tính 1 mục. Bytes vẫn theo unlink thực tế. Không đổi candidate/lease/pin/refcount/source/path/identity guards. | Orphan có/mất file, retry không đếm lại; shared 2 records vẫn đếm 2 và bytes một lần; toàn class cleanup cùng automatic eviction đạt. |
| 10. Mã preview dư | Xóa đúng nhánh offset_phase đã bị return phía trên bao phủ. | Preview/full-render, offset/automation và R1 thuộc bộ Python tập trung đạt. |

## Kết quả kiểm chứng mới

| Bộ kiểm tra | Kết quả | Bằng chứng |
|---|---|---|
| Python baseline lỗi mới | 8 failed, 7 passed sau khi sửa fixture thiếu `parentBusId`; đúng các lỗi mixer, source dict/list và backend. | [Red log](evidence/antigravity-residual-fixes/20261219/python-red.log) |
| Python tập trung | 190 passed: residual boundaries ban đầu, followup 6.1.2, F1–F4/R1, preview và snapshot graph. | [Log](evidence/antigravity-residual-fixes/20261219/python-focused.log) |
| Python boundary cuối | 18 passed, bổ sung 3 ca đối chứng PCM hợp lệ/bypass. Có 15 ca trùng bộ 190, nên tổng riêng biệt là **193**, không phải 208. | [Log](evidence/antigravity-residual-fixes/20261219/python-boundaries-green.log) |
| Swift workflow và hồi quy | Tổng **70 ca riêng biệt**, loại lượt chạy lặp; danh sách tên ca và không còn failed chưa được chạy đạt nằm trong summary. | [Summary](evidence/antigravity-residual-fixes/20261219/summary.json), [focused](evidence/antigravity-residual-fixes/20261219/swift-focused.log), [round-trip](evidence/antigravity-residual-fixes/20261219/swift-roundtrip.log), [job policy](evidence/antigravity-residual-fixes/20261219/swift-job-policy.log), [UI cuối](evidence/antigravity-residual-fixes/20261219/swift-ui-final.log) |
| Biên dịch | Debug executable và các test target build thành công trên toolchain Xcode/macOS arm64 hiện có. | Dòng `Build complete!` trong các log Swift cuối. |
| Diff và phạm vi | `git diff --check` đạt; 20 tệp baseline thay đổi đúng allowlist (17 mã sản phẩm, 3 test), 6 tệp test mới; 1.117 tệp baseline khác giữ SHA256, không xóa tệp baseline. | [Diff riêng đợt sửa](evidence/antigravity-residual-fixes/20261219/implementation.diff), [scope/hashes](evidence/antigravity-residual-fixes/20261219/scope-verification.json) |

Lệnh Python dùng `AudioEngine/.venv/bin/python -m pytest` với các tệp được liệt kê trong bảng. Swift chạy từ `AudioStudioUI` bằng `swift test --disable-sandbox --cache-path /private/tmp/automix-residuals-20261218/spm-cache --filter ...`, đặt `AUTOMIX_QA_ROOT`, `CLANG_MODULE_CACHE_PATH` và `SWIFTPM_MODULECACHE_OVERRIDE` riêng dưới `/private/tmp/automix-residuals-20261218`. [Lệnh/selector thực chạy](evidence/antigravity-residual-fixes/20261219/execution.json).

Không cộng các số test Antigravity hoặc lượt R1 cũ vào kết quả này. Không có skip được tính thành pass.

## Dữ liệu liên kết và các sửa cũ được giữ

Ca `testSourceNullEditorSaveReopenKeepsSnapshotAndSourceLinks` nhập nguồn vào fixture riêng, đóng băng snapshot/job trước khi sửa, save hai source effect qua IPC, mở DB bằng connection mới và build snapshot mới. Snapshot cũ, dự án B không liên quan và hash file nguồn giữ nguyên; `integrity_check=ok`, `foreign_key_check` rỗng.

Ca preset remap nguồn, string/null regions và khóa/ràng buộc vùng tiếp tục đạt. Queue race không tạo job/snapshot mồ côi. Bảy ca A/B kiểm tra gain, file identity và `reason=range` đạt; mười ca role/FIFO kiểm tra xung đột và không tự tiếp tục đạt. Bốn ca job/R1 giữ frozen inputs, hold và hành vi explicit Resume/Retry đạt, gồm matrix 10 trạng thái và chặn publish kết quả lệch stamp.

Không sửa số học `dsp.py`, schema/registry, native worker/binary hoặc metadata generator trong đợt này. Không chạy lại xử lý trên output lịch sử. Các DB/nguồn test là QA fixture dưới `/private/tmp` hoặc thư mục tạm của test; không mở DB sản xuất hoặc ứng dụng đang cài để smoke.

## Smoke và các lần kiểm chứng phải hiệu chỉnh

Hai lần smoke chỉ render native SwiftUI với state QA, không chạy toàn bộ điều hướng hoặc một chương trình âm thanh dài:

1. Lần đầu phát hiện thiếu bản dịch `Không có → None` trong phạm vi và một assertion cũ yêu cầu nút Cancel của các dialog khác vẫn tiếng Việt. Đã thêm bản dịch và đổi đúng assertion theo yêu cầu dịch dialog mới; không làm yếu logic model/data.
2. Lần cuối đạt: source None ở Phase/Parallel, checkbox loudness đã dịch và dialog Queue đúng EN. Đã xem ảnh Phase; ảnh/OCR được giữ để đối chiếu. [Ảnh cuối/OCR](evidence/antigravity-residual-fixes/20261219/render-smoke-final/ocr.json).

![Source None sau sửa](evidence/antigravity-residual-fixes/20261219/render-smoke-final/87-phase.png)

Lần chạy native audio trong sandbox bị abort với `freed pointer was not the last allocation`; cùng ca đạt dưới debugger ngoài sandbox và bộ native QA ngoài sandbox đạt sau đó. Đây là giới hạn môi trường của lần kiểm chứng; chưa khẳng định đã xác định nguyên nhân sâu của abort. Log sandbox được giữ, không tính là pass. Lệnh debugger có exit 1 vì yêu cầu backtrace sau khi tiến trình test đã kết thúc thành công; không dùng exit đó làm chứng cứ nghiệm thu. [Log](evidence/antigravity-residual-fixes/20261219/timeline-debugger.log).

Fixture round-trip ban đầu gửi nhầm trường native-UI `paramsJson` trực tiếp vào schema IPC, bị từ chối đúng `ipc.schemaMismatch`. Test được sửa sang `params` object giống adapter sản phẩm; validator không đổi và lượt cuối đạt. Test gọi builder của SwiftUI ngoài một view đã mount có cảnh báo State; ca này chứng minh serialization/fallback theo dữ liệu hydrate. Draft transition/language dùng test typed state và render riêng; không nhận đã tự động click toàn bộ dropdown trong ứng dụng thật.

## Giới hạn và khôi phục

Kết quả áp dụng cho các đường xử lý/fixture đã nêu trên macOS arm64 hiện tại, không phải chứng nhận mọi thiết bị/plugin hoặc mọi tính năng toàn ứng dụng. Ngoài các literal hữu hạn được duyệt, một số chữ minh họa khác vẫn có thể hiển thị tiếng Việt; đợt này không mở rộng thành dịch toàn bộ UI.

Nếu cần khôi phục, dùng baseline và diff riêng để đảo đúng phần đợt này, giữ mọi sửa đã có trước. Baseline source phục hồi nằm tại `/private/tmp/automix-residuals-20261218/baseline`; [manifest gốc](evidence/antigravity-residual-fixes/20261219/baseline-manifest.json) và [trạng thái gốc](evidence/antigravity-residual-fixes/20261219/baseline-status.txt) được lưu. Không reset toàn nhánh hoặc dọn dữ liệu người dùng.
