import SwiftUI
import WebKit
import StudioDesignSystem
import StudioFixtures

public struct DevArtboardSwitcherView: View {
    @Bindable public var state: StudioUIState
    @State private var query = ""
    @State private var selectedGroup = "Tất cả"

    private var groups: [String] {
        ["Tất cả"] + Array(Set(ArtboardID.allCases.map(\.group))).sorted()
    }

    private var filtered: [ArtboardID] {
        ArtboardID.allCases.filter { item in
            let gMatch = selectedGroup == "Tất cả" || item.group == selectedGroup
            let qMatch = query.isEmpty
                || item.rawValue.localizedCaseInsensitiveContains(query)
                || item.title.localizedCaseInsensitiveContains(query)
            return gMatch && qMatch
        }
    }

    public init(state: StudioUIState) {
        self.state = state
    }

    public var body: some View {
        ZStack {
            StudioColors.scrim.ignoresSafeArea().onTapGesture {
                state.isDevSwitcherPresented = false
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dev Artboard Switcher · 150 SVG")
                            .studioFont(18, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text("Chọn artboard bất kỳ để xem hoặc bật So sánh Song song SVG gốc.")
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    Toggle("So sánh SVG", isOn: $state.showSideBySideSVG)
                        .toggleStyle(.switch)
                    StudioButton("Chế độ Live", kind: .secondary, height: 30) {
                        state.pinnedArtboard = nil
                        state.isDevSwitcherPresented = false
                    }
                    Button { state.isDevSwitcherPresented = false } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                HStack(spacing: 10) {
                    TextField("Tìm mã hoặc tên artboard…", text: $query)
                        .textFieldStyle(.roundedBorder)
                    Picker("Nhóm", selection: $selectedGroup) {
                        ForEach(groups, id: \.self) { g in
                            Text(g).tag(g)
                        }
                    }
                    .frame(width: 200)
                }

                List(filtered) { item in
                    Button {
                        state.openArtboard(item)
                    } label: {
                        HStack {
                            Text(item.rawValue)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(StudioColors.muted)
                                .frame(width: 220, alignment: .leading)
                            Text(item.title)
                                .studioFont(13, weight: .medium)
                                .foregroundStyle(StudioColors.ink)
                            Spacer()
                            StudioChip(item.group)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }
            .padding(20)
            .frame(width: 780, height: 560)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.dialogBorder, lineWidth: 1))
        }
    }
}

public struct SVGReferenceWebView: NSViewRepresentable {
    public let artboardID: String

    public init(artboardID: String) {
        self.artboardID = artboardID
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView()
        loadSVGIfNeeded(into: web, coordinator: context.coordinator)
        return web
    }

    public func updateNSView(_ nsView: WKWebView, context: Context) {
        loadSVGIfNeeded(into: nsView, coordinator: context.coordinator)
    }

    private func loadSVGIfNeeded(into web: WKWebView, coordinator: Coordinator) {
        guard coordinator.lastArtboardID != artboardID else { return }
        coordinator.lastArtboardID = artboardID
        let repoRoot = RegistryLoader.locateRepoRoot()
        let svgURL = repoRoot.appendingPathComponent("UI_Kit/svg/\(artboardID).svg")
        if let data = try? Data(contentsOf: svgURL), let svg = String(data: data, encoding: .utf8) {
            let html = "<!doctype html><html><body style='margin:0;background:#fff;display:flex;justify-content:center;align-items:flex-start'>\(svg)</body></html>"
            web.loadHTMLString(html, baseURL: svgURL.deletingLastPathComponent())
        }
    }

    public final class Coordinator {
        var lastArtboardID: String?
    }
}
