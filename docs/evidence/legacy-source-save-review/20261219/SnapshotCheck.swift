import Foundation
import StudioBackend
@main struct SnapshotCheck {
    static func main() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/automix-legacy-save-review-20261219")
        let matrix = try JSONValue.decode(Data(contentsOf: root.appendingPathComponent("qa/legacy-save-matrix.json")))
        let db = try DatabaseStore(dbURL: URL(fileURLWithPath: matrix["qaDatabase"]!.string!))
        var result: [[String: Any]] = []
        for row in try await db.query("SELECT hash,document FROM snapshots ORDER BY hash") {
            guard case .text(let stored) = row[0], case .text(let raw) = row[1], var doc = try JSONValue.decode(Data(raw.utf8)).object else { fatalError("Invalid snapshot row") }
            let embedded = doc.removeValue(forKey: "snapshotHash")?.string
            let computed = try CanonicalJSON.sha256Hex(of: JSONValue.object(doc).foundation)
            precondition(stored == embedded && stored == computed)
            result.append(["storedHash": stored, "embeddedHash": embedded!, "recomputedCanonicalHash": computed, "matches": true])
        }
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: root.appendingPathComponent("snapshot-hash-checks.json"))
        print("SNAPSHOT_CANONICAL_HASH \(result.count)/\(result.count) passed (snapshotHash excluded from hash input as specified)")
    }
}
