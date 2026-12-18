# Reachability audit

- processing.start and project.save are serialized by the existing mutationTail (StudioBackendController start callback).
- finishRenderJob updates publication using WHERE project revision equals the frozen job revision. An r0 render finishing after Save advances to r1 cannot publish as r1.
- queue.add is not FIFO, but the current dialog captures reviewedProject.revision from liveProjectRevision; controller and updateRenderQueue check that revision. This does not prove an ordinary one-window bypass during Save refresh.
- Existing review fixture creates snapshot/job at the post-Save revision and invokes real finishRenderJob from controlled inspect completion. It demonstrates the state merge behavior, not render admission/DSP/GUI reachability end to end.
- This patch changes only Save merging: authoritative hydrated state wins; a proven Save-only legacy revision fallback can preserve fresh state. No FIFO/CAS/backend change is needed or authorized.
- Ordinary one-window GUI reproduction remains unverified. No claim of DB/audio corruption or automatic selection of a new version.
