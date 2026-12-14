import SwiftUI

public enum StudioColors {
    // MARK: - Core Palette (UI_Kit/generate.py)
    public static let bg = Color(hex: 0xFFFFFF)
    public static let side = Color(hex: 0xF6F6F6)
    public static let soft = Color(hex: 0xF7F7F7)
    public static let hover = Color(hex: 0xECECEC)
    public static let line = Color(hex: 0xE4E4E4)
    public static let ink = Color(hex: 0x171717)
    public static let muted = Color(hex: 0x666666)
    public static let faint = Color(hex: 0x888888)
    public static let green = Color(hex: 0x28764B)
    public static let greenBg = Color(hex: 0xEBF5EE)
    public static let amber = Color(hex: 0x986319)
    public static let amberBg = Color(hex: 0xFFF5E4)
    public static let red = Color(hex: 0xB53838)
    public static let redBg = Color(hex: 0xFFF0F0)
    public static let blue = Color(hex: 0x365E83)
    public static let dialogBorder = Color(hex: 0xD8D8D8)
    public static let faderTrack = Color(hex: 0xD4D4D4)
    public static let faderKnobStroke = Color(hex: 0xA8A8A8)
    public static let meterFill = Color(hex: 0x6C9C7B)
    public static let waveDefault = Color(hex: 0x858585)
    public static let waveTrackBg = Color(hex: 0xF1F1F1)
    public static let selectionOverlay = Color(hex: 0xD9E3EA).opacity(0.20)
    public static let scrim = Color(hex: 0x111111).opacity(0.25)

    // MARK: - macOS Traffic Lights (Snapshot Mode)
    public static let trafficRed = Color(hex: 0xFF6058)
    public static let trafficYellow = Color(hex: 0xFFBD2E)
    public static let trafficGreen = Color(hex: 0x28C840)

    // MARK: - Plugin V5 Palette (146-150 SVG)
    public static let pluginSide = Color(hex: 0xF5F5F5)
    public static let pluginLine = Color(hex: 0xE7E7E7)
    public static let pluginHover = Color(hex: 0xEAEAEA)
    public static let pluginInk = Color(hex: 0x222222)
    public static let pluginSub = Color(hex: 0x777777)
    public static let pluginBorder = Color(hex: 0xDDDDDD)
    public static let pluginCheckboxStroke = Color(hex: 0xAAAAAA)
    public static let pluginTableHeaderBg = Color(hex: 0xFAFAFA)
    public static let pluginRowDivider = Color(hex: 0xE6E6E6)
    public static let pluginProgressTrack = Color(hex: 0xDEDEDE)
    public static let pluginProgressFill = Color(hex: 0x333333)
    public static let pluginGreen = Color(hex: 0x26714C)
    public static let pluginRed = Color(hex: 0xAA2222)
    public static let pluginDotGreen = Color(hex: 0x28734C)
    public static let pluginScrim = Color.black.opacity(0.22)
}

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}
