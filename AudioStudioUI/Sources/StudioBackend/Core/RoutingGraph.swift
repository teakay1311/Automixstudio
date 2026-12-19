import Foundation
import StudioFixtures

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

extension RoutingGraph {
    /// Parameter references add scheduling dependencies without becoming audible sends.
    static func validateDSPBindings(archive:ProjectArchive,repoRoot:URL=RegistryLoader.locateRepoRoot(),strictEffects:Set<String>?=nil) throws {
        let tracks=archive.tables["tracks"] ?? [],buses=archive.tables["buses"] ?? []
        let nodes=Set((tracks+buses).compactMap { row -> String? in if case .text(let id)=row["id"] { return id };return nil })
        var edges:[(String,String)]=[]
        for row in tracks { if case .text(let id)=row["id"],case .text(let bus)=row["bus_id"] { edges.append((id,bus)) } }
        for row in buses { if case .text(let id)=row["id"],case .text(let parent)=row["parent_id"] { edges.append((id,parent)) } }
        for row in archive.tables["routing_edges"] ?? [] {
            if case .text(let raw)=row["document"] {
                let d=try JSONValue.decode(Data(raw.utf8))
                if d["enabled"] != .bool(false),let source=d["sourceId"]?.string ?? d["src"]?.string,let target=d["destId"]?.string ?? d["dst"]?.string { edges.append((source,target)) }
            }
        }
        for row in archive.tables["effects"] ?? [] {
            guard case .text(let raw)=row["document"],case .text(let effectID)=row["id"] else { continue }
            let d=try JSONValue.decode(Data(raw.utf8)),type=d["type"]?.string ?? d["effectType"]?.string ?? d["effectId"]?.string ?? ""
            if d["mode"] != .string("off"),["pitch","timing","noise_reduction","breath"].contains(type) {
                let params=try NativeEffectState.read(d,repoRoot:repoRoot)["params"]
                if let region=params?[type+".region"],region.object != nil {
                    guard case .text(let target)=row["target_track_id"],let track=tracks.first(where: { $0["id"] == .text(target) }),
                          case .text(let assetID)=track["asset_id"],let asset=(archive.tables["assets"] ?? []).first(where: { $0["id"] == .text(assetID) }),
                          case .text(let trackRaw)=track["document"],case .text(let assetRaw)=asset["document"],
                          case .int(let rate)=archive.tables["projects"]?.first?["sample_rate"],rate>0 else { throw DatabaseError.invalidMutation("effect.regionRequiresTrack") }
                    let trackDoc=try JSONValue.decode(Data(trackRaw.utf8)),assetDoc=try JSONValue.decode(Data(assetRaw.utf8))
                    let offset=trackDoc["offsetFrames"]?.number ?? ((trackDoc["offsetMs"]?.number ?? 0)*Double(rate)/1000).rounded()
                    let length=((assetDoc["frames"]?.number ?? 0)*Double(rate)/(assetDoc["sampleRate"]?.number ?? assetDoc["rate"]?.number ?? Double(rate))).rounded()
                    guard let start=region["startFrame"]?.number,let end=region["endFrame"]?.number,start>=offset,end<=offset+length else { throw DatabaseError.invalidMutation("effect.regionOutsideTrack") }
                }
            }
            guard d["mode"] != .string("off"),["offset_phase","parallel_compression"].contains(type) else { continue }
            guard let source=try NativeEffectState.read(d,repoRoot:repoRoot)["params"]?[type+".source"]?.string else { continue }
            let target:String?
            if case .text(let value)=row["target_track_id"] { target=value }
            else if case .text(let value)=row["target_bus_id"] { target=value }
            else { target=nil }
            guard let target,nodes.contains(source),source != target else {
                if strictEffects == nil || strictEffects!.contains(effectID) { throw DatabaseError.invalidMutation("effect.sourceUnavailable") }
                continue
            }
            edges.append((source,target))
        }
        try validate(nodes:nodes,edges:edges)
    }
}
