import Foundation
import SwiftUI
import StudioDesignSystem
import StudioFixtures

struct LiveRoutingRows: View {
    var state: StudioUIState
    private func name(_ id: String) -> String { state.liveRoutingNodes.first { $0.id == id }?.name ?? id }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let warning = state.liveRoutingDraftWarning {
                Text(warning).studioFont(13).foregroundStyle(StudioColors.amber).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(state.liveRoutingNodes.filter(\.isTrack), id: \.id) { node in
                HStack {
                    Text(node.name).studioFont(14)
                    Spacer()
                    Picker("Bus", selection: Binding(get: { state.liveRoutingDestinations[node.id] ?? node.destination ?? "" }, set: { state.liveRoutingDestinations[node.id] = $0 })) {
                        ForEach(state.liveRoutingNodes.filter { !$0.isTrack }, id: \.id) { bus in Text(bus.name).tag(bus.id) }
                    }.frame(width: 220)
                }
            }
            ForEach(state.liveRoutingNodes.filter { !$0.isTrack && $0.destination != nil }, id: \.id) { bus in
                Text("\(bus.name) → \(name(bus.destination!))").studioFont(13).foregroundStyle(StudioColors.muted)
            }
            ForEach(state.liveRoutingEdges, id: \.id) { edge in
                Toggle("\(name(edge.source)) → \(name(edge.destination))", isOn: Binding(get: { state.liveRoutingEnabled[edge.id] ?? edge.enabled }, set: { state.liveRoutingEnabled[edge.id] = $0 })).disabled(edge.locked)
            }
            if state.liveRoutingNodes.isEmpty { Text(state.t("Dự án chưa có tuyến âm thanh.")) }
        }.padding(.vertical, 12).disabled(state.liveRoutingSave != nil)
    }
    @MainActor static func isValid(_ state: StudioUIState) -> Bool {
        let nodes = Set(state.liveRoutingNodes.map(\.id))
        var adjacency: [String: [String]] = [:]
        for node in state.liveRoutingNodes {
            if let destination = state.liveRoutingDestinations[node.id] ?? node.destination {
                guard nodes.contains(destination) else { return false }
                adjacency[node.id,default:[]].append(destination)
            }
        }
        for edge in state.liveRoutingEdges where edge.locked ? edge.enabled : (state.liveRoutingEnabled[edge.id] ?? edge.enabled) {
            guard nodes.contains(edge.source), nodes.contains(edge.destination) else { return false }
            adjacency[edge.source,default:[]].append(edge.destination)
        }
        var visiting = Set<String>(), visited = Set<String>()
        func visit(_ id: String) -> Bool {
            if visiting.contains(id) { return false }
            if visited.contains(id) { return true }
            visiting.insert(id)
            for next in adjacency[id] ?? [] { if !visit(next) { return false } }
            visiting.remove(id); visited.insert(id)
            return true
        }
        return nodes.allSatisfy(visit)
    }
    @MainActor static func validationError(_ state: StudioUIState) -> String? {
        guard isValid(state) else { return "routing.cycle" }
        let tracks = Set(state.liveRoutingNodes.filter(\.isTrack).map(\.id))
        let buses = Set(state.liveRoutingNodes.filter { !$0.isTrack }.map(\.id))
        let edges = Set(state.liveRoutingEdges.map(\.id))
        guard Set(state.liveRoutingDestinations.keys).isSubset(of: tracks), Set(state.liveRoutingDestinations.values).isSubset(of: buses),
              Set(state.liveRoutingEnabled.keys).isSubset(of: edges) else { return "routing.targetMissing" }
        guard !state.liveRoutingEdges.contains(where: { edge in edge.locked && state.liveRoutingEnabled[edge.id].map { $0 != edge.enabled } == true }) else { return "routing.locked" }
        return nil
    }
    @MainActor static func save(_ state: StudioUIState) {
        guard state.liveRoutingSave == nil else { return }
        if let error = validationError(state) { state.showError(error); return }
        guard let project = state.liveProjectId else { return }
        var operations: [LiveRoutingOperation] = []
        func changeEdge(_ edge: (id: String, source: String, destination: String, enabled: Bool, locked: Bool, json: String), enabled: Bool) throws {
            guard var value = try JSONSerialization.jsonObject(with: Data(edge.json.utf8)) as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
            value["enabled"] = enabled
            let bytes = try JSONSerialization.data(withJSONObject: value)
            operations.append(.init(command: "routing.edit", payload: ["operation": "update", "edge": String(decoding: bytes, as: UTF8.self)]))
        }
        do {
            // The backend still validates every intermediate graph and stops on the first failure.
            for edge in state.liveRoutingEdges where !edge.locked && edge.enabled && state.liveRoutingEnabled[edge.id] == false { try changeEdge(edge, enabled: false) }
            for node in state.liveRoutingNodes where node.isTrack {
                if let destination = state.liveRoutingDestinations[node.id], destination != node.destination {
                    operations.append(.init(command: "track.setRouting", payload: ["trackId": node.id, "groupBusId": destination]))
                }
            }
            for edge in state.liveRoutingEdges where !edge.locked && !edge.enabled && state.liveRoutingEnabled[edge.id] == true { try changeEdge(edge, enabled: true) }
            let save = LiveRoutingSave(projectID: project, revision: state.liveProjectRevision, destinations: state.liveRoutingDestinations, enabled: state.liveRoutingEnabled, operations: operations)
            let encoded = try JSONEncoder().encode(save)
            guard encoded.count <= 1_048_576 else { state.showError("operation.failed"); return }
            guard state.liveCommandHandler != nil, state.beginRoutingSave(save) else { return }
            state.dispatchAction("routing.saveDraft", payload: ["saveJson": String(decoding: encoded, as: UTF8.self)])
        } catch { state.showError("routing.invalidDraft") }
    }
}
