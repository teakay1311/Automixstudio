import Foundation

public enum ConsentKind: String, Codable, Sendable {
    case pitch
    case timing
}

public struct TrackPermissionGrant: Codable, Sendable, Equatable, Hashable {
    public let trackId: String
    public let kind: ConsentKind
    public let startFrame: Int
    public let endFrame: Int
    public let sourceHash: String
    public let allowed: Bool

    public init(trackId: String, kind: ConsentKind, startFrame: Int, endFrame: Int, sourceHash: String, allowed: Bool) {
        self.trackId = trackId
        self.kind = kind
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.sourceHash = sourceHash
        self.allowed = allowed
    }
}

public struct SourceIntegrityStatus: Sendable, Equatable {
    public let exists: Bool
    public let sha256: String?
    public let inode: UInt64?
    public let matchesOriginal: Bool
}

/// Manages security locator tokens, source file `inode + sha256` invariance checks,
/// and per-(trackId, kind, region, sourceHash) pitch/timing consent (01_EXECUTION_RULES §1.3, §4.2).
public actor SecurityBookmarkStore {
    private var tokens: [String: URL] = [:]
    private var stagedReferences: [String: URL] = [:]
    private var exportReviews:[String:(versionID:String,snapshotHash:String,qcHash:String)] = [:]
    private var exportDestinations:[String:URL] = [:]
    private var confirmations:[String:(action:String,entityID:String,contentHash:String)] = [:]
    private var reservedConfirmations = Set<String>()
    private var consentGrants: [String: TrackPermissionGrant] = [:]
    private weak var persistentDB: DatabaseStore?

    private var scopedResources: [String:URL] = [:]
    public init() {}
    deinit { for url in scopedResources.values { url.stopAccessingSecurityScopedResource() } }

    private func retainScope(_ url:URL) {
        let key=url.standardizedFileURL.path
        if scopedResources[key] == nil, url.startAccessingSecurityScopedResource() { scopedResources[key]=url }
    }

    /// Attach SQLite persistence so security-scoped bookmark tokens survive app restarts (`BUG-15`).
    public func attachDatabase(_ db: DatabaseStore) async {
        for url in scopedResources.values { url.stopAccessingSecurityScopedResource() }
        scopedResources.removeAll(); tokens.removeAll(); exportDestinations.removeAll()
        self.persistentDB = db
        var refresh=false
        guard let rows = try? await db.query("SELECT document FROM settings WHERE key='security.bookmarks'"),
              case .text(let raw) = rows.first?.first,
              let obj = try? JSONValue.decode(Data(raw.utf8)).object else { return }
        if let savedTokens = obj["tokens"]?.object {
            for (tok, entry) in savedTokens {
                if let resolved = Self.resolvePersistedEntry(entry) {
                    tokens[tok] = resolved.url
                    retainScope(resolved.url); refresh = refresh || resolved.stale
                }
            }
        }
        if let savedDests = obj["exportDestinations"]?.object {
            for (tok, entry) in savedDests {
                if let resolved = Self.resolvePersistedEntry(entry) {
                    exportDestinations[tok] = resolved.url
                    retainScope(resolved.url); refresh = refresh || resolved.stale
                }
            }
        }
        if refresh { await persistBookmarks() }
    }

    private static func encodePersistedEntry(_ url: URL) -> JSONValue {
        var obj: [String: JSONValue] = ["path": .string(url.standardizedFileURL.path)]
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            obj["bookmark"] = .string(data.base64EncodedString())
        }
        return .object(obj)
    }

    private static func resolvePersistedEntry(_ entry: JSONValue) -> (url:URL, stale:Bool)? {
        if let b64 = entry["bookmark"]?.string, let data = Data(base64Encoded: b64) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
                return (url,stale)
            }
        }
        if let path = entry["path"]?.string, !path.isEmpty {
            return (URL(fileURLWithPath: path).standardizedFileURL,false)
        }
        return nil
    }

    private func persistBookmarks() async {
        guard let db = persistentDB else { return }
        let doc: JSONValue = .object([
            "tokens": .object(tokens.mapValues(Self.encodePersistedEntry)),
            "exportDestinations": .object(exportDestinations.mapValues(Self.encodePersistedEntry)),
        ])
        if let serialized = try? CanonicalJSON.serialize(doc.foundation) {
            try? await db.execute(
                "INSERT INTO settings(key,document) VALUES('security.bookmarks',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document",
                params: [.text(serialized)]
            )
        }
    }

    public func registerConfirmation(action:String,entityID:String,contentHash:String)->String {
        let token="confirm_"+UUID().uuidString;confirmations[token]=(action,entityID,contentHash);return token
    }
    public func isConfirmationAllowed(token:String,action:String,entityID:String,contentHash:String)->Bool {
        guard let grant=confirmations[token] else { return false };return grant.action==action && grant.entityID==entityID && grant.contentHash==contentHash
    }

    func reserveConfirmation(_ token: String) -> Bool {
        guard confirmations[token] != nil, !reservedConfirmations.contains(token) else { return false }
        reservedConfirmations.insert(token)
        return true
    }

    func finishConfirmation(_ token: String, committed: Bool) {
        reservedConfirmations.remove(token)
        if committed { confirmations.removeValue(forKey: token) }
    }

    public func registerURL(_ url: URL) async -> String {
        let token = "loc_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))"
        retainScope(url)
        tokens[token] = url.standardizedFileURL
        await persistBookmarks()
        return token
    }

    /// An invalid file or stale dialog must not leave a persistent access grant.
    public func stageReferenceURL(_ url: URL) -> String {
        let token = "loc_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))"
        stagedReferences[token] = url.standardizedFileURL
        return token
    }

    public func finishReferenceURL(_ token: String, committed: Bool) async {
        guard let url = stagedReferences.removeValue(forKey: token), committed else { return }
        tokens[token] = url
        await persistBookmarks()
    }

    public func resolveURL(token: String) -> URL? {
        tokens[token] ?? stagedReferences[token]
    }

    /// Issued by the native review dialog for exactly the displayed immutable result.
    public func registerExportReview(versionID:String,snapshotHash:String,qcHash:String) -> String {
        let token="review_"+UUID().uuidString
        exportReviews[token]=(versionID,snapshotHash,qcHash);return token
    }
    public func isExportReviewAllowed(token:String,versionID:String,snapshotHash:String,qcHash:String)->Bool {
        guard let grant=exportReviews[token] else { return false }
        return grant.versionID==versionID && grant.snapshotHash==snapshotHash && grant.qcHash==qcHash
    }
    public func registerExportDestination(_ url:URL) async -> String {
        retainScope(url)
        let token="destination_"+UUID().uuidString;exportDestinations[token]=url.standardizedFileURL
        await persistBookmarks()
        return token
    }
    func pickedExportDestination(token: String) -> URL? { exportDestinations[token] }
    public func resolveExportDestination(token:String,filename:String)->URL? {
        guard !filename.isEmpty, ![".", ".."].contains(filename),
              !filename.contains("/"), !filename.contains("\\"), !filename.contains("\0") else { return nil }
        if let url=exportDestinations[token] { return url.lastPathComponent==filename ? url:nil }
        guard let directory=tokens[token],(try? directory.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true else { return nil }
        return directory.appendingPathComponent(filename)
    }

    public func verifySourceIntegrity(url: URL, expectedSHA256: String, expectedInode: UInt64? = nil) -> SourceIntegrityStatus {
        let std = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: std.path) else {
            return SourceIntegrityStatus(exists: false, sha256: nil, inode: nil, matchesOriginal: false)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: std.path)
        let inode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
        let hash = try? CanonicalJSON.sha256Hex(fileAt: std)
        let inodeOK = expectedInode == nil || inode == expectedInode
        let hashOK = hash == expectedSHA256
        return SourceIntegrityStatus(exists: true, sha256: hash, inode: inode, matchesOriginal: inodeOK && hashOK)
    }

    public func setConsent(_ grant: TrackPermissionGrant) {
        let key = "\(grant.trackId)::\(grant.kind.rawValue)::\(grant.sourceHash)"
        consentGrants[key] = grant
    }

    public func isAllowed(trackId: String, kind: ConsentKind, sourceHash: String, startFrame: Int? = nil, endFrame: Int? = nil) -> Bool {
        let key = "\(trackId)::\(kind.rawValue)::\(sourceHash)"
        guard let grant = consentGrants[key], grant.allowed else { return false }
        if let sf = startFrame, let ef = endFrame, grant.endFrame > grant.startFrame {
            return sf >= grant.startFrame && ef <= grant.endFrame
        }
        return true
    }

    public func clearAllConsents() {
        consentGrants.removeAll()
    }
}
