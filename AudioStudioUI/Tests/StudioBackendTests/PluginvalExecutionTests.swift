import Darwin
import Foundation
import XCTest
@testable import StudioBackend

@MainActor
final class PluginvalExecutionTests: XCTestCase {
    private func stub(mode: String) throws -> (PluginvalAdapter, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PluginvalQA-\(UUID().uuidString)")
        let path = root.appendingPathComponent("NativeWorkers/build_pluginval/pluginval_build/pluginval_artefacts/Release/pluginval.app/Contents/MacOS/pluginval")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/usr/bin/env python3
        import os,sys,time
        from pathlib import Path
        if os.getpgrp()!=os.getpid():os.setpgid(0,0)
        Path('\(root.appendingPathComponent("pid").path)').write_text(str(os.getpid()))
        if '\(mode)'=='chatty':
            sys.stdout.buffer.write(b'x'*200000)
            sys.stdout.buffer.flush()
            sys.stderr.buffer.write(b'y'*200000)
            sys.stderr.buffer.flush()
            print('validation-complete')
        else:time.sleep(30)
        """
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        return (PluginvalAdapter(repoRoot: root), root)
    }

    func testB29LargeOutputDoesNotBlockValidation() async throws {
        let (adapter, root) = try stub(mode: "chatty")
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await adapter.validate(pluginPath: root.appendingPathComponent("qa.vst3").path, timeoutSeconds: 1)
        XCTAssertTrue(result.passed, result.outputSummary)
        XCTAssertTrue(result.outputSummary.contains("validation-complete"))
        XCTAssertLessThanOrEqual(result.outputSummary.utf8.count, 5000)
    }

    func testB29CancelledValidationReapsItsProcess() async throws {
        let (adapter, root) = try stub(mode: "sleep")
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { await adapter.validate(pluginPath: root.appendingPathComponent("qa.vst3").path, timeoutSeconds: 30) }
        let file = root.appendingPathComponent("pid"), deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: file.path), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let pid = try XCTUnwrap(Int32(try String(contentsOf: file, encoding: .utf8)))
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        task.cancel()
        let result = await task.value
        XCTAssertFalse(result.passed)
        XCTAssertEqual(kill(pid, 0), -1, "Cancelled validator process must not remain alive")
        XCTAssertEqual(errno, ESRCH)
    }

    func testB06PinnedValidatorRejectsMissingPluginWithoutCLIParseError() async throws {
        let adapter = PluginvalAdapter()
        guard await adapter.locateBinary() != nil else { throw XCTSkip("Pinned pluginval not built") }
        let result = await adapter.validate(pluginPath: "/private/tmp/automix-remediation-20261211/qa/missing.vst3", timeoutSeconds: 2)
        XCTAssertFalse(result.passed)
        XCTAssertFalse(result.outputSummary.contains("argument was not expected"), result.outputSummary)
        XCTAssertNotEqual(result.exitCode, 109)
    }
}
