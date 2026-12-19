Người dùng đã duyệt kế hoạch và đề xuất phù hợp nhất. Đã triển khai 9 nhóm tồn đọng và xóa đúng 1 nhánh mã dư; kiểm chứng mới có 193 ca Python và 70 ca Swift riêng biệt đạt. Giữ phạm vi chức năng hiện có, dữ liệu liên kết và DSP revision 4. Hoàn tất triển khai trong workspace; chưa commit/merge/phát hành. Báo cáo và bằng chứng: docs/ANTIGRAVITY_RESIDUAL_FIXES_2026-12-19.md trong AutoMixStudio.

# 1. Mục tiêu, phạm vi và nguyên tắc

Chỉ sửa các mục trong docs/ANTIGRAVITY_RESIDUAL_SUMMARY_2026-12-18.md, căn cứ follow-up Antigravity 15:55–15:57. Không đưa các lỗi đã được xác nhận sửa vào lại danh sách. Số test của Antigravity và kết quả R1 trước đây là bằng chứng nền, không được báo thành kết quả chạy mới.

Giữ nguyên các chỉnh sửa hợp lệ đang có trên nhánh codex/antigravity-612-followup, gồm R1, F1–F4 và các sửa workflow trước. Trước khi triển khai phải chụp trạng thái staged/unstaged/untracked và diff nền; không reset/clean/checkout đè công việc. Kế hoạch này không gồm commit, merge, đóng gói DMG, phát hành, thay cấu hình máy hay dọn dữ liệu thật.

Không migration DB, không đổi ID hoặc quan hệ project → track/bus → effect → source/region → snapshot → job → output. Không viết lại tài liệu legacy chỉ để kiểm tra. Giữ CAS/revision, transaction, snapshot bất biến, asset/hash protection và các cơ chế chống publish kết quả cũ.

Các thay đổi dự kiến không đổi kết quả âm thanh của đầu vào hợp lệ: giữ DSP revision 4, version 4.0.0+automix.1 và thuật toán hiện tại. Nếu phát hiện cần đổi số học DSP hoặc dữ liệu lưu trữ ngoài phạm vi, dừng phần đó và trình lại trước khi làm.

# 2. Chi tiết từng mục

## 2.1. Routing bỏ qua nguồn trong paramsJson legacy — ưu tiên cao

Bằng chứng: StudioBackend/Core/RoutingGraph.swift khoảng dòng 78 đọc thẳng params cho offset_phase.source và parallel_compression.source. NativeEffectState.read đã hỗ trợ gộp paramsJson và params; params mới có quyền ưu tiên.

Điều chỉnh:

1. Chỉ ở nhánh hai loại effect có nguồn nói trên, dùng bộ đọc canonical hiện có để lấy params.

2. Giữ nguyên mode off, tập strictEffects, kiểm tra node/self-reference/cycle và lỗi effect.sourceUnavailable. Không vô tình làm mọi lần lưu Routing trở thành strict toàn bộ effect.

3. Không tự sửa nguồn hỏng, không remap theo tên, không ghi lại legacy JSON khi validation.

Liên quan cần kiểm chứng: AudioEngineBridge lưu effect strict theo effect đang sửa; lưu Routing dùng strictEffects rỗng; ProjectSnapshot và ProjectPresets strict toàn bộ. AssetMutations chặn xóa nguồn được tham chiếu và preset remap đã dùng canonical reader: giữ logic, chỉ sửa nếu test chứng minh lỗi trực tiếp do thay đổi này.

Nghiệm thu: cả hai loại effect với nguồn legacy hợp lệ, missing/null, nguồn mất, self-reference, cycle kết hợp Routing/DSP, mode off và modern ghi đè legacy đều đúng quy tắc hiện hành. Mutation bị từ chối không đổi graph/effect/revision/history; đọc kiểm tra không rewrite tài liệu.

## 2.2. Effect Editor biến JSON null thành chuỗi "null" — ưu tiên cao

Bằng chứng: StudioFixtures/StudioUIState.swift khoảng dòng 986 làm phẳng NSNull thành string; EffectEditorView.swift khoảng dòng 193–194 và 286–295 nạp rồi giữ lại string khi chưa sửa dropdown. LiveEffectItem chỉ có params dạng chuỗi nên đã mất thông tin kiểu.

Điều chỉnh nhỏ nhất có đủ thông tin:

1. Giữ cấu trúc params phục vụ control hiện có; thêm metadata null ở LiveEffectItem, mặc định rỗng để tương thích initializer/fixtures. Metadata chỉ được tạo từ NSNull thật khi hydrate.

2. Với offset_phase.source và parallel_compression.source, dùng trạng thái lựa chọn nguồn có kiểu, chỉ trong phần nguồn của editor: không có nguồn hoặc ID nguồn. Metadata null thật thuộc dữ liệu đã hydrate; lựa chọn nháp là ý định hiện tại và thắng metadata cũ khi đã chọn lại. Serialize từ kiểu/ID, không suy từ nhãn hiển thị. Tái sử dụng helper hiện có nếu đủ; chỉ thêm helper nhỏ nếu thiếu.

3. Giữ ID nguồn nguyên vẹn, kể cả ID hợp lệ “null”; nguồn mất vẫn giữ ID cũ để báo lỗi theo cơ chế hiện hành. Khi chọn node phải bỏ trạng thái None; chọn None phải bỏ ID nháp. Nhãn “Không có”/“None” được dựng theo ngôn ngữ lúc render, không dùng làm giá trị nhận dạng. Tên trùng hoặc tên giống nhãn None không làm đổi binding.

4. Khi đổi track/project/effect, reload hoặc undo/redo, thay thế đầy đủ metadata và source draft theo đúng effect ở các điểm hydrate hiện có, không union với context cũ. Khi chỉ đổi VI/EN, cập nhật nhãn từ trạng thái có kiểu; không hydrate lại toàn form vì hydrate đang xóa editedRegions và có thể làm mất sửa chưa lưu. Không đổi cơ chế draft của control khác.

Hợp đồng dữ liệu:

- Khóa vắng: giữ default hiện có, không tự tạo nguồn.

- JSON null: round-trip thành JSON null.

- String ID: giữ nguyên, kể cả ID hợp lệ có chữ “null”; không trim/lowercase.

- Người dùng chọn None: lưu JSON null; chọn node: lưu ID.

- Nguồn cũ đã mất: không tự thay thế; giữ cơ chế xác thực/lỗi đang có.

- Không áp dụng null-conversion toàn cục cho region, reference, select hoặc string khác.

Nghiệm thu: ma trận hai chiều cho cả hai source effect: null → sửa tham số khác → save/reopen; null → node; node → None; None → node khác; ID “null”; tên trùng; rename nguồn; nguồn mất trước Save. Lặp lại sau đổi VI→EN và EN→VI khi có sửa chưa lưu: ID/null và sửa hợp lệ còn nguyên. Đổi context/undo/redo không mang metadata/draft sang effect khác. Mode/lock/region/automation và tham số không sửa giữ nguyên.

| Dữ liệu đã hydrate | Ý định mới | Dữ liệu serialize |
|---|---|---|
| JSON null | Không sửa nguồn | JSON null |
| JSON null | Chọn node X | String ID X; null cũ không ghi đè |
| String ID X | Chọn None | JSON null; ID X không ghi đè |
| None vừa chọn | Chọn node Y | String ID Y |
| ID “null” hợp lệ | Đổi ngôn ngữ/sửa tham số khác | String “null” |
| Khóa vắng hoặc ID mất | Không sửa nguồn | Giữ default/lỗi hiện có, không bịa ID hoặc tự sửa dữ liệu |

## 2.3. Vùng chọn Timeline lệch giữa UI và player — ưu tiên cao

Bằng chứng: TimelineWorkspaceView.swift khoảng dòng 67–77 dispatch set/clear, nhưng StudioBackendController.handleTimelineEdit khoảng dòng 418–433 chỉ đổi loop của player. Hai nút ở phần dưới vẫn tự gán liveSelection trước khi dispatch.

Điều chỉnh:

1. Đưa việc chấp nhận vùng chọn về một handler dùng chung, xử lý đồng bộ trên MainActor: đọc và kiểm tra toàn bộ đầu vào → xác nhận project/player → hủy hiệu lực preview cũ → thoát preview → đặt loop → cập nhật liveSelection từ đúng cặp frame. Không có await giữa việc chấp nhận cặp frame và cập nhật loop/UI.

2. Các nút “Vùng chọn”, “Đặt điểm bắt đầu”, “Xóa vùng chọn” chỉ gửi ý định/payload, không giữ các nhánh ghi state khác nhau. Giữ tương thích caller không có payload nếu vẫn còn dùng.

3. Lưu UI theo frame đã chuẩn hóa về giây để highlight, nhãn và loop dùng cùng ranh giới. Giữ hệ tọa độ frame của project, sample rate, offset và quy ước biên hiện tại.

4. Hợp đồng đầu vào: với từng startSec/endSec, chỉ fallback sang liveSelection tương ứng khi khóa thật sự vắng. Khóa có mặt nhưng rỗng/sai số/NaN/Inf/overflow thì từ chối toàn bộ lệnh, không fallback hoặc sửa một nửa. Sau đổi sang frame theo sample rate hiện có, yêu cầu first >= 0 và end > first. Dùng lỗi playback.emptySelection hiện có; trước khi từ chối không thay previewToken, loop, vùng UI hoặc trạng thái phát.

5. Khi player chưa khởi tạo, setSelection bị từ chối bằng playback.playFailed hiện có và không tạo vùng UI giả hoặc yêu cầu chờ. clearSelection xóa UI cũ an toàn, có player thì xóa loop; gọi lặp lại không tạo tác dụng phụ mới. Khi sinh vùng chọn mặc định, dùng thời lượng audio thật của project, không dùng max(1, …) hoặc phần đệm thước làm thời lượng phát; project rỗng/không đủ một frame không sinh vùng giả. Không âm thầm clamp payload tùy ý hoặc thay quy tắc A/B có hai phía dài khác nhau. Reset/chuyển project giữ hành vi xóa selection hiện có, không thêm persistence.

Giữ previewToken/regionGeneration và guard project/context để kết quả preview cũ không phục hồi vùng chọn sau set/clear hoặc đổi project. UI lấy frame project đã chấp nhận, không lấy giá trị trả về có thể thuộc clock preview. Test giữ chờ preview rồi cho hoàn tất sau ý định mới. Không đổi Play/Pause, A/B gain/range hoặc seek ngoài phần phụ thuộc trực tiếp.

Liên quan: playSelection, preview có offset, overlay/nhãn/nút, clear khi đang nghe, đổi project. Nghiệm thu: bật/tắt liên tiếp luôn đồng bộ; đặt đầu và clear cho cùng kết quả qua cả hai đường vào; dữ liệu ngắn/rỗng và input sai không tạo vùng phát giả; preview bị thay thế không phục hồi vùng cũ.

## 2.4. Dialog thêm hàng đợi đóng im lặng khi project thiếu/cũ — ưu tiên cao

Bằng chứng: StructuredDialogView.swift khoảng dòng 260 đóng dialog trước khi nhánh a61_batch_add kiểm tra reviewedProject; nhánh khoảng dòng 355–358 bỏ qua dispatch khi ID/revision không khớp.

Điều chỉnh:

1. Preflight a61_batch_add trước khi đóng: project ID phải có và không rỗng, vẫn là project đã review, revision khớp.

2. Preflight thất bại: dùng lỗi đã dịch hiện có, giữ activeDialog cùng reviewedProject và state nháp; dispatch count = 0, job/snapshot count không đổi. Đã đọc StudioUIState.showError: hàm này chỉ cập nhật toast/notice, không đổi activeDialog. Muốn review project mới, người dùng đóng/mở lại bằng thao tác sẵn có; không tự đổi ID/revision đã review.

3. Preflight hợp lệ: đóng dialog theo hành vi hiện có và dispatch đúng một queue.add mang projectId/revision đã review. Một lần xác nhận hợp lệ chỉ gửi một lệnh; kiểm thử đường confirm thật, dismiss và payload. Không thêm khóa/chức năng hàng đợi toàn cục hoặc retry tự động.

4. Nếu revision đổi sau preflight/trước khi backend nhận, giữ CAS/transaction làm quyết định cuối. Dialog đã đóng thì không tự mở lại hoặc dựng draft mới; báo lỗi qua notice ownership hiện có, không tự dispatch với revision mới. Transaction thất bại không để job/snapshot mới. Phản hồi lỗi cũ không ghi đè notice mới của người dùng.

| Thời điểm | Dialog | Command / dữ liệu | Thông báo |
|---|---|---|---|
| Thiếu/rỗng ID, khác project hoặc stale ở preflight | Giữ mở/context | Không dispatch, không ghi DB | Lỗi qua showError |
| Preflight đúng, backend chấp nhận | Đóng như hiện có | Một lệnh, một job đúng project/revision/snapshot | Thành công hiện có |
| Preflight đúng, backend xung đột | Giữ trạng thái đã đóng | Không job/snapshot mới; không retry | Lỗi hiện có, tôn trọng notice ownership |

Liên quan: RenderJobs.queue.add, snapshotHash, job.projectId/revision và xử lý lỗi IPC. Không sửa các dialog rename/model/reset/offset đã có hành vi riêng.

Nghiệm thu: thiếu/rỗng ID, đổi project, revision đổi trước confirm đều báo lỗi và giữ dialog/draft; không nhận project mới ngầm. Hợp lệ tạo một job đúng snapshot. Dùng barrier/hook trong test để ép revision đổi giữa preflight và backend, không dựa vào sleep; xác nhận không job/snapshot mồ côi, không retry/tự tiếp tục. Test showError qua state thật chứng minh activeDialog còn nguyên.

## 2.5. Bản dịch còn thiếu — phạm vi hữu hạn

Điều chỉnh đúng các vị trí đã nêu:

1. CustomDialogsPartB: dùng thống nhất literal đã có bản dịch “Thời gian hoặc giá trị automation không hợp lệ.” cho lỗi automation. Không thay parser/validation. Nếu caller vẫn cần literal “Thời điểm…” thì chỉ giữ alias tương thích cùng nghĩa.

2. StudioLocalization: bổ sung bản EN cho thông báo job được giữ an toàn, thiếu license, “Sắp xếp”, “Đã lưu”, “Thông số track”, chuỗi định dạng vai trò/vấn đề và các nhãn dialog/checkbox được chỉ ra.

3. TrackInspectorView: dịch label và format trước khi chèn giá trị; giữ tên track và dữ liệu người dùng.

4. EffectEditor: dịch ở caller của các checkbox liên quan vì component không tự dịch; tránh thay hành vi toàn bộ component nếu không cần.

5. StructuredDialog.displayText: dịch đúng năm trường giao diện đang đi qua hàm này: spec.title, spec.body, field.label, spec.primary, spec.secondary. Giữ nhánh a39_model_download riêng. Không đưa fieldValue, license text, tên project/model/file hoặc dữ liệu runtime qua phép dịch chung.

Danh sách dịch hữu hạn:

- Automation: literal lỗi thống nhất ở trên.

- Queue: “Tác vụ đang được giữ an toàn. Tiếp tục sẽ chạy lại từ đầu bằng DSP hiện tại.”

- License/Plugin: “Chưa có thông tin giấy phép.” và “Sắp xếp”.

- Track Inspector: “Đã lưu”, “Thông số track”, mẫu vai trò/gain/vấn đề, “Không có” và câu hướng dẫn fallback hiện có; giá trị chèn vào giữ nguyên.

- Effect Editor: “Kiểm tra an toàn đầu ra luôn bật”, “Bù loudness khi nghe A/B”.

Với StructuredDialog, tập literal là năm trường tĩnh nói trên trong DialogFixtures.swift tại baseline triển khai. Lập danh sách khóa thực sự thiếu trước khi thêm map; tái sử dụng khóa đã dịch. Không rà dịch cả ứng dụng hoặc thêm literal ngoài các nhóm này.

Nghiệm thu: VI giữ ý nghĩa cũ; EN không còn literal VI ở danh sách này; số lượng/kiểu placeholder khớp. Không dịch command ID, enum, source ID, file path, tên project/track/plugin/model do người dùng hoặc runtime cung cấp. Kiểm tra cả hàm dịch và vị trí render; test chỉ kiểm tra dictionary chưa đủ.

## 2.6. Mix rỗng trả lỗi tự do

Bằng chứng: AudioEngine/mixer.py khoảng dòng 752–753 trả ValueError("No tracks to mix"), trong khi graph và đường khác đã dùng mix.noAudioInRegion.

Điều chỉnh: thay đúng nhánh lỗi danh sách rỗng bằng mã mix.noAudioInRegion; dùng ánh xạ UI hiện có. Không thay cách mix, normalize, silence hợp lệ hoặc quy tắc output.

Nghiệm thu: mọi entrypoint mix rỗng liên quan trả cùng mã miền, không ghi file mới/ghi đè output cũ; mix hợp lệ có PCM/độ dài không đổi.

## 2.7. Backend pitch/time thiếu thư viện trả lỗi hệ thống

Bằng chứng: pitch_time.backend_stamp đọc hash thư viện trực tiếp; RuntimeLocator.processingBackend phía Swift cũng có đường đọc file/JSON có thể ném lỗi thô. Đây là tình huống bundle hỏng, chưa phải bằng chứng bundle đang phát hành bị thiếu file.

Điều chỉnh cả hai đầu vì cùng xác minh một backend:

1. Không tìm thấy backend ứng viên theo đường tìm hiện có → processing.pitchBackendUnavailable.

2. Backend đã có manifest nhưng thiếu/không đọc được file bắt buộc, manifest sai kiểu/thiếu trường, sai version/revision/hash → processing.pitchBackendMismatch.

3. Chuẩn hóa các lỗi đọc/parse cụ thể tại ranh giới xác minh; không catch rộng rồi bỏ qua. Backend ứng viên bị hỏng phải báo lỗi, không lặng lẽ bỏ kiểm tra hash hay chọn thư viện hệ thống.

4. Giữ thứ tự/tuyến tìm bundle/dev hợp lệ đang có, stamp fields, pinned version và hash. Không cài thêm backend, rebuild native hay đổi thuật toán.

Liên quan: tạo job, Resume/Retry, preflight render, preview và hiển thị lỗi. Nghiệm thu: thư viện mất, binary mất, manifest sai/thiếu trường, hash sai và backend không có đều ra mã đã chốt; không bắt đầu render/publish khi stamp sai. Backend hợp lệ cho stamp y hệt; policy job cũ giữ an toàn và chỉ Resume/Retry chạy lại từ đầu bằng DSP hiện tại vẫn giữ nguyên.

## 2.8. Graph source sai kiểu trả TypeError

Bằng chứng: AudioEngine/graph.py khoảng dòng 588–594 tra membership trước khi kiểm tra string; dict/list gây TypeError. Schema ở đường UI đã hạn chế kiểu: đây là bảo vệ ranh giới engine, không khẳng định người dùng tái hiện được qua UI.

Điều chỉnh: source null/vắng tiếp tục nghĩa hiện tại; source còn lại phải là string trước khi tra node, sai kiểu trả effect.sourceUnavailable. Không ép kiểu, không biến dict/list thành ID; giữ kiểm tra tồn tại, self-edge và cycle.

Nghiệm thu: dict/list/number/bool/string rỗng/string lạ đều bị từ chối đúng mã; None và ID hợp lệ xử lý như cũ; DAG/PDC và detector không trộn âm thanh nguồn vào output ngoài ý muốn.

## 2.9. Cache cleanup báo thiếu số mục đã xóa

Bằng chứng: CacheCleanup.swift khoảng dòng 117–119 chỉ đếm DELETE cache_entries. LEFT JOIN hiện có cho phép xóa artifact mồ côi không có cache row. Test shared-cache hiện có yêu cầu 2 entries khi 2 cache records dùng chung một artifact, bytes chỉ tính file một lần.

Điều chỉnh giữ tương thích:

1. Định nghĩa removedEntries = số cache records đã xóa; orphan artifact không có cache record được tính 1 mục.

2. Ghi lại số cache rows đã xóa; sau khi xóa artifact thành công tăng max(1, số cache rows). Transaction thất bại không công bố báo cáo thành công.

3. freedBytes vẫn là số byte thực unlink; metadata của file đã mất có thể tăng entries nhưng bytes bằng 0. Pending-unlink retry không cộng entries lần hai.

4. Giữ nguyên criteria/candidate order, lease, pin/refcount/version protection, identity ledger/path/inode/mtime guards và source protection.

Liên quan: báo cáo cleanup/preview và IPC removed/freedBytes; không đổi schema hay thêm UI. Nghiệm thu: orphan có/mất file; hai rows chung artifact; reference còn sống/pin/version/source; rollback; unlink retry; chạy lại không double-count; automatic eviction giữ đúng lựa chọn.

## 2.10. Nhánh preview offset_phase dư

Chỉ xóa nhánh offset_phase không thể chạy tới ở snapshot_renderer.py khoảng dòng 83–84, vì nhánh tổng quát phía trên đã return True. Đây là dọn đúng mã trùng đã chỉ ra, không tính thành lỗi âm thanh mới.

Giữ yêu cầu full-context của effect đang bật, preroll/history và preview crop. Nghiệm thu bằng kiểm thử preview/full-render sẵn có; không mở đợt tối ưu renderer.

# 3. Những phần cần điều chỉnh và phần chỉ cần kiểm chứng

Thay đổi chính dự kiến: RoutingGraph; StudioUIState/LiveEffectItem; EffectEditorView; StudioBackendController; TimelineWorkspaceView; StructuredDialogView; các caller localization đã liệt kê và StudioLocalization; mixer.py; pitch_time.py; RuntimeLocator; graph.py; CacheCleanup; đúng nhánh dư snapshot_renderer.py. Chỉ thêm helper nhỏ nếu cần chia sẻ chuyển đổi/validation hoặc kiểm chứng hành vi thật.

Chỉ kiểm chứng mặc định, không sửa sẵn: NativeEffectState; AssetMutations; ProjectPresets/ProjectSnapshot; AudioEngineBridge; RenderJobs/ProcessingJobs; AudioPlayerService; IPC schema; thuật toán DSP; job recovery; export/import; Routing draft; role confirmation và A/B. Mở rộng sang các tệp này chỉ khi có bằng chứng phụ thuộc trực tiếp; thay đổi hành vi ngoài phạm vi phải trình lại.

Giữ nguyên các quyết định đã chốt: EQ/limiter auto guard; Routing draft không mất sửa hợp lệ và cảnh báo cục bộ; role không tự tiếp tục sau xung đột; A/B không dùng gain cũ khi file đổi, phát mức gốc lúc chờ xác minh và giữ reason=range; thông báo export/quay lại ngữ cảnh trước; import permission mapping; R1 bypass noise/breath, automation và downmix hiện có.

# 4. Trình tự triển khai dự kiến — 6–9 giờ

1. **Khóa đường nền và viết regression tái hiện: 30–45 phút.** Ghi diff/hash, xác định test hiện có; thêm ca kiểm chứng hành vi thay vì test soi chuỗi source.

2. **Routing legacy + null round-trip: 90–120 phút.** Hoàn tất cùng nhau vì chung source contract, rồi xác minh preset/snapshot/delete và sửa không liên quan được giữ.

3. **Timeline + batch dialog + locale: 90–120 phút.** Xác lập một nơi cập nhật selection; kiểm chứng command payload và xung đột bằng state/job thực.

4. **Ba ranh giới lỗi engine/backend + cache + nhánh dư: 60–90 phút.** Không thay số học DSP hay cache safety.

5. **Kiểm chứng tập trung, review diff và báo cáo: 90–120 phút.** Gom selector cần thiết chạy một lượt sau khi mã ổn định; chỉ chạy lại phần bị tác động khi sửa thêm hoặc còn kết quả chưa giải thích được. Không mở thêm smoke để bù thiếu assertion. Thời gian toàn đợt là ước lượng, không rút gọn kiểm tra cần thiết để đạt số giờ.

Mỗi nhóm chỉ hoàn tất khi có regression đúng nguyên nhân, sửa nhỏ nhất và kiểm tra phụ thuộc trực tiếp. Không dùng một đợt refactor lớn để giải quyết nhiều lỗi rời nhau.

# 5. Ma trận kiểm chứng khi được duyệt triển khai

Các hàng dưới đây là việc sẽ chạy, chưa phải kết quả PASS.

| Nhóm | Selector/ca kiểm chứng cụ thể dự kiến | Kết quả bắt buộc |
|---|---|---|
| Routing | PostReviewWorkflowTests: bổ sung testLegacyDSPSourceUsesCanonicalParamsAndStrictness, testLegacyDSPSourceCycleRejectsAtomically; parameterize hai effect, precedence, off, strict scope | Legacy/modern cùng quy tắc; cycle không lọt; invalid mutation giữ graph/effect/revision/history; không rewrite legacy |
| Source hydrate/serialize | FollowupUIBoundaryTests: bổ sung testSourceSelectionPreservesNullAndLiteralNullID, testSourceSelectionTransitionsOverrideHydratedNull | JSON null khác string “null”; None↔ID không bị metadata cũ ghi đè; tham số khác giữ nguyên |
| Source/language/context | FollowupUIBoundaryTests: bổ sung testSourceSelectionLanguageChangeKeepsUnsavedEdits và testSourceSelectionContextResetDoesNotLeak | VI↔EN không mất draft/touched flags; đổi effect/project/undo/redo đúng dữ liệu |
| Timeline parser | AudioStudioAppTests/TimelineSelectionTests mới: testSelectionAbsentKeysFallbackButInvalidKeysReject, testInvalidSelectionHasNoPlaybackSideEffects | Vắng khóa fallback từng khóa; rỗng/sai/NaN/Inf/overflow/negative/zero-length bị từ chối trước side effect |
| Timeline tích hợp | TimelineSelectionTests: testSetClearUpdatesPlayerAndUIFromSameFrames, testNilPlayerDoesNotCreateSelection, testOldPreviewCannotRestoreSelection | UI và loop cùng frame; nút trên/dưới gửi đúng payload; project ngắn/rỗng không vùng giả; preview cũ không ghi đè |
| Queue dialog | FollowupUIBoundaryTests: bổ sung testBatchAddPreflightKeepsDialogAndDraftOnConflict, testBatchAddConfirmDispatchesReviewedContextOnce | Đường confirm thật dùng cùng validation; showError thật giữ activeDialog; invalid=0 dispatch, valid=1 đúng payload |
| Queue backend | AudioStudioAppTests/QueueAddCompletionTests mới: testQueueAddRevisionRaceDoesNotCreateJobOrRetry, testQueueAddErrorDoesNotOverwriteNewNotice; test transaction hiện có | Ép race bằng barrier; lỗi không tăng job/snapshot, không auto-retry; notice ownership giữ nguyên |
| Locale | Mở rộng testNewErrorsAndScopedLiveLabelsTranslateInBothLanguages; bổ sung testScopedDialogAndCheckboxRenderEnglishWithoutChangingData | Từng literal trong danh sách hữu hạn render đúng; placeholder và dữ liệu động giữ nguyên; model special-case đúng |
| Empty mix | test_followup_612.py::test_empty_graph_has_domain_error mở rộng cho entrypoint mixer | ValueError có mix.noAudioInRegion; không tạo/ghi đè output; PCM hợp lệ không đổi |
| Backend stamp | Bổ sung test_backend_stamp_failures.py và StudioBackendTests/RuntimeBackendValidationTests.swift với backend fixture riêng | Không ứng viên=Unavailable; có manifest nhưng thiếu/sai file/JSON/field/hash=Mismatch; Swift/Python nhất quán; valid stamp y hệt; lỗi chặn render |
| Graph source type | test_snapshot_graph.py: bổ sung test_graph_source_invalid_type_uses_domain_error, test_graph_valid_source_contract_unchanged | dict/list/number/bool/string lạ trả effect.sourceUnavailable, không TypeError; None/valid/off/self/cycle theo quy tắc |
| Cache | CacheCleanupRegressionTests toàn class; thêm testOrphanArtifactCountsOneEntry, testCleanupRetryDoesNotRecountOrphan; testAutomaticEvictionUsesNewestAccessAcrossSharedEntries | Orphan=1; shared 2 rows=2; bytes unlink một lần; mất file=0 bytes; bảo vệ pin/refcount/source/path/rollback |
| Preview/R1 | Ca liên quan test_preview_region.py; test_f1f4_regressions.py::test_preview_after_offset_and_automation_matches_full_render và nhóm test_r1_* | Full-context/crop giữ nguyên; bypass/automation không tái phát; revision vẫn 4 |
| Liên kết dữ liệu | Fixture QA dùng lại cho save/reopen, source/preset/snapshot/job; integrity_check, foreign_key_check và assertion quan hệ | integrity_check=ok, FK=0; source ID/project/revision/snapshotHash đúng; source và output hoàn tất giữ hash |

Các selector ghi “bổ sung”, lớp/tệp ghi “mới” là tên dự kiến sau khi được duyệt, không phải test đã tồn tại hoặc đã chạy. Có thể gộp ca cùng fixture thành test parameterized, giữ đầy đủ assertion. Tái sử dụng configureForTesting/IPC router hooks; chỉ thêm điểm quan sát tối thiểu nếu private handler/player chưa kiểm chứng được. Không đổi API công khai chỉ để test, không tạo framework hay logic mock thay cho sản phẩm.

Mỗi lỗi có bằng chứng trước/sau: regression thất bại đúng nguyên nhân trên baseline chưa sửa hoặc probe hành vi tái hiện rõ; sau patch ca đó đạt. Nhánh dư chỉ cần chứng minh preview không đổi. Bằng chứng là kết quả gọi đường xử lý thật cùng state/DB/file/PCM; không dùng test tìm literal trong source thay kiểm chứng hành vi.

Tận dụng thêm testPresetRemapsDSPSourceByExistingTargetMappingAndRejectsMissingSourceAtomically, testStringRegionsSaveSnapshotPresetAndLegacyReadWithoutChangingSources và testRegionKindsKeepTheirSchemaNullAndFrameGuards. Giữ test R1 và các test A/B range/gain/role hiện có liên quan tới thay đổi controller; không viết thêm bộ test rộng cho tính năng không đụng tới.

Chạy một lượt compile/build cần thiết sau các sửa Swift và các selector theo bảng, ghi lệnh thực tế cùng toolchain vào log. Với đầu vào hợp lệ không thay đường số học, so sánh PCM/buffer hoặc stamp bằng giá trị/hash chính xác khi có tính xác định; ca DSP hiện có giữ tolerance đã xác lập, không nới ngưỡng để test qua. Không mặc định chạy toàn bộ suite lặp lại. Ca bắt buộc bị skip/blocked mà chưa có bằng chứng tương đương thì mục liên quan chưa hoàn tất.

Tối đa **2 phiên smoke QA ngắn, tổng 20–30 phút**, dùng AUTOMIX_QA_ROOT riêng gắn vào mọi launcher, không mở database sản xuất. Chỉ chạy sau test tự động liên quan đạt; mỗi phiên lưu kết quả ngắn/ảnh khi cần. Không dựng phiên smoke khác cho từng ca biên đã có test tự động.

1. Effect Editor/Routing: null và nguồn thật → sửa tham số khác → save/reopen; kiểm tra liên kết nguồn/preset ở cùng dự án QA.

2. Timeline/Queue/EN: bật/đặt/xóa vùng chọn khi preview; stale dialog rồi thêm job hợp lệ; xem các nhãn được sửa. Không render cả thư viện hoặc thử lại toàn ứng dụng.

# 6. Cổng nghiệm thu, bằng chứng và khôi phục

Chỉ kết luận sửa đủ khi mục 1–9 có regression đúng nguyên nhân, kiểm tra phụ thuộc trực tiếp và bằng chứng theo bảng đạt; mục 10 giữ kết quả preview. Đường dữ liệu cần đối chiếu: UI có kiểu → payload IPC → validation/CAS → dữ liệu chuẩn hóa → snapshot/preset/job → player/output → thông báo, tùy nhóm. FK sạch là điều kiện cần; vẫn phải assert source ID, project/revision và snapshotHash đúng.

Review diff theo baseline và allowlist, giữ sửa cũ và chức năng nền, không thêm feature/dependency/schema/algorithm hoặc file ngoài phạm vi. Mức “10/10” chỉ đánh giá độ đầy đủ, nhất quán và khả năng kiểm chứng của kế hoạch; kết quả ứng dụng dựa vào kiểm chứng thực chạy, không hứa trước không còn mọi lỗi.

Báo cáo triển khai phải có bảng: mục → file/dòng → thay đổi → test/lệnh thực chạy → pass/fail/skip → tệp log/kết quả → giới hạn còn lại. Ghi hash/commit nền và hash các file cuối để bằng chứng gắn đúng phiên bản. Tách kết quả mới khỏi số liệu Antigravity/R1 cũ.

Nếu có test đỏ mới, output/hash đổi ngoài dự kiến, dữ liệu liên kết sai hoặc phải sửa thuật toán: dừng nhóm liên quan, giữ log và trình nguyên nhân/phạm vi cần mở. Không giải quyết bằng tắt validation/test, bỏ hash/CAS hoặc tự remap dữ liệu.

Khôi phục chỉ phần patch của đợt này dựa trên diff đã chụp; không reset toàn nhánh hoặc ghi đè dirty baseline. Dữ liệu QA có thể tạo lại, dữ liệu thật không bị migration/dọn/xóa trong đợt sửa.

Không còn lựa chọn sản phẩm bắt buộc cần chốt. Giữ nguyên các quyết định người dùng đã chọn. Parser, typed source state, counter và mã lỗi nêu trên là thiết kế kỹ thuật trong chức năng hiện có; không thêm màn hình, nút, workflow hoặc tùy chọn.

# 7. Điều kiện sẵn sàng triển khai

| Cổng | Điều kiện chuyển bước |
|---|---|
| Bắt đầu | Người dùng duyệt; refresh Page/comments và diff; mã thay đổi thì đối chiếu lại đoạn liên quan |
| Mỗi nhóm | Nguyên nhân đã đối chiếu, regression cụ thể, patch trong phạm vi và assertion bảo toàn |
| Kết thúc | Mục 1–9 có bằng chứng đạt; mục 10 giữ preview; compile đạt; tối đa hai smoke; mọi skip/fail công khai |
| Ngoài dự kiến | Buộc đổi algorithm/schema/quan hệ dữ liệu hoặc hành vi ngoài phạm vi: dừng phần phụ thuộc và báo lựa chọn cụ thể; tiếp tục việc độc lập được phép |

Đã triển khai theo phê duyệt. Hai lần smoke render native UI đã hoàn tất, lần cuối đạt; kiểm thử dữ liệu, Timeline/Queue, A/B/role và job policy có log. Các số liệu và giới hạn môi trường được ghi trong báo cáo triển khai. Nội dung các mục trên là hợp đồng đã dùng để nghiệm thu.
