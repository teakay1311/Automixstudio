import Foundation
import Testing
@testable import StudioBackend
import StudioFixtures

@Suite("Subsystem 4 — Mix, Master, QC, Export & ModelManager")
struct Subsystem4Tests {
    @Test func testEndToEndMixMasterQCExportAndModelVerify() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("s4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let db = try DatabaseStore(dbURL: tmp.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: tmp.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        let proc = try ProcessingExportCoordinator(db: db, bridge: bridge)
        let models = ModelManager(db: db, bridge: bridge)

        await bridge.registerHandlers(on: router)
        await proc.registerHandlers(on: router)
        await models.registerHandlers(on: router)

        let voxURL = tmp.appendingPathComponent("vox.wav")
        let instURL = tmp.appendingPathComponent("inst.wav")
        try BackendTestFixtures.writeProgram(to:voxURL,seconds:1,seed:42)
        try BackendTestFixtures.writeProgram(to:instURL,seconds:1,seed:123)

        let created=await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Render and export QA"), "type": .string("beat_vocal")]))
        let pid=try #require(created.result?["projectId"])
        for (index,path) in [voxURL.path,instURL.path].enumerated() {
            let imported=await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: pid, revision: index, path: path, key: UUID().uuidString))
            #expect(imported.ok)
        }
        let sourceHashes=try [voxURL,instURL].map { try CanonicalJSON.sha256Hex(fileAt:$0) }
        let ack=await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: pid, expectedRevision: 2, idempotencyKey: "render", jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "natural")]))
        #expect(ack.ok)
        let jobID=try #require(ack.result?["jobId"])
        let rendered=try await proc.waitForJob(jobID,projectID:pid,timeout:30)
        #expect(rendered.ok)
        let masterOut=try #require(rendered.result?["masterOutputPath"])
        #expect(FileManager.default.fileExists(atPath:masterOut))
        let versionID=try #require(rendered.result?["versionId"])
        let mp3URL=tmp.appendingPathComponent("final.mp3")
        let exportRequest=try await BackendTestFixtures.reviewedExport(router:router,db:db,projectID:pid,versionID:versionID,destination:mp3URL)
        let expResp=await router.dispatch(exportRequest)
        #expect(expResp.ok)
        #expect(expResp.result?["verified"]=="true")
        #expect(FileManager.default.fileExists(atPath:mp3URL.path))
        #expect(try [voxURL,instURL].map { try CanonicalJSON.sha256Hex(fileAt:$0) } == sourceHashes)

        // Model list & fallback
        let recResp = await router.dispatch(IPCRequestEnvelope(command: "model.installRecommended", idempotencyKey: UUID().uuidString, jsonPayload: [:]))
        #expect(recResp.ok)
        #expect(recResp.result?["mode"] == "dsp_fallback")

        try await proc.shutdown()
        await bridge.stopWorker()
    }

}
