# Dựng AutoMixStudio 6.1.2 trên máy Mac

Dành cho người phát triển. Người dùng thông thường chỉ cần [bộ cài](https://github.com/teakay1311/Automixstudio/releases/tag/v6.1.2).

Dùng macOS 14+ trên Apple Silicon, Xcode với Swift 6, CMake và Python 3.13 arm64. Chạy từ thư mục gốc của mã nguồn ở tag `v6.1.2`. Thư mục làm việc nên có đường dẫn trung tính để tránh nhúng tên tài khoản vào binary.

## Worker native

Tải gói mã nguồn bên thứ ba trong Release, kiểm tra SHA-256 rồi giải nén. Không cần tải lại JUCE từ nhánh mới hơn. Gói có cả bản NativeWorkers của tag này.

```sh
mkdir -p third-party
tar -xzf AutoMixStudio-6.1.2-third-party-source.tar.gz -C third-party
cd third-party
cmake -S NativeWorkers -B build -DCMAKE_BUILD_TYPE=Release -DBUILD_PLUGINVAL=ON \
  -DCPM_magic_enum_SOURCE="$PWD/magic_enum-src" -DCPM_CLI11_SOURCE="$PWD/cli11-src" \
  -DCPM_json_SOURCE="$PWD/json-src" -DCPM_xxHash_SOURCE="$PWD/xxhash-src" \
  -DCPM_vst3sdk_SOURCE="$PWD/vst3sdk-src" -DFETCHCONTENT_FULLY_DISCONNECTED=ON
cmake --build build --target PluginWorker pluginval -j 4
cd ..
mkdir -p NativeWorkers/build/PluginWorker_artefacts/Release NativeWorkers/build_pluginval
cp third-party/build/PluginWorker_artefacts/Release/PluginWorker NativeWorkers/build/PluginWorker_artefacts/Release/
ln -s "$PWD/third-party/build/pluginval_build" NativeWorkers/build_pluginval/pluginval_build
```

## Python và Swift

```sh
python3.13 -m venv AudioEngine/.venv
AudioEngine/.venv/bin/python -m pip install -r docs/python-packages.txt
cd AudioStudioUI
swift build -c release --product AudioStudioApp
AUTOMIX_QA_ROOT="$(mktemp -d)" swift test
```

Các kiểm thử xử lý âm thanh cần quyền truy cập dịch vụ âm thanh macOS. Dùng dữ liệu thử riêng. Tệp thực thi Release ở `AudioStudioUI/.build/release/AudioStudioApp`.

## Cấu trúc gói macOS

Đặt AudioStudioApp trong Contents/MacOS, bundle tài nguyên SwiftPM, AppIcon.icns, PluginWorker và pluginval.app trong Contents/Resources. Trong Runtime của Resources, giữ cấu trúc AudioEngine, Plugin_Engine, UI_Kit, registries và contracts. Bản phát hành dùng CPython arm64 độc lập trong AudioEngine/.venv, có bin/python khởi động bin/python3.13 với -B. Venv phát triển có liên kết tuyệt đối không thay thế được runtime di động.

Giữ các giấy phép trong Resources/Legal. Dùng bundle ID com.automixstudio.app, phiên bản 6.1.2, build 14, macOS tối thiểu 14.0 và mã commit nguồn công khai. Ký từng thành phần từ trong ra ngoài trước khi tạo DMG. Bản 14 dùng chữ ký ad hoc.

Các gói codec trong third-party/codecs có hướng dẫn build riêng. Để tạo libsndfile thay thế, giải nén libsndfile-1.2.2.tar.gz, dùng CMake với BUILD_SHARED_LIBS=ON và các thư viện codec phù hợp, rồi thay libsndfile_arm64.dylib trong bản sao cục bộ. Xem [điều khoản từng thành phần](../THIRD_PARTY_NOTICES.md).

Bản 6.1.2 giữ nguyên CPython, thư viện codec và pluginval đã phát hành ở 6.1.1. Tệp thực thi Swift và PluginWorker được biên dịch lại từ mã nguồn 6.1.2; mã Python và registry được đóng gói từ cùng commit. Gói nguồn bên thứ ba kèm NativeWorkers hiện tại cùng các dependency native/codec tương ứng. Phiên bản component trong CMake NativeWorkers vẫn là 6.1.0; phiên bản ứng dụng là 6.1.2 build 14.
