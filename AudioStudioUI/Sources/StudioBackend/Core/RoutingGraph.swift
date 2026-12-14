import Foundation

public enum RoutingValidationError: Error { case cycle }

/// Shared by mutation preflight and snapshot compilation; every endpoint must already be owned.
public enum RoutingGraph {
    public static func validate(archive: ProjectArchive) throws {
        func id(_ row: [String: SQLiteValue], _ key: String) throws -> String {
            guard case .text(let value) = row[key] else { throw DatabaseError.integrityCheckFailed("routing.\(key)") }; return value
        }
        let tracks = archive.tables["tracks"] ?? [], buses = archive.tables["buses"] ?? []
        let nodes = Set(try (tracks + buses).map { try id($0, "id") })
        var edges = try tracks.map { (try id($0, "id"), try id($0, "bus_id")) }
        for row in buses {
            if case .text(let parent) = row["parent_id"] { edges.append((try id(row, "id"), parent)) }
        }
        for row in archive.tables["routing_edges"] ?? [] {
            let document = try JSONValue.decode(Data(try id(row, "document").utf8))
            if document["enabled"] == .bool(false) { continue }
            guard let source = document["sourceId"]?.string ?? document["src"]?.string,
                  let destination = document["destId"]?.string ?? document["dst"]?.string else { throw DatabaseError.integrityCheckFailed("routing.endpoints") }
            edges.append((source, destination))
        }
        try validate(nodes: nodes, edges: edges)
    }

    public static func validate(nodes: Set<String>, edges: [(String, String)]) throws {
        var incoming = Dictionary(uniqueKeysWithValues: nodes.map { ($0, 0) })
        var adjacent: [String: Set<String>] = [:]
        for (source, destination) in edges {
            guard nodes.contains(source), nodes.contains(destination) else { throw DatabaseError.scopeMismatch }
            if adjacent[source, default: []].insert(destination).inserted { incoming[destination, default: 0] += 1 }
        }
        var ready = incoming.filter { $0.value == 0 }.map(\.key)
        var index = 0
        while index < ready.count {
            let source = ready[index]; index += 1
            for destination in adjacent[source] ?? [] {
                incoming[destination, default: 0] -= 1
                if incoming[destination] == 0 { ready.append(destination) }
            }
        }
        guard ready.count == nodes.count else { throw RoutingValidationError.cycle }
    }
}
