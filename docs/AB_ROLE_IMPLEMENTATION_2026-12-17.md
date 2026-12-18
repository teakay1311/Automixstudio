# A/B cùng độ to và xác nhận lead/beat — kết quả triển khai

Người dùng đã duyệt kế hoạch và các phương án khuyến nghị. Đợt này chỉ triển khai hai ưu tiên A/B và xác nhận vai trò; không triển khai các mốc DSP tiếp theo.

## Hành vi đã hoàn thiện

1. **A/B đo đúng hai bản đang nghe.** Tái dùng BS.1770 qua worker nội bộ chỉ đọc, xác minh path/hash/metadata trước và sau đo. Cặp có số đo hợp lệ dùng `T=min(LA,LB)`, `gainA=T-LA`, `gainB=T-LB`. Chỉ giảm, tối đa 12 dB; thiếu phía, sai định dạng, im lặng, đoạn ngắn, số đo không hợp lệ hoặc quá giới hạn thì unity và báo chưa khả dụng.
2. **Gain chỉ ở monitor.** Mỗi Pair giữ measurement riêng; Solo unity, preview không lấy gain của phiên bản chính. Callback cũ/cancel không lắp sang cặp mới. Bật/tắt matching không tự bật lại preference, không làm mất clock/loop. Caller legacy dùng số gain vẫn được kiểm tra riêng. UI không suy gain từ mốc −14 LUFS của master; nhãn ở nội dung và thanh phát dùng cùng trạng thái.
3. **Xác nhận vai trò trước tác vụ Mix mới.** Chỉ hỏi với `beat_vocal` + `mix_only/mix_master` còn track hoạt động chưa khóa vai trò. Dialog a31 dùng track thật, draft theo ID và lựa chọn registry; giữ vai trò đã khóa, không ép duet thành một lead. Hủy/Escape/click nền không ghi dữ liệu hoặc enqueue. Khi đang lưu, các đường đóng được chặn.
4. **Lưu và tiếp tục có kiểm soát.** Dùng `track.setRoles` typed batch hiện có, CAS và transaction nguyên tử. Nhận revision mới rồi refresh thành công mới tiếp tục một lần với intent ban đầu. Trung tính lưu `other + roleLocked` cho phần chưa chọn, giữ lựa chọn rõ ràng và vai trò đã khóa. Xung đột giữ nháp còn hợp lệ, bỏ đúng ID đã xóa và yêu cầu xác nhận lại; đã commit nhưng refresh lỗi thì chỉ retry đọc.

Phép đo giữ slot tài nguyên có sẵn, đọc budget đã lưu và đo tuần tự. Cặp quá lớn so với ước lượng bộ nhớ của meter toàn file được giữ unity. Worker đo có session riêng để hủy phép đo không dừng worker import/analysis. Không thêm dependency, schema, public IPC command, artifact hoặc output audio mới.

## Bằng chứng kiểm chứng

Các log và lệnh đầy đủ nằm trong [thư mục bằng chứng](evidence/ab-role-2026-12-17/commands.json).

| Nhóm | Kết quả và điều đã kiểm | Bằng chứng |
|---|---|---|
| Worker A/B | **14/14 đạt**: A to/B to/bằng nhau; mono/stereo, 44,1/48/96 kHz; sau gain lệch dưới 0,1 LU; silence/gated/<400 ms/>12 dB/hash/layout/nonfinite. Không đổi byte nguồn hoặc thêm file. | [Python log](evidence/ab-role-2026-12-17/python-pair.log) |
| Role/controller + VI/EN | **8 + 11 đạt**: confirm/cancel/trung tính, click đôi, CAS/xóa track/đổi project/đổi intent, commit rồi refresh lỗi, scope task/project/duet, phân tích lại và snapshot mới. Kiểm liên kết asset/track/bus, các trường ngoài role, snapshot cũ, revision và PRAGMA. | [Build và test cuối](evidence/ab-role-2026-12-17/handoff-build-final.log) |
| Native A/B | **4/4 đạt**: PCM thực qua CoreAudio offline được giảm đúng gain; toggle không seek, pair/preview/Solo/cancel/stale, legacy không ghi đè native, version cũ và preview đo chỉ đọc; thiếu phía/đổi file/budget thấp về unity. | [Pair acceptance](evidence/ab-role-2026-12-17/pair-acceptance.log) |
| Hồi quy liên quan | **8 bài Swift Testing + 16 XCTest đạt**: preview/window/clock, meter ngoài main thread, resolver stem 11 bộ tham số, LiveProjectState, Notice/Analysis/import. Luồng linked edit → preview → render → MP3 export chạy thật; hash source/mix/master/export và project archive không đổi khi bật/tắt matching. | [Native regression](evidence/ab-role-2026-12-17/native-final.log) |
| Legacy/selection | **5 bài đạt**, có thêm bộ tham số: phục hồi B sau nested preview/Solo có PCM delta=0; pause/resume, selection tại EOF, vùng chọn bị clip, nguồn khác sample rate, lệnh muộn bị loại. | [Legacy/selection log](evidence/ab-role-2026-12-17/legacy-selection.log) |

Tổng cộng **52 bài kiểm thử Swift và 14 ca Python có kết quả đạt**; một số bài Swift chạy nhiều bộ tham số. Đây là các lượt mục tiêu theo dependency, không phải toàn bộ suite. Đã kiểm lại 8 bài role với fixture có routing, effect manual khóa và automation không rỗng, so nguyên bảng trước/sau: [log liên kết cuối](evidence/ab-role-2026-12-17/linked-role-final.log).

Trong lượt native đầu, một fixture mới thiếu `snapshotHash/previewPath`; guard production đã từ chối đúng. Bổ sung đúng metadata fixture rồi chạy lại toàn bộ 4 bài Pair đạt; không nới guard. Log lỗi ban đầu được giữ trong `native-final.log`. Test cũ lấy −8 LUFS của master để kỳ vọng gain −6 dB đã được cập nhật: số master đơn lẻ phải cho native gain chưa đo = 0, status unavailable; gain đo thật được kiểm bằng PCM và bridge ở suite mới.

Sandbox ban đầu không tạo được `AVAudioPlayerNode`; chạy QA với quyền CoreAudio đã đạt. Giữ [log thất bại ban đầu](evidence/ab-role-2026-12-17/ab-initial.log) và [log native đối chứng](evidence/ab-role-2026-12-17/ab-native.log), không tính lỗi môi trường là lỗi logic ứng dụng.

## Smoke GUI và dữ liệu

Một luồng smoke ngắn trên bundle/DB QA riêng: mở role dialog → Escape → mở lại/xác nhận → một job → phiên bản kết quả → toggle/chuyển A/B → Solo/preview. Kiểm lại phần nhãn thanh phát/đồng hồ sau chỉnh sửa giao diện: cả hai vị trí cùng ready/off/ready; đồng hồ giữ `00:00 / 00:01`. Không dùng project thật hoặc thay âm lượng hệ thống.

Xem [ghi nhận GUI](evidence/ab-role-2026-12-17/gui-smoke.md) và [truy vấn DB/hash artifact](evidence/ab-role-2026-12-17/gui-db-invariants.json). DB có đúng một job, ba role đã khóa; `integrity_check=ok`, `foreign_key_check` rỗng; asset/track/bus cùng project và artifact ready đúng hash. Tone QA một giây có QC WARN và job partial theo cơ chế QC hiện có; không xem đây là đánh giá chất âm nhạc thật.

## Phạm vi và giữ các bản sửa cũ

- Baseline là checkout có sẵn nhiều chỉnh sửa, HEAD `6879cbdee5eae94fdc30433055a30d847aa98d03`; không reset checkout về HEAD.
- **740 tệp baseline** đã được chụp hash; **723 tệp không đổi**, 17 tệp có chỉnh sửa trong phạm vi và 3 test file mới. Có 14 tệp production và 6 tệp test trong delta này; tất cả khớp byte với QA. Xem [scope/parity](evidence/ab-role-2026-12-17/scope-and-parity.json) và [manifest baseline](evidence/ab-role-2026-12-17/baseline-manifest.json).
- Giữ nguyên resolver VersionPlayback/separationOriginal, renderer/mixer/mastering/DSP, ProjectSnapshot/schema, backend role transaction, Save/Routing/export publication, contracts và registry autoRange so với baseline. Các chỉnh sửa hợp lệ trước đợt này được giữ.
- Hai phụ thuộc UI bổ sung là đường Escape/click nền của dialog và nhãn matching ở footer dùng chung; Refine nhận cùng trạng thái. Không mở rộng nghiệp vụ hoặc thêm màn hình riêng.

## Review và hoàn tác

[Patch A/B](evidence/ab-role-2026-12-17/01-ab-matching.patch) rồi [patch role](evidence/ab-role-2026-12-17/02-role-confirmation.patch) tái tạo đúng source hiện tại. [Patch tổng](evidence/ab-role-2026-12-17/implementation.patch) chỉ chứa delta đợt này, không gộp các bản vá cũ từ HEAD. Trên bản sao tạm, đã áp hai patch rồi đảo theo thứ tự ngược; khôi phục chính xác hash của 17 tệp baseline đã chạm. Xem [log round-trip](evidence/ab-role-2026-12-17/patch-verification.log).

Chưa thực hiện hoàn tác trên workspace hoặc DB thật. Khi cần rollback, review delta hiện hành và gỡ role trước, A/B sau; không dùng reset toàn repo hoặc phục hồi cả DB để đảo vai trò đã lưu. Sửa lựa chọn role bằng chức năng chỉnh role hiện có.

## Giới hạn kết luận

Không phát hiện hồi quy còn tồn tại trong các luồng đã kiểm. Chưa kiểm toàn ứng dụng, máy/thiết bị âm thanh khác, dự án nhạc dài thực tế hoặc chất lượng nghe bằng tai. Không triển khai detector, A/B/C, DSP mới, benchmark/M1, release/installer hoặc commit. Các giới hạn không đủ điều kiện đo phải báo unavailable và vẫn giữ playback/export hợp lệ.

Môi trường: macOS 27.3 arm64, Swift 6.4.2, Python 3.13.14, pyloudnorm 0.2.0. QA chạy tại `/private/tmp/AutoMixStudio-OCR-fixes-iknbnin2/source`; dữ liệu và log tạm dưới `/private/tmp/AutoMixStudio-ABRole-noqilywe`. Bằng chứng chính đã sao chép vào repository để không phụ thuộc tuổi thọ `/tmp`.
