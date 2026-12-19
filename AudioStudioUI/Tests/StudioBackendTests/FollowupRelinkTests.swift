import Foundation
import XCTest
@testable import StudioBackend

@MainActor final class FollowupRelinkTests:XCTestCase {
    func testExactRelinkPreservesStateLocksParametersAndChainIndexAndRejectsMismatch() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("relink-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let fp=String(repeating:"a",count:64),hash=String(repeating:"b",count:64)
        let pin:JSONValue = .object(["pluginId":.string("p"),"installationId":.string("old"),"fingerprint":.string(fp),"format":.string("VST3"),"environmentHash":.string(hash),"profileId":.null,"profileHash":.null,"capabilityId":.null,"stateArtifactId":.string("state"),"stateHash":.string(hash),"nativeParams":.object(["0":.number(0.7)]),"nativeParamLocks":.array([.string("0")]),"locked":.bool(true),"required":.bool(true)])
        var table=pin.object!;table["mode"] = .string("manual");table["insertIndex"] = .integer(3)
        var document:[String:JSONValue]=["type":.string("external_plugin"),"mode":.string("manual"),"pluginPin":pin,"customRetained":.string("keep")]
        try await db.executeBatch([
            ("INSERT INTO projects VALUES('A','A','multitrack',0,48000,datetime('now'),'{}')",[]),
            ("INSERT INTO buses VALUES('master','A',NULL,'{}')",[]),
            ("INSERT INTO artifacts VALUES('state',?,'state.bin','plugin_state',4,'ready')",[.text(hash)]),
            ("INSERT INTO plugin_catalog VALUES('p','p','VST3','p','{}')",[]),
            ("INSERT INTO plugin_installations VALUES('old','p','/qa/old',?,'missing','manual','manual_only','completed',0,0,'{}')",[.text(fp)]),
            ("INSERT INTO plugin_installations VALUES('new','p','/qa/new',?,'present','manual','manual_only','completed',0,0,'{}')",[.text(fp)]),
            ("INSERT INTO plugin_installations VALUES('wrong','p','/qa/wrong',?,'present','manual','manual_only','completed',0,0,'{}')",[.text(hash)]),
            ("INSERT INTO effects VALUES('effect','A',NULL,'master',?)",[.text(try CanonicalJSON.serialize(JSONValue.object(document).foundation))]),
            ("INSERT INTO plugin_effect_pins VALUES('effect','old',NULL,'state',?)",[.text(try CanonicalJSON.serialize(JSONValue.object(table).foundation))])])
        func request(_ installation:String,_ revision:Int)->IPCRequestEnvelope {
            IPCRequestEnvelope(command:"plugin.relink",projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:["effectId":.string("effect"),"installationId":.string(installation)])
        }
        let before=try await db.projectArchive(projectID:"A").json()
        do { _=try await db.relinkPluginExactly(request("wrong",0),effectID:"effect",installationID:"wrong",projectID:"A",revision:0);XCTFail("Mismatch accepted") } catch {}
        let rejected=try await db.projectArchive(projectID:"A").json();XCTAssertEqual(rejected,before)
        let response=try await db.relinkPluginExactly(request("new",0),effectID:"effect",installationID:"new",projectID:"A",revision:0)
        XCTAssertTrue(response.ok)
        document["pluginPin"] = .object(pin.object!.merging(["installationId":.string("new")]) { _,new in new })
        let rows=try await db.query("SELECT document FROM effects WHERE id='effect'")
        guard case .text(let raw)=rows[0][0] else { return XCTFail("effect missing") }
        XCTAssertEqual(try JSONValue.decode(Data(raw.utf8)),.object(document))
        let pins=try await db.query("SELECT installation_id,profile_id,state_artifact_id,document FROM plugin_effect_pins WHERE effect_id='effect'")
        XCTAssertEqual(pins[0][0],.text("new"));XCTAssertEqual(pins[0][2],.text("state"))
        guard case .text(let pinRaw)=pins[0][3] else { return XCTFail("pin missing") }
        let preserved=try JSONValue.decode(Data(pinRaw.utf8))
        XCTAssertEqual(preserved["insertIndex"],.integer(3));XCTAssertEqual(preserved["mode"],.string("manual"));XCTAssertEqual(preserved["locked"],.bool(true));XCTAssertEqual(preserved["required"],.bool(true))
        let current=try await db.projectArchive(projectID:"A").json()
        do { _=try await db.relinkPluginExactly(request("new",0),effectID:"effect",installationID:"new",projectID:"A",revision:0);XCTFail("Stale revision accepted") } catch {}
        let after=try await db.projectArchive(projectID:"A").json();XCTAssertEqual(after,current)
        let foreignKeys=try await db.query("PRAGMA foreign_key_check");XCTAssertTrue(foreignKeys.isEmpty)
    }
}
