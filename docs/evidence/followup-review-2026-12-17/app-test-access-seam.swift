// QA-only access seam appended after the unmodified production class.
extension StudioBackendController {
    func reviewConfigure(router: IPCCommandRouter, project: String, revision: Int) {
        self.router = router; activeProjectId = project; activeProjectRevision = revision
        projectSelectionToken = UUID()
    }
}
