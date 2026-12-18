# Triển khai kế hoạch Antigravity — 16/12/2026

Đã triển khai các điều chỉnh trong phạm vi 35 finding của kế hoạch được duyệt; #10 giữ nguyên cơ chế bảo vệ và bổ sung xác minh. Chưa phát hành, tạo bộ cài, push hoặc thay ứng dụng đang cài trên máy.

- Baseline: `6879cbd` (v6.1.1); nhánh `codex/antigravity-remediation-20261216`.
- Mã nguồn được sửa tại workspace hiện tại. Build, DB, render và kiểm tra nằm trong clone riêng: `/private/tmp/AutoMixStudio-Remediation-bh5d97s3/source`.
- Dữ liệu QA: `/private/tmp/AutoMixStudio-Remediation-bh5d97s3/data`. Log: `/private/tmp/AutoMixStudio-Remediation-bh5d97s3/evidence`.
- Manifest baseline và SHA256 của các file được theo dõi nằm tại `baseline.json` trong thư mục QA.
- Pages hiện trả `page_read_forbidden`; không thể đồng bộ trạng thái Page. Báo cáo này ghi trạng thái đã kiểm tra tại workspace.

## Phạm vi và dữ liệu được giữ

1. Giữ file âm thanh nguồn, render/export cũ, lịch sử và snapshot/profile cũ. Không tự render lại dữ liệu lịch sử.
2. Không sửa migration SQLite v1/v2. Các journal/manifest mới dùng key nội bộ có phiên bản; không đưa metadata nội bộ vào DTO thiết lập plugin công khai.
3. Vẫn có **144 lệnh IPC công khai**. Chỉ bổ sung trường tùy chọn cho các chức năng đã có: ID xuất, yêu cầu xuất theo tác vụ, và dữ liệu preset JSON nhập vào. `plugin.rebindProfile` chỉ là thao tác nội bộ giữa worker và backend.
4. Vocal vẫn dùng ánh xạ 0–100 tương ứng tối đa ±3 dB; mức 65 tương ứng +0,9 dB. Không thêm tempo/BPM, calibration, định dạng preset hoặc tính năng sản phẩm mới.
5. Di chuyển storage xác minh file trong root do ứng dụng quản lý, chuyển root bằng CAS và giữ root cũ. Các file nguồn liên kết bên ngoài không bị di chuyển. SQLite đang dùng vẫn ở vị trí ứng dụng quản lý.

## Đối chiếu finding và thay đổi

| ID | Điều chỉnh đã triển khai | Bằng chứng chính |
|---|---|---|
| 1 | Sửa có backup và có giới hạn đối với `intent.fallbackDSP` cũ. Chuyển DSP tạo tác vụ `master_only` mới, giữ snapshot cha và phạm vi dự án. | R01 trong `AntigravityRemediationTests` |
| 2 | Hủy các tác vụ chờ theo dự án qua snapshot, đúng state machine, trong cùng giao dịch với xử lý plugin bắt buộc. | R02; kiểm tra dự án A/B và replay |
| 3 | Lease storage, manifest SHA256, staging, kiểm tra collision/nested root, CAS thiết lập và journal. Giữ nguyên root cũ khi lỗi. Render/scan/editor/export/preview/cache cùng tôn trọng lease. | R03 copy/collision/CAS/reopen/lease; `StorageMove.swift` |
| 4 | Ghi đủ cột notification; dedup bền vững; giữ ID và trạng thái đã đọc khi nội dung không đổi. Device notification dùng mã registry hợp lệ. | R04; reopen SQLite |
| 5 | Hold gate/expander chỉ nhìn tín hiệu quá khứ, không mở sớm vì tín hiệu tương lai. | Kiểm tra tín hiệu thực qua gate trước/sau xung |
| 6 | Automation Dry/Wet giữ sidechain cho ducking delay/reverb. | `test_graph_drywet_automation_preserves_duck_key` |
| 7 | Dùng chung kernel delay/reverb cho static và automation, giữ feedback state, stereo, filter, send và ducking. Nhánh static vẫn dùng xử lý vector khi có thể. | Hồi quy constant-lane và các test audio/automation hiện có |
| 8 | Copy/restore không thừa kế consent; undo/redo giữ ledger consent đang có, không hồi sinh quyền cũ. | R08; nhóm backup/version/linked workflow |
| 9 | Replace plugin ghi đồng bộ pin SQL và JSON; xác minh profile/capability/state; rollback khi capability không hợp lệ; giữ routing và yêu cầu xác nhận hiện có. | R09 trong `PluginSnapshotEligibilityTests` |
| 10 | Giữ `autoRange=null` chặn mapping biến thiên. EQ/limiter có cấu hình cố định hợp lệ vẫn được chấp nhận. Không giả lập Auto đã xác minh. | Hai fixture EQ/limiter và negative mapping |
| 11 | Bốn callback giữ weak controller/state; meter không giữ owner qua sleep và dừng theo lifetime. | Swift 6 compile; rà soát ownership; không khẳng định đã profile leak GUI |
| 12 | State artifact dùng content hash; tái dùng ID cũ nếu đã có cùng nội dung. Rebind ID trước khi tính profile hash mới; không sửa profile cũ. Chấp nhận state rỗng hợp lệ. | R12; scan persistence; profile rebind Python |
| 13 | Lệnh “đồng thời” truyền động từ sang các mục tiếp theo; phần trăm chỉ thuộc mục tương ứng. | Bass 30%, punch 35% từ mốc 50 |
| 14 | Phân biệt “nhé” với “nhẹ” trước khi bỏ dấu; giữ nguyên nội dung tên được trích dẫn. | Parser VI/EN và hồi quy phủ định/quoted names |
| 15 | Dispatch đúng clean/soft_clip/tube/tape/exciter; giữ oversampling, gain match, Dry/Wet và output gain. | Tín hiệu và hồi quy saturation; nghe nhạc thực còn chờ |
| 16 | `1/8t` = 1/3 beat; không thêm BPM vào sản phẩm. | Xung ở sample 8000 với 48 kHz, nhịp nội bộ 120 BPM |
| 17 | Tie role dùng thứ tự canonical ổn định, giữ confidence và yêu cầu người dùng khi thiếu bằng chứng. | Ba `PYTHONHASHSEED` |
| 18 | Strength của reference node đang bật được ưu tiên. Bypass không vô hiệu node đang bật khác; reference chỉ áp dụng một lần. | `test_snapshot_graph.py`: intent/node khác strength, duplicate Off và giới hạn dynamics |
| 19 | Hash output theo luồng, không đọc toàn bộ file bằng `read_bytes()`. | Snapshot/export regressions; đối chiếu hash |
| 20 | Mix chặn alias nguồn gồm symlink/hardlink; ghi temp, kiểm tra PCM/metadata, fsync rồi replace. Ghi lỗi không phá output cũ. | R20 alias và fault injection ghi file |
| 21 | Paused tiếp tục cùng tác vụ; failed/cancelled tạo attempt mới liên kết cha, giữ snapshot và giới hạn retry. | R21 |
| 22 | Manifest preview theo thư mục UUID; lease giữ khi render/đang nghe. Cleanup bỏ qua dữ liệu không rõ quyền sở hữu, nguồn, symlink và file bị pin. Journal trước unlink; chỉ unlink leaf đã xác minh, không xóa đệ quy nội dung lạ. | R22 lease/source; age/quota; cache regressions |
| 23 | Active job được lấy lại theo dự án khi A→B→A. Progress đọc job event; kết quả cũ không thay draft mới. | Queue/project/version tests và rà soát selection/revision guards |
| 24 | ID xuất có từ admission; mỗi export có worker/lease riêng. Cancel kiểm tra state thật. Rename, DB terminal và dedup commit trong một đoạn không await; failure/recovery không tự encode lại. Retry giữ session và liên kết cha. | R24 cancel trước/sau publish, replay, restart, fault injection, retry; export/stem integration |
| 25 | Cursor `(queue_order,job_id)` có phiên bản; không mất hàng khi trùng queue order. Từ chối cursor cũ/sai. | R25 phân trang 5 tác vụ cùng thứ tự |
| 26a | Xác nhận thêm hàng đợi hiện đúng dự án thực, số lượng và ID; hủy không tạo tác vụ. | Dialog state/IPC binding |
| 26b | Routing hiển thị node/edge thật; kiểm tra DAG/ID trước dispatch, tôn trọng lock và vô hiệu tuyến cũ trước khi bật tuyến mới; backend tiếp tục kiểm tra CAS/DAG. | `testRoutingRejectsCycleBeforeDispatchAndKeepsDraft`; routing regressions |
| 26c | Lock hiển thị tham số canonical kể cả khi chưa ghi giá trị; giá trị mặc định thật; lock native riêng không thay lock toàn plugin. | Pin/lock/hydration tests; `DetailPageView` |
| 26d | Nối nhập preset JSON vào lệnh save đã có; giới hạn 1 MiB; bỏ consent/reference/source/pin ownership ngoại lai; giữ mapping native theo role, không thêm định dạng. | R26 sanitize import; preset/undo tests |
| 26e | Editor đọc intent của tác vụ, không đọc draft mới của dự án. Edit tạo snapshot mới từ snapshot cũ; không đổi nguồn. Auto-export là metadata riêng của job, mặc định tắt, cần đích xuất, gắn version thực tế và chạy một lần. Không dùng `openResultOnCompletion`. | R26 frozen edit, auto-export fail-closed/once/version/history; queue persistence |
| 26f | Reset đúng effect/target; cache hiển thị dung lượng đo; license lấy metadata thật hoặc báo chưa xác minh. | Dialog bindings; cache/reset/model tests |
| 26g | Task/mode/style/loudness, chuỗi hiệu ứng và trạng thái lấy từ dữ liệu hiện có; banner model dựa task/readiness; không hiển thị phần trăm xuất minh họa trong live UI. | UI state/locale tests; source bindings |
| 26h | Popup hydrate detail và cập nhật policy; không báo thành công trước IPC; job control phân biệt installation ID/job ID; đọc toàn bộ các trang jobs. | Plugin UI tests; R25; native parameter tests |
| 27 | Worker chọn đúng class identity; không rơi về class đầu khi không khớp hoặc mơ hồ. Native ID đi xuyên editor/probe/render. | VST3 thật: ID sai bị từ chối, legacy single-class và exact-ID nạp được; chưa có runtime fixture nhiều class |
| 28 | FD dùng `F_DUPFD_CLOEXEC`; giữ token, sequence, timeout và generation guards. | Worker ownership/cancel/relaunch regressions; source review |
| 29 | HP/LP slope 6 dB dùng filter bậc 1; giữ nhánh slope khác. | Đáp tuyến xung, −3 dB tại cutoff và đúng hướng HP/LP |
| 30 | DSP tôn trọng cutoff DC 1–15 Hz và dehum 0–8 harmonics; 0 bypass notch. | So sánh filter 3 Hz và harmonic thứ 8 |
| 31 | Lỗi toast có flag/owner riêng, không tự hết hạn; giữ key để đổi ngôn ngữ; status dịch khi render UI. Giữ cơ chế ownership model notice hiện có. | `AntigravityPresentationTests`, toàn bộ locale/model notice regressions |
| 32 | Boolean không được coi như số khi xác minh canonical mapping/fixed values; giữ boolean thật và enum hợp lệ. | Positive/negative semantic fixtures |
| 33 | Region pitch/timing là object/null trong hai registry, hai validator Swift và codec/UI. Kiểm tra thứ tự/bounds trước persist; giữ region đã lưu khi sửa trường khác; runtime giao vùng hiệu ứng với consent và track. | R33 schema/bounds/no mutation; region hydration; preview clock/consent tests |
| 34 | Từ chối terminal self-transition và state/axis không tồn tại; giữ cleanup `failed → released` của plugin instance. | R34 và các state/recovery tests |
| 35a | Sửa plugin settings có before-image; JSON revision đồng bộ SQL; locator legacy chuyển vào sidecar nội bộ. | R35a roots/revision/repair/reopen |
| 35b | Launch task có generation; stop vô hiệu generation trước await; completion cũ không xóa owner mới. | Stop khi hello đang chờ, hai ensure cùng chia sẻ replacement launch |
| 35c | Hash bundle/state ngoài write transaction; recheck identity/metadata trong transaction ngắn; thay file cùng độ dài/mtime vẫn bị phát hiện qua identity/ctime. | Native editor lifecycle, fingerprint parity, R35 same-size edit |

## Kết quả kiểm tra

- Python toàn bộ: **1098 pass, 11 skip** (`python-final.log`). Sau điều chỉnh cuối về reference có duplicate Off: **22/22 pass** (`python-reference-final.log`).
- Swift: lượt mở rộng và các lượt chạy lại các phần sửa cuối được lưu nguyên log, không xóa dấu vết failure. Các lỗi kỳ vọng cũ đã được điều chỉnh theo admission export, content-addressed state và preview ownership mới.
- UI regression cuối: **48/48 pass**; backend tập trung: **26/26 pass**, gồm replacement pin và region; test auto-export riêng **1/1 pass**.
- Swift Testing liên thông: **25/25 pass** trong lượt mở rộng.
- Snapshot: **150/150 màn hình** render thành PNG trong clone; đây là kiểm tra render tĩnh, không chứng minh đầy đủ thao tác GUI.
- **71/71 file mã nguồn/test/contract thay đổi khớp SHA256 với clone QA**, không còn file lệch (`tested-source-sha256.json`).
- Native PluginWorker build thành công. VST3 thật xác nhận ID sai bị từ chối, nạp single-class/ID chính xác thành công, hash bundle không đổi.
- `validate_bundle.py`: **26 checks pass**; `validate_plugin_merge.py`: **12 checks pass** về cấu trúc/SQLite; giữ 144 IPC.
- Lượt nghiệm thu Swift gộp cuối: **48/48 UI**, **190 backend (1 skip, 0 failure)**, **25/25 Swift Testing** trong `swift-acceptance.log`. Không chạy lại 150 snapshot đã đạt.
- Sau lượt gộp: regression retry giữ session/parent **1/1 pass** (`swift-retry-session.log`); kiểm tra queue edit chặn reference ngoài snapshot **1/1 pass** (`swift-frozen-reference.log`).

Các lỗi `shm_open: Operation not permitted`, CoreAudio và dung lượng ổ đĩa trả 0 ở lượt sandbox đã được phân biệt với lỗi sản phẩm. Kiểm tra cần quyền native được chạy lại trong QA với quyền cần thiết; không hạ kiểm tra an toàn để làm test pass.

## Phần chưa nghiệm thu

1. **Nghe A/B với 3 đoạn nhạc thực:** đã hỏi người dùng chọn nguồn. Chưa có đường dẫn, không tự lấy nhạc khác và không chấm chất lượng nghe 10/10.
2. **Plugin nhiều class trong một bundle:** chưa có fixture runtime thật. Nhánh chọn identity đã sửa và single-class thật đã kiểm tra; chưa khẳng định đã thử mọi shell/plugin thương mại.
3. Chưa chạy suy luận model AI thật, chưa đo hiệu năng M1, chưa kiểm tra đầy đủ thao tác GUI, thiết bị audio và Accessibility. Native editor lifecycle dùng worker fixture; không gọi đó là kiểm chứng mọi editor bên thứ ba.

## Khôi phục và bàn giao

1. Xem diff trên nhánh sửa; baseline `6879cbd` là mốc so sánh. Chưa thực hiện reset/revert, commit, push, merge hay phát hành.
2. Repair legacy có before-image trong settings. Storage move giữ root cũ và journal; không tự xóa root cũ hoặc target copy dở.
3. Export retry tạo attempt mới. Startup đánh dấu attempt bị gián đoạn, không tự encode lại và không dùng đường dẫn journal để xóa file bên ngoài.
4. Preview cleanup chỉ xử lý manifest đáng tin cậy; thư mục legacy/không rõ nguồn gốc được giữ lại để tránh xóa nhầm.
5. Log QA và PNG là bằng chứng tạm trong `/private/tmp`; báo cáo này được lưu cùng mã nguồn để đối chiếu phạm vi và giới hạn.
