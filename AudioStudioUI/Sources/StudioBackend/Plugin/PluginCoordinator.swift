import Foundation
import StudioFixtures

/// Coordinates third-party VST3/AUv2 plugins across `DatabaseStore` V2 tables/triggers,
/// `AudioEngine.plugin_probe`, `PluginvalAdapter`, and `PluginWorker` (all 36 `plugin.*` IPC commands).
public actor PluginCoordinator {
    let db: DatabaseStore
    private let bridge: AudioEngineBridge
    private let pluginval: PluginvalAdapter
    private let repoRoot: URL
    private var batchTask: Task<Void, Never>?
    private var batchTaskToken: UUID?
    private var batchStopWaiter: Task<Void, Never>?
    private var activeScanBatchId: String?
    private var activeScanJobId: String?
    private var onScansBecameIdle: (@Sendable () async -> Void)?
    var editorSessions: [String: NativePluginEditorSession] = [:]
    var editorOperations: Set<String> = []
    var editorGeneration = UUID()
    var openingNativeEditor: (projectID: String, effectID: String, generation: UUID, worker: WorkerSupervisor)?

    public func setOnScansBecameIdle(_ handler: (@Sendable () async -> Void)?) {
        self.onScansBecameIdle = handler
    }

    public init(
        db: DatabaseStore,
        bridge: AudioEngineBridge,
        pluginval: PluginvalAdapter = PluginvalAdapter(),
        repoRoot: URL = RegistryLoader.locateRepoRoot()
    ) {
        self.db = db
        self.bridge = bridge.independentWorkerSession()
        self.pluginval = pluginval
        self.repoRoot = repoRoot
    }

    private nonisolated func encodeJSON(_ dict: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: dict)
    }

    private nonisolated func decodeJSON(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkerSupervisorError.invalidFrame
        }
        return obj
    }

    private nonisolated func jsonString(_ obj: Any) -> String {
        if let canonical = try? CanonicalJSON.serialize(obj) {
            return canonical
        }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    public nonisolated func locatePluginWorkerBinary() -> URL? {
        RuntimeLocator.pluginWorker(repoRoot: repoRoot)
    }

    public func registerHandlers(on router: IPCCommandRouter) async {
        await router.setNativeEditorCoordinator(self)
        // 1. plugin.settingsGet
        await router.registerHandler(for: "plugin.settingsGet") { [self] req in
            let current = try await self.db.pluginSettings()
            return .success(requestId: req.requestId, result: ["settingsJson": try CanonicalJSON.serialize(current.document.foundation), "revision": String(current.revision)])
        }

        for command in ["plugin.setDiscoveryConsent", "plugin.setAutoEnabled", "plugin.addRoot", "plugin.removeRoot"] {
            await router.registerHandler(for: command) { [self] request in
                var path: String?
                if command == "plugin.addRoot" {
                    guard let token = request.payload["locatorToken"], let url = await router.securityStore.resolveURL(token: token),
                          (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                          FileManager.default.isReadableFile(atPath: url.path) else { throw DatabaseError.invalidMutation("plugin.rootPermissionRequired") }
                    path = url.standardizedFileURL.resolvingSymlinksInPath().path
                }
                return try await self.db.updatePluginSettings(request, resolvedRoot: path)
            }
        }

        // 6. plugin.discover (enforces discoveryConsent per IMPLEMENTATION_CONTRACT.md §1)
        await router.registerHandler(for: "plugin.discover") { [self] req in
            let sRows = try await self.db.query("SELECT json_extract(document, '$.discoveryConsent') FROM plugin_settings WHERE key = 'global'")
            let consented: Bool = {
                guard let v = sRows.first?.first else { return false }
                if case .int(let i) = v { return i == 1 }
                if case .text(let s) = v { return s == "true" || s == "1" }
                return false
            }()
            guard consented else {
                return .failure(requestId: req.requestId, code: "CONSENT_REQUIRED", messageKey: "plugin.discover.consentRequired")
            }
            let settings = try await self.db.pluginSettings()
            let locators = try await self.db.pluginRootLocators()
            var customRoots: [String] = []
            do {
                let value = settings.document
                for token in value["customRootTokens"]?.array?.compactMap(\.string) ?? [] {
                    if token.hasPrefix("/") { customRoots.append(token) }
                    else if let path = locators[token]?.string { customRoots.append(path) }
                    else if let url = await router.securityStore.resolveURL(token: token) { customRoots.append(url.path) }
                    else { return .failure(requestId: req.requestId, code: "ROOT_UNAVAILABLE", messageKey: "plugin.rootUnavailable") }
                }
            }
            let reqData = try self.encodeJSON(["op": "plugin.discover", "customRoots": customRoots])
            let respData = try await self.bridge.callWorkerData(jsonData: reqData, timeoutSeconds: 30.0)
            let resp = try self.decodeJSON(respData)
            guard (resp["ok"] as? Bool) == true, let items = resp["plugins"] as? [[String: Any]] else {
                return .failure(requestId: req.requestId, code: "DISCOVER_FAILED", messageKey: "plugin.discover.failed")
            }
            var stmts: [(String, [SQLiteValue])] = []
            for item in items {
                guard let pid = item["pluginId"] as? String,
                      let ik = item["identityKey"] as? String,
                      let fmt = item["format"] as? String,
                      let nid = item["nativeId"] as? String,
                      let loc = item["locatorToken"] as? String else { continue }
                let catDoc = self.jsonString(item)
                stmts.append((
                    "INSERT OR IGNORE INTO plugin_catalog(plugin_id, identity_key, format, native_id, document) VALUES (?, ?, ?, ?, ?)",
                    [.text(pid), .text(ik), .text(fmt), .text(nid), .text(catDoc)]
                ))
                let instId = "inst-\(pid)"
                let fp: String
                if let discoveredFP = item["fingerprint"] as? String, discoveredFP.count == 64 {
                    fp = discoveredFP
                } else if let computedFP = try? PluginBundleFingerprint.hash(URL(fileURLWithPath: loc)), computedFP.count == 64 {
                    fp = computedFP
                } else {
                    continue
                }
                let avail = (item["availability"] as? String) ?? "present"
                stmts.append((
                    "INSERT OR IGNORE INTO plugin_installations(installation_id, plugin_id, locator_token, fingerprint, availability, support, policy, scan_state, quarantined, revision, document) VALUES (?, ?, ?, ?, ?, 'unverified', 'manual_only', 'unscanned', 0, 0, ?)",
                    [.text(instId), .text(pid), .text(loc), .text(fp), .text(avail), .text(catDoc)]
                ))
            }
            let statements = stmts, discovered = String(items.count)
            return try await self.db.requestTransaction(req) { store in
                for (sql, parameters) in statements { try store.execute(sql, params: parameters) }
                return ["discovered": discovered]
            }
        }

        // 7. plugin.list & 8. plugin.picker
        await router.registerHandler(for: "plugin.list") { [self] req in
            let queryText = (req.jsonPayload?["query"]?.string ?? req.payload["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let filter = (req.jsonPayload?["filter"]?.string ?? req.payload["filter"] ?? "all").lowercased()
            let cursor = req.jsonPayload?["cursor"]?.string ?? (req.jsonPayload == nil ? req.payload["cursor"] : nil)
            let limit = max(1, min(200, Int(req.jsonPayload?["limit"]?.integer ?? 200)))
            let rows = try await self.db.query("""
                SELECT c.plugin_id, c.format, c.native_id, i.installation_id, i.availability, i.support, i.policy,
                       CASE aj.state
                           WHEN 'running' THEN 'scanning'
                           WHEN 'queued' THEN 'queued'
                           WHEN 'paused' THEN 'paused'
                           WHEN 'pause_requested' THEN 'paused'
                           ELSE i.scan_state
                       END AS effective_scan_state,
                       i.quarantined, i.revision
                FROM plugin_catalog c
                JOIN plugin_installations i ON c.plugin_id = i.plugin_id
                LEFT JOIN (
                    SELECT installation_id, state
                    FROM plugin_scan_jobs
                    WHERE rowid IN (
                        SELECT MAX(rowid)
                        FROM plugin_scan_jobs
                        WHERE state IN ('queued','running','pause_requested','paused','cancel_requested')
                        GROUP BY installation_id
                    )
                ) aj ON aj.installation_id = i.installation_id
                ORDER BY c.plugin_id
            """)
            var mapped: [[String: String]] = rows.compactMap { r in
                guard r.count == 10,
                      case .text(let pid) = r[0],
                      case .text(let fmt) = r[1],
                      case .text(let nid) = r[2],
                      case .text(let iid) = r[3],
                      case .text(let avail) = r[4],
                      case .text(let sup) = r[5],
                      case .text(let pol) = r[6],
                      case .text(let scan) = r[7],
                      case .int(let quar) = r[8],
                      case .int(let rev) = r[9] else { return nil }
                if !queryText.isEmpty && !"\(pid) \(fmt) \(nid) \(iid)".lowercased().contains(queryText) { return nil }
                switch filter {
                case "ready": guard sup == "auto" && avail == "present" && quar == 0 else { return nil }
                case "unscanned": guard scan == "unscanned" else { return nil }
                case "limited": guard ["partial", "manual"].contains(sup) && avail == "present" && quar == 0 else { return nil }
                case "errors": guard quar == 1 || avail != "present" || sup == "incompatible" || scan == "failed" else { return nil }
                case "stale": guard scan == "stale" else { return nil }
                default: break
                }
                if let cursor, !cursor.isEmpty, pid <= cursor { return nil }
                return [
                    "pluginId": pid, "format": fmt, "nativeId": nid, "installationId": iid,
                    "availability": avail, "support": sup, "policy": pol, "scanState": scan,
                    "quarantined": quar == 1 ? "true" : "false",
                    "revision": "\(rev)",
                ]
            }
            let nextCursor = mapped.count > limit ? mapped[limit - 1]["pluginId"] : nil
            if mapped.count > limit { mapped = Array(mapped.prefix(limit)) }
            var result: [String: String] = ["count": String(mapped.count), "pluginsJson": self.jsonString(mapped)]
            if let nextCursor { result["nextCursor"] = nextCursor }
            return .success(requestId: req.requestId, result: result)
        }

        await router.registerHandler(for: "plugin.picker") { [self] req in
            let mode = req.jsonPayload?["mode"]?.string ?? req.payload["mode"] ?? "manual"
            let effectType = req.jsonPayload?["effectType"]?.string
            let rows = try await self.db.query("""
                SELECT i.installation_id, i.plugin_id, c.format, c.native_id, i.support, i.policy, ap.profile_id, p.document
                FROM plugin_installations i
                JOIN plugin_catalog c ON c.plugin_id = i.plugin_id
                LEFT JOIN plugin_active_profiles ap ON ap.installation_id = i.installation_id
                LEFT JOIN plugin_profiles p ON p.profile_id = ap.profile_id
                WHERE i.availability = 'present' AND i.quarantined = 0 AND i.policy <> 'disabled' AND i.support <> 'incompatible'
                ORDER BY i.plugin_id
            """)
            let items: [[String: String]] = rows.compactMap { r in
                guard r.count == 8,
                      case .text(let iid) = r[0], case .text(let pid) = r[1],
                      case .text(let fmt) = r[2], case .text(let nid) = r[3],
                      case .text(let sup) = r[4], case .text(let pol) = r[5] else { return nil }
                if mode == "auto" {
                    guard sup == "auto", ["auto", "prefer"].contains(pol),
                          case .text(let profId) = r[6], !profId.isEmpty,
                          case .text(let profRaw) = r[7],
                          let profDoc = try? JSONValue.decode(Data(profRaw.utf8)),
                          let caps = profDoc["capabilities"]?.array else { return nil }
                    let hasCap = caps.contains { cap in
                        cap["state"]?.string == "verified" && (effectType == nil || cap["effectType"]?.string == effectType)
                    }
                    guard hasCap else { return nil }
                }
                return ["installationId": iid, "pluginId": pid, "format": fmt, "nativeId": nid, "support": sup, "policy": pol]
            }
            return .success(requestId: req.requestId, result: ["count": String(items.count), "itemsJson": self.jsonString(items)])
        }

        // 9. plugin.detail
        await router.registerHandler(for: "plugin.detail") { [self] req in
            guard let iid = req.payload["installationId"] else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.detail.missingId")
            }
            let rows = try await self.db.query(
                "SELECT plugin_id, locator_token, availability, support, policy, scan_state, document FROM plugin_installations WHERE installation_id = ?",
                params: [.text(iid)]
            )
            guard let r = rows.first, r.count == 7,
                  case .text(let pid) = r[0], case .text(let loc) = r[1],
                  case .text(let avail) = r[2], case .text(let sup) = r[3],
                  case .text(let pol) = r[4], case .text(let scan) = r[5],
                  case .text(let doc) = r[6] else {
                return .failure(requestId: req.requestId, code: "NOT_FOUND", messageKey: "plugin.notFound")
            }
            let profRows = (try? await self.db.query(
                "SELECT document FROM plugin_profiles WHERE installation_id = ? ORDER BY rowid DESC LIMIT 1",
                params: [.text(iid)]
            )) ?? []
            var capsSummary = ""
            if case .text(let profDoc) = profRows.first?.first,
               let pObj = try? JSONValue.decode(Data(profDoc.utf8)),
               let caps = pObj["capabilities"]?.array {
                let names = caps.compactMap { $0["capabilityId"]?.string ?? $0["effectType"]?.string ?? $0["kind"]?.string }
                capsSummary = names.joined(separator: ", ")
            }
            return .success(requestId: req.requestId, result: [
                "installationId": iid, "pluginId": pid, "locatorToken": loc,
                "availability": avail, "support": sup, "policy": pol, "scanState": scan,
                "document": doc, "verifiedCapabilities": capsSummary,
            ])
        }

        // 10. plugin.scan
        await router.registerHandler(for: "plugin.scan") { [self] req in
            let resolvedPath: String
            let fmt: String
            let installationId = req.jsonPayload?["installationId"]?.string ?? req.payload["installationId"]
            if let iid = installationId, !iid.isEmpty {
                let rows = try await self.db.query(
                    "SELECT i.locator_token, c.format, i.revision FROM plugin_installations i JOIN plugin_catalog c ON c.plugin_id = i.plugin_id WHERE i.installation_id = ?",
                    params: [.text(iid)]
                )
                guard let row = rows.first, row.count == 3,
                      case .text(let loc) = row[0], case .text(let f) = row[1], case .int(let rev) = row[2] else {
                    return .failure(requestId: req.requestId, code: "NOT_FOUND", messageKey: "plugin.notFound")
                }
                if let expected = req.jsonPayload?["expectedRevision"]?.integer, expected != rev {
                    throw DatabaseError.casConflict(entity: "plugin:\(iid)", expected: Int(expected))
                }
                resolvedPath = loc
                fmt = f
            } else if let path = req.payload["path"], !path.isEmpty {
                resolvedPath = path
                fmt = req.payload["format"] ?? (path.hasSuffix(".component") ? "AUv2" : "VST3")
            } else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.scan.missingArgs")
            }
            let scanOut = try await self.executeScan(installationId: installationId, path: resolvedPath, format: fmt, batchId: nil, jobId: nil)
            return .success(requestId: req.requestId, result: scanOut)
        }

        // 11. plugin.setPolicy & 12. plugin.setProjectPolicy
        await router.registerHandler(for: "plugin.setPolicy") { [self] req in
            guard let iid = req.jsonPayload?["installationId"]?.string ?? req.payload["installationId"],
                  let policy = req.jsonPayload?["policy"]?.string ?? req.payload["policy"] else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.setPolicy.missingArgs")
            }
            guard ["auto", "prefer", "manual_only", "disabled"].contains(policy) else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.setPolicy.invalidPolicy")
            }
            let expRev = req.jsonPayload?["expectedRevision"]?.integer
            return try await self.db.requestTransaction(req) { store in
                let rows = try store.query(
                    "SELECT revision, availability, quarantined, support FROM plugin_installations WHERE installation_id = ?",
                    params: [.text(iid)]
                )
                guard let row = rows.first, row.count == 4,
                      case .int(let curRev) = row[0],
                      case .text(let avail) = row[1],
                      case .int(let quar) = row[2],
                      case .text(let sup) = row[3] else { throw DatabaseError.scopeMismatch }
                if let expRev, curRev != expRev {
                    throw DatabaseError.casConflict(entity: "plugin:\(iid)", expected: Int(expRev))
                }
                if policy != "disabled" {
                    guard avail == "present", quar == 0, sup != "incompatible" else {
                        throw DatabaseError.invalidMutation("plugin.unavailable")
                    }
                    if ["auto", "prefer"].contains(policy) {
                        let activeProf = try store.query("SELECT 1 FROM plugin_active_profiles WHERE installation_id = ? LIMIT 1", params: [.text(iid)])
                        guard sup == "auto", !activeProf.isEmpty else {
                            throw DatabaseError.invalidMutation("plugin.autoProfileUnavailable")
                        }
                    }
                }
                try store.execute(
                    "UPDATE plugin_installations SET policy = ?, revision = revision + 1 WHERE installation_id = ? AND revision = ?",
                    params: [.text(policy), .text(iid), .int(curRev)]
                )
                return ["installationId": iid, "policy": policy, "revision": "\(curRev + 1)"]
            }
        }

        await router.registerHandler(for: "plugin.setProjectPolicy") { [self] req in
            guard let pid = req.projectId,
                  let policy = req.jsonPayload?["policy"]?.string ?? req.payload["policy"] else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.setProjectPolicy.missingArgs")
            }
            guard ["inherit", "auto", "hybrid", "manual"].contains(policy) else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.setProjectPolicy.invalidPolicy")
            }
            if req.jsonPayload != nil, req.expectedRevision == nil {
                throw DatabaseError.invalidMutation("plugin.setProjectPolicy.revisionRequired")
            }
            if let expectedRev = req.expectedRevision {
                return try await self.db.requestTransaction(req) { store in
                    let next = try store.mutateProject(
                        projectID: pid,
                        expectedRevision: expectedRev,
                        statements: [
                            ("INSERT OR REPLACE INTO plugin_project_extensions(project_id, policy, document) VALUES (?, ?, '{}')", [.text(pid), .text(policy)]),
                        ]
                    )
                    return ["projectId": pid, "policy": policy, "revision": "\(next)"]
                }
            }
            let exists = try await self.db.query("SELECT 1 FROM projects WHERE id = ?", params: [.text(pid)])
            guard !exists.isEmpty else { throw DatabaseError.scopeMismatch }
            try await self.db.execute(
                "INSERT OR REPLACE INTO plugin_project_extensions(project_id, policy, document) VALUES (?, ?, '{}')",
                params: [.text(pid), .text(policy)]
            )
            return .success(requestId: req.requestId, result: ["projectId": pid, "policy": policy])
        }

        // 13. plugin.forgetProfile
        await router.registerHandler(for: "plugin.forgetProfile") { [self] req in
            guard let iid = req.jsonPayload?["installationId"]?.string ?? req.payload["installationId"] else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.forgetProfile.missingId")
            }
            if let token = req.payload["confirmationToken"] {
                let allowed = await router.securityStore.isConfirmationAllowed(token: token, action: "plugin.forgetProfile", entityID: iid, contentHash: iid)
                guard allowed else { throw DatabaseError.invalidMutation("confirmation.required") }
            } else {
                throw DatabaseError.invalidMutation("confirmation.required")
            }
            let expRev = req.jsonPayload?["expectedRevision"]?.integer
            return try await self.db.requestTransaction(req) { store in
                let rows = try store.query("SELECT revision FROM plugin_installations WHERE installation_id = ?", params: [.text(iid)])
                guard case .int(let curRev) = rows.first?.first else { throw DatabaseError.scopeMismatch }
                if let expRev, curRev != expRev {
                    throw DatabaseError.casConflict(entity: "plugin:\(iid)", expected: Int(expRev))
                }
                try store.execute("DELETE FROM plugin_active_profiles WHERE installation_id = ?", params: [.text(iid)])
                try store.execute(
                    "UPDATE plugin_installations SET scan_state = 'unscanned', support = 'unverified', revision = revision + 1 WHERE installation_id = ? AND revision = ?",
                    params: [.text(iid), .int(curRev)]
                )
                return ["installationId": iid, "forgotten": "true", "revision": "\(curRev + 1)"]
            }
        }

        // 14. plugin.relink
        await router.registerHandler(for: "plugin.relink") { [self] req in
            guard let effectId = req.jsonPayload?["effectId"]?.string ?? req.payload["effectId"],
                  let iid = req.jsonPayload?["installationId"]?.string ?? req.payload["installationId"],
                  let pid = req.projectId, let rev = req.expectedRevision else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.relink.missingArgs")
            }
            let instRows = try await self.db.query(
                "SELECT i.plugin_id, i.locator_token, i.fingerprint, c.format, i.quarantined, i.availability FROM plugin_installations i JOIN plugin_catalog c ON c.plugin_id = i.plugin_id WHERE i.installation_id = ?",
                params: [.text(iid)]
            )
            guard let irow = instRows.first, irow.count == 6,
                  case .text(let pluginId) = irow[0],
                  case .text(let loc) = irow[1],
                  case .text(let fmt) = irow[3],
                  case .int(let quar) = irow[4],
                  case .text(let avail) = irow[5] else { throw DatabaseError.scopeMismatch }
            guard quar == 0 else { throw DatabaseError.invalidMutation("plugin.quarantined") }
            guard avail == "present" else { throw DatabaseError.invalidMutation("plugin.unavailable") }
            let fp: String = {
                if case .text(let f) = irow[2], f.count == 64 { return f }
                return CanonicalJSON.sha256Hex(data: Data("\(pluginId)|\(loc)".utf8))
            }()
            return try await self.db.requestTransaction(req) { store in
                let next = try store.mutateProject(
                    projectID: pid,
                    expectedRevision: rev,
                    checks: [("SELECT 1 FROM effects WHERE id = ? AND project_id = ? AND json_extract(document,'$.type') = 'external_plugin'", [.text(effectId), .text(pid)])],
                    statements: [
                        ("UPDATE plugin_effect_pins SET installation_id = ?, profile_id = NULL, state_artifact_id = NULL, document = json_set(document, '$.installationId', ?, '$.pluginId', ?, '$.fingerprint', ?, '$.format', ?, '$.profileId', json('null'), '$.profileHash', json('null'), '$.capabilityId', json('null'), '$.stateArtifactId', json('null'), '$.stateHash', json('null'), '$.nativeParams', json('{}'), '$.nativeParamLocks', json('[]')) WHERE effect_id = ?", [
                            .text(iid), .text(iid), .text(pluginId), .text(fp), .text(fmt), .text(effectId),
                        ]),
                        ("UPDATE effects SET document = json_set(document, '$.mode', CASE WHEN json_extract(document,'$.mode')='auto' THEN 'manual' ELSE json_extract(document,'$.mode') END, '$.pluginPin.installationId', ?, '$.pluginPin.pluginId', ?, '$.pluginPin.fingerprint', ?, '$.pluginPin.format', ?, '$.pluginPin.profileId', json('null'), '$.pluginPin.profileHash', json('null'), '$.pluginPin.capabilityId', json('null'), '$.pluginPin.stateArtifactId', json('null'), '$.pluginPin.stateHash', json('null'), '$.pluginPin.nativeParams', json('{}'), '$.pluginPin.nativeParamLocks', json('[]')) WHERE id = ? AND project_id = ?", [
                            .text(iid), .text(pluginId), .text(fp), .text(fmt), .text(effectId), .text(pid),
                        ]),
                    ]
                )
                return ["effectId": effectId, "installationId": iid, "revision": "\(next)"]
            }
        }

        // 15. Batch & Job lifecycle (persisted to plugin_scan_batches & plugin_scan_jobs + async runner)
        await router.registerHandler(for: "plugin.batchStart") { [self] req in
            let batchId = "batch-\(UUID().uuidString.prefix(8))"
            let scope = req.jsonPayload?["scope"]?.string ?? req.payload["scope"] ?? "unscanned"
            let validScope = ["selected", "unscanned", "stale", "all"].contains(scope) ? scope : "unscanned"
            let selectedIds = (req.jsonPayload?["installationIds"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty }
            if validScope == "selected" && selectedIds.isEmpty {
                throw DatabaseError.invalidMutation("plugin.batchStart.selectedIdsRequired")
            }
            if validScope != "selected" && !selectedIds.isEmpty {
                throw DatabaseError.invalidMutation("plugin.batchStart.installationIdsMustBeEmpty")
            }
            let expectedInvRev = req.jsonPayload?["inventoryRevision"]?.integer
            let doc = self.jsonString(["scope": validScope, "startedAt": ISO8601DateFormatter().string(from: Date())])
            let zeroFP = String(repeating: "0", count: 64)
            let response = try await self.db.requestTransaction(req) { store in
                if let expectedInvRev {
                    let revRow = try store.query("SELECT COALESCE(SUM(revision), 0) FROM plugin_installations")
                    let actualInvRev: Int64 = if case .int(let s) = revRow.first?.first { s } else { 0 }
                    if expectedInvRev != actualInvRev {
                        throw DatabaseError.casConflict(entity: "plugin_inventory", expected: Int(expectedInvRev))
                    }
                }
                let targets: [[SQLiteValue]]
                if validScope == "selected" {
                    let placeholders = selectedIds.map { _ in "?" }.joined(separator: ",")
                    targets = try store.query(
                        "SELECT installation_id, COALESCE(fingerprint, ?) FROM plugin_installations WHERE availability = 'present' AND installation_id IN (\(placeholders)) ORDER BY rowid ASC",
                        params: [.text(zeroFP)] + selectedIds.map(SQLiteValue.text))
                } else {
                    let filterSQL: String = switch validScope {
                    case "unscanned": "WHERE scan_state = 'unscanned' AND availability = 'present'"
                    case "stale": "WHERE scan_state = 'stale' AND availability = 'present'"
                    default: "WHERE availability = 'present'"
                    }
                    targets = try store.query("SELECT installation_id, COALESCE(fingerprint, ?) FROM plugin_installations \(filterSQL) ORDER BY rowid ASC", params: [.text(zeroFP)])
                }
                let targetPairs: [(String, String)] = targets.compactMap { row in
                    guard row.count == 2, case .text(let iid) = row[0], case .text(let fp) = row[1] else { return nil }
                    return (iid, fp.count == 64 ? fp : zeroFP)
                }
                let started = try store.pluginBatchStartAtomic(batchId: batchId, scope: validScope, document: doc, targets: targetPairs, completeIfEmpty: true)
                return ["batchId": batchId, "scope": validScope, "state": started.state, "queuedJobs": String(started.queuedCount)]
            }
            if response.result?["state"] == "running", let batchID = response.result?["batchId"] { await self.startBatchScanRunnerIfNeeded(batchId: batchID) }
            return response
        }

        for (cmd, newState) in [
            ("plugin.batchPause", "paused"),
            ("plugin.batchResume", "running"),
            ("plugin.batchCancel", "cancelled"),
        ] {
            await router.registerHandler(for: cmd) { [self] req in
                var resolvedBid = req.jsonPayload?["batchId"]?.string ?? req.payload["batchId"]
                if resolvedBid == nil || resolvedBid?.isEmpty == true {
                    let filter = newState == "running" ? "state = 'paused'" : "state IN ('queued','running','paused')"
                    let rows = try await self.db.query("SELECT batch_id FROM plugin_scan_batches WHERE \(filter) ORDER BY rowid DESC LIMIT 1")
                    if case .text(let found) = rows.first?.first { resolvedBid = found }
                }
                guard let bid = resolvedBid, !bid.isEmpty else {
                    return .success(requestId: req.requestId, result: ["state": newState])
                }
                let expRev = req.jsonPayload?["expectedRevision"]?.integer
                // Commit atomic CAS transition + dedup inside one requestTransaction BEFORE interrupting the runner.
                let response = try await self.db.requestTransaction(req) { store in
                    let nextRev = try store.pluginBatchTransitionAtomic(
                        batchId: bid,
                        newState: newState,
                        expectedRevision: expRev
                    )
                    return ["batchId": bid, "state": newState, "revision": "\(nextRev)"]
                }
                if newState == "cancelled" || newState == "paused" {
                    await self.stopBatchScanRunnerAndWait(ifRunningBatch: bid)
                }
                if newState == "running" {
                    await self.startBatchScanRunnerIfNeeded(batchId: bid)
                } else {
                    let otherRunning = try await self.db.query("SELECT batch_id FROM plugin_scan_batches WHERE state = 'running' ORDER BY rowid ASC LIMIT 1")
                    if case .text(let otherBid) = otherRunning.first?.first {
                        await self.startBatchScanRunnerIfNeeded(batchId: otherBid)
                    } else {
                        await self.notifyScansBecameIdleIfConfigured()
                    }
                }
                return response
            }
        }

        await router.registerHandler(for: "plugin.batchGet") { [self] req in
            let requestedBid = req.jsonPayload?["batchId"]?.string ?? req.payload["batchId"]
            let rows: [[SQLiteValue]]
            if let requestedBid, !requestedBid.isEmpty {
                rows = try await self.db.query("SELECT batch_id, scope, state, revision FROM plugin_scan_batches WHERE batch_id = ? LIMIT 1", params: [.text(requestedBid)])
            } else {
                rows = try await self.db.query("SELECT batch_id, scope, state, revision FROM plugin_scan_batches ORDER BY rowid DESC LIMIT 1")
            }
            if let r = rows.first, r.count == 4, case .text(let bid) = r[0], case .text(let sc) = r[1], case .text(let st) = r[2], case .int(let rev) = r[3] {
                let statsRows = try await self.db.query("""
                    SELECT COUNT(*),
                           SUM(CASE WHEN state IN ('succeeded','failed','cancelled','skipped') THEN 1 ELSE 0 END)
                    FROM plugin_scan_jobs WHERE batch_id = ?
                """, params: [.text(bid)])
                var total = 0
                var done = 0
                if let sr = statsRows.first, sr.count == 2 {
                    if case .int(let t) = sr[0] { total = Int(t) }
                    if case .int(let d) = sr[1] { done = Int(d) }
                }
                let curRows = try await self.db.query("""
                    SELECT c.native_id
                    FROM plugin_scan_jobs j
                    JOIN plugin_installations i ON i.installation_id = j.installation_id
                    JOIN plugin_catalog c ON c.plugin_id = i.plugin_id
                    WHERE j.batch_id = ? AND j.state IN ('running','queued','paused')
                    ORDER BY CASE WHEN j.state = 'running' THEN 0 ELSE 1 END, j.queue_order ASC
                    LIMIT 1
                """, params: [.text(bid)])
                var currentName = ""
                if case .text(let nid) = curRows.first?.first {
                    let base = URL(fileURLWithPath: nid).deletingPathExtension().lastPathComponent
                    currentName = base.isEmpty ? nid : base
                }
                return .success(requestId: req.requestId, result: [
                    "batchId": bid,
                    "scope": sc,
                    "state": st,
                    "revision": "\(rev)",
                    "doneJobs": "\(done)",
                    "totalJobs": "\(total)",
                    "currentName": currentName,
                ])
            }
            return .success(requestId: req.requestId, result: ["state": "idle"])
        }

        await router.registerHandler(for: "plugin.jobs") { [self] req in
            let limit = max(1, min(200, Int(req.jsonPayload?["limit"]?.integer ?? 100)))
            let cursor = req.jsonPayload?["cursor"]?.string ?? (req.jsonPayload == nil ? req.payload["cursor"] : nil)
            let rows: [[SQLiteValue]]
            if let cursor, !cursor.isEmpty {
                let parts = cursor.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3, parts[0] == "v1", let ord = Int64(parts[1]),
                      let bytes = Data(base64Encoded: String(parts[2])), let id = String(data: bytes, encoding: .utf8), !id.isEmpty, id.utf8.count <= 128 else {
                    throw DatabaseError.invalidMutation("plugin.jobs.invalidCursor")
                }
                rows = try await self.db.query(
                    "SELECT job_id, installation_id, state, queue_order, revision FROM plugin_scan_jobs WHERE queue_order > ? OR (queue_order = ? AND job_id > ?) ORDER BY queue_order ASC,job_id ASC LIMIT ?",
                    params: [.int(ord), .int(ord), .text(id), .int(Int64(limit))]
                )
            } else {
                rows = try await self.db.query(
                    "SELECT job_id, installation_id, state, queue_order, revision FROM plugin_scan_jobs ORDER BY queue_order ASC,job_id ASC LIMIT ?",
                    params: [.int(Int64(limit))]
                )
            }
            let items: [[String: String]] = rows.compactMap { r in
                guard r.count == 5, case .text(let jid) = r[0], case .text(let iid) = r[1], case .text(let st) = r[2], case .int(let ord) = r[3], case .int(let rev) = r[4] else { return nil }
                return ["jobId": jid, "installationId": iid, "state": st, "queueOrder": "\(ord)", "revision": "\(rev)"]
            }
            var result: [String: String] = ["count": "\(items.count)", "jobsJson": self.jsonString(items)]
            if let last = items.last, let lastOrd = last["queueOrder"], let id = last["jobId"], items.count == limit {
                result["nextCursor"] = "v1:\(lastOrd):\(Data(id.utf8).base64EncodedString())"
            }
            return .success(requestId: req.requestId, result: result)
        }

        for (cmd, st) in [("plugin.jobPause", "paused"), ("plugin.jobResume", "queued"), ("plugin.jobCancel", "cancelled")] {
            await router.registerHandler(for: cmd) { [self] req in
                guard let jid = req.jsonPayload?["jobId"]?.string ?? req.payload["jobId"], !jid.isEmpty else {
                    throw DatabaseError.invalidMutation("plugin.job.missingId")
                }
                let expRev = req.jsonPayload?["expectedRevision"]?.integer
                let response = try await self.db.requestTransaction(req) { store in
                    let transition = try store.pluginJobTransitionAtomic(
                        jobId: jid,
                        newState: st,
                        expectedRevision: expRev
                    )
                    return ["jobId": jid, "state": st, "revision": "\(transition.nextRevision)"]
                }
                let wasRunningThisJob = (st != "queued") ? await self.stopBatchScanRunnerIfRunning(jobId: jid) : false
                if st == "queued" || wasRunningThisJob {
                    let otherRunning = try await self.db.query("SELECT batch_id FROM plugin_scan_batches WHERE state = 'running' ORDER BY rowid ASC LIMIT 1")
                    if case .text(let runBid) = otherRunning.first?.first {
                        await self.startBatchScanRunnerIfNeeded(batchId: runBid)
                    } else {
                        await self.notifyScansBecameIdleIfConfigured()
                    }
                } else {
                    let stillActive = try await self.db.query("SELECT 1 FROM plugin_scan_jobs WHERE state IN ('queued','running','pause_requested','cancel_requested') LIMIT 1")
                    if stillActive.isEmpty {
                        await self.notifyScansBecameIdleIfConfigured()
                    }
                }
                return response
            }
        }

        // 16. Logs & Diagnostics
        await router.registerHandler(for: "plugin.log") { [self] req in
            guard let installation = req.payload["installationId"] else { throw DatabaseError.invalidMutation("plugin.installationRequired") }
            let diagnostic: String
            if let value = req.jsonPayload?["diagnosticId"]?.string { diagnostic = value }
            else {
                let rows = try await db.query("SELECT evidence_id FROM plugin_evidence WHERE installation_id=? AND log_artifact_id IS NOT NULL ORDER BY rowid DESC LIMIT 1", params: [.text(installation)])
                guard case .text(let id) = rows.first?.first else { throw DatabaseError.invalidMutation("plugin.logNotAvailable") }
                diagnostic = id
            }
            let log = try await verifiedLog(diagnostic: diagnostic, installation: installation)
            return .success(requestId: req.requestId, result: ["diagnosticId": diagnostic, "artifactId": log.artifactID,
                "summary": log.text.isEmpty ? "Nhật ký trống." : String(log.text.prefix(4096)), "truncated": String(log.text.count > 4096)])
        }

        await router.registerHandler(for: "plugin.exportLog") { [self] request in
            try await exportLog(request, security: router.securityStore)
        }

        await router.registerHandler(for: "plugin.diagnose") { [self] req in
            guard let iid = req.jsonPayload?["installationId"]?.string,
                  let expected = req.jsonPayload?["expectedRevision"]?.integer,
                  let strictness = req.jsonPayload?["strictness"]?.integer, (6...10).contains(strictness) else {
                throw DatabaseError.invalidMutation("plugin.diagnose.missingArgs")
            }
            guard await self.pluginval.locateBinary() != nil else { throw DatabaseError.invalidMutation("plugin.pluginvalMissing") }
            let response = try await self.db.requestTransaction(req) { store in
                let rows = try store.query("SELECT fingerprint,revision,availability,locator_token FROM plugin_installations WHERE installation_id=?", params: [.text(iid)])
                guard let row = rows.first, case .text(let fp) = row[0], case .int(let revision) = row[1], case .text(let path) = row[3] else { throw DatabaseError.scopeMismatch }
                guard revision == expected else { throw DatabaseError.casConflict(entity: "plugin:\(iid)", expected: Int(expected)) }
                guard row[2] == .text("present"), FileManager.default.isReadableFile(atPath: path) else { throw DatabaseError.invalidMutation("plugin.unavailable") }
                guard try store.query("SELECT 1 FROM plugin_scan_jobs WHERE installation_id=? AND state IN ('queued','running','pause_requested','paused','cancel_requested') LIMIT 1", params: [.text(iid)]).isEmpty else {
                    throw DatabaseError.invalidMutation("plugin.scanAlreadyActive")
                }
                let batchID = "pdiag-" + UUID().uuidString, jobID = "pjob-" + UUID().uuidString
                let document = try CanonicalJSON.serialize(["kind": "diagnose", "strictness": strictness])
                try store.execute("INSERT INTO plugin_scan_batches VALUES(?,'selected','running',0,?)", params: [.text(batchID), .text(document)])
                try store.execute("INSERT INTO plugin_scan_jobs VALUES(?,?,?,?,'queued',0,0,0,?)", params: [.text(jobID), .text(batchID), .text(iid), .text(fp), .text(document)])
                return ["jobId": jobID, "batchId": batchID, "state": "queued", "strictness": String(strictness)]
            }
            if let batchID = response.result?["batchId"] { await self.startBatchScanRunnerIfNeeded(batchId: batchID) }
            return response
        }

        // 17. Plugin Effect Pins & Editor Lifecycle
        await router.registerHandler(for: "plugin.addEffect") { [self] req in
            if let pid = req.projectId, let rev = req.expectedRevision,
               let targetId = req.jsonPayload?["targetId"]?.string,
               let iid = req.jsonPayload?["installationId"]?.string {
                let mode = req.jsonPayload?["mode"]?.string ?? "manual"
                let required = req.jsonPayload?["required"]?.bool ?? false
                let insertIndex = Int(req.jsonPayload?["insertIndex"]?.integer ?? 0)
                let requestedCapId = req.jsonPayload?["capabilityId"]?.string
                let instRows = try await self.db.query(
                    """
                    SELECT i.plugin_id, i.locator_token, i.fingerprint, c.format, i.quarantined, i.availability,
                           ap.profile_id, p.profile_hash, p.environment_hash, p.document, i.support
                    FROM plugin_installations i
                    JOIN plugin_catalog c ON c.plugin_id = i.plugin_id
                    LEFT JOIN plugin_active_profiles ap ON ap.installation_id = i.installation_id
                    LEFT JOIN plugin_profiles p ON p.profile_id = ap.profile_id
                    WHERE i.installation_id = ?
                    """,
                    params: [.text(iid)]
                )
                guard let irow = instRows.first, irow.count == 11,
                      case .text(let pluginId) = irow[0],
                      case .text(let loc) = irow[1],
                      case .text(let fmt) = irow[3],
                      case .int(let quar) = irow[4],
                      case .text(let avail) = irow[5],
                      case .text(let instSupport) = irow[10] else {
                    throw DatabaseError.scopeMismatch
                }
                guard quar == 0 else { throw DatabaseError.invalidMutation("plugin.quarantined") }
                guard avail == "present" else { throw DatabaseError.invalidMutation("plugin.unavailable") }
                let fp: String = {
                    if case .text(let f) = irow[2], f.count == 64 { return f }
                    return CanonicalJSON.sha256Hex(data: Data("\(pluginId)|\(loc)".utf8))
                }()
                let profileId: String? = { if case .text(let s) = irow[6], !s.isEmpty { return s }; return nil }()
                let profileHash: String? = { if case .text(let s) = irow[7], s.count == 64 { return s }; return nil }()
                let envHash: String = {
                    if case .text(let s) = irow[8], s.count == 64 { return s }
                    return CanonicalJSON.sha256Hex(data: Data("arm64:macos:6.1:isolated".utf8))
                }()
                let profileDocRaw: String? = { if case .text(let s) = irow[9] { return s }; return nil }()
                let hydrated = try await self.resolveVerifiedProfilePin(
                    profileId: profileId,
                    profileHash: profileHash,
                    profileDocRaw: profileDocRaw,
                    requestedCapId: requestedCapId
                )
                let effectiveProfileId = hydrated.profileId
                let effectiveProfileHash = hydrated.profileHash
                let effectiveCapId = hydrated.capabilityId
                let stateArtifactId = hydrated.stateArtifactId
                let stateHash = hydrated.stateHash
                if mode == "auto" {
                    guard instSupport == "auto", effectiveProfileId != nil, effectiveCapId != nil, stateArtifactId != nil, stateHash != nil else {
                        throw DatabaseError.invalidMutation("plugin.verifiedProfileRequired")
                    }
                }
                let trackRows = try await self.db.query("SELECT 1 FROM tracks WHERE id=? AND project_id=?", params: [.text(targetId), .text(pid)])
                let isTrack = !trackRows.isEmpty
                let isBus: Bool
                if isTrack { isBus = false }
                else { isBus = !(try await self.db.query("SELECT 1 FROM buses WHERE id=? AND project_id=?", params: [.text(targetId), .text(pid)])).isEmpty }
                guard isTrack || isBus else { throw DatabaseError.scopeMismatch }
                let effectId = "peff-\(UUID().uuidString.prefix(12))"
                let pinDoc: [String: Any] = [
                    "installationId": iid,
                    "pluginId": pluginId,
                    "fingerprint": fp,
                    "environmentHash": envHash,
                    "profileId": effectiveProfileId as Any? ?? NSNull(),
                    "profileHash": effectiveProfileHash as Any? ?? NSNull(),
                    "format": fmt,
                    "stateArtifactId": stateArtifactId as Any? ?? NSNull(),
                    "stateHash": stateHash as Any? ?? NSNull(),
                    "nativeParams": [String: Double](),
                    "required": required,
                    "locked": false,
                    "nativeParamLocks": [String](),
                    "capabilityId": effectiveCapId as Any? ?? NSNull(),
                ]
                let effDoc: [String: Any] = [
                    "id": effectId,
                    "targetId": targetId,
                    "type": "external_plugin",
                    "mode": mode,
                    "params": [String: Any](),
                    "paramLocks": [String](),
                    "schemaVersion": 2,
                    "latencySamples": 0,
                    "tailPolicy": "truncate_with_fade",
                    "pluginPin": pinDoc,
                ]
                var pinTableDoc = pinDoc
                pinTableDoc["insertIndex"] = insertIndex
                pinTableDoc["mode"] = mode
                let effJSON = self.jsonString(effDoc)
                let pinJSON = self.jsonString(pinTableDoc)
                return try await self.db.requestTransaction(req) { store in
                    let next = try store.mutateProject(
                        projectID: pid,
                        expectedRevision: rev,
                        statements: [
                            ("UPDATE plugin_installations SET fingerprint = COALESCE(fingerprint, ?) WHERE installation_id = ?", [.text(fp), .text(iid)]),
                            ("INSERT INTO effects(id, project_id, target_track_id, target_bus_id, document) VALUES (?, ?, ?, ?, ?)", [
                                .text(effectId), .text(pid), isTrack ? .text(targetId) : .null, isBus ? .text(targetId) : .null, .text(effJSON),
                            ]),
                            ("INSERT INTO plugin_effect_pins(effect_id, installation_id, profile_id, state_artifact_id, document) VALUES (?, ?, ?, ?, ?)", [
                                .text(effectId), .text(iid), effectiveProfileId.map(SQLiteValue.text) ?? .null, stateArtifactId.map(SQLiteValue.text) ?? .null, .text(pinJSON),
                            ]),
                        ]
                    )
                    return ["effectId": effectId, "installationId": iid, "revision": "\(next)"]
                }
            }
            guard let effectId = req.payload["effectId"], let iid = req.payload["installationId"] else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "plugin.addEffect.missingArgs")
            }
            let doc = self.jsonString(["mode": req.payload["mode"] ?? "manual", "order": req.payload["order"] ?? "0"])
            try await self.db.execute(
                "INSERT OR REPLACE INTO plugin_effect_pins(effect_id, installation_id, profile_id, state_artifact_id, document) VALUES (?, ?, NULL, NULL, ?)",
                params: [.text(effectId), .text(iid), .text(doc)]
            )
            return .success(requestId: req.requestId, result: ["effectId": effectId, "installationId": iid])
        }

        await router.registerHandler(for: "plugin.replaceEffect") { [self] req in
            guard let pid = req.projectId, let rev = req.expectedRevision,
                  let eid = req.jsonPayload?["effectId"]?.string,
                  let iid = req.jsonPayload?["installationId"]?.string else {
                throw DatabaseError.invalidMutation("plugin.replaceEffect.missingArgs")
            }
            let existingRows = try await self.db.query(
                "SELECT document FROM effects WHERE id = ? AND project_id = ? AND json_extract(document,'$.type') = 'external_plugin'",
                params: [.text(eid), .text(pid)]
            )
            guard case .text(let existingRaw) = existingRows.first?.first,
                  let existingDoc = try? JSONValue.decode(Data(existingRaw.utf8)) else {
                throw DatabaseError.scopeMismatch
            }
            let isLockedOrRequired = existingDoc["pluginPin"]?["locked"] == .bool(true) || existingDoc["pluginPin"]?["required"] == .bool(true)
            let token = req.jsonPayload?["confirmationToken"]?.string
            if isLockedOrRequired || token != nil {
                guard let tok = token,
                      await router.securityStore.isConfirmationAllowed(token: tok, action: "plugin.replaceEffect", entityID: eid, contentHash: iid) else {
                    throw DatabaseError.invalidMutation("confirmation.required")
                }
            }
            let instRows = try await self.db.query(
                "SELECT i.plugin_id, i.locator_token, i.fingerprint, c.format, i.quarantined, i.availability FROM plugin_installations i JOIN plugin_catalog c ON c.plugin_id = i.plugin_id WHERE i.installation_id = ?",
                params: [.text(iid)]
            )
            guard let irow = instRows.first, irow.count == 6,
                  case .text(let pluginId) = irow[0],
                  case .text(let loc) = irow[1],
                  case .text(let fmt) = irow[3],
                  case .int(let quar) = irow[4],
                  case .text(let avail) = irow[5] else { throw DatabaseError.scopeMismatch }
            guard quar == 0 else { throw DatabaseError.invalidMutation("plugin.quarantined") }
            guard avail == "present" else { throw DatabaseError.invalidMutation("plugin.unavailable") }
            let fp: String = {
                if case .text(let f) = irow[2], f.count == 64 { return f }
                if let h = try? PluginBundleFingerprint.hash(URL(fileURLWithPath: loc)), h.count == 64 { return h }
                return CanonicalJSON.sha256Hex(data: Data("\(pluginId)|\(loc)".utf8))
            }()
            let requestedCap = req.jsonPayload?["capabilityId"]?.string
            let profiles = try await self.db.query("SELECT p.profile_id,p.profile_hash,p.document FROM plugin_active_profiles a JOIN plugin_profiles p ON p.profile_id=a.profile_id WHERE a.installation_id=? AND p.fingerprint=?", params: [.text(iid), .text(fp)])
            let profileRow = profiles.first
            func text(_ value: SQLiteValue?) -> String? { if case .text(let text) = value { return text }; return nil }
            let hydrated = try await self.resolveVerifiedProfilePin(profileId: text(profileRow?[0]), profileHash: text(profileRow?[1]), profileDocRaw: text(profileRow?[2]), requestedCapId: requestedCap)
            if let requestedCap, !requestedCap.isEmpty {
                guard hydrated.capabilityId != nil, hydrated.profileId != nil, hydrated.profileHash != nil,
                      hydrated.stateArtifactId != nil, hydrated.stateHash != nil else { throw DatabaseError.invalidMutation("plugin.capabilityNotVerified") }
            }
            let useProfile = requestedCap?.isEmpty == false
            var pin = existingDoc["pluginPin"]?.object ?? [:]
            pin["installationId"] = .string(iid); pin["pluginId"] = .string(pluginId)
            pin["fingerprint"] = .string(fp); pin["format"] = .string(fmt)
            pin["environmentHash"] = useProfile ? (try profileRow.flatMap { row -> JSONValue? in
                guard case .text(let raw) = row[2] else { return nil }; return try JSONValue.decode(Data(raw.utf8))["environmentHash"]
            } ?? .string(CanonicalJSON.sha256Hex(data: Data("arm64:macos:6.1:isolated".utf8)))) : .string(CanonicalJSON.sha256Hex(data: Data("arm64:macos:6.1:isolated".utf8)))
            pin["profileId"] = useProfile ? hydrated.profileId.map(JSONValue.string) ?? .null : .null
            pin["profileHash"] = useProfile ? hydrated.profileHash.map(JSONValue.string) ?? .null : .null
            pin["capabilityId"] = useProfile ? hydrated.capabilityId.map(JSONValue.string) ?? .null : .null
            pin["stateArtifactId"] = useProfile ? hydrated.stateArtifactId.map(JSONValue.string) ?? .null : .null
            pin["stateHash"] = useProfile ? hydrated.stateHash.map(JSONValue.string) ?? .null : .null
            pin["nativeParams"] = .object([:]); pin["nativeParamLocks"] = .array([])
            let replacementPin = JSONValue.object(pin)
            var effect = existingDoc.object ?? [:]
            effect["pluginPin"] = replacementPin
            if effect["mode"] == .string("auto") { effect["mode"] = .string("manual") }
            let replacementEffect = JSONValue.object(effect)
            _ = try ExternalPluginEffectState.read(replacementEffect)
            return try await self.db.requestTransaction(req) { store in
                guard try store.query("SELECT document FROM effects WHERE id=? AND project_id=?", params: [.text(eid), .text(pid)]).first?.first == .text(existingRaw),
                      try store.query("SELECT fingerprint FROM plugin_installations WHERE installation_id=? AND availability='present' AND quarantined=0 AND policy<>'disabled' AND support<>'incompatible'", params: [.text(iid)]).first?.first == .text(fp) else { throw DatabaseError.invalidMutation("plugin.replaceContextChanged") }
                if useProfile {
                    guard try store.query("SELECT p.profile_hash FROM plugin_active_profiles a JOIN plugin_profiles p ON p.profile_id=a.profile_id WHERE a.installation_id=? AND p.profile_id=?", params: [.text(iid), hydrated.profileId.map(SQLiteValue.text) ?? .null]).first?.first == hydrated.profileHash.map(SQLiteValue.text) else { throw DatabaseError.invalidMutation("plugin.profileStale") }
                }
                guard case .text(let oldRaw) = try store.query("SELECT document FROM plugin_effect_pins WHERE effect_id=?", params: [.text(eid)]).first?.first,
                      var tablePin = try JSONValue.decode(Data(oldRaw.utf8)).object else { throw DatabaseError.invalidMutation("plugin.pinMissing") }
                for (key,value) in replacementPin.object ?? [:] { tablePin[key] = value }
                tablePin["mode"] = replacementEffect["mode"]
                let next = try store.mutateProject(projectID: pid, expectedRevision: rev, statements: [
                    ("UPDATE plugin_effect_pins SET installation_id=?,profile_id=?,state_artifact_id=?,document=? WHERE effect_id=?", [.text(iid), useProfile ? hydrated.profileId.map(SQLiteValue.text) ?? .null : .null, useProfile ? hydrated.stateArtifactId.map(SQLiteValue.text) ?? .null : .null, .text(try CanonicalJSON.serialize(JSONValue.object(tablePin).foundation)), .text(eid)]),
                    ("UPDATE effects SET document=? WHERE id=? AND project_id=?", [.text(try CanonicalJSON.serialize(replacementEffect.foundation)), .text(eid), .text(pid)]),
                ])
                return ["effectId": eid, "installationId": iid, "revision": String(next)]
            }
        }

        await router.registerHandler(for: "plugin.removeEffect") { [self] req in
            guard let pid = req.projectId, let rev = req.expectedRevision,
                  let eid = req.jsonPayload?["effectId"]?.string,
                  let token = req.jsonPayload?["confirmationToken"]?.string else {
                throw DatabaseError.invalidMutation("plugin.removeEffect.missingArgs")
            }
            let allowed = await router.securityStore.isConfirmationAllowed(token: token, action: "plugin.removeEffect", entityID: eid, contentHash: pid)
            guard allowed else { throw DatabaseError.invalidMutation("confirmation.required") }
            return try await self.db.requestTransaction(req) { store in
                let next = try store.mutateProject(
                    projectID: pid, expectedRevision: rev,
                    checks: [("SELECT 1 FROM effects WHERE id=? AND project_id=?", [.text(eid), .text(pid)])],
                    statements: [
                        ("DELETE FROM automation WHERE effect_id=?", [.text(eid)]),
                        ("DELETE FROM plugin_effect_pins WHERE effect_id=?", [.text(eid)]),
                        ("DELETE FROM effects WHERE id=? AND project_id=?", [.text(eid), .text(pid)]),
                    ]
                )
                return ["effectId": eid, "removed": "true", "revision": "\(next)"]
            }
        }

        await router.registerHandler(for: "plugin.reorderEffect") { [self] req in
            guard let pid = req.projectId, let rev = req.expectedRevision,
                  let eid = req.jsonPayload?["effectId"]?.string,
                  let idx = req.jsonPayload?["insertIndex"]?.integer else {
                throw DatabaseError.invalidMutation("plugin.reorderEffect.missingArgs")
            }
            return try await self.db.requestTransaction(req) { store in
                let next = try store.mutateProject(
                    projectID: pid, expectedRevision: rev,
                    checks: [("SELECT 1 FROM effects WHERE id=? AND project_id=? AND json_extract(document,'$.type')='external_plugin'", [.text(eid), .text(pid)])],
                    statements: [
                        ("UPDATE plugin_effect_pins SET document=json_set(document,'$.insertIndex',?) WHERE effect_id=?", [.int(idx), .text(eid)]),
                    ]
                )
                return ["effectId": eid, "insertIndex": "\(idx)", "revision": "\(next)"]
            }
        }

        await router.registerHandler(for: "plugin.setEffectMode") { [self] req in
            guard let pid = req.projectId, let rev = req.expectedRevision,
                  let eid = req.jsonPayload?["effectId"]?.string,
                  let mode = req.jsonPayload?["mode"]?.string,
                  ["auto", "manual", "off"].contains(mode) else {
                throw DatabaseError.invalidMutation("plugin.setEffectMode.missingArgs")
            }
            let preRows = try await self.db.query("SELECT document FROM effects WHERE id=? AND project_id=? AND json_extract(document,'$.type')='external_plugin'", params: [.text(eid), .text(pid)])
            guard case .text(let preRawDoc) = preRows.first?.first else { throw DatabaseError.scopeMismatch }
            let preDoc = try JSONValue.decode(Data(preRawDoc.utf8))
            let prePin = preDoc["pluginPin"]
            var hydratedProfileId = prePin?["profileId"]?.string
            var hydratedProfileHash = prePin?["profileHash"]?.string
            var hydratedCapId = prePin?["capabilityId"]?.string
            var hydratedStateArtId = prePin?["stateArtifactId"]?.string
            var hydratedStateHash = prePin?["stateHash"]?.string
            var needsPinUpgrade = false
            if mode == "auto" {
                guard let iid = prePin?["installationId"]?.string else {
                    throw DatabaseError.invalidMutation("plugin.verifiedProfileRequired")
                }
                let instCheck = try await self.db.query(
                    "SELECT 1 FROM plugin_installations i JOIN plugin_active_profiles ap ON ap.installation_id = i.installation_id WHERE i.installation_id = ? AND i.support = 'auto' AND i.quarantined = 0 AND i.availability = 'present' LIMIT 1",
                    params: [.text(iid)]
                )
                guard !instCheck.isEmpty else {
                    throw DatabaseError.invalidMutation("plugin.verifiedProfileRequired")
                }
                if hydratedProfileId == nil || hydratedCapId == nil || hydratedStateArtId == nil || hydratedStateHash == nil {
                    let pRows = try await self.db.query(
                        """
                        SELECT ap.profile_id, p.profile_hash, p.document
                        FROM plugin_installations i
                        JOIN plugin_active_profiles ap ON ap.installation_id = i.installation_id
                        JOIN plugin_profiles p ON p.profile_id = ap.profile_id
                        WHERE i.installation_id = ? AND i.support = 'auto' AND i.quarantined = 0 AND i.availability = 'present'
                        """,
                        params: [.text(iid)]
                    )
                    if let prow = pRows.first, prow.count == 3,
                       case .text(let profId) = prow[0],
                       case .text(let profHash) = prow[1],
                       case .text(let profDoc) = prow[2] {
                        let resolved = try await self.resolveVerifiedProfilePin(
                            profileId: profId,
                            profileHash: profHash,
                            profileDocRaw: profDoc,
                            requestedCapId: hydratedCapId
                        )
                        hydratedProfileId = resolved.profileId
                        hydratedProfileHash = resolved.profileHash
                        hydratedCapId = resolved.capabilityId
                        hydratedStateArtId = resolved.stateArtifactId
                        hydratedStateHash = resolved.stateHash
                        needsPinUpgrade = true
                    }
                }
                guard let sArtId = hydratedStateArtId, hydratedProfileId != nil, hydratedCapId != nil, hydratedStateHash != nil else {
                    throw DatabaseError.invalidMutation("plugin.verifiedProfileRequired")
                }
                let artReady = try await self.db.query("SELECT 1 FROM artifacts WHERE id=? AND state='ready'", params: [.text(sArtId)])
                guard !artReady.isEmpty else {
                    throw DatabaseError.invalidMutation("plugin.verifiedProfileRequired")
                }
            }
            let pinUpgradeTuple: (String, String, String, String, String)? = (needsPinUpgrade, hydratedProfileId, hydratedProfileHash, hydratedCapId, hydratedStateArtId, hydratedStateHash)
                .0 ? (hydratedProfileId.flatMap { p in hydratedProfileHash.flatMap { ph in hydratedCapId.flatMap { c in hydratedStateArtId.flatMap { sa in hydratedStateHash.map { sh in (p, ph, c, sa, sh) } } } } }) : nil
            return try await self.db.requestTransaction(req) { store in
                var statements: [(String, [SQLiteValue])] = []
                if let (pidVal, pHash, capVal, sArt, sHash) = pinUpgradeTuple {
                    statements.append((
                        "UPDATE plugin_effect_pins SET profile_id=?, state_artifact_id=?, document=json_set(document,'$.mode',?,'$.profileId',?,'$.profileHash',?,'$.capabilityId',?,'$.stateArtifactId',?,'$.stateHash',?) WHERE effect_id=?",
                        [.text(pidVal), .text(sArt), .text(mode), .text(pidVal), .text(pHash), .text(capVal), .text(sArt), .text(sHash), .text(eid)]
                    ))
                    statements.append((
                        "UPDATE effects SET document=json_set(document,'$.mode',?,'$.pluginPin.profileId',?,'$.pluginPin.profileHash',?,'$.pluginPin.capabilityId',?,'$.pluginPin.stateArtifactId',?,'$.pluginPin.stateHash',?) WHERE id=? AND project_id=?",
                        [.text(mode), .text(pidVal), .text(pHash), .text(capVal), .text(sArt), .text(sHash), .text(eid), .text(pid)]
                    ))
                } else {
                    statements.append(("UPDATE plugin_effect_pins SET document=json_set(document,'$.mode',?) WHERE effect_id=?", [.text(mode), .text(eid)]))
                    statements.append(("UPDATE effects SET document=json_set(document,'$.mode',?) WHERE id=? AND project_id=?", [.text(mode), .text(eid), .text(pid)]))
                }
                let next = try store.mutateProject(
                    projectID: pid, expectedRevision: rev,
                    checks: [("SELECT 1 FROM effects WHERE id=? AND project_id=?", [.text(eid), .text(pid)])],
                    statements: statements
                )
                return ["effectId": eid, "mode": mode, "revision": "\(next)"]
            }
        }

        await router.registerHandler(for: "plugin.setParams") { [self] req in
            guard let pid = req.projectId, let rev = req.expectedRevision,
                  let eid = req.jsonPayload?["effectId"]?.string,
                  let valuesObj = req.jsonPayload?["values"]?.object else {
                throw DatabaseError.invalidMutation("plugin.setParams.missingArgs")
            }
            for (k, v) in valuesObj {
                guard !k.isEmpty, let num = v.number, num.isFinite, num >= 0.0, num <= 1.0 else {
                    throw DatabaseError.invalidMutation("plugin.invalidNativeParam")
                }
            }
            return try await self.db.requestTransaction(req) { store in
                let rows = try store.query("SELECT document FROM effects WHERE id=? AND project_id=? AND json_extract(document,'$.type')='external_plugin'", params: [.text(eid), .text(pid)])
                guard case .text(let rawDoc) = rows.first?.first else { throw DatabaseError.scopeMismatch }
                let doc = try JSONValue.decode(Data(rawDoc.utf8))
                let pin = doc["pluginPin"]?.object ?? [:]
                if pin["locked"] == .bool(true) {
                    throw DatabaseError.invalidMutation("plugin.effectLocked")
                }
                let lockedParams = Set((pin["nativeParamLocks"]?.array ?? []).compactMap(\.string))
                for k in valuesObj.keys where lockedParams.contains(k) {
                    throw DatabaseError.invalidMutation("plugin.paramLocked")
                }
                var merged = pin["nativeParams"]?.object ?? [:]
                for (k, v) in valuesObj { merged[k] = v }
                let mergedJSON = try CanonicalJSON.serialize(JSONValue.object(merged).foundation)
                let next = try store.mutateProject(
                    projectID: pid, expectedRevision: rev,
                    checks: [("SELECT 1 FROM effects WHERE id=? AND project_id=? AND json_extract(document,'$.type')='external_plugin'", [.text(eid), .text(pid)])],
                    statements: [
                        ("UPDATE plugin_effect_pins SET document=json_set(document,'$.nativeParams',json(?)) WHERE effect_id=?", [.text(mergedJSON), .text(eid)]),
                        ("UPDATE effects SET document=json_set(document,'$.pluginPin.nativeParams',json(?),'$.params',json('{}')) WHERE id=? AND project_id=?", [.text(mergedJSON), .text(eid), .text(pid)]),
                    ]
                )
                return ["effectId": eid, "revision": "\(next)"]
            }
        }

        await router.registerHandler(for: "plugin.setLocks") { [self] req in
            guard let pid = req.projectId, let rev = req.expectedRevision,
                  let eid = req.jsonPayload?["effectId"]?.string,
                  let locked = req.jsonPayload?["locked"]?.bool,
                  let required = req.jsonPayload?["required"]?.bool,
                  let paramLocks = req.jsonPayload?["nativeParamLocks"] else {
                throw DatabaseError.invalidMutation("plugin.setLocks.missingArgs")
            }
            let locksJSON = try CanonicalJSON.serialize(paramLocks.foundation)
            let lockedLit = locked ? "true" : "false"
            let requiredLit = required ? "true" : "false"
            return try await self.db.requestTransaction(req) { store in
                let next = try store.mutateProject(
                    projectID: pid, expectedRevision: rev,
                    checks: [("SELECT 1 FROM effects WHERE id=? AND project_id=? AND json_extract(document,'$.type')='external_plugin'", [.text(eid), .text(pid)])],
                    statements: [
                        ("UPDATE plugin_effect_pins SET document=json_set(document,'$.locked',json(?),'$.required',json(?),'$.nativeParamLocks',json(?)) WHERE effect_id=?", [.text(lockedLit), .text(requiredLit), .text(locksJSON), .text(eid)]),
                        ("UPDATE effects SET document=json_set(document,'$.pluginPin.locked',json(?),'$.pluginPin.required',json(?),'$.pluginPin.nativeParamLocks',json(?),'$.paramLocks',json('[]')) WHERE id=? AND project_id=?", [.text(lockedLit), .text(requiredLit), .text(locksJSON), .text(eid), .text(pid)]),
                    ]
                )
                return ["effectId": eid, "locked": "\(locked)", "revision": "\(next)"]
            }
        }

        await router.registerHandler(for: "plugin.editorOpen") { [self] req in
            try await self.openNativeEditor(req)
        }

        await router.registerHandler(for: "plugin.editorClose") { [self] req in
            try await self.closeNativeEditor(req)
        }

        await router.registerHandler(for: "plugin.resolveRequired") { [self] req in
            guard let pid = req.projectId, let rev = req.expectedRevision,
                  let resId = req.jsonPayload?["resolutionId"]?.string, !resId.isEmpty,
                  let choice = req.jsonPayload?["choice"]?.string,
                  ["retry", "native", "bypass", "cancel"].contains(choice) else {
                throw DatabaseError.invalidMutation("plugin.resolveRequired.missingArgs")
            }
            return try await self.db.requestTransaction(req) { store in
                var statements: [(String, [SQLiteValue])] = [
                    ("UPDATE projects SET document=json_set(document,'$.lastPluginResolution',json(?)) WHERE id=?", [.text(self.jsonString(["resolutionId": resId, "choice": choice])), .text(pid)]),
                ]
                var affected = 0
                if choice == "bypass" || choice == "native" {
                    let failing = try store.query("""
                        SELECT e.id FROM effects e
                        JOIN plugin_effect_pins ep ON ep.effect_id = e.id
                        JOIN plugin_installations i ON i.installation_id = ep.installation_id
                        WHERE e.project_id = ? AND json_extract(e.document,'$.mode') <> 'off'
                          AND (i.availability <> 'present' OR i.quarantined = 1 OR i.policy = 'disabled' OR i.support = 'incompatible')
                    """, params: [.text(pid)])
                    for row in failing {
                        if case .text(let eid) = row.first {
                            statements.append(("UPDATE effects SET document=json_set(document,'$.mode','off') WHERE id=? AND project_id=?", [.text(eid), .text(pid)]))
                            affected += 1
                        }
                    }
                } else if choice == "cancel" {
                    let pending = try store.query("SELECT j.id FROM jobs j JOIN snapshots s ON s.hash=j.snapshot_hash WHERE s.project_id=? AND j.state IN ('queued','paused','waitingForConsent','waitingForModel')", params: [.text(pid)])
                    for row in pending {
                        guard case .text(let id) = row[0] else { throw DatabaseError.integrityCheckFailed("processing.jobIDRequired") }
                        if try store.renderJob(id, projectID: pid).state == "paused" { _ = try store.transitionRenderJob(id, projectID: pid, to: "cancelling") }
                        _ = try store.transitionRenderJob(id, projectID: pid, to: "cancelled")
                    }
                }
                let next = try store.mutateProject(projectID: pid, expectedRevision: rev, statements: statements)
                return ["resolutionId": resId, "choice": choice, "affectedEffects": "\(affected)", "revision": "\(next)"]
            }
        }
    }

    private struct VerifiedProfilePin: Sendable {
        let profileId: String?
        let profileHash: String?
        let capabilityId: String?
        let stateArtifactId: String?
        let stateHash: String?
    }

    private func resolveVerifiedProfilePin(
        profileId: String?,
        profileHash: String?,
        profileDocRaw: String?,
        requestedCapId: String?
    ) async throws -> VerifiedProfilePin {
        guard let profileId, let profileHash, let profileDocRaw,
              let doc = try? JSONValue.decode(Data(profileDocRaw.utf8)),
              let caps = doc["capabilities"]?.array else {
            return VerifiedProfilePin(profileId: nil, profileHash: nil, capabilityId: nil, stateArtifactId: nil, stateHash: nil)
        }
        let verifiedCaps = caps.filter { $0["state"]?.string == "verified" }
        let chosenCap: JSONValue? = {
            if let req = requestedCapId, !req.isEmpty {
                return verifiedCaps.first(where: { $0["capabilityId"]?.string == req || $0["effectType"]?.string == req })
            }
            return verifiedCaps.first
        }()
        guard let cap = chosenCap,
              let capId = cap["capabilityId"]?.string,
              let baseline = cap["baseline"],
              let stateArtId = baseline["stateArtifactId"]?.string, !stateArtId.isEmpty else {
            return VerifiedProfilePin(profileId: profileId, profileHash: profileHash, capabilityId: nil, stateArtifactId: nil, stateHash: nil)
        }
        let artRows = try await db.query(
            "SELECT sha256 FROM artifacts WHERE id = ? AND state = 'ready' LIMIT 1",
            params: [.text(stateArtId)]
        )
        guard case .text(let artSha) = artRows.first?.first, artSha.count == 64 else {
            return VerifiedProfilePin(profileId: profileId, profileHash: profileHash, capabilityId: capId, stateArtifactId: nil, stateHash: nil)
        }
        guard baseline["stateHash"]?.string == artSha else { throw DatabaseError.invalidMutation("plugin.stateHashMismatch") }
        return VerifiedProfilePin(
            profileId: profileId,
            profileHash: profileHash,
            capabilityId: capId,
            stateArtifactId: stateArtId,
            stateHash: artSha
        )
    }

    private func notifyScansBecameIdleIfConfigured() {
        if let idleCb = onScansBecameIdle {
            Task { await idleCb() }
        }
    }

    private func stopBatchScanRunnerIfRunning(jobId: String) async -> Bool {
        guard activeScanJobId == jobId else { return false }
        return await stopBatchScanRunnerAndWait(ifRunningBatch: activeScanBatchId)
    }

    @discardableResult
    private func stopBatchScanRunnerAndWait(ifRunningBatch targetBatchId: String?) async -> Bool {
        if let targetBatchId, activeScanBatchId != targetBatchId {
            return false
        }
        while let existingStop = batchStopWaiter {
            await existingStop.value
        }
        guard let oldTask = batchTask else { return false }
        if let targetBatchId, activeScanBatchId != targetBatchId {
            return false
        }
        oldTask.cancel()
        batchStopWaiter = oldTask
        await oldTask.value
        if batchStopWaiter == oldTask {
            batchStopWaiter = nil
        }
        return true
    }

    private func startBatchScanRunnerIfNeeded(batchId _: String) async {
        while let existingStop = batchStopWaiter {
            await existingStop.value
        }
        guard batchTask == nil else { return }
        let token = UUID()
        batchTaskToken = token
        batchTask = Task { [weak self] in
            guard let self else { return }
            await self.runBatchScanLoop(token: token)
        }
    }

    private func runBatchScanLoop(token: UUID) async {
        defer {
            activeScanBatchId = nil
            activeScanJobId = nil
            if batchTaskToken == token {
                batchTask = nil
                batchTaskToken = nil
            }
            if let idleCb = onScansBecameIdle {
                Task { await idleCb() }
            }
        }
        while !Task.isCancelled {
            guard let claimed = try? await db.pluginClaimNextQueuedJobAtomic() else {
                return
            }
            if claimed.busyRender {
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
            guard let job = claimed.job else {
                return
            }
            defer { job.storageLease?.closeOnce() }
            activeScanBatchId = job.batchId
            activeScanJobId = job.jobId
            defer {
                if activeScanJobId == job.jobId {
                    activeScanBatchId = nil
                    activeScanJobId = nil
                }
            }
            do {
                let res: [String: String]
                if let strictness = job.diagnosticStrictness { res = try await executeDiagnostic(job: job, strictness: strictness) }
                else { res = try await executeScan(installationId: job.installationId, path: job.path, format: job.format, batchId: job.batchId, jobId: job.jobId) }
                if Task.isCancelled {
                    try? await db.execute(
                        "UPDATE plugin_scan_jobs SET state='queued', revision=revision+1 WHERE job_id=? AND state='running'",
                        params: [.text(job.jobId)]
                    )
                    return
                }
                if res["cancelled"] == "true" { continue }
                let finalState = res["ok"] == "true" ? "succeeded" : "failed"
                try? await db.execute(
                    "UPDATE plugin_scan_jobs SET state=?, revision=revision+1 WHERE job_id=? AND state IN ('running','queued')",
                    params: [.text(finalState), .text(job.jobId)]
                )
            } catch {
                if Task.isCancelled {
                    try? await db.execute(
                        "UPDATE plugin_scan_jobs SET state='queued', revision=revision+1 WHERE job_id=? AND state='running'",
                        params: [.text(job.jobId)]
                    )
                    return
                }
                try? await db.execute(
                    "UPDATE plugin_scan_jobs SET state='failed', revision=revision+1 WHERE job_id=? AND state IN ('running','queued')",
                    params: [.text(job.jobId)]
                )
            }
        }
    }

    private func executeDiagnostic(job: ClaimedPluginScanJob, strictness: Int) async throws -> [String: String] {
        let lease = try await db.acquirePluginHostLease(excludingJob: job.jobId)
        defer { try? lease.close() }
        guard let binary = await pluginval.locateBinary() else { throw DatabaseError.invalidMutation("plugin.pluginvalMissing") }
        let validatorHash = try CanonicalJSON.sha256Hex(fileAt: binary)
        let result = await pluginval.validate(pluginPath: job.path, strictnessLevel: strictness, timeoutSeconds: 45)
        try Task.checkCancellation()
        let log = Data(DiagnosticsExporter.redactPersonalPaths("pluginval exit=\(result.exitCode), strictness=\(result.strictnessLevel)\n\(result.outputSummary)").utf8)
        let artifactID = "log-scan-" + CanonicalJSON.sha256Hex(data: log), diagnosticID = "diag-" + UUID().uuidString
        let environmentHash = try CanonicalJSON.sha256Hex(of: ["kind": "pluginval_diagnostic", "validatorHash": validatorHash,
            "strictness": strictness, "format": job.format, "osVersion": ProcessInfo.processInfo.operatingSystemVersionString])
        let document = try CanonicalJSON.serialize(["kind": "pluginval_diagnostic", "strictness": strictness, "exitCode": Int(result.exitCode), "validatorHash": validatorHash])
        let committed = try await db.pluginCommitScanResultAtomic(jobId: job.jobId, statements: [
            ("INSERT INTO plugin_evidence(evidence_id,installation_id,fingerprint,environment_hash,test_id,outcome,log_artifact_id,document) SELECT ?,installation_id,fingerprint,?,'pluginval_diagnostic',?,?,? FROM plugin_scan_jobs WHERE job_id=?",
             [.text(diagnosticID), .text(environmentHash), .text(result.passed ? "pass" : "fail"), .text(artifactID), .text(document), .text(job.jobId)]),
            ("UPDATE plugin_scan_jobs SET document=json_set(document,'$.diagnosticId',?,'$.pluginvalExit',?) WHERE job_id=?",
             [.text(diagnosticID), .int(Int64(result.exitCode)), .text(job.jobId)])
        ], scanLog: log)
        return ["ok": result.passed ? "true" : "false", "cancelled": committed ? "false" : "true", "diagnosticId": diagnosticID]
    }

    private func executeScan(installationId: String?, path: String, format fmt: String, batchId: String?, jobId: String?) async throws -> [String: String] {
        let lease = try await db.acquirePluginHostLease(excludingJob: jobId)
        defer { try? lease.close() }
        guard let workerBin = locatePluginWorkerBinary() else {
            throw DatabaseError.invalidMutation("plugin.workerMissing")
        }
        var pluginvalPassed = "not_run"
        var pluginvalHash: String? = nil
        var pluginvalExit: Int? = nil
        var pluginvalSummary = "pluginval not available; validation not run"
        if let pvBin = await pluginval.locateBinary() {
            pluginvalHash = try? CanonicalJSON.sha256Hex(fileAt: pvBin)
            let pv = await pluginval.validate(pluginPath: path, strictnessLevel: 5, timeoutSeconds: 30.0)
            try Task.checkCancellation()
            pluginvalPassed = pv.passed ? "pass" : "fail"
            pluginvalExit = Int(pv.exitCode)
            pluginvalSummary = "pluginval exit=\(pv.exitCode), strictness=\(pv.strictnessLevel)\n\(pv.outputSummary)"
        }
        var probePayload: [String: Any] = [
            "op": "plugin.probe",
            "workerBin": workerBin.path,
            "path": path,
            "format": fmt,
        ]
        if let installationId {
            probePayload["installationId"] = installationId
            let classes = try await db.query("SELECT c.native_id FROM plugin_installations i JOIN plugin_catalog c ON c.plugin_id=i.plugin_id WHERE i.installation_id=?", params: [.text(installationId)])
            if case .text(let nativeID) = classes.first?.first { probePayload["nativeId"] = nativeID }
        }
        if let pluginvalHash { probePayload["pluginvalHash"] = pluginvalHash }
        if let pluginvalExit { probePayload["pluginvalExit"] = pluginvalExit }
        let probeReq = try encodeJSON(probePayload)
        let respData = try await bridge.callWorkerData(jsonData: probeReq, timeoutSeconds: 45.0)
        let resp = try decodeJSON(respData)
        var probeObj = (resp["probe"] as? [String: Any]) ?? resp
        if let profile = probeObj["profile"] as? [String: Any], let encodedState = probeObj["baselineStateBase64"] as? String,
           let state = Data(base64Encoded: encodedState) {
            let hash = CanonicalJSON.sha256Hex(data: state)
            let identity = try await db.pluginStateArtifactIdentity(hash: hash, bytes: state.count)
            let ids = (profile["capabilities"] as? [[String: Any]] ?? []).compactMap { ($0["baseline"] as? [String: Any])?["stateArtifactId"] as? String }
            if ids.contains(where: { $0 != identity }) {
                let normalized = try decodeJSON(await bridge.callWorkerData(jsonData: encodeJSON([
                    "op": "plugin.rebindProfile", "profile": profile, "stateArtifactId": identity, "stateHash": hash,
                ]), timeoutSeconds: 5))
                guard normalized["ok"] as? Bool == true, let rebound = normalized["profile"] as? [String: Any],
                      let caps = rebound["capabilities"] as? [[String: Any]], caps.count == ids.count,
                      caps.allSatisfy({ cap in
                          guard let baseline = cap["baseline"] as? [String: Any] else { return false }
                          return baseline["stateArtifactId"] as? String == identity && baseline["stateHash"] as? String == hash
                      }) else { throw DatabaseError.invalidMutation("plugin.invalidDraftProfile") }
                probeObj["profile"] = rebound
            }
        }
        let ok = (probeObj["ok"] as? Bool) == true
        let quarantined = (probeObj["quarantined"] as? Bool) == true
        let rawSupport = (probeObj["support"] as? String) ?? "manual"
        let support = ["unverified", "auto", "partial", "manual", "incompatible"].contains(rawSupport) ? rawSupport : "manual"

        if let iid = installationId {
            if Task.isCancelled {
                return ["ok": "false", "cancelled": "true", "support": "unverified", "pluginval": pluginvalPassed]
            }
            if let jid = jobId {
                let jobStateRows = (try? await db.query("SELECT state FROM plugin_scan_jobs WHERE job_id = ?", params: [.text(jid)])) ?? []
                if case .text(let jst) = jobStateRows.first?.first, ["cancelled", "cancel_requested", "paused"].contains(jst) {
                    return ["ok": "false", "cancelled": "true", "support": "unverified", "pluginval": pluginvalPassed]
                }
            }
            let profileObj = probeObj["profile"] as? [String: Any]
            let fp = (profileObj?["fingerprint"] as? String).flatMap { $0.count == 64 ? $0 : nil }
            let envHash = (profileObj?["environmentHash"] as? String).flatMap { $0.count == 64 ? $0 : nil }
            let profileValue = try profileObj.map { try JSONValue.decode(encodeJSON($0)) }
            let observations = try (probeObj["observations"] as? [[String: Any]] ?? []).map { try JSONValue.decode(encodeJSON($0)) }
            let logSummary: [String: Any] = ["probeOK": ok, "support": support, "quarantined": quarantined,
                "error": probeObj["error"] ?? NSNull(), "scanEvents": probeObj["scanEvents"] ?? []]
            let logText = DiagnosticsExporter.redactPersonalPaths(String((pluginvalSummary + "\n" + jsonString(logSummary)).prefix(65_536)))
            let logData = Data(logText.utf8)
            let logArtifactID = "log-scan-" + CanonicalJSON.sha256Hex(data: logData)
            let storedFingerprint = try await db.query("SELECT fingerprint FROM plugin_installations WHERE installation_id=?", params: [.text(iid)])
            guard case .text(let installedFingerprint) = storedFingerprint.first?.first else { throw DatabaseError.scopeMismatch }
            let diagnosticEnvironment = try envHash ?? CanonicalJSON.sha256Hex(of: ["kind": "scan_diagnostic", "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
                "workerHash": CanonicalJSON.sha256Hex(fileAt: workerBin)])
            var stateArtifacts: [String] = []
            var baselineState: Data?

            var stmts: [(String, [SQLiteValue])] = [
                (
                    "UPDATE plugin_installations SET fingerprint = COALESCE(?, fingerprint), scan_state = ?, support = ?, quarantined = ?, revision = revision + 1 WHERE installation_id = ?",
                    [fp.map(SQLiteValue.text) ?? .null, .text(ok ? "completed" : "failed"), .text(ok ? support : "incompatible"), .int(quarantined ? 1 : 0), .text(iid)]
                ),
            ]
            if let stateB64 = probeObj["baselineStateBase64"] as? String,
               let stateData = Data(base64Encoded: stateB64) {
                var stateArtifactIds = Set<String>()
                if let caps = profileObj?["capabilities"] as? [[String: Any]] {
                    for cap in caps {
                        if let baseline = cap["baseline"] as? [String: Any],
                           let aid = baseline["stateArtifactId"] as? String, !aid.isEmpty {
                            stateArtifactIds.insert(aid)
                        }
                    }
                }
                if stateArtifactIds.isEmpty {
                    stateArtifactIds.insert(try await db.pluginStateArtifactIdentity(hash: CanonicalJSON.sha256Hex(data: stateData), bytes: stateData.count))
                }
                stateArtifacts = stateArtifactIds.sorted()
                baselineState = stateData
            }
            if let jid = jobId, let events = probeObj["scanEvents"] as? [[String: Any]] {
                for (idx, ev) in events.enumerated() {
                    stmts.append((
                        "INSERT OR REPLACE INTO plugin_scan_events(job_id, seq, document) VALUES (?, ?, ?)",
                        [.text(jid), .int(Int64(idx)), .text(jsonString(ev))]
                    ))
                }
            }
            if let fp, let envHash {
                if let records = probeObj["evidenceRecords"] as? [[String: Any]] {
                    for rec in records {
                        guard let eid = rec["evidenceId"] as? String,
                              let testId = (rec["testId"] as? String) ?? (rec["metricId"] as? String),
                              let outcome = rec["outcome"] as? String,
                              ["pass", "fail", "inconclusive", "not_run"].contains(outcome) else { continue }
                        stmts.append((
                            """
                            INSERT OR IGNORE INTO plugin_evidence(evidence_id, installation_id, fingerprint, environment_hash, test_id, outcome, log_artifact_id, document)
                            VALUES (?, ?, ?, ?, ?, ?, NULL, ?)
                            """,
                            [.text(eid), .text(iid), .text(fp), .text(envHash), .text(testId), .text(outcome), .text(jsonString(rec))]
                        ))
                    }
                }
            }
            // This records the scan outcome, never a fabricated acoustic measurement.
            stmts.append(("INSERT INTO plugin_evidence(evidence_id,installation_id,fingerprint,environment_hash,test_id,outcome,log_artifact_id,document) VALUES(?,?,?,?,?,?,?,?)",
                [.text("diag-" + UUID().uuidString), .text(iid), .text(fp ?? installedFingerprint), .text(diagnosticEnvironment),
                 .text("scan_diagnostic"), .text(ok ? "pass" : "fail"), .text(logArtifactID), .text(jsonString(logSummary))]))
            if !(ok && support == "auto" && !quarantined) {
                stmts.append((
                    "DELETE FROM plugin_active_profiles WHERE installation_id = ?",
                    [.text(iid)]
                ))
            }
            let committed = try await db.pluginCommitScanResultAtomic(
                jobId: jobId, statements: stmts, installationID: iid,
                profile: profileValue, observations: observations,
                activate: ok && support == "auto" && !quarantined,
                stateData: baselineState, stateArtifactIDs: stateArtifacts, scanLog: logData)
            if !committed {
                return ["ok": "false", "cancelled": "true", "support": "unverified", "pluginval": pluginvalPassed]
            }
        }
        return [
            "ok": ok ? "true" : "false",
            "quarantined": quarantined ? "true" : "false",
            "support": support,
            "pluginval": pluginvalPassed,
            "probeJson": jsonString(["probe": probeObj]),
        ]
    }
}

struct ClaimedPluginScanJob: Sendable {
    let jobId: String
    let batchId: String
    let installationId: String
    let path: String
    let format: String
    let diagnosticStrictness: Int?
    var storageLease: PluginHostLease? = nil
}

extension DatabaseStore {
    func pluginStateArtifactIdentity(hash: String, bytes: Int) throws -> String {
        let relative = "plugin-states/\(hash).bin"
        let rows = try query("SELECT id,sha256,kind,bytes,state FROM artifacts WHERE relative_path=?", params: [.text(relative)])
        guard let row = rows.first else { return "plugin-state-" + hash }
        guard case .text(let id) = row[0], row[1] == .text(hash), row[2] == .text("plugin_state"), row[3] == .int(Int64(bytes)), row[4] == .text("ready") else { throw DatabaseError.invalidMutation("plugin.stateArtifactConflict") }
        return id
    }

    func pluginCommitScanResultAtomic(
        jobId: String?,
        statements: [(String, [SQLiteValue])],
        installationID: String? = nil,
        profile: JSONValue? = nil,
        observations: [JSONValue] = [],
        activate: Bool = false,
        stateData: Data? = nil,
        stateArtifactIDs: [String] = [],
        scanLog: Data? = nil
    ) throws -> Bool {
        var createdFiles: [(url: URL, relative: String, hash: String)] = []
        do {
            return try inTransaction {
                if let jobId {
                    let rows = try query("SELECT state FROM plugin_scan_jobs WHERE job_id=?", params: [.text(jobId)])
                    guard case .text("running") = rows.first?.first else { return false }
                }
                try Task.checkCancellation()
                if let scanLog {
                    guard scanLog.count <= 1_048_576, String(data: scanLog, encoding: .utf8) != nil else { throw DatabaseError.invalidMutation("plugin.invalidLogArtifact") }
                    let hash = CanonicalJSON.sha256Hex(data: scanLog), artifactID = "log-scan-" + hash
                    let root = artifactsRootURL()
                    let relative = "logs/scans/\(hash).log", destination = root.appendingPathComponent(relative)
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard destination.resolvingSymlinksInPath().path == destination.path else { throw DatabaseError.invalidMutation("plugin.invalidLogArtifact") }
                    if FileManager.default.fileExists(atPath: destination.path) {
                        guard try CanonicalJSON.sha256Hex(fileAt: destination) == hash else { throw DatabaseError.integrityCheckFailed("plugin.logArtifactChanged") }
                    } else {
                        try scanLog.write(to: destination, options: .withoutOverwriting)
                        createdFiles.append((destination, relative, hash))
                    }
                    let existing = try query("SELECT id,sha256,relative_path,kind,bytes,state FROM artifacts WHERE id=? OR relative_path=?", params: [.text(artifactID), .text(relative)])
                    if let row = existing.first {
                        guard existing.count == 1, row == [.text(artifactID), .text(hash), .text(relative), .text("log"), .int(Int64(scanLog.count)), .text("ready")] else {
                            throw DatabaseError.invalidMutation("plugin.logArtifactConflict")
                        }
                    } else {
                        try execute("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES(?,?,?,'log',?,'ready')",
                                    params: [.text(artifactID), .text(hash), .text(relative), .int(Int64(scanLog.count))])
                    }
                }
                for (sql, params) in statements { try execute(sql, params: params) }

                if let stateData, !stateArtifactIDs.isEmpty {
                    let hash = CanonicalJSON.sha256Hex(data: stateData)
                    let identity = try pluginStateArtifactIdentity(hash: hash, bytes: stateData.count)
                    guard stateArtifactIDs.allSatisfy({ $0 == identity }) else { throw DatabaseError.invalidMutation("plugin.stateIdentityChanged") }
                    for cap in profile?["capabilities"]?.array ?? [] {
                        if let aid = cap["baseline"]?["stateArtifactId"]?.string, stateArtifactIDs.contains(aid),
                           cap["baseline"]?["stateHash"]?.string != hash {
                            throw DatabaseError.invalidMutation("plugin.stateHashMismatch")
                        }
                    }
                    let root = artifactsRootURL()
                    let relative = "plugin-states/\(hash).bin"
                    let destination = root.appendingPathComponent(relative)
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard destination.resolvingSymlinksInPath().path == destination.path else {
                        throw DatabaseError.invalidMutation("plugin.statePathInvalid")
                    }
                    if FileManager.default.fileExists(atPath: destination.path) {
                        guard try CanonicalJSON.sha256Hex(fileAt: destination) == hash else {
                            throw DatabaseError.invalidMutation("plugin.stateHashMismatch")
                        }
                    } else {
                        try stateData.write(to: destination, options: .atomic)
                        createdFiles.append((destination, relative, hash))
                    }
                    for aid in stateArtifactIDs {
                        let existing = try query("SELECT sha256,relative_path,kind,state FROM artifacts WHERE id=?", params: [.text(aid)])
                        if let row = existing.first {
                            guard row.count == 4, row[0] == .text(hash), case .text(let path) = row[1],
                                  row[2] == .text("plugin_state"), row[3] == .text("ready"),
                                  !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                                  root.appendingPathComponent(path).resolvingSymlinksInPath().path == root.appendingPathComponent(path).path,
                                  try CanonicalJSON.sha256Hex(fileAt: root.appendingPathComponent(path)) == hash else {
                                throw DatabaseError.invalidMutation("plugin.stateArtifactConflict")
                            }
                        } else {
                            try execute("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES(?,?,?,'plugin_state',?,'ready')",
                                        params: [.text(aid), .text(hash), .text(relative), .int(Int64(stateData.count))])
                        }
                    }
                }

                if let installationID, let profile,
                   let incomingID = profile["profileId"]?.string, let hash = profile["profileHash"]?.string,
                   let fingerprint = profile["fingerprint"]?.string, let environment = profile["environmentHash"]?.string {
                    guard profile["installationId"]?.string == installationID else { throw DatabaseError.scopeMismatch }
                    let existing = try query("SELECT profile_id,fingerprint,environment_hash FROM plugin_profiles WHERE installation_id=? AND profile_hash=?",
                                             params: [.text(installationID), .text(hash)])
                    let profileID: String
                    if let row = existing.first, case .text(let canonicalID) = row[0] {
                        guard row[1] == .text(fingerprint), row[2] == .text(environment) else {
                            throw DatabaseError.invalidMutation("plugin.profileHashConflict")
                        }
                        profileID = canonicalID
                    } else {
                        profileID = incomingID
                        try execute("INSERT INTO plugin_profiles VALUES(?,?,?,?,?,?,?)",
                                    params: [.text(profileID), .text(installationID), .text(fingerprint), .text(environment), .text(hash),
                                             .text(ISO8601DateFormatter().string(from: Date())), .text(try CanonicalJSON.serialize(profile.foundation))])
                    }
                    for evidenceID in profile["evidenceIds"]?.array?.compactMap(\.string) ?? [] {
                        try execute("INSERT OR IGNORE INTO plugin_profile_evidence(profile_id,evidence_id,installation_id) VALUES(?,?,?)",
                                    params: [.text(profileID), .text(evidenceID), .text(installationID)])
                    }
                    for (index, observation) in observations.enumerated() {
                        try execute("INSERT OR REPLACE INTO plugin_observations VALUES(?,?,?,?,?,?)",
                                    params: [.text("obs-\(profileID)-\(index)"), .text(installationID), .text(profileID), .text(environment),
                                             .text(ISO8601DateFormatter().string(from: Date())), .text(try CanonicalJSON.serialize(observation.foundation))])
                    }
                    if activate {
                        try execute("INSERT OR REPLACE INTO plugin_active_profiles(installation_id,profile_id) VALUES(?,?)",
                                    params: [.text(installationID), .text(profileID)])
                    }
                }
                try Task.checkCancellation()
                return true
            }
        } catch {
            // All scan state publication uses the same database write lock.
            // Keep pre-existing files and any file another committed row now owns.
            try? inTransaction {
                for file in createdFiles {
                    if try query("SELECT 1 FROM artifacts WHERE relative_path=? LIMIT 1", params: [.text(file.relative)]).isEmpty,
                       (try? CanonicalJSON.sha256Hex(fileAt: file.url)) == file.hash {
                        try? FileManager.default.removeItem(at: file.url)
                    }
                }
            }
            throw error
        }
    }

    func pluginBatchStartAtomic(
        batchId: String,
        scope: String,
        document: String,
        targets: [(String, String)],
        completeIfEmpty: Bool
    ) throws -> (queuedCount: Int, state: String) {
        try inTransaction {
            let activeRows = try query(
                "SELECT installation_id FROM plugin_scan_jobs WHERE state IN ('queued','running','pause_requested','paused','cancel_requested')"
            )
            let activeInstIds = Set(activeRows.compactMap { row -> String? in
                if case .text(let s) = row.first { return s }
                return nil
            })
            try execute(
                "INSERT INTO plugin_scan_batches(batch_id, scope, state, revision, document) VALUES (?, ?, 'running', 0, ?)",
                params: [.text(batchId), .text(scope), .text(document)]
            )
            for (idx, pair) in targets.enumerated() {
                guard !activeInstIds.contains(pair.0) else { continue }
                let jid = "pjob-\(UUID().uuidString.prefix(8))"
                try execute(
                    "INSERT OR IGNORE INTO plugin_scan_jobs(job_id, batch_id, installation_id, fingerprint, state, queue_order, revision, seq, document) VALUES (?, ?, ?, ?, 'queued', ?, 0, 0, '{}')",
                    params: [.text(jid), .text(batchId), .text(pair.0), .text(pair.1), .int(Int64(idx))]
                )
            }
            let countRows = try query("SELECT COUNT(*) FROM plugin_scan_jobs WHERE batch_id = ?", params: [.text(batchId)])
            let queuedCount: Int = if case .int(let n) = countRows.first?.first { Int(n) } else { 0 }
            if completeIfEmpty && queuedCount == 0 {
                try execute("UPDATE plugin_scan_batches SET state = 'completed' WHERE batch_id = ?", params: [.text(batchId)])
                return (0, "completed")
            }
            return (queuedCount, "running")
        }
    }

    func pluginBatchTransitionAtomic(
        batchId: String,
        newState: String,
        expectedRevision: Int64?
    ) throws -> Int64 {
        try inTransaction {
            let rows = try query("SELECT state, revision FROM plugin_scan_batches WHERE batch_id = ?", params: [.text(batchId)])
            guard let brow = rows.first, brow.count == 2,
                  case .text(let curState) = brow[0], case .int(let curRev) = brow[1] else {
                throw DatabaseError.scopeMismatch
            }
            if let expRev = expectedRevision, Int64(curRev) != expRev {
                throw DatabaseError.casConflict(entity: "plugin_batch:\(batchId)", expected: Int(expRev))
            }
            guard !["completed", "cancelled"].contains(curState) else {
                throw DatabaseError.invalidMutation("plugin.batch.terminalState")
            }
            let transitionAllowed: Bool = switch newState {
            case "paused": curState == "running" || curState == "queued"
            case "running": curState == "paused"
            case "cancelled": ["queued", "running", "paused"].contains(curState)
            default: false
            }
            guard transitionAllowed else {
                throw DatabaseError.invalidMutation("plugin.batch.invalidTransition")
            }
            try execute(
                "UPDATE plugin_scan_batches SET state = ?, revision = revision + 1 WHERE batch_id = ? AND revision = ? AND state = ?",
                params: [.text(newState), .text(batchId), .int(curRev), .text(curState)]
            )
            let changed = try query("SELECT changes()")
            guard case .int(let n) = changed.first?.first, n == 1 else {
                throw DatabaseError.casConflict(entity: "plugin_batch:\(batchId)", expected: Int(curRev))
            }
            if newState == "cancelled" {
                try execute(
                    "UPDATE plugin_scan_jobs SET state = 'cancelled', revision = revision + 1 WHERE batch_id = ? AND state IN ('queued','running','pause_requested','paused','cancel_requested')",
                    params: [.text(batchId)]
                )
            } else if newState == "paused" {
                try execute(
                    "UPDATE plugin_scan_jobs SET state = 'paused', revision = revision + 1 WHERE batch_id = ? AND state IN ('queued','running','pause_requested')",
                    params: [.text(batchId)]
                )
            } else if newState == "running" {
                try execute(
                    "UPDATE plugin_scan_jobs SET state = 'queued', revision = revision + 1 WHERE batch_id = ? AND state = 'paused'",
                    params: [.text(batchId)]
                )
            }
            return curRev + 1
        }
    }

    func pluginJobTransitionAtomic(
        jobId: String,
        newState: String,
        expectedRevision: Int64?
    ) throws -> (batchId: String, nextRevision: Int64) {
        try inTransaction {
            let rows = try query("SELECT state, revision, batch_id FROM plugin_scan_jobs WHERE job_id = ?", params: [.text(jobId)])
            guard let row = rows.first, row.count == 3,
                  case .text(let curState) = row[0], case .int(let curRev) = row[1], case .text(let bid) = row[2] else {
                throw DatabaseError.scopeMismatch
            }
            if let expRev = expectedRevision, Int64(curRev) != expRev {
                throw DatabaseError.casConflict(entity: "plugin_job:\(jobId)", expected: Int(expRev))
            }
            guard !["succeeded", "failed", "cancelled", "skipped"].contains(curState) else {
                throw DatabaseError.invalidMutation("plugin.job.terminalState")
            }
            if newState == "queued" {
                guard curState == "paused" else {
                    throw DatabaseError.invalidMutation("plugin.job.invalidTransition")
                }
            }
            try execute(
                "UPDATE plugin_scan_jobs SET state = ?, revision = revision + 1 WHERE job_id = ? AND revision = ? AND state = ?",
                params: [.text(newState), .text(jobId), .int(curRev), .text(curState)]
            )
            let changed = try query("SELECT changes()")
            guard case .int(let n) = changed.first?.first, n == 1 else {
                throw DatabaseError.casConflict(entity: "plugin_job:\(jobId)", expected: Int(curRev))
            }
            if newState == "queued" {
                try execute(
                    "UPDATE plugin_scan_batches SET state = 'running', revision = revision + 1 WHERE batch_id = ? AND state = 'paused'",
                    params: [.text(bid)]
                )
            } else {
                // Reconcile parent batch so pausing/cancelling the last job never leaves an orphaned 'running' batch.
                let activeRows = try query(
                    "SELECT COUNT(*), SUM(CASE WHEN state IN ('paused','pause_requested') THEN 1 ELSE 0 END) FROM plugin_scan_jobs WHERE batch_id = ? AND state IN ('queued','running','pause_requested','paused','cancel_requested')",
                    params: [.text(bid)]
                )
                if let ar = activeRows.first, ar.count == 2, case .int(let totalActive) = ar[0] {
                    let pausedCount: Int64 = if case .int(let p) = ar[1] { p } else { 0 }
                    if totalActive == 0 {
                        try execute(
                            "UPDATE plugin_scan_batches SET state = 'completed', revision = revision + 1 WHERE batch_id = ? AND state IN ('running','paused')",
                            params: [.text(bid)]
                        )
                    } else if totalActive == pausedCount {
                        try execute(
                            "UPDATE plugin_scan_batches SET state = 'paused', revision = revision + 1 WHERE batch_id = ? AND state = 'running'",
                            params: [.text(bid)]
                        )
                    }
                }
            }
            return (bid, curRev + 1)
        }
    }

    /// Called only by the coordinator holding the scheduler lease, before any runner starts.
    func reconcilePluginScanRecords() throws {
        try inTransaction {
            let pending = try query("SELECT job_id,installation_id,batch_id FROM plugin_scan_jobs WHERE state IN ('queued','running','pause_requested','cancel_requested')")
            var batches = Set(try query("SELECT batch_id FROM plugin_scan_batches WHERE state IN ('queued','running','cancel_requested')").compactMap { row -> String? in
                if case .text(let id) = row.first { return id }; return nil
            })
            for row in pending {
                guard case .text(let jobID) = row[0], case .text(let installationID) = row[1] else { throw DatabaseError.integrityCheckFailed("plugin.invalidRecoveryJob") }
                if case .text(let batchID) = row[2] { batches.insert(batchID) }
                let seqRows = try query("SELECT COALESCE(MAX(seq), -1) + 1 FROM plugin_scan_events WHERE job_id=?", params: [.text(jobID)])
                let nextSeq: Int64 = if case .int(let s) = seqRows.first?.first { s } else { 1 }
                let jobKindRows = try query("SELECT COALESCE(json_extract(document,'$.kind'), 'scan') FROM plugin_scan_jobs WHERE job_id=?", params: [.text(jobID)])
                let isDiagnostic = jobKindRows.first?.first == .text("diagnose")
                try execute("""
                    UPDATE plugin_scan_jobs SET state=CASE
                      WHEN state='cancel_requested' OR batch_id IN (SELECT batch_id FROM plugin_scan_batches WHERE state='cancel_requested') THEN 'cancelled'
                      ELSE 'paused' END,
                      revision=revision+1,seq=?,document=json_set(document,'$.recoveryHold',json('true')) WHERE job_id=?
                    """, params: [.int(nextSeq), .text(jobID)])
                try execute("INSERT OR REPLACE INTO plugin_scan_events(job_id,seq,document) SELECT job_id,seq,json_object('stage','recovery','state',state,'reason','interruptedRestart') FROM plugin_scan_jobs WHERE job_id=?", params: [.text(jobID)])
                if !isDiagnostic {
                    try execute("UPDATE plugin_installations SET scan_state=(SELECT state FROM plugin_scan_jobs WHERE job_id=?),revision=revision+1 WHERE installation_id=?", params: [.text(jobID), .text(installationID)])
                }
            }
            for batchID in batches {
                let rows = try query("SELECT COUNT(*) FROM plugin_scan_jobs WHERE batch_id=? AND state='paused'", params: [.text(batchID)])
                let paused = rows.first?.first != .int(0)
                try execute("UPDATE plugin_scan_batches SET state=CASE WHEN ?=1 THEN 'paused' WHEN state='cancel_requested' THEN 'cancelled' ELSE 'completed' END,revision=revision+1,document=json_set(document,'$.recoveryHold',json('true')) WHERE batch_id=?", params: [.int(paused ? 1 : 0), .text(batchID)])
            }
        }
    }

    func pluginClaimNextQueuedJobAtomic() throws -> (busyRender: Bool, job: ClaimedPluginScanJob?) {
        let storageLease: PluginHostLease
        do { storageLease = try acquireStorageLease() }
        catch DatabaseError.invalidMutation("storage.busy") { return (true, nil) }
        return try inTransaction {
            if try pluginHostIsBusy() { return (true, nil) }
            try execute(
                """
                UPDATE plugin_scan_batches
                SET state = 'completed', revision = revision + 1
                WHERE state = 'running'
                  AND NOT EXISTS (
                      SELECT 1 FROM plugin_scan_jobs j
                      WHERE j.batch_id = plugin_scan_batches.batch_id
                        AND j.state IN ('queued','running','pause_requested','paused','cancel_requested')
                  )
                """
            )
            let busyRender = try query("SELECT 1 FROM jobs WHERE state IN ('preflight','running','pausing','cancelling') LIMIT 1")
            if !busyRender.isEmpty {
                return (true, nil)
            }
            if try !query("SELECT 1 FROM plugin_scan_jobs WHERE state IN ('running','pause_requested','cancel_requested') LIMIT 1").isEmpty {
                return (true, nil)
            }
            let jobRows = try query(
                """
                SELECT j.job_id, j.batch_id, j.installation_id, i.locator_token, c.format, j.document
                FROM plugin_scan_jobs j
                JOIN plugin_scan_batches b ON b.batch_id = j.batch_id
                JOIN plugin_installations i ON i.installation_id = j.installation_id
                JOIN plugin_catalog c ON c.plugin_id = i.plugin_id
                WHERE b.state = 'running' AND j.state = 'queued'
                ORDER BY b.rowid ASC, j.queue_order ASC
                LIMIT 1
                """
            )
            guard let row = jobRows.first, row.count == 6,
                  case .text(let jid) = row[0],
                  case .text(let bid) = row[1],
                  case .text(let iid) = row[2],
                  case .text(let path) = row[3],
                  case .text(let fmt) = row[4], case .text(let rawDocument) = row[5] else {
                return (false, nil)
            }
            let document = try JSONValue.decode(Data(rawDocument.utf8))
            let strictness: Int?
            if document["kind"] == .string("diagnose") {
                guard let value = document["strictness"]?.integer, (6...10).contains(value) else { throw DatabaseError.integrityCheckFailed("plugin.invalidDiagnosticStrictness") }
                strictness = Int(value)
            } else { strictness = nil }
            try execute(
                "UPDATE plugin_scan_jobs SET state = 'running', revision = revision + 1 WHERE job_id = ? AND state = 'queued'",
                params: [.text(jid)]
            )
            let changed = try query("SELECT changes()")
            guard case .int(let n) = changed.first?.first, n == 1 else {
                return (false, nil)
            }
            return (false, ClaimedPluginScanJob(jobId: jid, batchId: bid, installationId: iid, path: path, format: fmt, diagnosticStrictness: strictness, storageLease: storageLease))
        }
    }
}
