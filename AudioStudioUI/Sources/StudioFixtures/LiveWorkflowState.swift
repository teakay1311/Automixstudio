import Foundation
import StudioDesignSystem

/// Native UI intent only. Each operation still uses its existing IPC command/transaction.
public struct LiveRoutingOperation: Codable, Sendable, Equatable {
    public let command: String
    public let payload: [String: String]
    public init(command: String, payload: [String: String]) { self.command = command; self.payload = payload }
}

public struct LiveRoutingSave: Codable, Sendable, Equatable {
    public let id: UUID
    public let projectID: String
    public let revision: Int
    public let destinations: [String: String]
    public let enabled: [String: Bool]
    public let operations: [LiveRoutingOperation]

    public init(id: UUID = UUID(), projectID: String, revision: Int, destinations: [String: String], enabled: [String: Bool], operations: [LiveRoutingOperation]) {
        self.id = id; self.projectID = projectID; self.revision = revision
        self.destinations = destinations; self.enabled = enabled; self.operations = operations
    }
}

public struct LiveExportContext: Sendable, Equatable {
    public let id: String
    public let projectID: String
    public let versionID: String
    public let selection: UUID
    public let returnRoute: StudioRoute
    public var noticeOwner: Int
}

public enum LiveExportOutcome: Sendable {
    case completed(String)
    case failed(String)
    case cancelled
}

extension StudioUIState {
    @discardableResult public func beginRoutingSave(_ save: LiveRoutingSave) -> Bool {
        guard liveRoutingSave == nil, liveProjectId == save.projectID, liveProjectRevision == save.revision else { return false }
        liveRoutingSave = save
        routingDrafts[save.projectID] = save
        return true
    }

    /// Only the matching batch may acknowledge values from its original snapshot.
    public func recordRoutingCompletion(_ save: LiveRoutingSave, completed: Int) {
        guard routingDrafts[save.projectID]?.id == save.id else { return }
        if liveProjectId == save.projectID { captureRoutingDraftEdits() }
        guard let draft = routingDrafts[save.projectID], draft.id == save.id,
              completed == save.operations.count else { return }
        let destinations = draft.destinations.filter { save.destinations[$0.key] != $0.value }
        let enabled = draft.enabled.filter { save.enabled[$0.key] != $0.value }
        if destinations.isEmpty && enabled.isEmpty {
            routingDrafts.removeValue(forKey: save.projectID)
            routingPrunedProjects.remove(save.projectID)
        } else {
            storeRoutingDraft(draft, destinations: destinations, enabled: enabled)
        }
    }

    public func endRoutingSave(_ save: LiveRoutingSave) {
        guard liveRoutingSave?.id == save.id else { return }
        liveRoutingSave = nil
        if let draft = routingDrafts[save.projectID], draft.id == save.id,
           draft.destinations.isEmpty && draft.enabled.isEmpty {
            routingDrafts.removeValue(forKey: save.projectID)
        }
    }

    /// Preserve newer UI values only for an existing failed/pending draft, not every unsaved edit.
    func captureRoutingDraftEdits() {
        guard let projectID = liveProjectId, let draft = routingDrafts[projectID] else { return }
        storeRoutingDraft(draft,
            destinations: draft.destinations.merging(liveRoutingDestinations) { _, latest in latest },
            enabled: draft.enabled.merging(liveRoutingEnabled) { _, latest in latest })
    }

    private func storeRoutingDraft(_ draft: LiveRoutingSave, destinations: [String: String], enabled: [String: Bool]) {
        // Keep batch identity/operations immutable; retries are built anew from the current graph.
        routingDrafts[draft.projectID] = LiveRoutingSave(id: draft.id, projectID: draft.projectID, revision: draft.revision,
            destinations: destinations, enabled: enabled, operations: draft.operations)
    }

    func restoreRoutingDraft(projectID: String) {
        guard let draft = routingDrafts[projectID] else { return }
        let tracks = liveRoutingNodes.filter(\.isTrack)
        let buses = Set(liveRoutingNodes.filter { !$0.isTrack }.map(\.id))
        var destinations: [String: String] = [:], enabled: [String: Bool] = [:]
        var pruned = false
        for (id, destination) in draft.destinations {
            guard let track = tracks.first(where: { $0.id == id }), buses.contains(destination) else { pruned = true; continue }
            if track.destination != destination { destinations[id] = destination }
        }
        for (id, desired) in draft.enabled {
            guard let edge = liveRoutingEdges.first(where: { $0.id == id }) else { pruned = true; continue }
            if edge.enabled != desired { enabled[id] = desired }
        }
        liveRoutingDestinations = destinations; liveRoutingEnabled = enabled
        if pruned { routingPrunedProjects.insert(projectID) }
        if destinations.isEmpty && enabled.isEmpty && liveRoutingSave?.id != draft.id {
            routingDrafts.removeValue(forKey: projectID)
        } else {
            storeRoutingDraft(draft, destinations: destinations, enabled: enabled)
        }
    }

    /// Never prune against an incomplete, cross-project or broken persisted routing graph.
    func validateRoutingDraftGraph(_ graph: [String: [[String: Any]]], projectID: String) throws {
        guard routingDrafts[projectID] != nil else { return }
        guard let tracks = graph["tracks"], let buses = graph["buses"], let edges = graph["routing_edges"] else { throw CocoaError(.coderReadCorrupt) }
        let rows = tracks + buses
        let ids = rows.compactMap { $0["id"] as? String }, nodes = Set(rows.compactMap { $0["id"] as? String })
        let busIDs = Set(buses.compactMap { $0["id"] as? String })
        guard ids.count == rows.count, nodes.count == rows.count,
              (rows + edges).allSatisfy({ $0["project_id"] as? String == projectID }) else { throw CocoaError(.coderReadCorrupt) }
        var adjacent: [String: [String]] = [:]
        for track in tracks {
            guard let id = track["id"] as? String, let bus = track["bus_id"] as? String, busIDs.contains(bus) else { throw CocoaError(.coderReadCorrupt) }
            adjacent[id, default: []].append(bus)
        }
        for bus in buses {
            if let parent = bus["parent_id"] as? String {
                guard busIDs.contains(parent), let id = bus["id"] as? String else { throw CocoaError(.coderReadCorrupt) }
                adjacent[id, default: []].append(parent)
            } else if let parent = bus["parent_id"], !(parent is NSNull) { throw CocoaError(.coderReadCorrupt) }
        }
        var edgeIDs = Set<String>()
        for row in edges {
            guard let id = row["id"] as? String, edgeIDs.insert(id).inserted,
                  let raw = row["document"] as? String,
                  let edge = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                  let source = (edge["sourceId"] ?? edge["src"]) as? String, let destination = (edge["destId"] ?? edge["dst"]) as? String,
                  nodes.contains(source), nodes.contains(destination) else { throw CocoaError(.coderReadCorrupt) }
            if edge["enabled"] as? Bool != false { adjacent[source, default: []].append(destination) }
        }
        var visiting = Set<String>(), visited = Set<String>()
        func visit(_ id: String) -> Bool {
            if visiting.contains(id) { return false }; if visited.contains(id) { return true }
            visiting.insert(id)
            for next in adjacent[id] ?? [] { if !visit(next) { return false } }
            visiting.remove(id); visited.insert(id); return true
        }
        guard nodes.allSatisfy(visit) else { throw CocoaError(.coderReadCorrupt) }
    }

    /// Called once the save panel/preflight has succeeded, never when a panel is cancelled.
    public func beginLiveExport(projectID: String, versionID: String, selection: UUID, id: String = UUID().uuidString) -> LiveExportContext {
        var origin = currentRoute
        if origin == .tableOrDetail(.a104_export_rendering) || origin == .tableOrDetail(.a105_export_cancelled) {
            origin = liveExports[projectID]?.returnRoute ?? cancelledExportOrigins[projectID] ?? .results(stale: liveRenderStale)
        }
        let context = LiveExportContext(id: id, projectID: projectID, versionID: versionID, selection: selection, returnRoute: origin, noticeOwner: beginToastOperation())
        liveExports[projectID] = context
        currentRoute = .tableOrDetail(.a104_export_rendering)
        return context
    }

    public func claimExportNotice(_ context: LiveExportContext, owner: Int) {
        guard var current = liveExports[context.projectID], current.id == context.id else { return }
        current.noticeOwner = owner
        liveExports[context.projectID] = current
    }

    @discardableResult public func finishLiveExport(_ context: LiveExportContext, outcome: LiveExportOutcome, selectionIsCurrent: Bool, noticeOwner: Int? = nil) -> Bool {
        guard let current = liveExports[context.projectID], current.id == context.id else { return false }
        liveExports.removeValue(forKey: context.projectID)
        guard selectionIsCurrent, liveProjectId == context.projectID, currentRoute == .tableOrDetail(.a104_export_rendering) else { return false }
        let owner = noticeOwner ?? current.noticeOwner
        switch outcome {
        case .cancelled:
            currentRoute = .tableOrDetail(.a105_export_cancelled)
            cancelledExportOrigins[context.projectID] = context.returnRoute
            if ownsToastOperation(owner) { toastMessage = StudioStrings.localizeError("export.cancelled", language: language) }
        case .completed(let displayName):
            returnFromExport(context.returnRoute)
            if ownsToastOperation(owner) { toastMessage = t("Đã xuất: ") + displayName }
        case .failed(let key):
            returnFromExport(context.returnRoute)
            showError(key, owner: owner)
        }
        return true
    }

    private func returnFromExport(_ route: StudioRoute) {
        if case .results = route { currentRoute = .results(stale: liveRenderStale) }
        else { currentRoute = route }
    }
}
