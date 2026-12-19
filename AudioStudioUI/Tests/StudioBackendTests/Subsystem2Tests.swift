import AVFoundation
import XCTest
@testable import StudioBackend
@testable import StudioFixtures

final class Subsystem2Tests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AutoMixSub2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    private func makeTestWav(at url: URL, freq: Double = 440.0) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let frameCount = AVAudioFrameCount(48000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        for c in 0..<2 {
            let ptr = buffer.floatChannelData![c]
            for i in 0..<Int(frameCount) {
                ptr[i] = Float(0.2 * sin(2.0 * .pi * freq * Double(i) / 48000.0))
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    @MainActor
    func testB15InvalidOutputDeviceCannotReportSuccessOrChangeSettings() async throws {
        let db = try DatabaseStore(dbURL: tempDir.appendingPathComponent("device.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: tempDir.appendingPathComponent("backup"))
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        let player = AudioPlayerService()
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let before = try await db.applicationSettings()
        let reply = await router.dispatch(IPCRequestEnvelope(command: "playback.setDevice", jsonPayload: ["deviceId": .string("automix-qa-missing-device-19d992")]))
        XCTAssertFalse(reply.ok)
        XCTAssertEqual(player.outputDeviceID, "system-default")
        let after = try await db.applicationSettings()
        XCTAssertEqual(before.revision, after.revision)
        XCTAssertEqual(before.document, after.document)
    }

    @MainActor
    func testAudioPlayerLoadSeekABAndUnderrunAdaptation() throws {
        let wavA = tempDir.appendingPathComponent("a.wav")
        let wavB = tempDir.appendingPathComponent("b.wav")
        try makeTestWav(at: wavA, freq: 440)
        try makeTestWav(at: wavB, freq: 880)

        let player = AudioPlayerService()
        try player.loadFiles(originalURL: wavA, processedURL: wavB)
        XCTAssertEqual(player.lastMeter.totalFrames, 48000)

        try player.seek(toFrame: 12000)
        XCTAssertEqual(player.lastMeter.currentFrame, 12000)

        player.selectAB(.original, loudnessMatchDB: -2.0)
        player.setMonitorGain(linear: 0.75)

        // Underrun growth: 512 -> 1024 on 2nd underrun, -> 2048 on 4th
        XCTAssertEqual(player.reportUnderrun(), 512)
        XCTAssertEqual(player.reportUnderrun(), 1024)
        XCTAssertEqual(player.reportUnderrun(), 1024)
        XCTAssertEqual(player.reportUnderrun(), 2048)

        player.handleDeviceLoss()
        XCTAssertFalse(player.isPlaying)
        player.stop()
    }

    func testWorkerSupervisorLengthPrefixedPipeRoundtrip() async throws {
        let repoRoot = RegistryLoader.locateRepoRoot()
        let pyExe = repoRoot.appendingPathComponent("AudioEngine/.venv/bin/python")
        let script = """
        import os, sys, struct, json
        tok = os.environ.get('AUDIOSTUDIO_LAUNCH_TOKEN')
        raw_len = sys.stdin.buffer.read(4)
        n = struct.unpack('<I', raw_len)[0]
        msg = json.loads(sys.stdin.buffer.read(n).decode('utf-8'))
        assert msg['launchToken'] == tok
        out = json.dumps({'ok': True, 'echo': msg['op'], 'seq': msg['seq'], 'launchToken':tok}).encode('utf-8')
        sys.stdout.buffer.write(struct.pack('<I', len(out)) + out)
        sys.stdout.buffer.flush()
        """

        let supervisor = WorkerSupervisor()
        try await supervisor.launch(executableURL: pyExe, arguments: ["-c", script])
        let reqData = try JSONSerialization.data(withJSONObject: ["op": "hello"])
        let respData = try await supervisor.sendAndReceiveData(jsonData: reqData, timeoutSeconds: 5.0)
        let resp = try XCTUnwrap(JSONSerialization.jsonObject(with: respData) as? [String: Any])
        XCTAssertEqual(resp["ok"] as? Bool, true)
        XCTAssertEqual(resp["echo"] as? String, "hello")
        await supervisor.stop()
        let running = await supervisor.isRunning
        XCTAssertFalse(running)
    }

    func testResourceAndQueueManagers() async throws {
        let rm = ResourceManager(profile: .eco) // 4 GB budget
        let acquired1 = await rm.acquireHeavyJobSlot()
        let acquired2 = await rm.acquireHeavyJobSlot()
        XCTAssertTrue(acquired1)
        XCTAssertFalse(acquired2) // Strictly 1 heavy job at a time
        await rm.releaseHeavyJobSlot()

        // Pressure checks
        let p1 = await rm.evaluatePressure(rssBytes: Int64(3.6 * 1_073_741_824), thermalState: .nominal)
        let p2 = await rm.evaluatePressure(rssBytes: Int64(3.6 * 1_073_741_824), thermalState: .nominal)
        let p3 = await rm.evaluatePressure(rssBytes: Int64(3.6 * 1_073_741_824), thermalState: .nominal)
        XCTAssertEqual(p1, .normal)
        XCTAssertEqual(p2, .normal)
        XCTAssertEqual(p3, .throttleLoad) // 3 consecutive samples >85%

        let crit = await rm.evaluatePressure(rssBytes: 100, thermalState: .critical)
        XCTAssertEqual(crit, .pauseAndUnload)

        // Queue + Router integration
        let db = try DatabaseStore(dbURL: tempDir.appendingPathComponent("q.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: tempDir.appendingPathComponent("bak"))
        let fsm = try StateMachineEngine()
        let qm = QueueManager(db: db, resourceManager: rm, fsm: fsm)
        let player = await MainActor.run { AudioPlayerService() }
        await qm.registerPlaybackAndQueueHandlers(on: router, player: player)

        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let coordinator=try ProcessingExportCoordinator(db:db,bridge:bridge)
        await coordinator.registerHandlers(on:router)
        let pause=await router.dispatch(IPCRequestEnvelope(command:"queue.pauseAll",idempotencyKey:"qa-pause",jsonPayload:[:]))
        XCTAssertTrue(pause.ok)
        let wav=tempDir.appendingPathComponent("queue.wav");try makeTestWav(at:wav)
        var projectIDs:[String]=[]
        for title in ["Song 1","Song 2"] {
            let created=await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string(title), "type": .string("beat_vocal")]))
            let id=try XCTUnwrap(created.result?["projectId"]);projectIDs.append(id)
            let imported=await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: id, revision: 0, path: wav.path, key: UUID().uuidString))
            XCTAssertTrue(imported.ok)
        }
        let template=try JSONValue.decode(Data(contentsOf:RegistryLoader.locateRepoRoot().appendingPathComponent("contracts/snapshot.example.json")))
        let added=await router.dispatch(IPCRequestEnvelope(command:"queue.add",idempotencyKey:"queue-batch",jsonPayload:["projectIds":.array(projectIDs.map(JSONValue.string)),"intent":try XCTUnwrap(template["intent"])]))
        XCTAssertTrue(added.ok,added.error?.messageKey ?? "")
        let ids=try JSONDecoder().decode([String].self,from:Data(try XCTUnwrap(added.result?["jobIdsJson"]).utf8))
        let reordered=await router.dispatch(IPCRequestEnvelope(command:"queue.reorder",idempotencyKey:"queue-reorder",jsonPayload:["orderedJobIds":.array(ids.reversed().map(JSONValue.string))]))
        XCTAssertTrue(reordered.ok)
        let reopened=QueueManager(db:db,resourceManager:rm,fsm:fsm)
        let jobs=try await reopened.listJobs()
        XCTAssertEqual(jobs.map(\.id),Array(ids.reversed()))
        try await coordinator.shutdown()
        await bridge.stopWorker()

        let abResp = await router.dispatch(IPCRequestEnvelope(command: "playback.selectAB", jsonPayload: ["side": .string("A")]))
        XCTAssertTrue(abResp.ok)
    }
}
