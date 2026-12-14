import AppKit
import Foundation
import WebKit

private struct ManifestItem: Decodable {
    let id: String
    let file: String
}

@MainActor
final class BatchSVGRenderer: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var continuation: CheckedContinuation<Void, Error>?

    override init() {
        let config = WKWebViewConfiguration()
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
    }

    func render(svgURL: URL, width: Int, height: Int, to outURL: URL) async throws {
        webView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let svgContent = try String(contentsOf: svgURL, encoding: .utf8)
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><style>
        html,body{margin:0;padding:0;width:\(width)px;height:\(height)px;overflow:hidden;background:#ffffff;}
        svg{display:block;width:\(width)px;height:\(height)px;}
        </style></head><body>\(svgContent)</body></html>
        """

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            self.webView.loadHTMLString(html, baseURL: svgURL.deletingLastPathComponent())
        }

        try await Task.sleep(nanoseconds: 30_000_000)

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(x: 0, y: 0, width: width, height: height)
        snapConfig.snapshotWidth = NSNumber(value: width)

        let image = try await webView.takeSnapshot(configuration: snapConfig)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "SVGRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Bitmap allocation failed"])
        }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height),
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .copy,
                   fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "SVGRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encode failed"])
        }
        try png.write(to: outURL)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            let cont = self.continuation
            self.continuation = nil
            cont?.resume()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            let cont = self.continuation
            self.continuation = nil
            cont?.resume(throwing: error)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            let cont = self.continuation
            self.continuation = nil
            cont?.resume(throwing: error)
        }
    }
}

@main
struct SVGRendererMain {
    static func main() async throws {
        _ = NSApplication.shared
        let fileURL = URL(fileURLWithPath: #filePath)
        let audioStudioUI = fileURL
            .deletingLastPathComponent() // SVGRenderer
            .deletingLastPathComponent() // Tools
            .deletingLastPathComponent() // AudioStudioUI
        let repoRoot = audioStudioUI.deletingLastPathComponent()

        let manifestURL = repoRoot.appendingPathComponent("UI_Kit/manifest.json")
        let manifest = try JSONDecoder().decode([ManifestItem].self, from: Data(contentsOf: manifestURL))

        let outDir = audioStudioUI.appendingPathComponent(".snapshots/reference")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let renderer = BatchSVGRenderer()
        for item in manifest {
            let svgURL = repoRoot.appendingPathComponent("UI_Kit/\(item.file)")
            let (w, h): (Int, Int) = switch item.id {
            case "118-responsive-1024", "119-responsive-1024-settings": (1024, 700)
            case "120-responsive-1280", "121-responsive-1280-settings": (1280, 800)
            case "122-responsive-1920": (1920, 1080)
            default: (1440, 900)
            }
            let outURL = outDir.appendingPathComponent("\(item.id).png")
            try await renderer.render(svgURL: svgURL, width: w, height: h, to: outURL)
        }
        print("Rendered \(manifest.count) reference SVG PNGs to \(outDir.path)")
    }
}
