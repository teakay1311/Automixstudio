import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct ArtboardRendererView: View {
    public let artboard: ArtboardID
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    public init(artboard: ArtboardID, state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.artboard = artboard
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    @ViewBuilder
    public var body: some View {
        switch artboard {
        // MARK: - Core Flows
        case .a01_home:
            HomeNewProjectView(state: state, sidebarWidth: sidebarWidth)
        case .a02_beat_vocal, .a03_multitrack, .a04_full_song, .a05_missing_model, .a06_processing:
            OverviewWorkspaceView(state: state, variant: artboard, sidebarWidth: sidebarWidth)
        case .a07_timeline:
            TimelineWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .a08_mixer:
            MixerWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .a09_track_inspector:
            TrackInspectorView(state: state, sidebarWidth: sidebarWidth)
        case .a17_mastering:
            MasteringWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .a18_results:
            ResultsWorkspaceView(state: state, stale: false, sidebarWidth: sidebarWidth)
        case .a19_queue:
            QueueWorkspaceView(state: state, sidebarWidth: sidebarWidth)
        case .a26_qc_report:
            QCReportView(state: state, sidebarWidth: sidebarWidth)
        case .a27_versions:
            VersionHistoryView(state: state, sidebarWidth: sidebarWidth)
        case .a28_search:
            SearchProjectsView(state: state, sidebarWidth: sidebarWidth)
        case .a29_refine:
            RefineWorkspaceView(state: state, sidebarWidth: sidebarWidth)

        // MARK: - 26 Effect & Restoration Editors
        case .a10_eq, .a11_dynamics, .a12_restoration, .a13_pitch_timing,
             .a14_space_stereo, .a15_routing_masking, .a16_automation,
             .a79_dynamic_eq, .a80_multiband, .a81_deesser, .a82_gate_expander,
             .a83_transient, .a84_saturation, .a85_delay, .a86_stereo, .a87_phase,
             .a88_timing, .a89_limiter, .a90_parallel, .a91_sidechain,
             .a140_noise, .a141_dehum, .a142_declick, .a143_declip,
             .a144_plosive_breath, .a145_dereverb:
            if let spec = EffectFixtures.byID[artboard] {
                EffectEditorView(state: state, spec: spec, sidebarWidth: sidebarWidth)
                    .id("\(state.liveProjectId ?? "none")|\(state.liveSelectedTrackID ?? "none")|\(state.liveSelectedEffectID ?? "none")|\(String(describing:state.currentRoute))")
            }

        // MARK: - Full-Workspace Settings (6 Core Tabs + Subviews)
        case .a20_settings_general:
            SettingsWorkspaceView(state: state, activeTab: .general, sidebarWidth: sidebarWidth)
        case .a21_settings_models:
            SettingsWorkspaceView(state: state, activeTab: .models, sidebarWidth: sidebarWidth)
        case .a22_settings_performance:
            SettingsWorkspaceView(state: state, activeTab: .performance, sidebarWidth: sidebarWidth)
        case .a23_settings_audio:
            SettingsWorkspaceView(state: state, activeTab: .audio, sidebarWidth: sidebarWidth)
        case .a24_settings_storage:
            SettingsWorkspaceView(state: state, activeTab: .storage, sidebarWidth: sidebarWidth)
        case .a25_settings_diagnostics:
            SettingsWorkspaceView(state: state, activeTab: .diagnostics, sidebarWidth: sidebarWidth)
        case .a110_model_lifecycle:
            ModelLifecycleView(state: state, sidebarWidth: sidebarWidth)
        case .a111_runtime_setup:
            RuntimeSetupView(state: state, sidebarWidth: sidebarWidth)
        case .a125_model_dependencies, .a126_download_history, .a132_backup_restore:
            if let spec = StateAndDetailFixtures.detailPages[artboard] {
                SettingsDetailPageView(state: state, spec: spec, sidebarWidth: sidebarWidth)
            }

        // MARK: - V6.0 Plugin Engine (146-150)
        case .a146_plugin_library:
            PluginLibraryView(state: state, sidebarWidth: sidebarWidth, forcedBatchStatus: .idle)
        case .a147_plugin_knowledge:
            PluginKnowledgePopupView(state: state, plugin: PluginFixtures.defaultLibraryRows[1], sidebarWidth: sidebarWidth)
        case .a148_plugin_batch:
            PluginLibraryView(state: state, sidebarWidth: sidebarWidth, forcedBatchStatus: .running(done: 4, total: 8, currentName: "LoudMax"))
        case .a149_plugin_empty:
            PluginLibraryView(state: state, sidebarWidth: sidebarWidth, forceEmpty: true)
        case .a150_plugin_batch_paused:
            PluginLibraryView(state: state, sidebarWidth: sidebarWidth, forcedBatchStatus: .paused(done: 4, total: 8, currentName: "LoudMax"))

        // MARK: - 28 Structured Dialogs
        case .a32_timeline_offset, .a38_export_error, .a39_model_download,
             .a41_model_incompatible, .a42_model_failed, .a43_model_detail,
             .a44_model_update, .a45_model_remove, .a49_disk_space, .a50_qc_fail,
             .a51_qc_no_improve, .a52_recovery, .a53_source_missing, .a54_file_invalid,
             .a55_delete_project, .a56_rename_project, .a57_clear_cache,
             .a58_natural_language, .a59_unsupported_intent, .a61_batch_add,
             .a62_loudness_limit, .a63_license, .a64_first_run, .a65_preview_failure,
             .a66_offline, .a67_retry_job, .a69_reset_effect, .a70_undo_lock:
            if let spec = DialogFixtures.structuredByID[artboard] {
                StructuredDialogView(state: state, spec: spec, sidebarWidth: sidebarWidth)
            }

        // MARK: - 22 Custom Dialogs
        case .a30_import, .a31_track_classify, .a33_advanced_processing,
             .a34_reference, .a35_export, .a36_export_conflict, .a40_model_progress,
             .a46_cancel_job, .a60_pitch_permission, .a68_remove_track,
             .a71_stem_preview, .a73_export_stems:
            CustomDialogsPartA(state: state, artboard: artboard, sidebarWidth: sidebarWidth)
        case .a112_reset_settings, .a113_app_update, .a114_permission, .a115_save_preset,
             .a116_shortcuts, .a123_timing_permission, .a128_automation_point,
             .a130_export_codec, .a131_device_error, .a136_batch_job, .a139_export_restored:
            CustomDialogsPartB(state: state, artboard: artboard, sidebarWidth: sidebarWidth)

        // MARK: - 4 Notification Overlays
        case .a37_export_success, .a47_memory_pressure, .a48_thermal, .a72_job_done:
            NotificationOverlayView(state: state, artboard: artboard, sidebarWidth: sidebarWidth)

        // MARK: - 5 Component Sheets
        case .a74_notifications: NotificationsSheetView()
        case .a75_menus: MenusSheetView()
        case .a76_states: EmptyLoadingErrorSheetView()
        case .a77_design_system: DesignSystemSheetView()
        case .a117_control_states: ControlStatesSheetView()

        // MARK: - 16 Inline States
        case .a94_stale_result:
            ResultsWorkspaceView(state: state, stale: true, sidebarWidth: sidebarWidth)
        case .a95_analyzing, .a96_analysis_failed, .a97_analysis_stale, .a98_preview_running,
             .a99_preview_cancelled, .a100_processing_partial, .a101_project_readonly,
             .a102_save_failed, .a103_no_result, .a104_export_rendering,
             .a105_export_cancelled, .a106_import_partial, .a107_job_paused,
             .a108_model_fallback, .a109_duplicate_source:
            if let spec = StateAndDetailFixtures.statePages[artboard] {
                InlineStateWorkspaceView(state: state, spec: spec, sidebarWidth: sidebarWidth)
            }

        // MARK: - 10 Table & Detail Pages
        case .a92_processing_modes, .a93_presets:
            if let spec = StateAndDetailFixtures.tablePages[artboard] {
                TablePageView(state: state, spec: spec, sidebarWidth: sidebarWidth)
            }
        case .a124_notification_center, .a127_effect_locks, .a129_routing_editor,
             .a133_presets, .a134_processing_plan, .a135_qc_metric,
             .a137_tooltip_focus, .a138_localization:
            if let spec = StateAndDetailFixtures.detailPages[artboard] {
                DetailPageView(state: state, spec: spec, sidebarWidth: sidebarWidth)
            }

        // MARK: - 6 Compact & Responsive Views
        case .a78_compact_sidebar:
            CompactSidebarWorkspaceView(state: state)
        case .a118_responsive_1024, .a119_responsive_1024_settings,
             .a120_responsive_1280, .a121_responsive_1280_settings,
             .a122_responsive_1920:
            ResponsiveShowcaseView(state: state, artboard: artboard)
        }
    }
}
