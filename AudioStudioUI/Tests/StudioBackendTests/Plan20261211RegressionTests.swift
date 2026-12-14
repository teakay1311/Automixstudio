import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend

@MainActor
final class Plan20261211RegressionTests: XCTestCase {
    func testA17NotificationWritesRollBackWhenTheirDedupReceiptFails() async throws {
        for command in ["notification.read", "notification.readAll", "notification.dismiss"] {
            let (db, router) = try await fixture()
            try await db.execute("INSERT INTO notifications(id,code,dedup_key,read,timestamp,document) VALUES('qa-note','qa','qa-note',0,'2026-12-11T00:00:00Z','{}')")
            try await db.execute("CREATE TRIGGER fail_notification_receipt BEFORE INSERT ON request_dedup WHEN NEW.idempotency_key='notification-failure' BEGIN SELECT RAISE(ABORT,'QA dedup failure'); END")
            let payload: [String: JSONValue] = command == "notification.readAll" ? [:] : ["notificationId": .string("qa-note")]
            let reply = await router.dispatch(IPCRequestEnvelope(command: command, idempotencyKey: "notification-failure", jsonPayload: payload))
            XCTAssertFalse(reply.ok)
            let rows = try await db.query("SELECT id,read,document FROM notifications WHERE id='qa-note'")
            XCTAssertEqual(rows, [[.text("qa-note"), .int(0), .text("{}")]], command)
        }
    }

    func testB15ExportDestinationRejectsTruncatedOrTraversingNames() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ExportNameQA-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SecurityBookmarkStore()
        let token = await store.registerURL(directory)
        for name in ["", ".", "..", "../outside.wav", "sub/file.wav", "sub\\file.wav", "mix.wav\0suffix"] {
            let result = await store.resolveExportDestination(token: token, filename: name)
            XCTAssertNil(result, "Unsafe export filename: \(name.debugDescription)")
        }
        let valid = await store.resolveExportDestination(token: token, filename: "Mix 01.wav")
        XCTAssertEqual(valid?.lastPathComponent, "Mix 01.wav")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    private func fixture() async throws -> (DatabaseStore, IPCCommandRouter) {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("PlanRegression-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup"))
        let response = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(response.ok)
        try await db.executeBatch([
            ("INSERT INTO assets VALUES('asset','A',?,?,'{}')", [.text(String(repeating: "a", count: 64)), .text(root.appendingPathComponent("source.wav").path)]),
            ("INSERT INTO buses VALUES('bus','A',NULL,'{}')", []),
            ("INSERT INTO tracks VALUES('track','A','asset','bus','{}')", []),
            ("INSERT INTO effects VALUES('effect','A','track',NULL,?)", [.text(#"{"type":"gain","mode":"manual","params":{"gain.db":-6},"locks":{},"bands":[]}"#)])
        ])
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        await ModelManager(db: db, bridge: bridge).registerHandlers(on: router)
        return (db, router)
    }

    func testA17RenameKeepsRenderMetadataAndJSONRevisionMatchesColumn() async throws {
        let (db, router) = try await fixture()
        try await db.execute("UPDATE projects SET document=json_set(document,'$.currentVersionId','rendered','$.renderStale',json('false'),'$.customField','keep') WHERE id='A'")
        let request = IPCRequestEnvelope(command: "project.rename", projectId: "A", expectedRevision: 0, idempotencyKey: "rename", jsonPayload: ["name": .string("Renamed")])
        let first = await router.dispatch(request)
        XCTAssertTrue(first.ok)
        let replay = await router.dispatch(request)
        XCTAssertTrue(replay.ok)
        let rows = try await db.query("SELECT revision,json_extract(document,'$.revision'),json_extract(document,'$.currentVersionId'),json_extract(document,'$.renderStale'),json_extract(document,'$.customField') FROM projects WHERE id='A'")
        XCTAssertEqual(rows.first, [.int(1), .int(1), .text("rendered"), .int(0), .text("keep")])
    }

    func testA03LegacyDeleteWithoutConfirmationCannotRemoveProject() async throws {
        let (db, router) = try await fixture()
        let response = await router.dispatch(IPCRequestEnvelope(command: "project.delete", projectId: "A", expectedRevision: 0, idempotencyKey: "delete", jsonPayload: [:]))
        XCTAssertFalse(response.ok)
        let rows = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(rows.first, [.int(0)])
    }

    func testA03EffectResetRejectsFakeConfirmationWithoutMutation() async throws {
        let (db, router) = try await fixture()
        let response = await router.dispatch(IPCRequestEnvelope(command: "effect.reset", projectId: "A", expectedRevision: 0, idempotencyKey: "reset", jsonPayload: ["effectId": .string("effect"), "confirmationToken": .string("fake")]))
        XCTAssertFalse(response.ok)
        let rows = try await db.query("SELECT json_extract(document,'$.params.\"gain.db\"') FROM effects WHERE id='effect'")
        XCTAssertEqual(rows.first, [.int(-6)])
    }

    private func removal(_ router: IPCCommandRouter, version: String? = "2", key: String = UUID().uuidString) async throws -> IPCRequestEnvelope {
        let row = ["modelId": "QA", "version": "2", "sha256": "b", "state": "verified", "document": "{}"]
        let token = await router.securityStore.registerConfirmation(action: "model.remove", entityID: "QA",
            contentHash: try ModelManager.removalHash(row))
        var payload: [String: JSONValue] = ["modelId": .string("QA"), "confirmationToken": .string(token)]
        if let version { payload["version"] = .string(version) }
        return IPCRequestEnvelope(command: "model.remove", idempotencyKey: key, jsonPayload: payload)
    }

    func testVersionedRemovalProtectsSiblingsAndReplaysReceipt() async throws {
        let (db, router) = try await fixture()
        try await db.execute("INSERT INTO model_versions VALUES('QA','1','a','verified','{}'),('QA','2','b','verified','{}')")
        for version in [nil, "1", "", " ", "missing"] as [String?] {
            let reply = await router.dispatch(try await removal(router, version: version))
            XCTAssertFalse(reply.ok)
        }
        try await db.execute("INSERT INTO snapshots VALUES('s','A',1,'{}')")
        try await db.execute("INSERT INTO jobs VALUES('j','s',NULL,'running',1,'{}')")
        try await db.execute("INSERT INTO job_models VALUES('j','QA','2')")
        let busy = await router.dispatch(try await removal(router))
        XCTAssertFalse(busy.ok)
        try await db.execute("UPDATE job_models SET version='1'")
        let request = try await removal(router, key: "remove-2")
        let success = await router.dispatch(request)
        XCTAssertTrue(success.ok, "\(String(describing: success.error))")
        let replay = await router.dispatch(request)
        XCTAssertTrue(replay.ok)
        let rows = try await db.query("SELECT state FROM model_versions ORDER BY version")
        XCTAssertEqual(rows, [[.text("verified")], [.text("notInstalled")]])
        let receipts = try await db.query("SELECT idempotency_key FROM request_dedup WHERE idempotency_key='remove-2'")
        XCTAssertEqual(receipts, [[.text("remove-2")]])
    }

    func testVersionedRemovalRejectsStaleContentAndRollsBackFailedReceipt() async throws {
        let (db, router) = try await fixture()
        try await db.execute("INSERT INTO model_versions VALUES('QA','2','b','verified','{}')")
        for field in ["sha256='c'", "state='ready'", "document='{\"size\":1}'"] {
            let request = try await removal(router)
            try await db.execute("UPDATE model_versions SET \(field)")
            let rejected = await router.dispatch(request)
            XCTAssertFalse(rejected.ok)
            try await db.execute("UPDATE model_versions SET sha256='b',state='verified',document='{}'")
        }
        try await db.execute("CREATE TRIGGER fail_remove BEFORE INSERT ON request_dedup WHEN NEW.idempotency_key='fail-remove' BEGIN SELECT RAISE(ABORT,'QA failure'); END")
        let failed = await router.dispatch(try await removal(router, key: "fail-remove"))
        XCTAssertFalse(failed.ok)
        let rows = try await db.query("SELECT state FROM model_versions")
        XCTAssertEqual(rows, [[.text("verified")]])
        let legacy = await router.dispatch(try await removal(router, version: nil))
        XCTAssertTrue(legacy.ok)
    }

    func testVersionedConcurrentRemovalCommitsOnce() async throws {
        let (db, router) = try await fixture()
        try await db.execute("INSERT INTO model_versions VALUES('QA','2','b','verified','{}')")
        let a = try await removal(router, key: "remove-a")
        let b = try await removal(router, key: "remove-b")
        async let first = router.dispatch(a)
        async let second = router.dispatch(b)
        let results = await [first, second]
        XCTAssertEqual(results.filter { $0.ok }.count, 1)
        let rows = try await db.query("SELECT state FROM model_versions")
        XCTAssertEqual(rows, [[.text("notInstalled")]])
    }

    func testModelIdentifiersRejectNULBeforeDispatchOrReceipt() async throws {
        let (db, router) = try await fixture()
        let receipts = try await db.query("SELECT COUNT(*) FROM request_dedup")
        for name in ["install", "pause", "resume", "cancel", "verify", "update", "remove", "repair", "detail", "history"] {
            let command = "model." + name
            await router.registerHandler(for: command) { request in
                XCTFail("Invalid identifier reached \(command)")
                return .success(requestId: request.requestId, result: [:])
            }
            for field in ["modelId", "version"] {
                for value in ["\0QA", "Q\0A", "QA\0"] {
                    var payload = ["modelId": "QA", "version": "2"]
                    payload[field] = value
                    let keys: [String?] = ["detail", "history"].contains(name) ? [nil, "probe"] : ["probe"]
                    for key in keys {
                        for request in [
                            IPCRequestEnvelope(command: command, idempotencyKey: key, payload: payload),
                            IPCRequestEnvelope(command: command, idempotencyKey: key, jsonPayload: payload.mapValues(JSONValue.string))
                        ] {
                            let reply = await router.dispatch(request)
                            XCTAssertEqual(reply.requestId, request.requestId)
                            XCTAssertEqual(reply.error?.code, "INVALID_ARGUMENT", command)
                            XCTAssertEqual(reply.error?.messageKey, "ipc.invalidPayload", command)
                            XCTAssertNil(reply.result)
                        }
                    }
                }
            }
        }
        let after = try await db.query("SELECT COUNT(*) FROM request_dedup")
        XCTAssertEqual(after, receipts)
    }

    func testModelNULRejectionPreservesTokenKeyAndLiteralBackslash() async throws {
        let (db, router) = try await fixture()
        try await db.execute("INSERT INTO model_versions VALUES('QA','2','b','verified','{}'),('QA',?,'c','ready','{}')",
                             params: [.text(#"2\0x"#)])
        let literal = await router.dispatch(IPCRequestEnvelope(command: "model.detail", payload: ["modelId": "QA", "version": #"2\0x"#]))
        XCTAssertEqual(literal.result?["sha256"], "c")
        let valid = try await removal(router, key: "same-key")
        var invalid = valid.payload
        invalid["version"] = "2\0x"
        let refused = await router.dispatch(IPCRequestEnvelope(command: valid.command, idempotencyKey: valid.idempotencyKey, payload: invalid))
        XCTAssertEqual(refused.error?.code, "INVALID_ARGUMENT")
        let before = try await db.query("SELECT state FROM model_versions ORDER BY version")
        XCTAssertEqual(before, [[.text("verified")], [.text("ready")]])
        let accepted = await router.dispatch(valid)
        XCTAssertTrue(accepted.ok)
        let after = try await db.query("SELECT state FROM model_versions ORDER BY version")
        XCTAssertEqual(after, [[.text("notInstalled")], [.text("ready")]])
        let receipts = try await db.query("SELECT COUNT(*) FROM request_dedup WHERE idempotency_key='same-key'")
        XCTAssertEqual(receipts, [[.int(1)]])
    }

    func testVersionedDetailAcrossBothIPCFormats() async throws {
        let (db, router) = try await fixture()
        try await db.execute("INSERT INTO model_versions VALUES('QA','2','b','notInstalled','{}'),('QA','1','a','verified','{}'),('Other','1','c','ready','{}')")
        let sql = "SELECT * FROM model_versions ORDER BY model_id, version"
        let before = try await db.query(sql)
        for typed in [true, false] {
            func request(_ id: String, _ version: String? = nil) -> IPCRequestEnvelope {
                var values = ["modelId": id]
                values["version"] = version
                return typed ? IPCRequestEnvelope(command: "model.detail", jsonPayload: values.mapValues(JSONValue.string))
                    : IPCRequestEnvelope(command: "model.detail", payload: values)
            }
            for (id, version, sha, status) in [("QA", "1", "a", "verified"), ("QA", "2", "b", "notInstalled"), ("Other", "1", "c", "ready")] {
                let reply = await router.dispatch(request(id, id == "Other" ? nil : version))
                XCTAssertEqual(reply.result, ["modelId": id, "version": version, "sha256": sha, "state": status])
            }
            for invalid in [request("QA"), request("QA", ""), request("QA", "  "), request(" ")] {
                let reply = await router.dispatch(invalid)
                XCTAssertEqual(reply.error?.code, "INVALID_ARGUMENT")
            }
            for missing in [request("absent"), request("QA", "absent")] {
                let reply = await router.dispatch(missing)
                XCTAssertEqual(reply.error?.code, "NOT_FOUND")
            }
        }
        let wrongType = await router.dispatch(IPCRequestEnvelope(command: "model.detail", jsonPayload: ["modelId": .string("QA"), "version": .integer(1)]))
        XCTAssertEqual(wrongType.error?.code, "INVALID_ARGUMENT")
        for (command, field) in [("model.list", "modelsJson"), ("model.history", "historyJson")] {
            let payload: [String: JSONValue] = command == "model.list" ? [:] : ["modelId": .string("QA")]
            let response = await router.dispatch(IPCRequestEnvelope(command: command, jsonPayload: payload))
            let raw = try XCTUnwrap(response.result?[field])
            let rows = try JSONDecoder().decode([[String: String]].self, from: Data(raw.utf8))
            XCTAssertEqual(rows.count, command == "model.list" ? 3 : 2)
            for row in rows {
                let id = try XCTUnwrap(row["modelId"])
                let version = try XCTUnwrap(row["version"])
                let detail = await router.dispatch(IPCRequestEnvelope(command: "model.detail", payload: ["modelId": id, "version": version]))
                XCTAssertEqual(detail.result, row.filter { $0.key != "document" })
            }
        }
        let after = try await db.query(sql)
        XCTAssertEqual(before, after)
    }

    func testAmbiguousModelRemovalNeverUpdatesSiblings() async throws {
        let (db, router) = try await fixture()
        try await db.execute("INSERT INTO model_versions VALUES('QA','1','a','verified','{}'),('QA','2','b','verified','{}')")
        let token = await router.securityStore.registerConfirmation(action: "model.remove", entityID: "QA", contentHash: "QA")
        let response = await router.dispatch(IPCRequestEnvelope(command: "model.remove", idempotencyKey: "ambiguous", jsonPayload: ["modelId": .string("QA"), "confirmationToken": .string(token)]))
        XCTAssertFalse(response.ok)
        let rows = try await db.query("SELECT state FROM model_versions ORDER BY version")
        XCTAssertEqual(rows, [[.text("verified")], [.text("verified")]])
    }

    func testA03ModelRemoveRejectsFakeConfirmationWithoutMutation() async throws {
        let (db, router) = try await fixture()
        try await db.execute("INSERT INTO model_versions VALUES('model','1',?,'ready','{}')", params: [.text(String(repeating: "b", count: 64))])
        let response = await router.dispatch(IPCRequestEnvelope(command: "model.remove", idempotencyKey: "remove", jsonPayload: ["modelId": .string("model"), "confirmationToken": .string("fake")]))
        XCTAssertFalse(response.ok)
        let rows = try await db.query("SELECT state FROM model_versions WHERE model_id='model'")
        XCTAssertEqual(rows.first, [.text("ready")])
    }

    func testA03ConfirmedEffectResetStillReplaysWithoutAnotherMutation() async throws {
        let (db, router) = try await fixture()
        let token = await router.securityStore.registerConfirmation(action: "effect.reset", entityID: "effect", contentHash: "A")
        let request = IPCRequestEnvelope(command: "effect.reset", projectId: "A", expectedRevision: 0, idempotencyKey: "confirmed-reset", jsonPayload: ["effectId": .string("effect"), "confirmationToken": .string(token)])
        let first = await router.dispatch(request)
        let replay = await router.dispatch(request)
        XCTAssertTrue(first.ok)
        XCTAssertTrue(replay.ok)
        XCTAssertEqual(first.result, replay.result)
        let rows = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(rows.first, [.int(1)])
    }

    func testA03ConfirmationCannotAuthorizeAnotherRequestAfterCommit() async throws {
        let (db, router) = try await fixture()
        let token = await router.securityStore.registerConfirmation(action: "effect.reset", entityID: "effect", contentHash: "A")
        let first = await router.dispatch(IPCRequestEnvelope(command: "effect.reset", projectId: "A", expectedRevision: 0, idempotencyKey: "first-reset", jsonPayload: ["effectId": .string("effect"), "confirmationToken": .string(token)]))
        XCTAssertTrue(first.ok)
        let second = await router.dispatch(IPCRequestEnvelope(command: "effect.reset", projectId: "A", expectedRevision: 1, idempotencyKey: "another-reset", jsonPayload: ["effectId": .string("effect"), "confirmationToken": .string(token)]))
        XCTAssertFalse(second.ok)
        let rows = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(rows.first, [.int(1)])
    }

    func testA04SnapshotKeepsStatePerEffectInstance() async throws {
        let (db, _) = try await fixture()
        let root = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("artifacts").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fingerprint = String(repeating: "c", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog VALUES('plugin','qa-plugin','VST3','/tmp/QA.vst3','{}')", []),
            ("INSERT INTO plugin_installations VALUES('installation','plugin','/tmp/QA.vst3',?,'present','manual','manual_only','completed',0,0,'{}')", [.text(fingerprint)])
        ])
        for (index, effectID) in ["effect", "other-effect"].enumerated() {
            let bytes = Data("state-\(index)".utf8), artifactID = "state-\(index)", hash = CanonicalJSON.sha256Hex(data: Data("state-\(index)".utf8))
            try bytes.write(to: root.appendingPathComponent(artifactID + ".bin"))
            let pin: [String: JSONValue] = ["pluginId": .string("plugin"), "installationId": .string("installation"), "fingerprint": .string(fingerprint), "environmentHash": .string(String(repeating: "d", count: 64)), "format": .string("VST3"), "stateArtifactId": .string(artifactID), "stateHash": .string(hash)]
            let doc = try CanonicalJSON.serialize(JSONValue.object(["type": .string("external_plugin"), "mode": .string("manual"), "pluginPin": .object(pin)]).foundation)
            if index == 0 { try await db.execute("UPDATE effects SET document=? WHERE id=?", params: [.text(doc), .text(effectID)]) }
            else { try await db.execute("INSERT INTO effects VALUES(?,'A','track',NULL,?)", params: [.text(effectID), .text(doc)]) }
            try await db.executeBatch([
                ("INSERT INTO artifacts VALUES(?,?,?,'plugin_state',?,'ready')", [.text(artifactID), .text(hash), .text(artifactID + ".bin"), .int(Int64(bytes.count))]),
                ("INSERT INTO plugin_effect_pins VALUES(?,'installation',NULL,?,'{}')", [.text(effectID), .text(artifactID)])
            ])
        }
        let archive = try await db.projectArchive(projectID: "A")
        let snapshot = try ProjectSnapshot.build(archive: archive, intentJSON: nil, artifactsRoot: root)
        let first = URL(fileURLWithPath: try XCTUnwrap(snapshot.pluginSources["effect:effect"]?["statePath"]))
        let second = URL(fileURLWithPath: try XCTUnwrap(snapshot.pluginSources["effect:other-effect"]?["statePath"]))
        XCTAssertEqual(first.resolvingSymlinksInPath(), root.appendingPathComponent("state-0.bin").resolvingSymlinksInPath())
        XCTAssertEqual(second.resolvingSymlinksInPath(), root.appendingPathComponent("state-1.bin").resolvingSymlinksInPath())
        XCTAssertNil(snapshot.pluginSources["installation"]?["statePath"])
    }
}
