import Foundation
import StudioFixtures

/// Manages local AI model versions (`model_versions` SQLite table), SHA-256 verification,
/// and all 12 `model.*` IPC commands without fabricating remote URLs or hashes.
public actor ModelManager {
    private let db: DatabaseStore
    private let bridge: AudioEngineBridge

    public init(db: DatabaseStore, bridge: AudioEngineBridge) {
        self.db = db
        self.bridge = bridge
    }

    private func jsonString(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    public func listModels() async throws -> [[String: String]] {
        let rows = try await db.query("SELECT model_id, version, sha256, state, document FROM model_versions ORDER BY model_id")
        return rows.compactMap(Self.modelRow)
    }

    private static func modelRow(_ r: [SQLiteValue]) -> [String: String]? {
        guard r.count == 5,
              case .text(let mid) = r[0],
              case .text(let ver) = r[1],
              case .text(let sha) = r[2],
              case .text(let st) = r[3],
              case .text(let doc) = r[4] else { return nil }
        return ["modelId": mid, "version": ver, "sha256": sha, "state": st, "document": doc]
    }

    package static func removalHash(_ row: [String: String]) throws -> String {
        let fields = ["modelId", "version", "sha256", "state", "document"]
        let values = fields.compactMap { row[$0] }
        guard values.count == fields.count,
              values.prefix(2).allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw DatabaseError.invalidMutation("model.confirmationRequired")
        }
        // SQLite compares these keys byte-for-byte, including Unicode normalization.
        return CanonicalJSON.sha256Hex(data: try JSONEncoder().encode(values))
    }

    private func releaseGate(modelID: String, version: String?) throws -> String {
        let url = RegistryLoader.locateRepoRoot().appendingPathComponent("registries/model_registry.json")
        let registry = try JSONValue.decode(Data(contentsOf: url))
        guard let model = registry["models"]?.array?.first(where: { $0["id"]?.string == modelID }) else { return "MODEL_NOT_FOUND" }
        guard model["downloadEnabled"] == .bool(true), model["status"]?.string == "verified_release",
              let release = model["release"]?.object,
              version == nil || release["version"]?.string == version else { return "MODEL_RELEASE_UNVERIFIED" }
        guard let required = model["requiredReleaseFields"]?.array,
              required.allSatisfy({ $0.string.map { release[$0] != nil && release[$0] != .null } ?? false }) else { return "MODEL_RELEASE_UNVERIFIED" }
        // Readiness also requires the registered loader's real inference smoke, never metadata alone.
        return "MODEL_RUNTIME_NOT_VERIFIED"
    }

    public func registerHandlers(on router: IPCCommandRouter) async {
        await router.registerHandler(for: "model.list") { [self] req in
            let models = try await self.listModels()
            let json = (try? String(data: JSONSerialization.data(withJSONObject: models), encoding: .utf8)) ?? "[]"
            return .success(requestId: req.requestId, result: ["count": String(models.count), "modelsJson": json])
        }

        await router.registerHandler(for: "model.install") { [self] req in
            guard let modelID = req.payload["modelId"], let version = req.payload["version"] else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "model.install.missingArgs")
            }
            let gate = try await self.releaseGate(modelID: modelID, version: version)
            return .failure(requestId: req.requestId, code: gate, messageKey: "model.releaseNotVerified")
        }

        await router.registerHandler(for: "model.installRecommended") { req in
            // Safe DSP fallback is always available offline without fabricating model URLs
            .success(requestId: req.requestId, result: ["mode": "dsp_fallback", "installed": "0"])
        }

        await router.registerHandler(for: "model.verify") { [self] req in
            guard let modelId = req.payload["modelId"] else { return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "model.verify.missingArgs") }
            let rows = try await self.db.query("SELECT version,sha256,state,document FROM model_versions WHERE model_id=? AND (? IS NULL OR version=?) ORDER BY rowid DESC LIMIT 1", params: [.text(modelId), req.payload["version"].map(SQLiteValue.text) ?? .null, req.payload["version"].map(SQLiteValue.text) ?? .null])
            guard let row = rows.first, case .text(let version) = row[0], case .text(let expected) = row[1], case .text(let document) = row[3],
                  let object = try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any], let path = object["localPath"] as? String else {
                return .failure(requestId: req.requestId, code: "NOT_FOUND", messageKey: "model.notFound")
            }
            let payloadData = try JSONSerialization.data(withJSONObject: [
                "op": "model.verify",
                "path": path,
                "expectedSha256": expected,
            ])
            let respData = try await self.bridge.callWorkerData(jsonData: payloadData)
            let obj=try JSONValue.decode(respData)
            let actual=obj["actualSha256"]?.string
            let hasDigest=actual.map { $0.count==64 && $0.allSatisfy { "0123456789abcdef".contains($0) } } ?? false
            guard let ok = obj["ok"]?.bool, let state = obj["state"]?.string,
                  ["VERIFIED", "CORRUPTED", "MISSING"].contains(state),
                  (ok && state == "VERIFIED" && hasDigest && actual == expected.lowercased()) || (!ok && state == "MISSING") ||
                    (!ok && state == "CORRUPTED" && hasDigest && actual != expected.lowercased()) else {
                throw DatabaseError.invalidMutation("model.verificationFailed")
            }
            return try await self.db.requestTransaction(req) { store in
                let current = try store.query("SELECT sha256,state,document FROM model_versions WHERE model_id=? AND version=?", params: [.text(modelId), .text(version)])
                guard current == [[.text(expected), row[2], .text(document)]] else { throw DatabaseError.invalidMutation("model.verificationContextChanged") }
                try store.execute(
                    "UPDATE model_versions SET state = ? WHERE model_id = ? AND version = ?",
                    params: [.text(state), .text(modelId), .text(version)]
                )
                return ["modelId": modelId, "ok": ok ? "true" : "false", "state": state]
            }
        }

        for cmd in ["model.pause", "model.resume", "model.cancel", "model.update", "model.repair"] {
            await router.registerHandler(for: cmd) { [self] req in
                guard let mid = req.payload["modelId"] else { return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "model.missingId") }
                if cmd == "model.update" || cmd == "model.repair" {
                    let gate = try await self.releaseGate(modelID: mid, version: req.payload["version"])
                    return .failure(requestId: req.requestId, code: gate, messageKey: "model.releaseNotVerified")
                }
                return .failure(requestId: req.requestId, code: "MODEL_NO_ACTIVE_TRANSFER", messageKey: "model.noActiveTransfer")
            }
        }

        await router.registerHandler(for: "model.remove") { [self] req in
            guard let mid = req.payload["modelId"], let token = req.payload["confirmationToken"] else {
                throw DatabaseError.invalidMutation("model.confirmationRequired")
            }
            // Legacy requests without a version are safe only for a unique row.
            let version = req.payload["version"]
            let sql = "SELECT model_id, version, sha256, state, document FROM model_versions WHERE model_id=?" +
                (version == nil ? "" : " AND version=?") + " LIMIT 2"
            let params: [SQLiteValue] = [.text(mid)] + (version.map { [.text($0)] } ?? [])
            let rows = try await self.db.query(sql, params: params)
            guard rows.count == 1, let row = Self.modelRow(rows[0]), let ver = row["version"],
                  row["state"] != "notInstalled" else {
                throw DatabaseError.invalidMutation("model.confirmationRequired")
            }
            let hash = try Self.removalHash(row)
            guard await router.securityStore.isConfirmationAllowed(token: token, action: "model.remove",
                    entityID: mid, contentHash: hash) else {
                throw DatabaseError.invalidMutation("model.confirmationRequired")
            }
            let activeStates = "'queued','preflight','waitingForConsent','waitingForModel','running','paused','pausing','cancelling','pause_requested','cancel_requested'"
            return try await self.db.requestTransaction(req) { store in
                // Authorization suspends. Recheck both uniqueness and content under the write lock.
                let current = try store.query(sql, params: params)
                guard current.count == 1, let latest = Self.modelRow(current[0]),
                      try Self.removalHash(latest) == hash else {
                    throw DatabaseError.invalidMutation("model.confirmationRequired")
                }
                let target: [SQLiteValue] = [.text(mid), .text(ver)]
                let used = try store.query(
                    "SELECT 1 FROM job_models m JOIN jobs j ON j.id=m.job_id WHERE m.model_id=? AND m.version=? AND j.state IN (\(activeStates)) LIMIT 1",
                    params: target
                )
                guard used.isEmpty else { throw DatabaseError.invalidMutation("model.inUse") }
                try store.execute("UPDATE model_versions SET state='notInstalled' WHERE model_id=? AND version=?", params: target)
                guard store.changesCount() == 1 else { throw DatabaseError.invalidMutation("model.confirmationRequired") }
                return ["removed": mid]
            }
        }

        await router.registerHandler(for: "model.detail") { [self] req in
            guard let mid = req.payload["modelId"], !mid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "model.detail.missingId")
            }
            var sql = "SELECT version, sha256, state FROM model_versions WHERE model_id = ?"
            var params: [SQLiteValue] = [.text(mid)]
            if let version = req.payload["version"] {
                guard !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "model.detail.invalidVersion")
                }
                sql += " AND version = ?"
                params.append(.text(version))
            }
            let rows = try await self.db.query(sql + " LIMIT 2", params: params)
            guard rows.count <= 1 else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "model.detail.versionRequired")
            }
            guard let row = rows.first, case .text(let ver) = row[0], case .text(let sha) = row[1], case .text(let st) = row[2] else {
                return .failure(requestId: req.requestId, code: "NOT_FOUND", messageKey: "model.notFound")
            }
            return .success(requestId: req.requestId, result: ["modelId": mid, "version": ver, "sha256": sha, "state": st])
        }

        await router.registerHandler(for: "model.history") { [self] req in
            let filterID = req.jsonPayload?["modelId"]?.string ?? req.payload["modelId"]
            let models = try await self.listModels().filter { m in
                guard let filterID, !filterID.isEmpty else { return true }
                return m["modelId"] == filterID
            }
            let encoded = (try? CanonicalJSON.serialize(models)) ?? "[]"
            return .success(requestId: req.requestId, result: ["count": String(models.count), "historyJson": encoded])
        }
    }
}
