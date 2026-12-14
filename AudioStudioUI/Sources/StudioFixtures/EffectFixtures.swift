import StudioDesignSystem

public struct EffectParamSpec: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: String
    public let kind: StudioControlKind
    public let isDisabled: Bool

    public init(_ label: String, _ value: String, _ kind: StudioControlKind = .select, isDisabled: Bool = false) {
        self.id = label
        self.label = label
        self.value = value
        self.kind = kind
        self.isDisabled = isDisabled
    }
}

public struct EffectSpec: Identifiable, Sendable {
    public let id: ArtboardID
    public let title: String
    public let subtitle: String
    public let graphKind: StudioGraphKind
    public let controls: [EffectParamSpec]
    public let category: String
    public let activeMode: String
    public let isMastering: Bool

    public init(
        id: ArtboardID,
        title: String,
        subtitle: String = "Lead Vocal · Hiệu ứng không phá hủy · thông số minh họa",
        graphKind: StudioGraphKind,
        controls: [EffectParamSpec],
        category: String,
        activeMode: String = "Thủ công",
        isMastering: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.graphKind = graphKind
        self.controls = controls
        self.category = category
        self.activeMode = activeMode
        self.isMastering = isMastering
    }
}

public enum EffectFixtures {
    public static let all: [EffectSpec] = [
        EffectSpec(id: .a10_eq, title: "EQ tham số", graphKind: .eq, controls: [
            .init("Loại bộ lọc", "Bell"),
            .init("Tần số", "320 Hz", .slider),
            .init("Gain", "−2.0 dB", .slider),
            .init("Q", "1.2", .slider),
            .init("Dải đang chọn", "2 / 4"),
            .init("Bật dải", "Bật", .toggle),
            .init("Slope HP/LP", "Không áp dụng", .read)
        ], category: "EQ tĩnh"),
        EffectSpec(id: .a11_dynamics, title: "Compressor", graphKind: .compress, controls: [
            .init("Threshold", "−18 dB", .slider),
            .init("Ratio", "3:1", .slider),
            .init("Attack", "20 ms", .slider),
            .init("Release", "100 ms", .slider),
            .init("Knee", "6 dB", .slider),
            .init("Makeup gain", "+2 dB", .slider),
            .init("Detector", "RMS"),
            .init("Lookahead", "0 ms", .slider),
            .init("Stereo link", "100%", .slider),
            .init("Dry/Wet", "100%", .slider)
        ], category: "Dynamics"),
        EffectSpec(id: .a12_restoration, title: "Phục hồi âm thanh", graphKind: .restoration, controls: [
            .init("Giảm nhiễu", "4 dB", .slider),
            .init("De-hum", "50 Hz"),
            .init("De-click", "Tự động"),
            .init("De-clip", "Tắt"),
            .init("DC offset", "Bật", .toggle),
            .init("De-plosive", "Tự động"),
            .init("Hơi thở", "Nhẹ"),
            .init("De-reverb", "Tắt")
        ], category: "Phục hồi"),
        EffectSpec(id: .a13_pitch_timing, title: "Chỉnh cao độ", graphKind: .pitch, controls: [
            .init("Cho phép chỉnh pitch", "Tắt", .toggle),
            .init("Key / scale", "C major", .select, isDisabled: true),
            .init("Cường độ", "25%", .slider, isDisabled: true),
            .init("Retune", "80 ms", .slider, isDisabled: true),
            .init("Giữ formant", "Bật", .toggle, isDisabled: true),
            .init("Giữ vibrato", "Bật", .toggle, isDisabled: true),
            .init("Độ tin cậy", "0,85", .read, isDisabled: true)
        ], category: "Pitch & timing", activeMode: "Tắt"),
        EffectSpec(id: .a14_space_stereo, title: "Reverb", graphKind: .reverb, controls: [
            .init("Loại không gian", "Plate"),
            .init("Pre-delay", "25 ms", .slider),
            .init("Decay", "1,2 s", .slider),
            .init("Damping", "45%", .slider),
            .init("High-pass", "180 Hz"),
            .init("Low-pass", "7 kHz"),
            .init("Send", "−18 dB", .slider),
            .init("Ducking", "Tự động")
        ], category: "Không gian"),
        EffectSpec(id: .a15_routing_masking, title: "Spectral Masking & Sidechain", graphKind: .mask, controls: [
            .init("Nguồn detector", "Lead Vocal"),
            .init("Track đích", "Instrumental"),
            .init("Dải ưu tiên", "1–4 kHz"),
            .init("Mức giảm tối đa", "3 dB", .slider),
            .init("Attack", "20 ms", .slider),
            .init("Release", "150 ms", .slider),
            .init("Bus đầu ra", "Music Bus"),
            .init("Bù độ trễ", "Tự động")
        ], category: "Routing"),
        EffectSpec(id: .a16_automation, title: "Automation", graphKind: .automation, controls: [
            .init("Tham số", "Vocal Gain"),
            .init("Chế độ", "Tự động"),
            .init("Điểm đang chọn", "Verse · +0,8 dB"),
            .init("Độ mượt", "250 ms", .slider),
            .init("Giới hạn", "±2 dB", .slider),
            .init("Khóa điểm", "Bật", .toggle)
        ], category: "Automation"),
        EffectSpec(id: .a79_dynamic_eq, title: "Dynamic EQ", graphKind: .dynamic, controls: [
            .init("Tần số", "3,2 kHz", .slider),
            .init("Q", "2,0", .slider),
            .init("Threshold", "−20 dB", .slider),
            .init("Range", "4 dB", .slider),
            .init("Hướng", "Cut"),
            .init("Ratio", "2:1", .slider),
            .init("Attack", "15 ms", .slider),
            .init("Release", "120 ms", .slider),
            .init("Detector", "Band / Peak")
        ], category: "EQ động"),
        EffectSpec(id: .a80_multiband, title: "Multiband Compressor", graphKind: .multiband, controls: [
            .init("Dải đang chọn", "Low-mid"),
            .init("Crossover 1", "120 Hz", .slider),
            .init("Crossover 2", "1 kHz", .slider),
            .init("Crossover 3", "5 kHz", .slider),
            .init("Threshold", "−18 dB", .slider),
            .init("Ratio", "2:1", .slider),
            .init("Attack", "20 ms", .slider),
            .init("Release", "120 ms", .slider),
            .init("Makeup gain", "0 dB", .slider),
            .init("Solo dải", "Tắt", .toggle),
            .init("Dry/Wet", "100%", .slider)
        ], category: "Dynamics"),
        EffectSpec(id: .a81_deesser, title: "De-esser", graphKind: .dynamic, controls: [
            .init("Dải detector", "4–10 kHz"),
            .init("Tần số trung tâm", "5,8 kHz", .slider),
            .init("Threshold", "−24 dB", .slider),
            .init("Mức giảm tối đa", "4 dB", .slider),
            .init("Attack", "3 ms", .slider),
            .init("Release", "80 ms", .slider),
            .init("Nghe detector", "Tắt", .toggle),
            .init("Kiểu xử lý", "Split-band")
        ], category: "Dynamics"),
        EffectSpec(id: .a82_gate_expander, title: "Gate & Expander", graphKind: .gate, controls: [
            .init("Kiểu", "Expander"),
            .init("Threshold", "−42 dB", .slider),
            .init("Ratio", "2:1", .slider),
            .init("Range", "12 dB", .slider),
            .init("Hold", "40 ms", .slider),
            .init("Attack", "5 ms", .slider),
            .init("Release", "150 ms", .slider)
        ], category: "Dynamics"),
        EffectSpec(id: .a83_transient, title: "Transient Shaper", graphKind: .transient, controls: [
            .init("Attack", "+15%", .slider),
            .init("Sustain", "−10%", .slider),
            .init("Sensitivity", "50%", .slider),
            .init("Dry/Wet", "80%", .slider),
            .init("Output gain", "0 dB", .slider)
        ], category: "Dynamics"),
        EffectSpec(id: .a84_saturation, title: "Saturation", graphKind: .saturation, controls: [
            .init("Kiểu", "Soft clip"),
            .init("Drive", "2 dB", .slider),
            .init("Dry/Wet", "15%", .slider),
            .init("Output gain", "−1 dB", .slider),
            .init("Oversampling", "2×"),
            .init("Bù gain", "Bật", .toggle)
        ], category: "Tone"),
        EffectSpec(id: .a85_delay, title: "Delay", graphKind: .delay, controls: [
            .init("Tempo sync", "Bật", .toggle),
            .init("Nhịp", "1/8 dotted"),
            .init("Time", "375 ms", .slider),
            .init("Feedback", "20%", .slider),
            .init("High-pass", "180 Hz", .slider),
            .init("Low-pass", "6 kHz", .slider),
            .init("Dry/Wet", "12%", .slider),
            .init("Ducking", "Tự động")
        ], category: "Không gian"),
        EffectSpec(id: .a86_stereo, title: "Stereo & Mid/Side", graphKind: .stereo, controls: [
            .init("Width", "100%", .slider),
            .init("Balance", "Center", .slider),
            .init("Mid gain", "0 dB", .slider),
            .init("Side gain", "0 dB", .slider),
            .init("Mono bass", "Tự động"),
            .init("Mono preview", "Tắt", .toggle),
            .init("Correlation", "+0,82", .read)
        ], category: "Không gian"),
        EffectSpec(id: .a87_phase, title: "Phase & Polarity", graphKind: .timing, controls: [
            .init("Nguồn liên quan", "Mic 2"),
            .init("Offset", "0 samples", .slider),
            .init("Polarity", "Giữ nguyên"),
            .init("Tự căn phase", "Tắt", .toggle),
            .init("Bù latency", "Bật", .toggle),
            .init("Kiểm tra mono", "Bật", .toggle)
        ], category: "Routing"),
        EffectSpec(id: .a88_timing, title: "Timing & Offset", graphKind: .timing, controls: [
            .init("Track", "Lead Vocal"),
            .init("Offset", "0 ms", .slider),
            .init("Chỉnh biểu diễn", "Tắt", .toggle),
            .init("Vùng chọn", "01:12–01:18", .select, isDisabled: true),
            .init("Time stretch", "100%", .slider, isDisabled: true),
            .init("Giữ formant", "Bật", .toggle, isDisabled: true)
        ], category: "Pitch & timing"),
        EffectSpec(id: .a89_limiter, title: "True Peak Limiter", subtitle: "Master Bus · thông số minh họa", graphKind: .limit, controls: [
            .init("Ceiling", "−1 dBTP", .slider),
            .init("Input gain", "+1 dB", .slider),
            .init("Lookahead", "5 ms", .slider),
            .init("Release", "Auto"),
            .init("Oversampling", "4×"),
            .init("Loudness mục tiêu", "−14 LUFS"),
            .init("Giới hạn giảm gain", "3 dB", .slider)
        ], category: "Mastering", isMastering: true),
        EffectSpec(id: .a90_parallel, title: "Parallel Compression", graphKind: .compress, controls: [
            .init("Nguồn", "Drum Bus"),
            .init("Threshold", "−24 dB", .slider),
            .init("Ratio", "6:1", .slider),
            .init("Attack", "15 ms", .slider),
            .init("Release", "120 ms", .slider),
            .init("Wet", "25%", .slider),
            .init("Bù latency", "Bật", .toggle)
        ], category: "Dynamics"),
        EffectSpec(id: .a91_sidechain, title: "Sidechain Compression", graphKind: .compress, controls: [
            .init("Nguồn detector", "Kick"),
            .init("Track đích", "Bass"),
            .init("Threshold", "−20 dB", .slider),
            .init("Ratio", "3:1", .slider),
            .init("Attack", "10 ms", .slider),
            .init("Release", "100 ms", .slider),
            .init("Detector filter", "60–150 Hz"),
            .init("Mức giảm tối đa", "3 dB", .slider)
        ], category: "Routing"),
        EffectSpec(id: .a140_noise, title: "Giảm nhiễu", graphKind: .restoration, controls: [
            .init("Noise profile", "Tự động / vùng chọn"),
            .init("Reduction", "4 dB", .slider),
            .init("Smoothing", "50%", .slider),
            .init("Strength", "50%", .slider),
            .init("Nghe residual", "Tắt", .toggle)
        ], category: "Phục hồi"),
        EffectSpec(id: .a141_dehum, title: "De-hum", graphKind: .eq, controls: [
            .init("Tần số", "50 Hz"),
            .init("Q", "20", .slider),
            .init("Harmonics", "3"),
            .init("Depth", "12 dB", .slider)
        ], category: "Phục hồi"),
        EffectSpec(id: .a142_declick, title: "De-click / De-crackle", graphKind: .restoration, controls: [
            .init("Kiểu", "De-click"),
            .init("Sensitivity", "50%", .slider),
            .init("Max duration", "3 ms", .slider),
            .init("Amount", "50%", .slider)
        ], category: "Phục hồi"),
        EffectSpec(id: .a143_declip, title: "De-clip", graphKind: .restoration, controls: [
            .init("Detect only", "Bật", .toggle),
            .init("Threshold", "−0,1 dBFS", .slider),
            .init("Strength", "50%", .slider),
            .init("Headroom", "3 dB", .slider)
        ], category: "Phục hồi"),
        EffectSpec(id: .a144_plosive_breath, title: "De-plosive & Breath", graphKind: .restoration, controls: [
            .init("Kiểu", "De-plosive"),
            .init("Sensitivity", "50%", .slider),
            .init("Range", "4 dB", .slider),
            .init("Attack", "5 ms", .slider),
            .init("Release", "100 ms", .slider),
            .init("Vùng", "Vùng đã chọn")
        ], category: "Phục hồi"),
        EffectSpec(id: .a145_dereverb, title: "De-reverb / DC offset", subtitle: "Lead Vocal · De-reverb chưa khả dụng · DC offset độc lập", graphKind: .restoration, controls: [
            .init("Backend", "Chưa xác minh"),
            .init("Strength", "0%", .slider, isDisabled: true),
            .init("Decay", "0,5 s", .slider, isDisabled: true),
            .init("DC cutoff", "5 Hz", .slider)
        ], category: "Phục hồi")
    ]

    public static let byID: [ArtboardID: EffectSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
}
