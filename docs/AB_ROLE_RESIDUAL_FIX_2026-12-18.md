# Sửa hai lỗi còn lại của xác nhận role và A/B

Đã triển khai đúng phạm vi R1/R2 được duyệt. Bộ nghiệm thu cuối đạt **58 bài Swift và 24 ca Python**, không có assertion thất bại. Kiểm thử chạy tối 17/12; hoàn tất bàn giao 18/12/2026. Chưa commit hoặc phát hành.

## 1. R1 — xác nhận cũ không tự tiếp tục sau xung đột

- Mỗi lần xác nhận có token dùng một lần, tách khỏi context của dialog. UI chốt token khi bấm; controller tiêu thụ trước `await` đầu tiên. Lệnh cũ trong FIFO không được mượn revision/token mới.
- CAS thất bại giữ nháp theo ID track còn hợp lệ, bỏ mục đã xóa và yêu cầu xác nhận mới. Các giá trị gain/routing/effect/automation và role đã khóa được giữ.
- Nếu chưa lưu mà refresh lỗi, nút **Tải lại** chỉ đọc và cập nhật nháp. Cần bấm **Xác nhận** mới để ghi/resume. Nếu đã lưu rồi refresh lỗi, retry chỉ đọc, không ghi lại role.
- Thành công chỉ tiếp tục một lần, sau khi kiểm lại context, project, revision và ý đồ xử lý. Hủy, trung tính, bypass theo task/project và lịch sử snapshot giữ hành vi hiện có.

Tệp liên quan: `StudioBackendController.swift`, `StudioUIState.swift`, `CustomDialogsPartA.swift`, localization và các test role.

**Bằng chứng:** FIFO production với hai xác nhận cũ và writer khác tăng revision: dừng ở revision **1**, role chưa khóa, **0** lần `processing.start`, dialog còn mở. Xác nhận mới tăng lên revision **2**, gọi xử lý đúng **1** lần, giữ gain **−2 dB** của writer khác. Spy chặn xử lý để không tạo job render trong ca FIFO. Test khác kiểm riêng tải lại trước/sau commit, nháp đã xóa track, cancel, neutral, đổi intent/project, phân tích lại và snapshot.

## 2. R2 — A/B không dùng gain cũ khi file đổi

- Measurement giữ hash của hai file đã được đo/xác minh; bước xác minh lại chỉ đối chiếu hash này, không lấy nội dung mới làm baseline.
- Play/phát tiếp, bật lại matching và khôi phục pair sau preview/Solo kiểm identity nhanh. Khi cần xác minh hash, phát ngay với compensation **0 dB**, giữ tùy chọn matching và hiển thị trạng thái kiểm tra.
- Worker nội bộ `playback.verifyPair` chỉ đọc/hash theo khối **1 MiB**, không giải mã hay đo LUFS lại. Dùng deadline monotonic **10 giây**, gồm khởi động/hello; hủy/timeout dừng riêng session đó. Cleanup tiến trình có thể thêm thời gian rất ngắn sau deadline; kết quả quá hạn không được khôi phục gain.
- Chỉ kết quả đúng pair/request/generation, còn hạn và identity hợp lệ mới khôi phục cache. Hash/identity đổi: unavailable/unity đến khi nạp lại pair được xác minh hoặc tạo preview mới. Timeout/lỗi tạm: unity, chỉ thử lại ở thao tác Play/bật matching mới; không lặp nền.
- Seek nội bộ không tạo vòng xác minh hash mới; toggle, time sync, loop, Solo, preview và giao diện legacy tiếp tục theo đường hiện có. Matching chỉ tác động monitor.

Tệp liên quan: `AudioPlayerService.swift`, `AudioEngineBridge.swift`, `StudioBackendController.swift`, UI state/localization, worker và các test A/B.

**Bằng chứng:** CoreAudio offline phát peak **0,2** ở unity trong lúc kiểm tra. File đổi nội dung nhưng giữ inode/kích thước/mtime vẫn bị hash từ chối, trạng thái unavailable và gain 0. Có ca kết quả muộn, deadline hết, hủy đang đọc, timeout lúc hello, tắt/bật matching, pause, seek và quay lại từ Solo/preview. Worker session khác vẫn trả hello sau khi hủy session xác minh.

## 3. Kiểm chứng và liên kết dữ liệu

| Nhóm | Kết quả nghiệm thu |
|---|---|
| Xác nhận role | 9 bài trực tiếp + 1 bài FIFO production đạt; giữ graph, nháp hợp lệ và revision/resume đúng. |
| Native A/B và xác minh | 4 bài Pair hiện có cập nhật theo hành vi đã duyệt + 4 bài verification mới đạt; phép so PCM giữ ngưỡng sai số **0,00001**. |
| Các luồng liên quan | Tổng cộng **58 bài Swift** đạt, gồm UI/locale, notice/import/analysis, preview/clock, selection/loop, meter, stem/legacy và linked edit → preview → render → MP3 export. Một số bài có nhiều bộ tham số. |
| Python | **24 ca** đạt: 14 ca đo cũ + 10 ca xác minh hash, mutation giữa lần đọc, deadline, validation và launch token. Xác minh không gọi decoder/meter, không sửa byte nguồn. |
| Dữ liệu | **80 DB fixture** của lượt nghiệm thu có `integrity_check=ok`, `foreign_key_check` rỗng. Test liên kết kiểm routing/effect/automation, snapshot và byte source/mix/master/export. Export MP3 của ca liên kết có **66.285 byte**, revision **15**. |

Log chính: [nghiệm thu Swift](evidence/ab-role-residual-fix-2026-12-18/swift-acceptance.log), [Python](evidence/ab-role-residual-fix-2026-12-18/python.log), [DB](evidence/ab-role-residual-fix-2026-12-18/database-checks.json), [lệnh và lịch sử chạy](evidence/ab-role-residual-fix-2026-12-18/commands-and-results.json).

Các lượt trung gian được giữ trong evidence: fixture ban đầu dùng revision mock cố định, phục hồi mtime mất độ chính xác và chưa đợi đủ frame cho ramp CoreAudio; một lượt build thiếu import trong test mới. Đã sửa các fixture/import này. Lượt nghiệm thu cuối chạy chung toàn bộ nhóm đã chọn và đạt; không hạ ngưỡng PCM hoặc bỏ ca kiểm.

## 4. Bảo toàn phạm vi và hoàn tác

- Lưu baseline hash **768 tệp** trước sửa. Delta gồm **13 tệp source/test**: 11 tệp có sẵn và 2 test mới. Không có tệp baseline ngoài phạm vi bị thay đổi; các chỉnh sửa hợp lệ từ những đợt trước được giữ nguyên.
- **176 tệp** Swift source/test và các entry point/package liên quan khớp bản QA; 13 tệp trong delta đều khớp hash. [Manifest delta](evidence/ab-role-residual-fix-2026-12-18/scope-manifest.json), [bảo toàn và parity](evidence/ab-role-residual-fix-2026-12-18/preservation-and-parity.json).
- Không đổi schema DB, public IPC registry/contract, DSP, output, dependency hoặc cơ chế bảo vệ EQ/limiter. Không thêm tính năng ngoài R1/R2. Toàn bộ DB/app QA nằm trong thư mục tạm riêng.
- Hai patch tuần tự để review/hoàn tác: [01 role attempt](evidence/ab-role-residual-fix-2026-12-18/01-role-attempt.patch) → [02 pair verification](evidence/ab-role-residual-fix-2026-12-18/02-pair-verification.patch). Đã thử áp tiến rồi đảo ngược trên bản sao tạm, khôi phục chính xác baseline đang có nhiều chỉnh sửa trước đó: [roundtrip](evidence/ab-role-residual-fix-2026-12-18/patch-roundtrip.json). Nếu cần hoàn tác, kiểm hash trước và đảo patch 02 rồi 01; không reset checkout về HEAD.

**Giới hạn:** chưa hoàn thành smoke GUI vì công cụ CUA trả `unknown or expired node_repl continuation` khi mở bundle QA. Không coi kiểm thử native/offline là bằng chứng nghe trên thiết bị thật hoặc kiểm toàn bộ ứng dụng. Không có lỗi chưa xử lý trong các ca nghiệm thu đã chạy; kết luận chỉ áp dụng phạm vi được kiểm.
