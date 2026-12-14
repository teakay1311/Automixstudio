import Foundation
import StudioFixtures

public enum StateTransitionError: Error, LocalizedError {
    case invalidTransition(axis: String, from: String, to: String)
    case registryMissing(String)

    public var errorDescription: String? {
        switch self {
        case .invalidTransition(let axis, let from, let to):
            "Invalid state transition on axis '\(axis)': \(from) -> \(to)"
        case .registryMissing(let name):
            "State transition registry missing: \(name)"
        }
    }
}

/// Authoritative FSM validator backed by `registries/state_transitions.json`,
/// `Plugin_Engine/registries/plugin_states.json`, and `plugin_instance_states.json`.
public final class StateMachineEngine: Sendable {
    public let v5Axes: [String: [String: [String]]]
    public let pluginJobTransitions: [String: [String]]
    public let pluginInstanceTransitions: [String: [String]]
    public let uiPrecedence: [String]

    public init(repoRoot: URL = RegistryLoader.locateRepoRoot()) throws {
        let v5URL = repoRoot.appendingPathComponent("registries/state_transitions.json")
        let v5Raw = try JSONSerialization.jsonObject(with: Data(contentsOf: v5URL)) as? [String: Any]
        guard let axesObj = v5Raw?["axes"] as? [String: Any] else {
            throw StateTransitionError.registryMissing("registries/state_transitions.json")
        }
        var parsedV5: [String: [String: [String]]] = [:]
        for (axis, def) in axesObj {
            if let defDict = def as? [String: Any], let trans = defDict["transitions"] as? [String: [String]] {
                parsedV5[axis] = trans
            }
        }
        self.v5Axes = parsedV5

        let pStatesURL = repoRoot.appendingPathComponent("Plugin_Engine/registries/plugin_states.json")
        let pRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: pStatesURL)) as? [String: Any]
        let jobObj = pRaw?["job"] as? [String: Any]
        self.pluginJobTransitions = (jobObj?["transitions"] as? [String: [String]]) ?? [:]
        self.uiPrecedence = (pRaw?["uiPrecedence"] as? [String]) ?? []

        let pInstURL = repoRoot.appendingPathComponent("Plugin_Engine/registries/plugin_instance_states.json")
        let instRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: pInstURL)) as? [String: Any]
        self.pluginInstanceTransitions = (instRaw?["transitions"] as? [String: [String]]) ?? [:]
    }

    private static let terminalStates: Set<String> = ["deleted", "completed", "released"]

    public func validateV5Transition(axis: String, from: String, to: String) throws {
        if from == to && !Self.terminalStates.contains(from) { return }
        guard let trans = v5Axes[axis], let allowed = trans[from], allowed.contains(to) else {
            throw StateTransitionError.invalidTransition(axis: axis, from: from, to: to)
        }
    }

    public func validatePluginJobTransition(from: String, to: String) throws {
        if from == to && !Self.terminalStates.contains(from) { return }
        guard let allowed = pluginJobTransitions[from], allowed.contains(to) else {
            throw StateTransitionError.invalidTransition(axis: "plugin.job", from: from, to: to)
        }
    }

    public func validatePluginInstanceTransition(from: String, to: String) throws {
        if from == to && !Self.terminalStates.contains(from) { return }
        guard let allowed = pluginInstanceTransitions[from], allowed.contains(to) else {
            throw StateTransitionError.invalidTransition(axis: "plugin.instance", from: from, to: to)
        }
    }
}
