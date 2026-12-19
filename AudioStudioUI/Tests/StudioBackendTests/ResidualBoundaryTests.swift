import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend

final class ResidualBoundaryTests: XCTestCase {
    func testSourceParameterMergeContractAndRawLayout() throws {
        let root = RegistryLoader.locateRepoRoot()
        for kind in ["offset_phase", "parallel_compression"] {
            let key = kind + ".source"
            func document(_ legacy: JSONValue?, modern: JSONValue? = nil) -> JSONValue {
                var fields: [String: JSONValue] = ["type": .string(kind)]
                fields["paramsJson"] = legacy; fields["params"] = modern
                return .object(fields)
            }
            for legacy in [nil, JSONValue.null, .string("{}")] {
                XCTAssertEqual(try NativeEffectState.mergedParameters(document(legacy), strictContainers: true), [:])
                XCTAssertNoThrow(try NativeEffectState.read(document(legacy), repoRoot: root))
            }
            for source in [JSONValue.null, .string("null"), .string("key")] {
                let legacy = JSONValue.string(try CanonicalJSON.serialize([key: source.foundation]))
                XCTAssertEqual(try NativeEffectState.mergedParameters(document(legacy), strictContainers: true)[key], source)
                for modern in [JSONValue.null, .string("modern")] {
                    XCTAssertEqual(try NativeEffectState.mergedParameters(document(legacy, modern: .object([key: modern])), strictContainers: true)[key], modern)
                }
            }
            for legacy in [JSONValue.string("null"), .string("[]"), .string("1"), .string("true"), .string(""), .string("  "), .string("{"), .array([]), .object([:]), .bool(false), .integer(3)] {
                XCTAssertThrowsError(try NativeEffectState.read(document(legacy, modern: .object([key: .null])), repoRoot: root)) {
                    XCTAssertEqual($0.localizedDescription, "effect.invalidParameters")
                }
            }
            for modern in [JSONValue.null, .string("{}"), .array([]), .bool(false)] {
                XCTAssertThrowsError(try NativeEffectState.mergedParameters(document(.null, modern: modern), strictContainers: true))
            }
        }
        // Merge-only must never inject EQ bands or normalize root state into raw params.
        let eq: JSONValue = .object(["type": .string("parametric_eq"), "params": .object([:]), "bands": .array([])])
        XCTAssertNil(try NativeEffectState.mergedParameters(eq)["bands"])
        XCTAssertEqual(try NativeEffectState.read(eq, repoRoot: root)["params"]?["bands"], .array([]))
    }

    func testLegacyDSPSourceUsesCanonicalParamsAndStrictness() throws {
        for kind in ["offset_phase", "parallel_compression"] {
            func archive(_ source: String?, mode: String = "manual", modern: JSONValue? = nil) throws -> ProjectArchive {
                var document: [String: JSONValue] = ["type": .string(kind), "mode": .string(mode)]
                if let source { document["paramsJson"] = .string(try CanonicalJSON.serialize([kind + ".source": source])) }
                if let modern { document["params"] = .object([kind + ".source": modern]) }
                return ProjectArchive(tables: [
                    "tracks": [["id": .text("track"), "bus_id": .text("master")], ["id": .text("key"), "bus_id": .text("master")]],
                    "buses": [["id": .text("master"), "parent_id": .null]],
                    "effects": [["id": .text("fx"), "target_track_id": .text("track"), "document": .text(try CanonicalJSON.serialize(document.mapValues(\.foundation)))]]
                ])
            }
            for source in [nil, "key"] { XCTAssertNoThrow(try RoutingGraph.validateDSPBindings(archive: archive(source))) }
            for source in ["missing", "track"] {
                XCTAssertThrowsError(try RoutingGraph.validateDSPBindings(archive: archive(source)))
                XCTAssertNoThrow(try RoutingGraph.validateDSPBindings(archive: archive(source), strictEffects: []))
                XCTAssertNoThrow(try RoutingGraph.validateDSPBindings(archive: archive(source, mode: "off")))
            }
            XCTAssertThrowsError(try RoutingGraph.validateDSPBindings(archive: archive("master"), strictEffects: []))
            XCTAssertNoThrow(try RoutingGraph.validateDSPBindings(archive: archive("missing", modern: .null)))
            XCTAssertNoThrow(try RoutingGraph.validateDSPBindings(archive: archive("missing", modern: .string("key"))))
        }
    }

    func testBackendStampFailuresAreDomainErrorsAndValidStampUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("backend-boundary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = root.appendingPathComponent("rubberband"), library = root.appendingPathComponent("libsndfile.1.dylib"), manifest = root.appendingPathComponent("backend.json")
        func restore() throws -> JSONValue {
            try Data("binary".utf8).write(to: binary); try Data("library".utf8).write(to: library)
            let info: JSONValue = .object(["id": .string("fixture"), "version": .string("4.0.0+automix.1"), "dspRevision": .integer(4),
                "binarySHA256": .string(try CanonicalJSON.sha256Hex(fileAt: binary)), "librarySHA256": .string(try CanonicalJSON.sha256Hex(fileAt: library))])
            try Data(CanonicalJSON.serialize(info.foundation).utf8).write(to: manifest)
            return info
        }
        XCTAssertThrowsError(try RuntimeLocator.processingBackend(candidates: [root])) {
            XCTAssertEqual($0.localizedDescription, "processing.pitchBackendUnavailable")
        }
        let valid = try restore()
        XCTAssertEqual(try RuntimeLocator.processingBackend(candidates: [root]), valid)
        for damage in ["library", "binary", "json", "type", "id", "hash", "revision"] {
            _ = try restore()
            if damage == "library" { try FileManager.default.removeItem(at: library) }
            else if damage == "binary" { try FileManager.default.removeItem(at: binary) }
            else if damage == "json" { try Data("{".utf8).write(to: manifest) }
            else {
                var values = valid.object!
                if damage == "id" { values.removeValue(forKey: "id") }
                if damage == "hash" { values["librarySHA256"] = .string("wrong") }
                if damage == "revision" { values["dspRevision"] = .integer(3) }
                let value: JSONValue = damage == "type" ? .array([]) : .object(values)
                try Data(CanonicalJSON.serialize(value.foundation).utf8).write(to: manifest)
            }
            XCTAssertThrowsError(try RuntimeLocator.processingBackend(candidates: [root]), damage) {
                XCTAssertEqual($0.localizedDescription, "processing.pitchBackendMismatch")
            }
        }
    }
}
