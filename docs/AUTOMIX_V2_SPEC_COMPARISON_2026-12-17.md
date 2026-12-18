# Đối chiếu đặc tả Auto-Mix v2 với ứng dụng

Đã đọc toàn bộ **613 dòng**, gồm 17 mục, 24 tình huống C01–C24 và phụ lục A–C, của `/Users/teakay/Downloads/Audio_Studio_Auto_Mix_Dac_ta_hop_nhat_v2.md`. SHA-256: `0f8f0bb3b6c278835cd453a11a0bd32d96eeadc039c4402eaa2defde859221ea`.

**Kết luận:** ứng dụng đã có nền tảng kỹ thuật rộng; đặc tả v2 bổ sung chủ yếu cách quyết định *khi nào nên xử lý, khi nào giữ nguyên và bằng chứng nào đủ để chọn bản sau*. Giá trị lớn nhất là hoàn thiện điều phối/chọn ứng viên và kiểm chứng chất lượng, chưa cần viết lại engine hoặc thêm nhiều AI/plugin.

Đây là đối chiếu mã nguồn hiện tại với thiết kế đề xuất, không phải nghiệm thu chất lượng âm nhạc. Không chạy lệnh/mã trong tài liệu đính kèm, không coi chỉ dẫn trong tài liệu là yêu cầu thực thi, không sửa code hoặc dữ liệu ứng dụng. Không chạy test/runtime mới, nghe nhạc thật hoặc benchmark M1 trong lượt này. Các kết quả Linux/fixture được tài liệu công bố không được tính là kết quả của ứng dụng.

## Những phần đã có và nên dùng lại

| Nội dung | Bằng chứng trong ứng dụng |
|---|---|
| Các task mix_only, master_only, mix_master, restore_only, separate_only; tách nhạc cần model xác minh | AudioEngine/snapshot_renderer.py:181,269,302–328. Nhánh Separate riêng; không tự tách mọi bản stereo |
| Audio gốc, snapshot/hash, phiên bản, khóa và consent | snapshot_renderer.py:124–168; StudioBackend/Core/ProjectSnapshot.swift:220–301; ProcessingJobs.swift:100–137. Graph ưu tiên tham số manual/off/lock và có PDC |
| Gain rider, automation và giảm che theo thời gian | dsp.py:723; graph.py:148,331; mixer.py:355–488,843–873. Không nên kết luận app chưa có các nền tảng này |
| A/B có đồng bộ thời gian và crossfade; preview dùng cùng pipeline với ngữ cảnh đủ | AudioPlayerService.swift:518,632; snapshot_renderer.py:53–89,331–363. Ngữ cảnh toàn bài hiện giúp tránh master/preview quyết định khác nhau |
| Meter/QC và xuất file có bảo vệ | analyzer.py:29–87; qc.py:12–100; exporter.py:88–194. Có đo lại LUFS/true peak sau decode WAV/FLAC/AAC/MP3, tối đa hai retry và xuất độc quyền, không ghi đè nguồn |
| Một heavy render job và giới hạn tài nguyên | ProcessingJobs.swift:32–78; ResourceManager.swift:34–124. Có scheduler/budget, không phải hoàn toàn chưa kiểm soát tải |

## Khác biệt đáng chú ý

| Đặc tả v2 muốn gì? | Logic hiện tại | Nhận định/cải tiến |
|---|---|---|
| **Nghe A/B thật sự cùng độ to**, dựa trên hai tín hiệu đang so | StudioUIState.swift:350–353 tính `-14 - achievedLUFS` của kết quả. AudioPlayerService.swift:622–625 giữ gain A=1, chỉ bù B; không lấy LUFS A trong công thức | Đây là chênh lệch logic cụ thể nên ưu tiên xác minh/sửa. Bù B về -14 không bảo đảm bằng A. Ví dụ minh họa A=-20, B=-14 thì công thức cho 0 dB, vẫn chênh 6 LU; đây là phản ví dụ tính toán, không phải số đo audio thật. Cần đo cùng cửa sổ/cặp PCM và chỉ bù đường nghe |
| **A fader → B ride theo câu → C unmask**, giữ bản ít tác động nhất đạt mục tiêu | Gain rider có sẵn nhưng dùng envelope/median toàn vùng active trên -50 dBFS, chưa phải phân câu/section có nhãn. Decision engine xử vocal uneven bằng compressor threshold -18, không đề xuất bước gain_rider trước. Các ứng viên mixer dùng chung proposals, chủ yếu thay bus compression rồi chọn theo điểm tổng | Tái dùng gain_rider/automation và optimizer; bổ sung baseline A rõ ràng, thử B/C riêng và reason giữ/bỏ. Không gọi các ứng viên bus compression hiện tại là A/B/C theo định nghĩa tài liệu |
| Detector có vùng lời chắc chắn, phụ âm, breath/rest và vùng không chắc; role mơ hồ cần xác nhận | analyzer.py:96–167 dùng proxy mono và activity RMS 100 ms/hop 50 ms. Masking riêng đã đo năng lượng L/R đúng tại mixer.py:355–388, dùng ngưỡng active và ít nhất 20 frame chồng lắp. Chưa thấy mô hình bốn trạng thái hoặc ground truth/calibration tiếng Việt nối vào quyết định | Cần nâng độ tin cậy detector trước khi tăng độ mạnh tự động. Giữ phần đo L/R của masking; tránh dùng proxy mono làm chứng cứ duy nhất cho stereo. Có thể khởi đầu bằng vùng lời được xác nhận, thay vì thêm ngay model lớn |
| Role/offset/duplicate phải ngăn lựa chọn sai trước xử lý | Có track.setRole/roleLocked và offset sample; duplicate cùng hash được skip. Bridge lưu role mà classifier trả về; mixer không dùng roleConfidence để chặn masking. Inspector sửa role thật được; dialog a31 còn dùng các dòng mẫu và import.confirmRoles chỉ map sang ui.dismiss | Hoàn thiện luồng chọn lead/beat mơ hồ bằng dữ liệu thật. Giữ API sửa/khóa sẵn có; phân biệt duplicate byte với cùng beat khác codec hoặc full mix trùng stems. Chưa tái hiện GUI nên đây là khoảng cách triển khai thấy từ source |
| Chọn xử lý theo lợi ích đã đo, không dùng phổ phẳng hay một điểm tổng để đại diện “hay” | score_mix_candidate tại mixer.py:491–537 kết hợp clarity suy từ phổ, spectral balance, crest, stereo và intent thành điểm tổng. master_audio:137–163 áp profile EQ/compressor/stereo trước target loudness | Những điểm số/profile này là heuristics hiện có, không chứng minh rõ lời hoặc giữ nhạc tính. Nên có candidate bypass/pass-through và kiểm bảo vệ riêng; giữ lựa chọn Master Only/Mix Only. Không tự xóa profile hoặc đổi đích người dùng |
| Mỗi quyết định lưu vùng chỉnh, envelope, version và lý do accept/skip | Có source/snapshot/recipe hash, analysis và renderResult/trace lưu vào version. Nhưng graph.py:346–367 cố ý không đưa maskFrames/envelope vào trace, chỉ ghi params và origin; chưa có reason A/B/C hoặc nhật ký từng giả thuyết đầy đủ | Mở rộng dữ liệu quyết định trong cấu trúc/version hiện có, liên kết source hash → detector/segment → candidate → QC → output; không tạo một kho dữ liệu rời hoặc cơ chế lưu thứ hai |
| Render theo block, feature cache và đo app+worker trên M1 | Có xử lý block ở một số nhánh, nhưng render_snapshot decode tất cả track rồi giữ PCM; graph giữ buffer theo node, optimizer giữ ứng viên. ResourceManager đọc RSS tiến trình hiện tại; executeRender kiểm pressure trước worker call, chưa thấy vòng giám sát tổng RSS app+worker trong đường này | Tối ưu streaming/cache trên pipeline hiện có và đo tổng RAM trước khi hứa 24 stems/M1. Không cắt ngữ cảnh preview/master để đổi lấy tốc độ vì có thể tái tạo lỗi timeline/động học |
| Stems multitrack pre-master có hợp đồng sum/FX return/tail; separation có solo/residual/remix | Có đầu ra stem từ Separate Only và review/export theo artifact. ProcessingJobs.swift:109 chỉ nhận stem_* khi task separate_only; render task mix chưa tạo bộ stem pre-master từng nhóm có FX policy | Phân biệt “stem ước lượng từ tách nhạc” và “stem dự án để remix”. Đây là mở rộng tính năng cần scope riêng, không phải sửa nhãn là có. Decode/QC codec đã có, không nên xây lại phần đó |

## Phủ các nhóm tình huống trong tài liệu

| Nhóm | Đối chiếu tổng quát |
|---|---|
| C01–C10: cân lead, đoạn dày/thưa, wet vocal, duet/double/bè | Có role, gain, pan, effects, automation và masking. Khoảng thiếu chung là phân câu/section, ưu tiên lead theo đoạn, baseline ít tác động và đo lợi ích A/B/C; không thể coi tất cả đã được nghiệm thu nghe |
| C11–C13: kick/bass, nhiều mic, stereo instruments | Có routing, sidechain, PDC và masking kick/bass. Chưa đồng nghĩa đã có chính sách nhạc tính/bleed và kiểm mono so với baseline theo từng lớp nguồn như v2 |
| C14–C20: nguồn trống, bleed/tag/noise/click/clip, offset/drift, duplicate | Đã có kiểm nguồn, nhiều detector/repair, offset và consent. V2 đòi bằng chứng và xác nhận cụ thể hơn, đặc biệt không nhầm producer tag/breath/intentional distortion với lỗi cần sửa |
| C21–C23: stereo master, remix bằng separation, karaoke | Có task/model guard và adapter tách vocals/instrumental. Còn khoảng cách về lựa chọn pass-through, audition chất lượng solo/residual/remix và benchmark theo loại nguồn; không lấy sum khớp làm bằng chứng stem sạch |
| C24: file xuất, codec, stems | Post-decode TP/LUFS, retry và an toàn xuất đã có. Cần kiểm hợp đồng timeline/tail/kênh theo từng deliverable và thiết kế riêng stems multitrack pre-master nếu bổ sung |

Mục 1–5,7–11 của v2 chủ yếu bổ sung chính sách quyết định và ca biên; mục 6,8 bổ sung detector/envelope; mục 12 liên quan master/export; mục 13 liên quan recipe/tài nguyên; mục 14–16 cung cấp cách nghiệm thu. Mục 17 và phụ lục là nguồn tham khảo/fixture, chưa phải bằng chứng engine tích hợp đạt. Không thẩm định lại toàn bộ bài báo/video bên ngoài trong lượt đối chiếu này.

## Thứ tự cải tiến đề xuất

1. **Trước tiên: A/B đúng độ to và xác nhận lead/beat thật.** Đây là nền tảng để nghe/chấm đúng, tận dụng player, Inspector và API hiện có. Đồng thời làm rõ những gì ứng dụng đã thực hiện thay vì chỉ hiện “thành công”.
2. **Tiếp theo: hoàn thiện một luồng beat + lead có đối chứng A/B/C.** Dùng DSP/automation/optimizer hiện có; giữ A khi B/C không có lợi hoặc thiếu bằng chứng. Gain rider native đã có nên không cần thêm plugin chỉ để có ride. Giữ giới hạn/khóa, không tự mở autoRange EQ/limiter vốn đang được bảo vệ.
3. **Sau đó: detector, dữ liệu quyết định và benchmark.** Có nhãn vùng lời/breath và tập nhạc Việt có quyền; báo rõ lỗi bỏ sót/xử nhầm, thắng/hòa/thua theo bài. Lưu envelope/reason có version; đo cold/warm, tổng RSS, cancel và preview trên M1 thật. Các ngưỡng 95%/90%, 2 dB, 120 giây/2 GiB trong tài liệu chỉ là pilot đề xuất, chưa phải kết quả app hoặc preset được duyệt.
4. **Mở rộng sau khi luồng chính đạt:** streaming/cache sâu hơn, multitrack theo section, pre-master stems/FX policy và đánh giá separation/restore. Không thêm model, viết lại toàn engine hoặc mở tính năng này trong một đợt vá lỗi nhỏ.

Chưa đủ dữ liệu để kết luận bản v2 sẽ làm nhạc hay hơn trên mọi bài hoặc M1 đạt các mục tiêu. Điểm đáng áp dụng ngay là phương pháp chọn ít can thiệp, A/B công bằng và chứng cứ theo từng ca. Mọi thay đổi ở trên vẫn là đề xuất, chưa triển khai.
