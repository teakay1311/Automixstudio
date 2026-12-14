import Foundation

public enum PluginFixtures {
    public static let defaultLibraryRows: [PluginRowItem] = [
        PluginRowItem(id: "proq4", name: "FabFilter Pro-Q 4", vendor: "FabFilter", category: "EQ", format: "VST3", alternateFormats: ["AUv2"], status: .ready, verifiedCapabilities: "EQ bell (minh họa)"),
        PluginRowItem(id: "nova", name: "TDR Nova", vendor: "Tokyo Dawn Labs", category: "EQ / Dynamic EQ", format: "VST3", alternateFormats: ["AUv2"], status: .ready, verifiedCapabilities: "EQ bell (minh họa)"),
        PluginRowItem(id: "kotelnikov", name: "TDR Kotelnikov", vendor: "Tokyo Dawn Labs", category: "Compressor", format: "AUv2", status: .unscanned, policy: "Chỉ thủ công", verifiedCapabilities: "Chưa quét", knowledgeStatus: "Chưa xác minh"),
        PluginRowItem(id: "supermassive", name: "Valhalla Supermassive", vendor: "Valhalla DSP", category: "Reverb", format: "VST3", status: .unscanned, policy: "Chỉ thủ công", verifiedCapabilities: "Chưa quét", knowledgeStatus: "Chưa xác minh"),
        PluginRowItem(id: "loudmax", name: "LoudMax", vendor: "Thomas Mundt", category: "Limiter", format: "AUv2", status: .ready, verifiedCapabilities: "Limiter ceiling & inputGain (minh họa)"),
        PluginRowItem(id: "ozone", name: "iZotope Ozone", vendor: "iZotope", category: "Mastering", format: "VST3", status: .partial, policy: "Tự động", verifiedCapabilities: "Chỉ dùng: EQ bell; phần còn lại không tự điều khiển", knowledgeStatus: "Đã lưu cục bộ"),
        PluginRowItem(id: "rvox", name: "Waves R-Vox", vendor: "Waves", category: "Compressor", format: "AUv2", status: .unscanned, policy: "Chỉ thủ công", verifiedCapabilities: "Chưa quét", knowledgeStatus: "Chưa xác minh"),
        PluginRowItem(id: "example", name: "Example Plugin", vendor: "Unknown Vendor", category: "Chưa xác minh", format: "VST3", status: .failed, policy: "Vô hiệu hóa", verifiedCapabilities: "Không có capability đạt kiểm tra", knowledgeStatus: "Cần quét lại")
    ]

    public static let batchRunningRows: [PluginRowItem] = [
        PluginRowItem(id: "proq4", name: "FabFilter Pro-Q 4", vendor: "FabFilter", category: "EQ", format: "VST3", status: .ready),
        PluginRowItem(id: "nova", name: "TDR Nova", vendor: "Tokyo Dawn Labs", category: "EQ / Dynamic EQ", format: "VST3", status: .ready),
        PluginRowItem(id: "kotelnikov", name: "TDR Kotelnikov", vendor: "Tokyo Dawn Labs", category: "Compressor", format: "AUv2", status: .ready),
        PluginRowItem(id: "supermassive", name: "Valhalla Supermassive", vendor: "Valhalla DSP", category: "Reverb", format: "VST3", status: .manualOnly, policy: "Chỉ thủ công"),
        PluginRowItem(id: "loudmax", name: "LoudMax", vendor: "Thomas Mundt", category: "Limiter", format: "AUv2", status: .scanning),
        PluginRowItem(id: "ozone", name: "iZotope Ozone", vendor: "iZotope", category: "Mastering", format: "VST3", status: .queued),
        PluginRowItem(id: "rvox", name: "Waves R-Vox", vendor: "Waves", category: "Compressor", format: "AUv2", status: .queued),
        PluginRowItem(id: "example", name: "Example Plugin", vendor: "Unknown Vendor", category: "Chưa xác minh", format: "VST3", status: .queued)
    ]

    public static let batchPausedRows: [PluginRowItem] = [
        PluginRowItem(id: "proq4", name: "FabFilter Pro-Q 4", vendor: "FabFilter", category: "EQ", format: "VST3", status: .ready),
        PluginRowItem(id: "nova", name: "TDR Nova", vendor: "Tokyo Dawn Labs", category: "EQ / Dynamic EQ", format: "VST3", status: .ready),
        PluginRowItem(id: "kotelnikov", name: "TDR Kotelnikov", vendor: "Tokyo Dawn Labs", category: "Compressor", format: "AUv2", status: .ready),
        PluginRowItem(id: "supermassive", name: "Valhalla Supermassive", vendor: "Valhalla DSP", category: "Reverb", format: "VST3", status: .manualOnly, policy: "Chỉ thủ công"),
        PluginRowItem(id: "loudmax", name: "LoudMax", vendor: "Thomas Mundt", category: "Limiter", format: "AUv2", status: .paused),
        PluginRowItem(id: "ozone", name: "iZotope Ozone", vendor: "iZotope", category: "Mastering", format: "VST3", status: .queued),
        PluginRowItem(id: "rvox", name: "Waves R-Vox", vendor: "Waves", category: "Compressor", format: "AUv2", status: .queued),
        PluginRowItem(id: "example", name: "Example Plugin", vendor: "Unknown Vendor", category: "Chưa xác minh", format: "VST3", status: .queued)
    ]

    public static let sampleSanitizedLog: [String] = [
        "[2026-12-09T11:00:00Z] host: JUCE worker ARM64 (isolated)",
        "[2026-12-09T11:00:01Z] pin: sha256:<redacted-fingerprint>",
        "[2026-12-09T11:00:02Z] pluginval: level=5 strictness (chưa chạy trên máy thật)",
        "[2026-12-09T11:00:03Z] acoustic_probe: repeat=0,1 outcome=minh_hoa"
    ]
}
