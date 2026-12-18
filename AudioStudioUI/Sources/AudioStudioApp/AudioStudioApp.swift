import SwiftUI
import AppKit
import UniformTypeIdentifiers
import StudioDesignSystem
import StudioFixtures
import StudioScreens

@main
struct AudioStudioApp: App {
    @State private var state = StudioUIState()
    @State private var backendController = StudioBackendController()

    var body: some Scene {
        WindowGroup {
            MainStudioRootView(state: state, backendController: backendController)
                .environment(\.studioLanguage, state.language)
                .environment(\.studioProjects, state.liveProjects)
                .environment(\.studioActiveProject, state.liveProjects.first { $0.id == state.liveProjectId })
                .environment(\.studioProjectMenuAction, { action in
                    switch action {
                    case "project.rename": state.activeDialog = .a56_rename_project
                    case "project.delete": state.activeDialog = .a55_delete_project
                    case "preset.list":
                        state.currentRoute = .tableOrDetail(.a133_presets)
                        state.dispatchAction(action)
                    default: state.dispatchAction(action)
                    }
                })
                .frame(minWidth: StudioMetrics.minWindowSize.width, minHeight: StudioMetrics.minWindowSize.height)
                .task {
                    if let url = Bundle.module.url(forResource: "AppIcon", withExtension: "icns"),
                       let icon = NSImage(contentsOf: url) {
                        NSApplication.shared.applicationIconImage = icon
                    }
                    await backendController.start(binding: state)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: StudioMetrics.canvasDefault.width, height: StudioMetrics.canvasDefault.height)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(state.t("Dự án mới")) { state.selectSidebar(.newProject) }
                    .keyboardShortcut("n", modifiers: .command)
                Button(state.t("Nhập âm thanh…")) { backendController.presentImportAudioPanel(state: state) }
                    .keyboardShortcut("o", modifiers: .command)
                Button(state.t("Xuất âm thanh…")) { backendController.presentExportAudioPanel(state: state) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button(state.t("Lưu")) { state.dispatchAction("project.save") }
                    .keyboardShortcut("s", modifiers: .command)
            }
            CommandGroup(replacing: .undoRedo) {
                Button(state.t("Hoàn tác")) { state.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(state.undoStack.isEmpty)
                Button(state.t("Làm lại")) { state.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(state.redoStack.isEmpty)
            }
            CommandGroup(replacing: .appSettings) {
                Button(state.t("Cài đặt…")) { state.selectSidebar(.settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu(state.t("Phát & Xem")) {
                Button(state.t("Phát / Tạm dừng")) {
                    state.togglePlayback()
                }
                #if DEBUG
                Divider()
                Button("Dev Artboard Switcher (150 màn hình)…") {
                    state.isDevSwitcherPresented.toggle()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                #endif
            }
        }
    }
}

private struct MainStudioRootView: View {
    @Bindable var state: StudioUIState
    let backendController: StudioBackendController
    @State private var spaceKeyMonitor: Any?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let effectiveSidebarWidth: CGFloat = {
                if state.isSidebarCollapsed || w <= 1100 {
                    return StudioMetrics.sidebarRailWidth
                } else if w < 1360 {
                    return StudioMetrics.sidebarWidth1280
                }
                return StudioMetrics.sidebarWidth
            }()

            ZStack(alignment: .bottomTrailing) {
                if let pinned = state.pinnedArtboard {
                    if state.showSideBySideSVG {
                        HStack(spacing: 0) {
                            VStack(spacing: 4) {
                                Text("SwiftUI Live · \(pinned.rawValue)")
                                    .studioFont(11, weight: .semibold)
                                    .foregroundStyle(StudioColors.muted)
                                ArtboardRendererView(artboard: pinned, state: state, sidebarWidth: effectiveSidebarWidth)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            Rectangle().fill(StudioColors.line).frame(width: 1)

                            VStack(spacing: 4) {
                                Text("SVG Gốc · UI_Kit/\(pinned.svgFile)")
                                    .studioFont(11, weight: .semibold)
                                    .foregroundStyle(StudioColors.muted)
                                SVGReferenceWebView(artboardID: pinned.rawValue)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        ArtboardRendererView(artboard: pinned, state: state, sidebarWidth: effectiveSidebarWidth)
                    }
                } else {
                    interactiveRouteView(sidebarWidth: effectiveSidebarWidth)
                }

                if let dialog = state.activeDialog {
                    ArtboardRendererView(artboard: dialog, state: state, sidebarWidth: effectiveSidebarWidth)
                }

                if let pluginModal = state.activePluginModal {
                    pluginModalOverlay(pluginModal, sidebarWidth: effectiveSidebarWidth)
                }

                if let toast = state.toastMessage {
                    let toastID = state.toastID
                    HStack(spacing: 10) {
                        StudioIcon(.info, size: 16, color: StudioColors.bg)
                        Text(toast)
                            .studioFont(12, weight: .medium)
                            .foregroundStyle(StudioColors.bg)
                        Button {
                            state.dismissToast(toastID)
                        } label: {
                            StudioIcon(.close, size: 14, color: StudioColors.bg)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(StudioColors.ink))
                    .padding(20)
                    .padding(.bottom, StudioMetrics.transportHeight + 16)
                    .task(id: toastID) {
                        let lower = toast.lowercased()
                        let isError = lower.contains("lỗi") || lower.contains("error") || lower.contains("failed") || lower.contains("không thể")
                        if case .ordinary = toastID, isError { return }
                        guard !state.modelToastIsError else { return }
                        do { try await Task.sleep(for: .milliseconds(3500)) }
                        catch { return }
                        state.expireToast(toastID)
                    }
                }

                if state.isDevSwitcherPresented {
                    DevArtboardSwitcherView(state: state)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                let droppedProject = backendController.activeProjectId
                Task { @MainActor in
                    var urls: [URL] = []
                    for provider in providers {
                        let url: URL? = await withCheckedContinuation { continuation in
                            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                        }
                        if let url { urls.append(url) }
                    }
                    guard backendController.activeProjectId == droppedProject else { return }
                    backendController.handleDroppedFiles(urls, state: state)
                }
                return !providers.isEmpty
            }
            .onExitCommand {
                if state.isDevSwitcherPresented {
                    state.isDevSwitcherPresented = false
                } else if state.activePluginModal != nil {
                    state.activePluginModal = nil
                } else if state.activeDialog != nil {
                    if state.activeDialog == .a31_track_classify { state.cancelRoleDraft() }
                    else { state.activeDialog = nil }
                }
            }
            .onAppear {
                if spaceKeyMonitor == nil {
                    spaceKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        guard event.keyCode == 49, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
                            return event
                        }
                        if NSApp.keyWindow?.firstResponder is NSTextView {
                            return event
                        }
                        state.togglePlayback()
                        return nil
                    }
                }
            }
            .onDisappear {
                if let monitor = spaceKeyMonitor {
                    NSEvent.removeMonitor(monitor)
                    spaceKeyMonitor = nil
                }
            }
        }
    }

    @ViewBuilder
    private func pluginModalOverlay(_ modal: PluginModalKind, sidebarWidth: CGFloat) -> some View {
        switch modal {
        case .detail(let pluginID):
            if let item = state.pluginItems.first(where: { $0.id == pluginID }) {
                PluginKnowledgePopupView(state: state, plugin: item, sidebarWidth: sidebarWidth)
            } else {
                VStack(spacing: 16) {
                    Text(state.t("Plugin không còn trong danh sách."))
                    Button(state.t("Đóng")) { state.activePluginModal = nil }
                }.padding(24).background(StudioColors.bg)
            }
        case .batchScope:
            PluginBatchScopeModal(state: state)
        case .log(let name):
            PluginLogModal(state: state, pluginName: name)
        case .picker(let target, let targetID):
            PluginPickerSheet(state: state, targetName: target, targetID: targetID)
        case .discoveryConsent:
            PluginDiscoveryConsentModal(state: state)
        case .genericEditor(let name):
            PluginGenericEditorView(state: state, pluginName: name)
                .id("\(state.liveProjectId ?? "")|\(state.liveSelectedEffectID ?? "")")
        case .resolveRequired(let name):
            PluginResolveRequiredModal(state: state, pluginName: name)
        case .missing(let name):
            PluginMissingPlaceholderView(state: state, pluginName: name)
        case .scanRoots:
            PluginScanRootsModal(state: state)
        }
    }

    @ViewBuilder
    private func interactiveRouteView(sidebarWidth: CGFloat) -> some View {
        switch state.currentRoute {
        case .home:
            HomeNewProjectView(state: state, sidebarWidth: sidebarWidth)
        case .search:
            SearchProjectsView(state: state, sidebarWidth: sidebarWidth)
        case .queue:
            QueueWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .overview(let variant):
            OverviewWorkspaceView(state: state, variant: variant, sidebarWidth: sidebarWidth)
        case .timeline:
            TimelineWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .mixer:
            MixerWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .trackInspector:
            TrackInspectorView(state: state, sidebarWidth: sidebarWidth)
        case .effectEditor(let id, _):
            ArtboardRendererView(artboard: id, state: state, sidebarWidth: sidebarWidth)
        case .mastering:
            MasteringWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .results(let stale):
            ResultsWorkspaceView(state: state, stale: stale, sidebarWidth: sidebarWidth)
        case .qcReport:
            QCReportView(state: state, sidebarWidth: sidebarWidth)
        case .versions:
            VersionHistoryView(state: state, sidebarWidth: sidebarWidth)
        case .refine:
            RefineWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .settings(let tab):
            SettingsWorkspaceView(state: state, activeTab: tab, sidebarWidth: sidebarWidth)
        case .settingsSubpage(let id), .statePage(let id), .tableOrDetail(let id), .componentSheet(let id), .responsiveShowcase(let id):
            ArtboardRendererView(artboard: id, state: state, sidebarWidth: sidebarWidth)
        }
    }
}
