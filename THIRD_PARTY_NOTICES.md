# Thành phần đi kèm AutoMixStudio 6.1.3

[Apache-2.0](LICENSE) áp dụng cho phần mã gốc của AutoMixStudio. Các chương trình và thư viện bên dưới giữ bản quyền và giấy phép riêng của tác giả. Không có bảo hành ngoài những gì pháp luật yêu cầu.

## Mã nguồn đi kèm

Tải [gói mã nguồn của các thành phần native và codec](https://github.com/teakay1311/Automixstudio/releases/download/v6.1.3/AutoMixStudio-6.1.3-third-party-source.tar.gz) và xem [cách build](docs/BUILD.md). Gói chứa mã được dùng để biên dịch, các cấu hình CMake, phần tích hợp cục bộ và giấy phép gốc. Có thể tải miễn phí từ cùng trang với bộ cài. Những thư mục tài liệu và ví dụ không dùng để biên dịch có thể được lược bỏ.

| Thành phần | Phạm vi và điều khoản |
| --- | --- |
| [JUCE](https://github.com/juce-framework/JUCE) 9.0.7 | Sử dụng lựa chọn nguồn mở [AGPLv3](licenses/AGPL-3.0.md) theo [điều khoản JUCE](licenses/JUCE.md). PluginWorker liên kết JUCE được phân phối theo AGPLv3. Xem thêm JUCE.spdx.json trong gói nguồn. |
| [pluginval](https://github.com/Tracktion/pluginval) 2.0.0 | © Tracktion Corporation. Mã pluginval theo [GPLv3](licenses/GPL-3.0.txt). Bản tích hợp CMake cục bộ dùng JUCE 9 từ dự án cha. Các phần JUCE giữ điều khoản AGPLv3, xem mục 13 của cả hai giấy phép về kết hợp mã. |
| [Steinberg VST3 SDK](https://github.com/steinbergmedia/vst3sdk) 3.7.14 build 55 | Trình xác minh VST3 dùng [lựa chọn GPLv3](licenses/VST3-SDK.txt). Các tệp có giấy phép riêng giữ nguyên điều khoản. VST là nhãn hiệu của Steinberg Media Technologies GmbH. |
| CLI11 2.6.2, magic_enum 0.9.7, nlohmann/json 3.12.0, xxHash 0.8.3 | Giữ nguyên giấy phép trong gói nguồn. Xem thêm [thông báo native](licenses/native). |
| [CPython 3.13.14](https://www.python.org/downloads/release/python-31314/) | [Giấy phép Python](licenses/Python.txt). Bản macOS arm64 điều chỉnh đường dẫn runtime để chạy trong gói ứng dụng. |
| NumPy, SciPy, pyloudnorm, SoundFile và các gói Python khác | Xem [phiên bản cụ thể](docs/python-packages.txt). Giấy phép đi kèm các thư mục dist-info và [bản sao](licenses/python). |
| [libsndfile 1.2.2](https://github.com/libsndfile/libsndfile) | Thư viện động theo [LGPL 2.1](licenses/LGPL-2.1.txt). Nguồn libsndfile và các gói codec LAME, mpg123, Ogg, FLAC, Vorbis, Opus nằm trong gói nguồn phát hành. |
| [Rubber Band Library](https://github.com/breakfastquay/rubberband) 4.0.0 + AutoMix patch 1 | Chương trình DSP riêng `rubberband`, theo [GPLv2 hoặc mới hơn](licenses/rubberband/COPYING), © Breakfast Quay. Nguồn gốc, SHA-256 và toàn bộ bản vá cục bộ nằm trong [script build](NativeWorkers/build_pitch_time.py). Bản vá giữ Float32 headroom, đồng bộ đường cao độ và giới hạn số frame đầu ra. |

Thư viện libsndfile nằm trong `Contents/Resources/Runtime/AudioEngine/.venv/lib/python3.13/site-packages/_soundfile_data/`. Bạn có thể thay thế bằng bản tương thích, ký lại bản sao ứng dụng cục bộ và kiểm tra thay đổi theo quyền mà LGPL cấp. Không giới hạn quyền sửa đổi và gỡ lỗi theo giấy phép tương ứng.

Các tệp giấy phép và thông báo cũng có trong `AutoMixStudio.app/Contents/Resources/Legal/`.

Bản 6.1.3 đóng gói `Runtime/PitchTime/bin/rubberband`, `libsndfile.1.dylib` và `backend.json`. Thư viện libsndfile dùng lại bản động nói trên; có thể thay thế và ký lại bản sao cục bộ. Gói nguồn 6.1.3 đi kèm có tarball Rubber Band đúng SHA-256, `NativeWorkers/build_pitch_time.py` và các giấy phép để dựng bản vá `4.0.0+automix.1`. Gói nguồn 6.1.2 cũ được giữ trong lịch sử và chưa chứa thành phần mới này.
