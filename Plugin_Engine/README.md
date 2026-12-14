# Plugin Engine V6.1

Đọc PLUGIN_SPEC.md (đã bao gồm IMPLEMENTATION_CONTRACT.md). Hợp đồng này thay thế Plugin V6.0 cũ. 5 module, 36 command, 33 thông báo, 30 DTO, 189 alias entries, 32 capability entries (4 auto-recipe candidates, 28 manual-first). Knowledge pack không chứa verified vendor profile giả.

Chạy `python validate_extension.py /path/to/Audio_Studio_Master_Package_V5.0.zip` và `python test_semantic.py` (Python + jsonschema). Đây là static/reference contract, không phải runtime. Master V6.0 đã hợp nhất, được phân phối riêng.
