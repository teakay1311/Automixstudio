# Sửa A/B làm mất `reason=range` — 18/12/2026

**Đã sửa lỗi theo kế hoạch: `range` được giữ từ kết quả đo đến player và nhãn UI VI/EN; trạng thái vẫn `unavailable`, gain A/B vẫn 0 dB.** Lượt nghiệm thu đạt **22 bài Swift và 24 ca Python**, không có kiểm tra bắt buộc bị bỏ qua. Chưa commit hoặc phát hành.

## 1. Thay đổi

Chỉ sửa **một dòng production** tại `AudioStudioUI/Sources/StudioBackend/Audio/AudioPlayerService.swift:272`: nhánh hoàn tất đo giữ `result` đã qua kiểm tra, thay vì bỏ mọi result có `reason`.

- Kết quả bị từ chối giữ lý do trong đúng Pair; `reason != nil` vẫn đặt trạng thái `unavailable`.
- `matchingGains` chỉ sử dụng measurement khi matching bật, trạng thái `ready` và `reason == nil`; descriptor lỗi không thể được dùng như gain hợp lệ.
- Các nhánh kiểm request/Pair, đổi identity/hash, timeout/cancellation và cache pinned giữ nguyên. Không khởi động đo/xác minh mới từ trạng thái `unavailable`.
- Controller và UI tiếp tục dùng getter/bản dịch hiện có. Không thay worker, public API/IPC, schema, dependency, DSP, export, giới hạn 12 dB hoặc code role R1.

Tệp source/test thứ hai là `AudioStudioUI/Tests/StudioBackendTests/PlaybackLoudnessPairTests.swift`: thêm ba test đúng tên trong kế hoạch và import dependency test đã có. Không thêm test framework hay thay cấu hình package.

[Bản vá riêng đợt này](evidence/ab-range-reason-fix-2026-12-18/range-reason.patch), [manifest trước/sau](evidence/ab-range-reason-fix-2026-12-18/scope-manifest.json).

## 2. Bằng chứng trước và sau sửa

Test `rangeReasonReachesLocalizedStatusWithoutChangingAudio` tạo PCM stereo 48 kHz dài 1 giây, amplitude 0,001/0,1; gọi worker đo thật qua bridge. UI state lấy lý do từ **player**, không lấy thẳng từ worker để bỏ qua nhánh lỗi.

| Kiểm tra | Trước sửa | Sau sửa |
|---|---|---|
| Worker | `range` | `range` |
| Player/UI state | **`unmeasured`** | **`range`** |
| Nhãn VI | “Chưa đủ dữ liệu để cân độ to hai bản.” | “Chênh lệch quá lớn để cân độ to an toàn.” |
| Nhãn EN | “Loudness matching is unavailable for this pair.” | “The loudness difference exceeds the safe matching range.” |
| Trạng thái và gain | `unavailable`, A/B 0 dB | `unavailable`, A/B 0 dB |
| Kiểm tra test | 3 assertion thất bại cùng một nguyên nhân | Đạt toàn bộ |

PCM của hai lượt giống hệt byte/hash; không thay đầu vào để làm test đạt. Test kiểm archive project trước/sau phép đo bằng nhau, hash nguồn không đổi, SQLite integrity đạt và không có lỗi khóa ngoại.

[Log tái hiện trước sửa](evidence/ab-range-reason-fix-2026-12-18/before-fix.log), [log nghiệm thu sau sửa](evidence/ab-range-reason-fix-2026-12-18/acceptance.log), [đối chiếu PCM](evidence/ab-range-reason-fix-2026-12-18/pcm-before-after.json).

## 3. Vòng đời Pair và chức năng liên quan

| Ca bắt buộc | Kết quả mới |
|---|---|
| Tắt/bật matching khi Pair có `range` | Giữ `range`, gain 0, không có yêu cầu đo/xác minh mới; nhãn tắt/bật đúng, không đổi clock/generation. |
| Primary `range` → preview `unmeasured` → thoát preview | Trạng thái preview riêng; trở về primary vẫn `range`. |
| Normal `range` → Solo → Normal | Solo trả `solo`, gain 0; Normal nhận lại `range` của primary. |
| Nạp Pair mới và callback Pair cũ | Pair mới giữ `pending/unmeasured`; callback cũ không ghi đè. |
| Hủy request và kết quả muộn | Sau hủy vẫn `pending/unmeasured`; callback cũ không ghi `range` vào Pair mới và không xóa `range` từ kết quả mới hợp lệ. |
| Identity nguồn thay đổi | Guard hiện có bỏ descriptor cũ, trả `unavailable/unmeasured`, gain 0, không tái sử dụng lý do/gain cũ. |

Ba test mới đều đạt: `rangeReasonReachesLocalizedStatusWithoutChangingAudio`, `rangeReasonStaysWithItsPairAcrossMonitorTransitions`, `obsoleteResultsCannotReplaceRangeReason`. Không thêm sleep hay giảm ngưỡng kiểm PCM.

Một lượt hồi quy tập trung đạt **22 hàm test Swift** (1 XCTest + 21 Swift Testing; có hàm chạy nhiều bộ tham số), gồm A/B/verification, preview/clock, Solo/legacy/selection, locale, FIFO role và `ApprovedRemediationTests.linkedEditsPreviewAndExport`.

- Phép so PCM native giữ ngưỡng **0,00001**; preview A/B so với vùng full có `maxPCMDelta=0`.
- Các ca hash pinned, thay nội dung giữ metadata, callback muộn, timeout lúc hello và hủy session riêng đều đạt.
- FIFO role dừng ở revision 1 và 0 lệnh xử lý khi gặp conflict; xác nhận mới xử lý đúng một lần, không hồi quy R1.
- **24 ca Python** hiện có đạt một lượt; Python/worker không bị sửa trong đợt này.

## 4. Dữ liệu liên kết và bảo toàn phạm vi

- `verifiedLegacyVersionAndPreviewMeasureWithoutDatabaseMutation` kiểm nguyên archive project cùng hash A/B. Archive bao gồm revision, snapshot/version, metadata artifact và quan hệ `version_artifacts` của fixture.
- `linkedEditsPreviewAndExport` kiểm graph hiệu ứng/automation và snapshot, render và xuất MP3 thành công. Sau khi hoàn tất render/export, riêng thao tác monitor không đổi archive hay hash source/mix/master/export; log có `MONITOR_IMMUTABILITY_OK`, revision 15. MP3 fixture có **66.285 byte**.
- **4 tệp SQLite fixture còn lưu** có `integrity_check=ok`, `foreign_key_check` rỗng. Đây là tệp QA, gồm backup fixture; không phải dữ liệu ứng dụng thật. [Kết quả DB](evidence/ab-range-reason-fix-2026-12-18/database-checks.json).
- Đã lưu baseline **799 tệp**. Chỉ hai tệp source/test nêu trên thay đổi; không có tệp baseline ngoài phạm vi bị sửa. **221 tệp** source/test/package liên quan khớp bản QA. Chỉ thêm báo cáo và evidence ngoài delta code. [Bảo toàn và parity](evidence/ab-range-reason-fix-2026-12-18/preservation-and-parity.json).
- Đã thử áp rồi đảo patch trên bản sao tạm, khôi phục chính xác baseline có sẵn các chỉnh sửa trước đó. Không reset checkout về HEAD. [Roundtrip](evidence/ab-range-reason-fix-2026-12-18/patch-roundtrip.json).

[Lệnh, môi trường, cwd, exit code và kết quả](evidence/ab-range-reason-fix-2026-12-18/commands-and-results.json).

**Giới hạn:** không chạy smoke GUI theo kế hoạch; view/controller không đổi, nhãn được kiểm qua UI state, âm thanh qua CoreAudio offline và worker. Không khẳng định toàn bộ ứng dụng hoặc mọi thiết bị âm thanh đều đã được kiểm. Không có kiểm tra bắt buộc nào thất bại hoặc chưa chạy trong nhóm nghiệm thu này.
