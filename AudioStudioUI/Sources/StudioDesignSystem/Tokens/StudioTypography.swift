import SwiftUI

@MainActor
public enum StudioRenderEnvironment {
    public static var isSnapshotMode: Bool = false
}

public extension View {
    func studioFont(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        self.font(.system(size: size, weight: weight))
    }
}
