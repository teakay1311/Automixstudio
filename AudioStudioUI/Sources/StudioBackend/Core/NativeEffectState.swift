import Foundation

/// The same native parameter/lock representation is used by snapshots and presets.
enum NativeEffectState {
    /// Merge only parameters: callers that persist raw documents must keep their other fields intact.
    static func mergedParameters(_ document: JSONValue, strictContainers: Bool = false) throws -> [String: JSONValue] {
        if strictContainers, let modern = document["params"], modern.object == nil {
            throw DatabaseError.invalidMutation("effect.invalidParameters")
        }
        var params = document["params"]?.object ?? [:]
        if strictContainers, let legacy = document["paramsJson"], legacy != .null {
            guard let raw = legacy.string, let decoded = try? JSONValue.decode(Data(raw.utf8)),
                  let values = decoded.object else { throw DatabaseError.invalidMutation("effect.invalidParameters") }
            params.merge(values) { current, _ in current }
        } else if let raw = document["paramsJson"]?.string {
            guard let legacy = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.invalidMutation("effect.invalidParameters") }
            params.merge(legacy) { current, _ in current }
        }
        return params
    }

    static func read(_ document: JSONValue, repoRoot: URL) throws -> [String: JSONValue] {
        guard let kind = document["type"]?.string ?? document["effectType"]?.string ?? document["effectId"]?.string,
              kind != "external_plugin" else { throw DatabaseError.invalidMutation("snapshot.pluginPinRequired") }
        let registry = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("registries/dsp_parameters.json")))
        guard let definition = registry["effects"]?.array?.first(where: { $0["id"]?.string == kind }) else {
            throw DatabaseError.invalidMutation("effect.unknownType")
        }
        let definitions = Dictionary(uniqueKeysWithValues: (definition["parameters"]?.array ?? []).compactMap { parameter in
            parameter["id"]?.string.map { ($0, parameter) }
        })
        var params = try mergedParameters(document, strictContainers: ["offset_phase", "parallel_compression"].contains(kind))
        if let bands = document["bands"] { params["bands"] = bands }
        func validate(_ patch: [String: JSONValue]) throws {
            for (key, value) in patch {
                guard let parameter = definitions[key] else { throw DatabaseError.invalidMutation("effect.unknownParameter") }
                try NativeParameterSchema.validate(value, definition: parameter)
            }
        }
        try validate(params.filter { $0.key != "bands" })
        if let bands = params["bands"] {
            guard kind == "parametric_eq", let rows = bands.array else { throw DatabaseError.invalidMutation("effect.invalidBands") }
            var ids = Set<String>()
            for band in rows {
                guard let id = band["id"]?.string, !id.isEmpty, ids.insert(id).inserted,
                      let patch = band["params"]?.object, band["locked"]?.bool != nil else { throw DatabaseError.invalidMutation("effect.invalidBands") }
                try validate(patch)
            }
        }
        var locks = Set(document["paramLocks"]?.array?.compactMap(\.string) ?? [])
        if let values = document["locks"]?.object { locks.formUnion(values.filter { $0.value == .bool(true) || $0.value == .string("true") }.keys) }
        if document["locked"] == .bool(true) || document["locked"] == .string("true") { locks.formUnion(definitions.keys) }
        guard locks.allSatisfy({ definitions[$0] != nil }) else { throw DatabaseError.invalidMutation("effect.unknownParameterLock") }
        let mode = document["mode"]?.string ?? "manual", tail = document["tailPolicy"]?.string ?? "none"
        let latency = document["latencySamples"]?.integer ?? 0
        guard ["auto", "manual", "off"].contains(mode), ["none", "keep", "truncate_with_fade"].contains(tail), latency >= 0 else { throw DatabaseError.invalidMutation("effect.invalidState") }
        return ["type": .string(kind), "mode": .string(mode), "params": .object(params),
                "paramLocks": .array(locks.sorted().map(JSONValue.string)), "latencySamples": .integer(latency),
                "tailPolicy": .string(tail), "schemaVersion": .integer(1)]
    }
}

/// Validates and normalizes `external_plugin` effect documents against `contracts/domain.schema.json`
/// `#/$defs/effect` (branch 2) and `#/$defs/plugin_pin` (all 14 required keys + 3 `allOf` invariants).
enum ExternalPluginEffectState {
    private static func isHex64(_ value: String?) -> Bool {
        guard let value, value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57) || (s.value >= 97 && s.value <= 102)
        }
    }

    static func read(_ document: JSONValue) throws -> [String: JSONValue] {
        guard (document["type"]?.string ?? document["effectType"]?.string) == "external_plugin" else {
            throw DatabaseError.invalidMutation("effect.invalidExternalPluginType")
        }
        let mode = document["mode"]?.string ?? "manual"
        let rawTail = document["tailPolicy"]?.string ?? "truncate_with_fade"
        let tail = rawTail == "truncate" ? "truncate_with_fade" : rawTail
        let latency = document["latencySamples"]?.integer ?? 0
        guard ["auto", "manual", "off"].contains(mode),
              ["truncate_with_fade", "keep", "none"].contains(tail),
              latency >= 0 else {
            throw DatabaseError.invalidMutation("effect.invalidState")
        }
        guard let pin = document["pluginPin"]?.object else {
            throw DatabaseError.invalidMutation("snapshot.pluginPinRequired")
        }
        guard let installationId = pin["installationId"]?.string, !installationId.isEmpty,
              let pluginId = pin["pluginId"]?.string, !pluginId.isEmpty,
              let fingerprint = pin["fingerprint"]?.string, isHex64(fingerprint),
              let environmentHash = pin["environmentHash"]?.string, isHex64(environmentHash),
              let format = pin["format"]?.string, ["VST3", "AUv2", "AUv3"].contains(format) else {
            throw DatabaseError.invalidMutation("snapshot.pluginPinInvalid")
        }
        let profileId = pin["profileId"]?.string
        let profileHash = pin["profileHash"]?.string
        let capabilityId = pin["capabilityId"]?.string
        let stateArtifactId = pin["stateArtifactId"]?.string
        let stateHash = pin["stateHash"]?.string

        if profileId == nil {
            guard profileHash == nil && capabilityId == nil else {
                throw DatabaseError.invalidMutation("snapshot.pluginPinProfileInvariant")
            }
        } else {
            guard isHex64(profileHash) else {
                throw DatabaseError.invalidMutation("snapshot.pluginPinProfileHashInvalid")
            }
        }
        if stateArtifactId == nil {
            guard stateHash == nil else {
                throw DatabaseError.invalidMutation("snapshot.pluginPinStateInvariant")
            }
        } else {
            guard isHex64(stateHash) else {
                throw DatabaseError.invalidMutation("snapshot.pluginPinStateHashInvalid")
            }
        }
        if mode == "auto" {
            guard profileId != nil, capabilityId != nil, stateArtifactId != nil else {
                throw DatabaseError.invalidMutation("plugin.verifiedProfileRequired")
            }
        }

        let rawNativeParams = pin["nativeParams"]?.object ?? [:]
        var nativeParams: [String: JSONValue] = [:]
        for (k, v) in rawNativeParams {
            guard !k.isEmpty, k.count <= 512, let num = v.number, num.isFinite, num >= 0.0, num <= 1.0 else {
                throw DatabaseError.invalidMutation("plugin.invalidNativeParam")
            }
            nativeParams[k] = .number(num)
        }
        let requiredFlag = pin["required"]?.bool ?? false
        let lockedFlag = pin["locked"]?.bool ?? false
        let nativeParamLocks = Array(Set((pin["nativeParamLocks"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty && $0.count <= 512 })).sorted()
        let paramLocks = Array(Set((document["paramLocks"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty && $0.count <= 128 })).sorted()

        let normalizedPin: [String: JSONValue] = [
            "installationId": .string(installationId),
            "pluginId": .string(pluginId),
            "fingerprint": .string(fingerprint),
            "environmentHash": .string(environmentHash),
            "profileId": profileId.map(JSONValue.string) ?? .null,
            "profileHash": profileHash.map(JSONValue.string) ?? .null,
            "format": .string(format),
            "stateArtifactId": stateArtifactId.map(JSONValue.string) ?? .null,
            "stateHash": stateHash.map(JSONValue.string) ?? .null,
            "nativeParams": .object(nativeParams),
            "required": .bool(requiredFlag),
            "locked": .bool(lockedFlag),
            "nativeParamLocks": .array(nativeParamLocks.map(JSONValue.string)),
            "capabilityId": capabilityId.map(JSONValue.string) ?? .null,
        ]
        return [
            "type": .string("external_plugin"),
            "mode": .string(mode),
            "params": .object([:]),
            "paramLocks": .array(paramLocks.map(JSONValue.string)),
            "schemaVersion": .integer(2),
            "latencySamples": .integer(latency),
            "tailPolicy": .string(tail),
            "pluginPin": .object(normalizedPin),
        ]
    }
}

/// Preserve nested object constraints instead of weakening structured parameters to free JSON.
enum NativeParameterSchema {
    static func validate(_ value: JSONValue, definition: JSONValue) throws {
        var schema: [String: JSONValue] = [:]
        for field in ["type", "enum", "properties", "required", "additionalProperties"] { schema[field] = definition[field] }
        schema["minimum"] = definition["min"]; schema["maximum"] = definition["max"]
        try JSONSchemaValidator(root: .object(schema)).validate(value)
        if definition["reference"] == .string("region"), value.object != nil {
            guard let start = value["startFrame"]?.integer, let end = value["endFrame"]?.integer, start < end else {
                throw DatabaseError.invalidMutation("effect.invalidRegion")
            }
        }
    }
}
