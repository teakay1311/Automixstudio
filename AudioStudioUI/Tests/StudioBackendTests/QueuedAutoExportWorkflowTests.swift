import Foundation
import AVFoundation
import Testing
@testable import StudioBackend

@Suite("Queued render automatically exports its committed version")
struct QueuedAutoExportWorkflowTests {
    @Test func queueAddRendersAndExportsWithoutCallingTheHelper() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("queued-auto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let db = try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db:db)
        await bridge.registerHandlers(on:router)
        let coordinator = try ProcessingExportCoordinator(db:db,bridge:bridge)
        await coordinator.registerHandlers(on:router)
        let created = await router.dispatch(IPCRequestEnvelope(command:"project.create",projectId:"A",idempotencyKey:"create",jsonPayload:["name":.string("Queued"),"type":.string("multitrack")]))
        #expect(created.ok)
        let input = root.appendingPathComponent("Lead_Vocal.wav")
        try BackendTestFixtures.writeProgram(to:input,seconds:36,seed:42)
        do {
            let reader = try AVAudioFile(forReading:input)
            let pcm = AVAudioPCMBuffer(pcmFormat:reader.processingFormat,frameCapacity:AVAudioFrameCount(reader.length))!
            try reader.read(into:pcm)
            for frame in 0..<Int(pcm.frameLength) {
                let seconds = Double(frame) / reader.processingFormat.sampleRate
                pcm.floatChannelData![0][frame] *= seconds.truncatingRemainder(dividingBy:16) < 8 ? 0.25 : 1
            }
            let writer = try AVAudioFile(forWriting:input,settings:reader.fileFormat.settings)
            try writer.write(from:pcm)
        }
        let imported = await router.dispatch(await BackendTestFixtures.importRequest(router:router,projectID:"A",revision:0,path:input.path))
        #expect(imported.ok)
        let revision = try #require(imported.result?["revision"].flatMap(Int.init))
        let current = try await db.projectIntent(projectID:"A")
        let destination = root.appendingPathComponent("automatic.wav")
        let token = await router.securityStore.registerExportDestination(destination)
        let spec: JSONValue = .object(["outputTypes":.array([.string("master")]),"format":.string("wav"),"rate":.integer(48000),"channels":.integer(2),"bitDepth":.integer(24),"destinationToken":.string(token),"filename":.string("automatic.wav"),"collisionPolicy":.string("ask")])
        let response = await router.dispatch(IPCRequestEnvelope(command:"queue.add",projectId:"A",expectedRevision:revision,idempotencyKey:"queued",jsonPayload:["projectIds":.array([.string("A")]),"intent":current.intent,"outputRequirements":.object(["enabled":.bool(true),"spec":spec])]))
        #expect(response.ok)
        let ids = try JSONDecoder().decode([String].self,from:Data(try #require(response.result?["jobIdsJson"]).utf8))
        let id = try #require(ids.first)
        let rendered = try await coordinator.waitForJob(id,projectID:"A",timeout:30)
        #expect(rendered.ok)
        var job = try await db.renderJob(id)
        for _ in 0..<200 {
            if let state = job.document["outputExport"]?["state"]?.string, state != "queued" { break }
            try await Task.sleep(for:.milliseconds(100))
            job = try await db.renderJob(id)
        }
        let version = try #require(job.document["versionId"]?.string)
        #expect(["completed","partial"].contains(job.state))
        let attempts = try await db.query("SELECT id,version_id,json_extract(document,'$.state') FROM exports")
        #expect(attempts.count == 1)
        #expect(attempts.first?[0] == .text("auto-"+id))
        #expect(attempts.first?[1] == .text(version))
        let qc = try await db.query("SELECT document FROM qc_reports WHERE version_id=?",params:[.text(version)])
        print("QUEUED_AUTO_EXPORT", id, version, job.document["outputExport"] ?? .null, qc)
        #expect(job.document["result"]?["qcOverall"] == .string("PASS"))
        #expect(job.document["outputExport"]?["state"] == .string("completed"))
        #expect(FileManager.default.fileExists(atPath:destination.path))
        let unchanged = try await db.projectIntent(projectID:"A")
        #expect(unchanged.revision == revision)
        try await coordinator.shutdown()
    }
}
