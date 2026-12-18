# Kết quả cần đạt và ranh giới

Sửa đủ 5 nhóm tồn dư trong báo cáo Antigravity cập nhật 20:28 ngày 17/12/2026: quyền thông báo, lỗi phân tích, nút thiếu model, nhãn lưu Routing và các chuỗi VI/EN liên quan. Sau sửa, nhãn phải khớp hành động, kết quả tác vụ thuộc đúng ngữ cảnh, dữ liệu và những chức năng hiện có giữ liên kết.

Kế hoạch và đề xuất phù hợp nhất đã được người dùng duyệt để triển khai. Nút thiếu model được chốt mở hộp thoại tải model hiện có; không còn câu hỏi hành vi đang mở. Các lựa chọn kỹ thuật dùng helper/luồng hiện có theo ponytail full.

| Nhóm | Kết quả cần đạt | Ranh giới |
|---|---|---|
| 1. Quyền thông báo | Thao tác plugin cục bộ và mở rồi Hủy Import/Export không làm mất quyền hiển thị kết quả đang chờ | Xác nhận một tác vụ mới vẫn được nhận owner mới; giữ chống completion cũ |
| 2. Phân tích | Lỗi từ phân tích thủ công và sau import được dịch, hiện đúng mức lỗi và đúng owner | Giữ backend analysis, revision, partial import và hợp đồng trả error key |
| 3. Thiếu model | Nhãn và hành động thống nhất với trạng thái thiếu model | Đã chốt mở hộp thoại tải model hiện có |
| 4. Routing | Nút lưu mang nhãn Lưu Routing ở Live | Giữ nguyên save, batch, draft, cảnh báo nội bộ và snapshot fixture |
| 5. VI/EN | Các chuỗi và fallback xác minh dưới đây có bản dịch phù hợp | Dịch tại nơi trình bày; không đổi command, ID, enum, dữ liệu hoặc nối thêm chức năng |

Không thêm màn hình, tính năng, dependency, framework test, migration hoặc service quản lý thông báo mới. Không sửa schema, IPC, FIFO/CAS, DSP, native worker, auto-range guard #10 hoặc thuật toán Save Render State/F1/F3.

# Căn cứ và mức xác minh

Nguồn là final_verification_report_2026_12_17.md trong Antigravity brain/51e08c8d-2304-4cba-af5d-30657aa4d2e2. Đã đọc mã hiện tại và các caller liên quan. Đây là xác minh tĩnh khi lập kế hoạch; chưa chạy test, mở ứng dụng hoặc ghi dữ liệu QA/thật.

Báo cáo nêu “12 chuỗi” nhưng không cung cấp manifest. Kế hoạch dùng danh mục caller/key đã truy nguồn bên dưới thay vì ép số lượng bằng 12 hoặc đoán thêm lỗi. Con số 1.467 pass là kết quả Antigravity, không được dùng thay cho nghiệm thu bản sửa tương lai.

Vị trí dòng dưới đây thuộc source tại thời điểm khảo sát; khi triển khai phải đối chiếu lại hàm và hash, vì checkout đang có nhiều chỉnh sửa hợp lệ chưa commit.

# Thiết kế sửa từng nhóm

## 1. Quyền sở hữu thông báo qua lệnh cục bộ và hộp thoại

Nguồn lỗi nằm ở StudioUIState.toastOperation(for:) tại :484–489, handleUICommand tại Controller:428 và presentExportAudioPanel tại :2527. Chỉ dời beginToastOperation trong panel là chưa đủ vì dispatch đã tăng owner trước khi đi vào panel.

Thêm plugin.ui.closeDetail, plugin.ui.selectRows và plugin.ui.copyLog vào tập lệnh giữ owner hiện có. Giữ nguyên việc đóng popup, chọn dòng, sao chép clipboard và message riêng của snapshot; dispatchPluginUIAction hiện không đẩy message mẫu vào Live nên không cần đổi clipboard hoặc popup.

Với luồng mở Import/Export, phân biệt “mở để chọn” với “đã xác nhận thực hiện”. Ở cửa vào controller, các nhánh picker giữ owner đang có; nhánh đã có payload để thực hiện tác vụ vẫn giữ cách nhận owner hiện hành. Có thể dùng một điều kiện/private helper nhỏ để cùng một phân loại được kiểm bằng test; không tạo một policy framework hoặc đổi nghĩa mọi lệnh trong ứng dụng.

| Điểm vào | Trước khi xác nhận | Khi thực sự thực hiện |
|---|---|---|
| import.addFile / ui.chooseFile | Mở panel không nhận owner mới | Sau OK và có URL hợp lệ, nhận owner tại enqueueImport trước khi chờ FIFO |
| requestImportAudio callback và drag/drop | Hủy panel trực tiếp vốn không tăng owner; giữ nguyên | Cùng vào enqueueImport, nhận đúng một owner cho lần nhập, truyền tới completion |
| export.chooseFolder / export.start thiếu destPath / requestExportAudio callback | Capture owner để bảo vệ lỗi preflight; giữ exportPresentationToken và PID/selection guard | Sau tất cả xác nhận và chọn đích hợp lệ, beginLiveExport nhận owner; không begin thêm vì hàm này đã làm |
| export.start đã có payload thực thi | Không coi là mở panel | Giữ đường dispatch và ownership thực thi hiện có |
| preset.import | Capture ở cửa vào controller | Hàm con đã begin sau OK tại :1846; giữ nguyên, không begin thêm |
| diagnostics.export thiếu path và callback xuất chẩn đoán trực tiếp | Capture trước panel; Hủy không nhận owner mới | Begin sau OK; scope cả success/catch sau await theo owner đó |
| qc.exportReport | Capture trước Save panel | Begin sau OK + guard selection; scope success/catch bằng owner mới |

Owner của import phải được chụp khi người dùng xác nhận/đưa file vào hàng FIFO, không chờ tới lúc task được chạy mới nhận owner, vì lúc đó có thể đã có hành động mới hơn. Truyền owner này qua importAudioURLs, phân tích và refresh liên quan; mọi ghi thông báo kết quả sau await phải kiểm owner và project/selection.

Nhóm picker này chỉ gồm audio Import/Export, preset.import và xuất báo cáo diagnostics/QC, là các caller cùng lỗi đã truy nguồn. diagnostics.export có path sẵn vẫn nhận owner cho tác vụ thực. export.cancel luôn là thao tác thực có claimExportNotice; không đưa vào nhóm capture.

Hủy ở chọn stem, cảnh báo QC, chọn thư mục hoặc Save panel không tự tạo context export, không ghi request export và không thay quyền thông báo. Không khôi phục một owner cũ khi Hủy: việc đó có thể khiến completion cũ được quyền ghi lại thông báo.

Nếu preflight cần hiện một lỗi thật, kiểm captured owner cùng PID/selection/presentation token trước; chỉ khi vẫn còn hợp lệ mới trình bày lỗi bằng cơ chế hiện có. Không để lỗi của panel cũ ghi đè một thông báo mới. Giữ claimExportNotice và nhánh late cancellation để một yêu cầu Hủy muộn vẫn thuộc đúng export.

## 2. Phân tích thủ công và phân tích sau import

analyzeProjectTracks tại Controller:2655–2670 có hai caller: analysis.run tại :604 và importAudioURLs tại :2695. Cả hai nằm trong phạm vi sửa vì cùng hiển thị kết quả của helper này.

Giữ giá trị trả về String? là error key, giữ router request, force flag, CAS/revision và logic đọc kết quả. Chuyển thông báo thành công đang được helper tự gán tại :2669 ra caller: phân tích thủ công hiển thị kết quả riêng; import dùng summary cuối. Điều này tránh helper chiếm thông báo giữa quy trình.

| Đường đi | Điều chỉnh | Kết quả bắt buộc |
|---|---|---|
| analysis.run thành công | Caller nhận owner cho thao tác, kiểm PID/selection/owner sau await rồi hiện thông báo thành công đã dịch | Revision mới được giữ; không thông báo sang project khác |
| analysis.run lỗi | showError(errorKey, owner: owner), không gán raw key vào toastMessage | VI/EN có nghĩa; error flag được giữ, không tự hết hạn như toast thường |
| Import thành công một phần | Dịch riêng error fragment trước khi ghép với basename; giữ count, thứ tự và dữ liệu đã nhập; dùng showError cho summary có lỗi | Không báo toàn bộ nhập thất bại; không rollback file thành công; không hiện raw key đã biết |
| Import thành công đầy đủ | Dùng summary thành công đã dịch, có kiểm owner | Không xuất hiện thông báo phân tích trung gian đè summary |
| Có thao tác/project mới hơn | Vẫn hoàn tất xử lý hợp lệ thuộc request cũ nhưng bỏ việc ghi thông báo sai ngữ cảnh | Không đổi ngược route, selection, revision hoặc thông báo mới |

Các refresh phục vụ thông báo này dùng noticeOwner hiện có; không thay quy tắc hydrate hoặc giảm bảo vệ revision. Khi cần truyền context vào helper private, chỉ thêm tham số nội bộ tối thiểu, không đổi public API hoặc kiểu lỗi backend.

Thông báo import tổng hợp được dựng theo ngôn ngữ tại lúc hiển thị, như cơ chế chuỗi động hiện có. Không bổ sung tính năng tự dịch lại toàn bộ summary đang mở khi đổi ngôn ngữ. Lỗi key đơn tiếp tục dùng getter/localizeError hiện có để đổi ngôn ngữ.

## 3. Nút thiếu model — đã chốt

OverviewWorkspaceView:17 xác định Live thiếu model khi liveTask=separate_only và liveHasSeparationModel=false. Banner tại :107–110 đã gọi state.openModelDialog(); helper tại StudioUIState:623 mở a39_model_download.

Nút chính dùng cùng luồng này: nhãn “Tải model” / “Download model” đã có bản dịch; không gửi processing.start chỉ để mở lựa chọn model. Không tự tải model, chọn model thay người dùng hoặc đổi task sang DSP.

| Trạng thái | Quy tắc đã chốt |
|---|---|
| Đang xử lý | Giữ nút Hủy và a46_cancel_job, ưu tiên trước nhánh thiếu model |
| Live separate_only, thiếu model | Mở hộp thoại tải model hiện có |
| Có model phù hợp | Giữ processing.start và profile hiện có |
| Task khác separate_only | Giữ logic xử lý hiện có |
| Snapshot Mode | Giữ nhãn, route mẫu và fixtures hiện hành |

Đóng hộp thoại không đổi project, task, track, selected version, Routing draft hoặc current route. Cài/gỡ model vẫn đi qua cơ chế xác minh và refreshModels đã có. Phương án này đã được người dùng duyệt.

## 4. Nhãn Routing và footer liên quan

Tại DetailPageView:194, chỉ thay nhãn primary cho a129_routing_editor ở Live thành state.t("Lưu Routing"). Giữ nguyên callback performPrimary → LiveRoutingRows.save tại :211, cơ chế lưu một phần, ACK, khóa/cycle guard và cảnh báo ngay trong Routing đã chốt trước đây.

Dịch primary/secondary title ở lớp trình bày bằng t, với secondary optional giữ nil. Nút “Đánh dấu đã đọc” ở :184 dùng cùng cách dịch vì notification center không có footer. Giữ nguyên notification.readAll và các callback hiện có; không nối thêm chức năng cho các case đang default: break.

Không sửa StateAndDetailFixtures để đổi nhãn mẫu “Thêm kết nối”. t() vốn giữ văn bản gốc trong Snapshot Mode nên phải tiếp tục bảo toàn kết quả mẫu.

## 5. Danh mục dịch và fallback đã xác minh

Chỉ sửa bảng dịch và điểm trình bày. Giữ nguyên tên file, command, payload, error key backend thật và dữ liệu model/filter. Mỗi dòng dưới đây phải xuất hiện trong manifest triển khai với caller, thay đổi thực tế và ca kiểm chứng.

### Các literal đã gọi t nhưng thiếu enMap

| Caller | VI hiện tại | EN cần có |
|---|---|---|
| AudioStudioApp:222 | Plugin không còn trong danh sách. | Plugin is no longer in the list. |
| StudioUIState:742 | Không có thao tác để hoàn tác | No action to undo |
| StudioUIState:752 | Không có thao tác để làm lại | No action to redo |
| TimelineWorkspaceView:184 | Chưa chọn vùng thời gian | No time region selected |
| LiveRoutingRows:29 | Dự án chưa có tuyến âm thanh. | The project has no audio routes. |

Năm caller đã dùng t nên chỉ cần thêm bản dịch, không phải sửa cả năm tệp caller.

### Nhãn action của DetailPageSpec

| VI được dùng trong Live | EN cần có | Lưu ý |
|---|---|---|
| Đánh dấu đã đọc | Mark as read | Nút notification tại :184 |
| Quay lại Model AI | Back to AI Models | Giữ callback/route hiện có |
| Lưu thông số | Save parameters | Chỉ đổi nhãn |
| Lưu Routing | Save Routing | Thay nhãn Live “Thêm kết nối” |
| Kiểm tra routing | Validate routing | Không thay validation/action |
| Sao lưu ngay | Back up now | Không thay backup |
| Lưu cấu hình mới | Save new preset | Không thay preset |
| Nhập cấu hình | Import preset | Không thay sanitization/schema |
| Xử lý theo kế hoạch | Process according to plan | Chỉ dịch action đã có |
| Quay lại kết quả | Back to results | Không đổi selected version |
| Đóng hướng dẫn | Close guide | Chỉ dịch |
| Áp dụng ngôn ngữ | Apply language | Không đổi enum ngôn ngữ |

Lọc thông báo, Hoàn tác và Nghe thử nhanh đã có bản dịch; tái dùng. Không thêm dịch nhãn Routing cũ chỉ để đủ số đếm. Hai nhãn của TablePageSpec “Áp dụng công việc” và “Xử lý tự động” không thuộc tập DetailPageSpec này, không đưa vào đợt sửa theo suy đoán.

### Error key và chuỗi trực tiếp của hai luồng bị sửa

| Key / literal | VI | EN |
|---|---|---|
| analysis.projectRequired | Chọn dự án trước khi phân tích âm thanh. | Select a project before analyzing audio. |
| analysis.sourceMissing | Thiếu đường dẫn tệp âm thanh nguồn. | The source audio file path is missing. |
| analysis.noTracks | Dự án chưa có track để phân tích. | The project has no tracks to analyze. |
| analysis.sourceChanged | Tệp âm thanh nguồn đã thay đổi; hãy kiểm tra lại tệp. | The source audio file changed. Check the file and try again. |
| analysis.alreadyRunning | Lượt phân tích này đang chạy. | This analysis request is already running. |
| analysis.cancelled | Đã hủy phân tích âm thanh. | Audio analysis cancelled. |
| asset.import.failed | Không thể nhập tệp âm thanh. | Could not import the audio file. |
| plugin.scanFailed | Không thể quét plugin. | Could not scan the plugin. |
| diagnostics.exportFailed | Không thể xuất báo cáo chẩn đoán. | Could not export the diagnostic report. |
| Đã hoàn tất phân tích âm thanh. | Giữ văn bản VI | Audio analysis completed. |
| Đã nhập %@ tệp. | Giữ count từ response | Imported %@ files. |
| Lỗi: | Giữ cách nối danh sách lỗi | Errors: |
| Chọn thư mục xuất stem | Giữ prompt hiện có, đưa qua t | Choose stem export folder |

analysis.failed đã có VI/EN nên giữ nguyên. Các key analysis cụ thể được truy từ AudioEngineBridge:111–190, chỉ bổ sung bản dịch trong UI; không sửa backend.

Bốn vị trí Controller:1224/1296/1465/1540 hiện ghép 20 fallback động chưa có bản dịch. Cách sửa nhỏ hơn là dùng operation.failed cho plugin/effect và processing.failed cho processing khi messageKey không có. Cả hai key đã có VI/EN; luôn ưu tiên messageKey thực từ backend. Nếu trả chuỗi rỗng, xử lý như thiếu key ở đúng các nhánh này.

Tập command đã rà: plugin.jobPause/jobResume/jobCancel; processing.fallback/reviewStems; plugin.setEffectMode/setParams/setLocks/reorderEffect/removeEffect/replaceEffect/editorOpen/editorClose/resolveRequired; effect.setMode/setParams/reset/lock/bandAdd/bandRemove. Không thêm 20 bản dịch trùng ý nghĩa. Thay hai fallback literal “Quét thất bại” và “Lỗi xuất báo cáo” bằng key cụ thể ở bảng trên.

# Tệp sẽ sửa và phần chỉ dùng đối chiếu

Dự kiến đúng 5 tệp production; không tạo target hoặc dependency mới.

| Tệp | Điều chỉnh giới hạn |
|---|---|
| AudioStudioApp/StudioBackendController.swift | Owner ở cửa vào/panel/nhập file; hai caller phân tích và summary; fallback lỗi; prompt stem |
| StudioFixtures/StudioUIState.swift | Phân loại ba lệnh plugin cục bộ; helper nhỏ phục vụ phân loại picker nếu thực sự cần |
| StudioScreens/CoreFlows/OverviewWorkspaceView.swift | Nhãn/action thiếu model sau khi chốt |
| StudioScreens/StatesAndDetails/DetailPageView.swift | Nhãn Routing Live và dịch action title |
| StudioDesignSystem/Tokens/StudioLocalization.swift | Các enMap/errorMap đã liệt kê, tái dùng key có sẵn |

Chỉ đọc để giữ hợp đồng: LiveWorkflowState.beginLiveExport/claimExportNotice/finishLiveExport, LiveRoutingRows.save, StateAndDetailFixtures, refreshCurrentProject, backend analysis/Save/export, snapshot và registry.

Test ưu tiên mở rộng PostReviewPresentationTests, RenderAndLocaleTests và RoutingDraftRecoveryTests. Nếu cần ca controller riêng, thêm một tệp test gọn trong AudioStudioAppTests hiện có, dùng configureForTesting DEBUG/router handler sẵn có; không nhét test notice không liên quan vào SaveCompletionTests. SaveCompletion được chạy làm hồi quy. Test seam mới nếu buộc phải có chỉ ở DEBUG và nội bộ, không tạo abstraction production để giả lập toàn bộ AppKit.

# Những điều phải bất biến và cách chứng minh

| Liên kết / chức năng | Điều phải giữ | Bằng chứng cần lưu khi triển khai |
|---|---|---|
| Project → version → snapshot → QC/artifact | Không sửa các ID, owner, hash, file hoặc renderStale chỉ để đổi UI | So graph/DB trước-sau trên QA; chỉ những request nghiệp vụ có sẵn được phép thay dữ liệu vốn thuộc request đó |
| Import → tracks/assets → analysis | Giữ kết quả file thành công, tên lỗi/thứ tự/count, revision và hàng đợi mutation | Fixture có file thành công/lỗi; đối chiếu track/asset linkage và expected CAS |
| Export → context/exportId → notice/returnRoute | Không tạo request khi Hủy; thao tác thật giữ ID, token, QC confirmation và route quay về đã chốt | Đếm request, kiểm context/notice owner; regression retry/late cancellation/newer notice |
| Routing draft → batch → history | Chỉ đổi nhãn; save/ACK/valid edits, partial failures và undo/redo không đổi | Regression draft recovery + footer; so dispatch command/payload |
| Ngôn ngữ/model → UI state | Đổi ngôn ngữ không đổi command, enum, selected IDs; mở model không tự tải/chạy xử lý | VI/EN/VI cho nhãn và key đơn; kiểm command log, model/project selection và trạng thái dialog |

Save Render State, F1 recovery và F3 native là baseline phải giữ. Không thay công thức freshness, hydrate chung, FIFO/CAS, publication, export lineage hoặc guard #10.

# Ma trận kiểm chứng gọn

Không mặc định chạy lại 1.467 test, toàn bộ snapshot, DSP, model download hoặc AU/VST. Dùng fixture dữ liệu nhỏ và barrier/await có kiểm soát; không dùng sleep tùy ý để tạo race.

| Nhóm ca mục tiêu | Expected bắt buộc |
|---|---|
| Tác vụ đang chờ + closeDetail/selectRows/copyLog | Owner giữ nguyên; completion hợp lệ vẫn hiện; thao tác UI/clipboard vẫn đúng |
| Audio import/export: dispatch và callback trực tiếp; Hủy trước confirm | Không nhận owner mới, không gửi request ghi dữ liệu, không tạo export context |
| Preset import, xuất diagnostics/QC: Hủy và OK qua từng cửa vào | Hủy giữ owner; OK nhận đúng một quyền cho tác vụ, completion/catch không đè notice mới; không đổi sanitize/QC/report |
| OK thực sự; import còn chờ FIFO; export có context | Nhận đúng quyền cho tác vụ tại thời điểm xác nhận; thao tác mới hơn vẫn thắng |
| Preflight chậm + thao tác mới/project A→B→A/panel mới | Lỗi/completion cũ không đổi thông báo, route hoặc selection mới |
| Export retry/cancel/completed tranh thứ tự | Giữ đúng exportId/returnRoute, thông báo của lần mới không bị lần cũ đè; late cancellation regression đạt |
| Analysis success/failure qua router/controller | Hai caller đúng; known key VI/EN có nghĩa; lỗi giữ error flag; helper không tự phát success giữa import |
| Import partial và toàn bộ thành công | Count, basename, thứ tự và dữ liệu thành công giữ nguyên; chỉ partial có error flag; không raw key đã liệt kê |
| Thiếu model / có model / task khác / đang xử lý | Đúng bảng trạng thái sau khi chốt CTA; không tự tải model hoặc đổi task |
| Routing label VI/EN + Save/Undo/footer | Label đúng, command/payload/save draft không đổi; Snapshot giữ nhãn mẫu |
| Manifest dịch, fallback nil/rỗng, VI→EN→VI | Mọi dòng manifest có expected cụ thể; backend key thật vẫn được ưu tiên; ID/filter không đổi |
| SaveCompletion + Routing + notice/export presentation | Toàn bộ regression liên quan đạt trên đúng source được bàn giao |

Chạy một lượt các nhóm liên quan sau khi test mục tiêu đạt: SaveCompletionTests, PostReviewPresentationTests, RenderAndLocaleTests, RoutingDraftRecoveryTests và FollowupRoutingAndNoticeTests, cộng test controller mới của đợt này. Test build phải biên dịch được AudioStudioApp và các view đổi; nếu swift test đã build đầy đủ thì không build lặp chỉ để tăng số kiểm tra.

Smoke tối đa một lượt đại diện nếu cần kiểm chứng AppKit panel/CTA thật mà test chưa bao phủ: mở/hủy panel, kiểm thông báo tác vụ và mở/đóng model dialog trên QA riêng. Không chạy thêm nếu không có lỗi mới. Nếu chưa chạy GUI, ghi rõ phần chỉ kiểm state/router/source; không trình bày như đã kiểm GUI.

Native/backend không sửa: đối chiếu hash với baseline; không chạy lại native live probe hoặc render audio chỉ để chứng minh thay đổi nhãn/ownership.

# Trình tự triển khai và bằng chứng bàn giao

Chỉ thực hiện sau khi kế hoạch được chốt và người dùng yêu cầu triển khai riêng.

1. **Baseline và QA — 10–15 phút.** Chụp HEAD/status/hash cùng file untracked; xác minh source QA khớp checkout và đường AUTOMIX_QA_ROOT tách biệt. Chốt manifest chuỗi/caller từ source hiện tại. Đầu ra: baseline và danh sách tệp được phép sửa, chưa thay dữ liệu thật.

2. **Owner và phân tích — 25–35 phút.** Bổ sung regression bắt lỗi hiện tại, sửa điểm nhận owner và presentation của hai caller. Đầu ra: ca Hủy không chiếm owner, tác vụ mới vẫn chống completion cũ, partial import giữ dữ liệu.

3. **Nhãn/model/bản dịch — 15–25 phút.** Sửa nhãn Routing và CTA đã duyệt; bổ sung manifest map và fallback nhỏ nhất. Đầu ra: nhãn VI/EN khớp action, command/payload không đổi, snapshot mẫu giữ nguyên.

4. **Nghiệm thu mục tiêu — 25–35 phút.** Chạy ma trận và regression một lượt; dùng DB QA read-only để kiểm integrity/FK và liên kết. Chỉ một smoke đại diện nếu cần. Đầu ra: expected/actual, lệnh/cwd/QA root, log/exit code và source hashes; phần chưa kiểm phải ghi riêng.

5. **Review và bàn giao — 10–15 phút.** So incremental diff, kiểm không đụng baseline ngoài phạm vi, lưu patch riêng và thử reverse-check trên QA. Đầu ra: finding → thay đổi → test → bằng chứng; không tự commit/push/đóng gói.

Ước lượng 85–125 phút sau khi chốt CTA; build lạnh hoặc giới hạn môi trường có thể làm tăng thời gian. Không dùng mốc thời gian này để bỏ qua kiểm chứng cần thiết.

Bàn giao cần có một báo cáo trong docs và thư mục evidence của riêng đợt sửa: manifest trước/sau, patch incremental, command/log mới, bảng expected/actual, DB linkage/integrity và coverage thực tế. Không dùng số pass cũ thay cho test sau sửa; không hứa trước số test pass.

# Điều kiện dừng và hoàn tác

| Tình huống | Xử lý |
|---|---|
| Cần đổi DB/schema, IPC, DSP, native, dependency hoặc nối thêm chức năng | Dừng phần mở rộng, báo bằng chứng/tác động để chốt phạm vi; không tự làm |
| Fixture mâu thuẫn contract hoặc con số báo cáo không khớp source | Điều chỉnh danh mục theo bằng chứng, không ép expected hoặc thêm key cho đủ số |
| Test owner/partial import/Routing/Save/export hoặc build thất bại | Chưa nghiệm thu; điều tra đúng thay đổi liên quan, không che bằng tổng pass |
| Có chỉnh sửa đồng thời hoặc source QA lệch | Giữ công việc người dùng, cập nhật baseline và thử lại phần bị ảnh hưởng |
| Cần hoàn tác | Chỉ hoàn tác hunk/patch của đợt này sau kiểm trên QA; không reset checkout, xóa DB hoặc xóa file người dùng |

Bản vá không cần migration hay phục hồi dữ liệu thật. Nếu phát sinh nhu cầu sửa dữ liệu thật, báo riêng trước khi thực hiện.

# Quyết định đã chốt và tiêu chuẩn hoàn tất

Đã chốt nút chính khi Live thiếu model mở hộp thoại tải model hiện có, nhãn “Tải model”; các trạng thái còn lại giữ theo bảng mục 3. Người dùng đã yêu cầu triển khai kế hoạch.

| Tiêu chí hoàn thiện | Điều kiện đạt |
|---|---|
| Phạm vi và bằng chứng | 5 nhóm gắn caller/key cụ thể; không trộn lỗi vòng cũ hoặc suy đoán đủ “12” |
| Thiết kế nhỏ nhất | 5 tệp production dự kiến; giữ owner/token/return contract, không framework mới |
| Dữ liệu và chức năng | Có invariant và cách chứng minh cho project/version, import/export, Routing, model/ngôn ngữ |
| Kiểm chứng hiệu quả | Ma trận mục tiêu, regression sẵn có, QA tách biệt, tối đa một smoke có lý do |
| Sẵn sàng triển khai | Thứ tự, đầu ra, ước lượng, điều kiện dừng/hoàn tác và CTA được người dùng chốt |

Kế hoạch đã hoàn thiện các khoảng trống kỹ thuật và đã chốt CTA, đạt 10/10 về độ đầy đủ trong phạm vi đã xác định. Điểm kế hoạch không chứng minh code đã đúng hoặc toàn bộ ứng dụng không lỗi; nghiệm thu triển khai cần bằng chứng mới theo ma trận.
