import Foundation
import StudioFixtures

/// Optional global/project plugin settings context injected by callers when building a snapshotV2.
public struct SnapshotPluginContext: Sendable {
    public let pluginPolicy: String
    public let effectivePluginAutoEnabled: Bool
    public let pluginSettingsRevision: Int
    public let activeProfileIDs: [String: String]

    public init(pluginPolicy: String = "inherit", effectivePluginAutoEnabled: Bool = false, pluginSettingsRevision: Int = 0, activeProfileIDs: [String: String] = [:]) {
        self.pluginPolicy = ["inherit", "auto", "hybrid", "manual"].contains(pluginPolicy) ? pluginPolicy : "inherit"
        self.effectivePluginAutoEnabled = effectivePluginAutoEnabled
        self.pluginSettingsRevision = max(0, pluginSettingsRevision)
        self.activeProfileIDs = activeProfileIDs
    }
}

/// An immutable render input captured from one database revision, never from UI arrays.
public struct ProjectSnapshot: Sendable {
    public let projectID: String
    public let revision: Int
    public let hash: String
    public let json: String
    public let sources: [String: String]
    public let pluginSources: [String: [String: String]]
    public let modelPins: [JSONValue]

    /// V1 and V2 share the same source links. Never use the mutable project's
    /// current reference to decide which files an older version depends on.
    static func requiredAssetIDs(in recipe: [String: Any], available: Set<String>) throws -> Set<String> {
        guard let tracks = recipe["tracks"] as? [[String: Any]],
              let intent = recipe["intent"] as? [String: Any],
              let effects = recipe["effects"] as? [[String: Any]] else {
            throw DatabaseError.invalidMutation("snapshot.invalidSourceLinks")
        }
        var required = Set<String>()
        func include(_ value: Any?) throws {
            guard let id = value as? String, !id.isEmpty, available.contains(id) else {
                throw DatabaseError.invalidMutation("snapshot.sourceUnresolved")
            }
            required.insert(id)
        }
        for track in tracks { try include(track["assetId"]) }
        if let ref = intent["referenceId"], !(ref is NSNull) { try include(ref) }
        // Native parameters are open objects. Preserve even disabled bindings
        // and any opaque parameter that refers to an existing asset ID.
        func retainLinks(_ value: Any) {
            if let id = value as? String, available.contains(id) { required.insert(id) }
            else if let array = value as? [Any] { array.forEach(retainLinks) }
            else if let object = value as? [String: Any] {
                for (key, child) in object {
                    if available.contains(key) { required.insert(key) }
                    retainLinks(child)
                }
            }
        }
        for effect in effects {
            guard let params = effect["params"] as? [String: Any] else {
                throw DatabaseError.invalidMutation("snapshot.invalidSourceLinks")
            }
            if let ref = params["reference.referenceId"], !(ref is NSNull) { try include(ref) }
            retainLinks(params)
        }
        // Historical files can carry opaque decoder references. Do not prune
        // dependencies we cannot prove are unused.
        if let assets = recipe["assets"] as? [[String: Any]],
           assets.contains(where: { $0["decodeRef"] is String }) { return available }
        return required
    }

    public static func build(
        archive: ProjectArchive,
        intentJSON: String?,
        pluginContext: SnapshotPluginContext? = nil,
        verifiedModelPins: [JSONValue] = [],
        artifactsRoot: URL? = nil,
        repoRoot: URL = RegistryLoader.locateRepoRoot()
    ) throws -> ProjectSnapshot {
        func text(_ row: [String: SQLiteValue], _ key: String) throws -> String {
            guard case .text(let value) = row[key] else { throw DatabaseError.integrityCheckFailed("snapshot.\(key)") }; return value
        }
        func number(_ row: [String: SQLiteValue], _ key: String) throws -> Int {
            guard case .int(let value) = row[key] else { throw DatabaseError.integrityCheckFailed("snapshot.\(key)") }; return Int(value)
        }
        func document(_ row: [String: SQLiteValue]) throws -> [String: Any] {
            guard let value = try JSONSerialization.jsonObject(with: Data(try text(row,"document").utf8)) as? [String: Any] else { throw DatabaseError.integrityCheckFailed("snapshot.document") }; return value
        }
        guard let root = archive.tables["projects"]?.first else { throw DatabaseError.scopeMismatch }
        let pid = try text(root,"id"), revision = try number(root,"revision"), rate = try number(root,"sample_rate")
        let rootDocument = try document(root)
        let projectDocument = try JSONValue.decode(Data(try text(root,"document").utf8))
        var intent = ProjectIntent.read(document:projectDocument).foundation as! [String:Any]
        if let intentJSON {
            guard let supplied = try JSONSerialization.jsonObject(with: Data(intentJSON.utf8)) as? [String: Any] else { throw DatabaseError.invalidMutation("snapshot.intent") }
            intent.merge(supplied) { _, new in new }
        }
        var sources: [String: String] = [:]
        var assetHashByID: [String: String] = [:]
        for row in archive.tables["assets"] ?? [] {
            let id = try text(row, "id")
            guard row["project_id"] == .text(pid), assetHashByID[id] == nil else { throw DatabaseError.scopeMismatch }
            assetHashByID[id] = try text(row, "sha256")
        }
        // Merge persisted native consent grants from projects.document["consentGrants"] when verified against current track asset hashes.
        let trackAssetMap: [String: String] = Dictionary(uniqueKeysWithValues: try (archive.tables["tracks"] ?? []).map { row in
            (try text(row, "id"), try text(row, "asset_id"))
        })
        func permKey(_ entry: [String: Any]) -> String {
            let tid = entry["trackId"] as? String ?? ""
            let kind = entry["kind"] as? String ?? ""
            let region = entry["region"] as? [String: Any]
            let s = (region?["startFrame"] as? NSNumber)?.int64Value ?? -1
            let e = (region?["endFrame"] as? NSNumber)?.int64Value ?? -1
            return "\(tid)|\(kind)|\(s)|\(e)"
        }
        if let ledgerGrants = rootDocument["consentGrants"] as? [[String: Any]], !ledgerGrants.isEmpty {
            let verified = ledgerGrants.filter { entry in
                guard let tid = entry["trackId"] as? String,
                      let sha = entry["sourceHash"] as? String,
                      (entry["allowed"] as? Bool) == true,
                      let aid = trackAssetMap[tid],
                      assetHashByID[aid] == sha else { return false }
                return true
            }
            if !verified.isEmpty {
                var merged = intent["permissions"] as? [[String: Any]] ?? []
                var indexByKey: [String: Int] = [:]
                for (i, item) in merged.enumerated() { indexByKey[permKey(item)] = i }
                for grant in verified {
                    let key = permKey(grant)
                    if let existingIdx = indexByKey[key] {
                        if (merged[existingIdx]["allowed"] as? Bool) != true {
                            merged[existingIdx] = grant
                        }
                    } else {
                        indexByKey[key] = merged.count
                        merged.append(grant)
                    }
                }
                intent["permissions"] = merged
            }
        }
        var pluginCatalogFormat: [String: String] = [:]
        var pluginCatalogNativeID: [String: String] = [:]
        for row in archive.tables["plugin_catalog"] ?? [] {
            if case .text(let plid) = row["plugin_id"], case .text(let fmt) = row["format"] {
                pluginCatalogFormat[plid] = fmt
                if case .text(let nativeID) = row["native_id"] { pluginCatalogNativeID[plid] = nativeID }
            }
        }
        var pluginSources: [String: [String: String]] = [:]
        var installationRows: [String: [String: SQLiteValue]] = [:]
        var quarantinedInstallations = Set<String>()
        for row in archive.tables["plugin_installations"] ?? [] {
            if case .text(let iid) = row["installation_id"],
               case .text(let plid) = row["plugin_id"],
               case .text(let loc) = row["locator_token"] {
                installationRows[iid] = row
                if case .int(let q) = row["quarantined"], q != 0 {
                    quarantinedInstallations.insert(iid)
                }
                pluginSources[iid] = [
                    "locatorToken": loc,
                    "format": pluginCatalogFormat[plid] ?? "VST3",
                    "nativeId": pluginCatalogNativeID[plid] ?? "",
                ]
            }
        }
        var artifactRelPathByID: [String: String] = [:]
        var artifactHashByID: [String: String] = [:]
        for row in archive.tables["artifacts"] ?? [] {
            if case .text(let aid) = row["id"],
               case .text(let rel) = row["relative_path"],
               case .text(let st) = row["state"], st == "ready" {
                artifactRelPathByID[aid] = rel
                if case .text(let hash) = row["sha256"] { artifactHashByID[aid] = hash }
            }
        }
        var pinInsertOrderByEffectID: [String: Int64] = [:]
        for row in archive.tables["plugin_effect_pins"] ?? [] {
            if case .text(let eid) = row["effect_id"],
               case .text(let rawPin) = row["document"],
               let pinObj = try? JSONValue.decode(Data(rawPin.utf8)),
               let idx = pinObj["insertIndex"]?.integer {
                pinInsertOrderByEffectID[eid] = idx
            }
        }
        let orderedEffectRows = (archive.tables["effects"] ?? []).enumerated().sorted { lhs, rhs in
            let lId: String = if case .text(let s) = lhs.element["id"] { s } else { "" }
            let rId: String = if case .text(let s) = rhs.element["id"] { s } else { "" }
            let lIdx = pinInsertOrderByEffectID[lId] ?? Int64.max
            let rIdx = pinInsertOrderByEffectID[rId] ?? Int64.max
            if lIdx != rIdx { return lIdx < rIdx }
            return lhs.offset < rhs.offset
        }.map(\.element)
        var effectTargets: [String: [String]] = [:]
        var hasExternalPlugin = false
        let effects: [[String: Any]] = try orderedEffectRows.map { row in
            let id = try text(row,"id")
            let target: String
            if case .text(let track) = row["target_track_id"] { target = track } else { target = try text(row,"target_bus_id") }
            let raw = try JSONValue.decode(Data(try text(row,"document").utf8))
            let rawType = raw["type"]?.string ?? raw["effectType"]?.string ?? raw["effectId"]?.string
            var state: [String: JSONValue]
            if rawType == "external_plugin" {
                hasExternalPlugin = true
                state = try ExternalPluginEffectState.read(raw)
                if let pin = state["pluginPin"]?.object,
                   let iid = pin["installationId"]?.string {
                    let active = state["mode"]?.string != "off"
                    if active && quarantinedInstallations.contains(iid) {
                        throw DatabaseError.invalidMutation("plugin.quarantined")
                    }
                    if active {
                        guard let installation = installationRows[iid], installation["availability"] == .text("present"),
                              installation["policy"] != .text("disabled"), installation["support"] != .text("incompatible") else {
                            throw DatabaseError.invalidMutation("plugin.unavailable")
                        }
                        if case .text(let fingerprint) = installation["fingerprint"], fingerprint != pin["fingerprint"]?.string {
                            throw DatabaseError.invalidMutation("plugin.fingerprintMismatch")
                        }
                        if state["mode"]?.string == "auto", pluginContext?.effectivePluginAutoEnabled == true {
                            guard case .text(let policy) = installation["policy"], ["auto", "prefer"].contains(policy),
                                  let profileID = pin["profileId"]?.string, pluginContext?.activeProfileIDs[iid] == profileID,
                                  let profileRow = archive.tables["plugin_profiles"]?.first(where: { $0["profile_id"] == .text(profileID) }),
                                  profileRow["installation_id"] == .text(iid),
                                  profileRow["fingerprint"] == installation["fingerprint"],
                                  profileRow["environment_hash"] == pin["environmentHash"]?.string.map(SQLiteValue.text),
                                  profileRow["profile_hash"] == pin["profileHash"]?.string.map(SQLiteValue.text),
                                  case .text(let profileJSON) = profileRow["document"],
                                  var profile = try JSONValue.decode(Data(profileJSON.utf8)).object,
                                  profile["profileId"]?.string == profileID,
                                  let capability = profile["capabilities"]?.array?.first(where: { $0["capabilityId"]?.string == pin["capabilityId"]?.string && $0["state"]?.string == "verified" }),
                                  capability["baseline"]?["stateArtifactId"] == pin["stateArtifactId"],
                                  capability["baseline"]?["stateHash"] == pin["stateHash"] else {
                                throw DatabaseError.invalidMutation("plugin.autoProfileUnavailable")
                            }
                            profile.removeValue(forKey: "profileHash")
                            guard try CanonicalJSON.sha256Hex(of: JSONValue.object(profile).foundation) == pin["profileHash"]?.string else {
                                throw DatabaseError.invalidMutation("plugin.profileHashMismatch")
                            }
                            let hasSidechain = (archive.tables["routing_edges"] ?? []).contains { edge in
                                guard case .text(let raw) = edge["document"], let value = try? JSONValue.decode(Data(raw.utf8)) else { return false }
                                return (value["destId"]?.string ?? value["dst"]?.string) == target && value["type"]?.string == "sidechain" && value["enabled"] != .bool(false)
                            }
                            guard capability["contexts"]?.array?.contains(where: { context in
                                context["sampleRate"]?.integer == Int64(rate) && context["channels"]?.integer == 2 &&
                                context["mainInputChannels"]?.integer == 2 && context["outputChannels"]?.integer == 2 &&
                                context["sidechain"]?.bool == hasSidechain && context["processingMode"]?.string == "offline"
                            }) == true else { throw DatabaseError.invalidMutation("plugin.contextNotVerified") }
                        }
                    }
                    var source = pluginSources[iid] ?? [:]
                    if active, let stateArtId = pin["stateArtifactId"]?.string {
                        guard let rel = artifactRelPathByID[stateArtId], !rel.isEmpty, !rel.hasPrefix("/"),
                              !rel.split(separator: "/").contains(".."), let artifactsRoot,
                              let expected = pin["stateHash"]?.string, artifactHashByID[stateArtId] == expected else {
                            throw DatabaseError.invalidMutation("plugin.stateMissing")
                        }
                        let root = artifactsRoot.standardizedFileURL.resolvingSymlinksInPath()
                        let path = root.appendingPathComponent(rel).standardizedFileURL
                        guard path.path.hasPrefix(root.path + "/"), path.resolvingSymlinksInPath() == path,
                              (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                              try CanonicalJSON.sha256Hex(fileAt: path) == expected else {
                            throw DatabaseError.invalidMutation("plugin.stateHashMismatch")
                        }
                        source["statePath"] = path.path
                    }
                    pluginSources["effect:" + id] = source
                }
            } else {
                state = try NativeEffectState.read(raw, repoRoot: repoRoot)
            }
            effectTargets[target,default:[]].append(id)
            state["id"] = .string(id);state["targetId"] = .string(target)
            return state.mapValues(\.foundation)
        }
        let registry = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("registries/dsp_parameters.json")))
        var lanes: [[String: Any]] = []
        for effect in effects {
            let effectID = effect["id"] as! String, kind = effect["type"] as! String
            if kind == "external_plugin" { continue }
            let definitions = Dictionary(uniqueKeysWithValues: (registry["effects"]?.array?.first { $0["id"]?.string == kind }?["parameters"]?.array ?? []).compactMap { parameter in
                parameter["id"]?.string.map { ($0, parameter) }
            })
            let rows = try (archive.tables["automation"] ?? []).filter { row in
                try text(row,"effect_id") == effectID
            }.map { row in
                (try text(row,"id"),try JSONValue.decode(Data(try text(row,"document").utf8)))
            }
            lanes += try PersistedAutomation.normalize(rows,effectID:effectID,kind:kind,definitions:definitions).map { $0.document.mapValues(\.foundation) }
        }
        let knownEffects = Set(effects.compactMap { $0["id"] as? String })
        guard try (archive.tables["automation"] ?? []).allSatisfy({ knownEffects.contains(try text($0,"effect_id")) }) else { throw DatabaseError.scopeMismatch }
        let tracks: [[String: Any]] = try (archive.tables["tracks"] ?? []).map { row in
            let doc = try document(row), id = try text(row,"id")
            let roleEvidence = (doc["analysis"] as? [String: Any])?["role"] as? [String: Any] ?? [:]
            let effectIDs = effectTargets[id] ?? []
            let laneIDs = lanes.filter { effectIDs.contains($0["effectId"] as? String ?? "") }.compactMap { $0["id"] }
            return ["id":id,"assetId":try text(row,"asset_id"),"role":doc["role"] ?? "other","roleConfidence":doc["roleConfidence"] ?? roleEvidence["confidence"] ?? 0,"roleLocked":(doc["roleLocked"] as? Bool) == true || (doc["roleLocked"] as? Int) == 1,"name":doc["name"] ?? id,"offsetFrames":doc["offsetFrames"] ?? Int(((doc["offsetMs"] as? Double ?? 0) * Double(rate) / 1000).rounded()),"gainDb":doc["gainDb"] ?? 0,"pan":doc["pan"] ?? 0,"renderMute":(doc["renderMute"] as? Bool) == true || (doc["muted"] as? Bool) == true || (doc["muted"] as? Int) == 1,"groupBusId":try text(row,"bus_id"),"effectIds":effectIDs,"automationIds":laneIDs]
        }
        guard !tracks.isEmpty else { throw DatabaseError.invalidMutation("snapshot.noTracks") }
        let buses: [[String: Any]] = try (archive.tables["buses"] ?? []).map { row in
            let doc = try document(row), id = try text(row,"id")
            let parent: Any = if case .text(let value) = row["parent_id"] { value } else { NSNull() }
            return ["id":id,"projectId":pid,"type":doc["type"] ?? doc["kind"] ?? (parent is NSNull ? "master":"group"),"name":doc["name"] ?? id,"parentBusId":parent,"gainDb":doc["gainDb"] ?? 0,"pan":doc["pan"] ?? 0,"effectIds":effectTargets[id] ?? [],"sendIds":doc["sendIds"] ?? []]
        }
        let edges: [[String: Any]] = try (archive.tables["routing_edges"] ?? []).map { row in
            let doc = try document(row)
            guard let src = doc["sourceId"] ?? doc["src"], let dst = doc["destId"] ?? doc["dst"] else { throw DatabaseError.invalidMutation("snapshot.edge") }
            return ["id":try text(row,"id"),"sourceId":src,"destId":dst,"type":doc["type"] ?? "audio","gainDb":doc["gainDb"] ?? 0,"prePost":doc["prePost"] ?? "post","enabled":doc["enabled"] ?? true]
        }
        let timestamp = try text(root,"updated_at")
        let project: [String: Any] = ["id":pid,"name":try text(root,"name"),"type":try text(root,"type"),"sampleRate":rate,"revision":revision,"settingsRevision":rootDocument["settingsRevision"] ?? 0,"createdAt":rootDocument["createdAt"] ?? timestamp,"updatedAt":timestamp,"status":"ready","sourcePolicy":rootDocument["sourcePolicy"] ?? "linked","schemaVersion":1,"currentVersionId":rootDocument["currentVersionId"] ?? NSNull()]
        let modelPinFoundations = verifiedModelPins.map(\.foundation)
        var snapshot: [String: Any] = ["schemaVersion": hasExternalPlugin ? 2 : 1,"project":project,"intent":intent,"tracks":tracks,"buses":buses,"effects":effects,"edges":edges,"automation":lanes,"modelPins":modelPinFoundations]
        if hasExternalPlugin {
            let ctx = pluginContext ?? SnapshotPluginContext()
            snapshot["pluginPolicy"] = ctx.pluginPolicy
            snapshot["effectivePluginAutoEnabled"] = ctx.effectivePluginAutoEnabled
            snapshot["pluginSettingsRevision"] = ctx.pluginSettingsRevision
        }
        let required = try requiredAssetIDs(in: snapshot, available: Set(assetHashByID.keys))
        let assets: [[String: Any]] = try (archive.tables["assets"] ?? []).compactMap { row in
            guard required.contains(try text(row, "id")) else { return nil }
            let doc = try document(row), id = try text(row,"id"), token = try text(row,"locator_token"), sha = try text(row,"sha256")
            if let path = doc["path"] as? String { sources[id] = path }
            else if token.hasPrefix("/") { sources[id] = token }
            else { throw DatabaseError.invalidMutation("snapshot.sourceUnresolved") }
            // Historical desktop rows stored native paths in locator_token. Preserve them
            // privately as source mappings while the snapshot uses a bounded opaque key.
            let locator = token.hasPrefix("/") ? "legacy_" + CanonicalJSON.sha256Hex(data: Data(token.utf8)).prefix(32) : token
            return ["id":id,"projectId":pid,"locatorToken":String(locator),"sha256":sha,"originalFormat":doc["format"] ?? doc["originalFormat"] ?? "wav","rate":doc["sampleRate"] ?? doc["rate"] ?? rate,"channels":doc["channels"] ?? 2,"frames":doc["frames"] ?? 0,"availability":"available","warnings":[]]
        }
        snapshot["assets"] = assets
        let hash = try CanonicalJSON.sha256Hex(of: snapshot)
        snapshot["snapshotHash"] = hash
        let json = try CanonicalJSON.serialize(snapshot)
        let schema = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("contracts/domain.schema.json")))
        let schemaRef = hasExternalPlugin ? "#/$defs/snapshotV2" : "#/$defs/snapshotV1"
        try JSONSchemaValidator(root: schema).validate(JSONValue.decode(Data(json.utf8)), schema: .object(["$ref":.string(schemaRef)]))
        let assetIDs=Set(assets.compactMap { $0["id"] as? String })
        let trackIDs=Set(tracks.compactMap { $0["id"] as? String })
        let busIDs=Set(buses.compactMap { $0["id"] as? String })
        guard tracks.allSatisfy({ assetIDs.contains($0["assetId"] as? String ?? "") && busIDs.contains($0["groupBusId"] as? String ?? "") }),effects.allSatisfy({ trackIDs.union(busIDs).contains($0["targetId"] as? String ?? "") }) else { throw DatabaseError.scopeMismatch }
        try RoutingGraph.validate(archive:archive)
        try RoutingGraph.validateDSPBindings(archive:archive,repoRoot:repoRoot)
        return ProjectSnapshot(projectID: pid, revision: revision, hash: hash, json: json, sources: sources, pluginSources: pluginSources, modelPins: verifiedModelPins)
    }
}
