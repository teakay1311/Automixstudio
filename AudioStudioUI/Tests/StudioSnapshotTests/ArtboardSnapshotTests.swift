import XCTest
import SwiftUI
import AppKit
@testable import StudioDesignSystem
@testable import StudioFixtures
@testable import StudioScreens

@MainActor
final class ArtboardSnapshotTests: XCTestCase {
    private var outDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        StudioRenderEnvironment.isSnapshotMode = true
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // StudioSnapshotTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // AudioStudioUI
        outDir = packageRoot.appendingPathComponent(".snapshots/actual")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        StudioRenderEnvironment.isSnapshotMode = false
        try await super.tearDown()
    }

    private func expectedSidebarWidth(for id: ArtboardID) -> CGFloat {
        switch id {
        case .a78_compact_sidebar:
            return StudioMetrics.sidebarCompactWidth
        case .a118_responsive_1024, .a119_responsive_1024_settings:
            return StudioMetrics.sidebarRailWidth
        case .a120_responsive_1280, .a121_responsive_1280_settings, .a122_responsive_1920:
            return StudioMetrics.sidebarWidth1280
        default:
            return StudioMetrics.sidebarWidth
        }
    }

    func testRenderAll150ArtboardsToPNG() throws {
        XCTAssertEqual(ArtboardID.allCases.count, 150)

        for artboard in ArtboardID.allCases {
            let state = StudioUIState()
            let size = artboard.canvasSize
            let sidebarW = expectedSidebarWidth(for: artboard)

            let view = ArtboardRendererView(artboard: artboard, state: state, sidebarWidth: sidebarW)
                .frame(width: size.width, height: size.height)
                .background(StudioColors.bg)

            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(size)
            renderer.scale = 1.0

            let cgImage = try XCTUnwrap(renderer.cgImage, "Failed to render CGImage for \(artboard.rawValue)")
            XCTAssertEqual(cgImage.width, Int(size.width), "Width mismatch for \(artboard.rawValue)")
            XCTAssertEqual(cgImage.height, Int(size.height), "Height mismatch for \(artboard.rawValue)")

            let rep = NSBitmapImageRep(cgImage: cgImage)
            let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]), "Failed PNG encoding for \(artboard.rawValue)")
            let outURL = outDir.appendingPathComponent("\(artboard.rawValue).png")
            try pngData.write(to: outURL)
        }
    }
}
