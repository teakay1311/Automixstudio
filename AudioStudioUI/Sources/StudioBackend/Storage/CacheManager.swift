import Foundation

public enum CacheTier: Int, CaseIterable, Sendable {
    case source = 0
    case decode = 1
    case features = 2
    case rolePlan = 3
    case targetDSP = 4
    case busMix = 5
    case master = 6
    case qc = 7
    case exports = 8

    public var downstreamTiers: [CacheTier] {
        CacheTier.allCases.filter { $0.rawValue >= self.rawValue }
    }
}

public struct CacheCleanupReport: Sendable, Equatable {
    public let removedEntries: Int
    public let freedBytes: Int64
}

/// 9-tier cache invalidation DAG & LRU manager (20 GB / 30 days default, protects `plugin_saved_pins`).
public actor CacheManager {
    private let db: DatabaseStore
    public var maxBytes: Int64
    public var maxAgeDays: Int

    public init(db: DatabaseStore, maxBytes: Int64 = 20 * 1_073_741_824, maxAgeDays: Int = 30) {
        self.db = db
        self.maxBytes = maxBytes
        self.maxAgeDays = maxAgeDays
    }

    public func configure(maxGB: Int64, maxAgeDays: Int) throws {
        let bytes = maxGB.multipliedReportingOverflow(by: 1_073_741_824)
        guard maxGB >= 1, !bytes.overflow, maxAgeDays >= 0 else { throw DatabaseError.invalidMutation("settings.invalidCacheLimits") }
        maxBytes = bytes.partialValue; self.maxAgeDays = maxAgeDays
    }

    /// Returns all tiers invalidated by a change at `changedTier`.
    /// Note: monitor volume/solo/zoom do not trigger cache invalidation.
    public nonisolated func invalidatedTiers(from changedTier: CacheTier) -> [CacheTier] {
        changedTier.downstreamTiers
    }

    public func clearRecreateableCache() async throws -> CacheCleanupReport {
        try await db.clearManagedCache()
    }

    public func evictIfNeeded() async throws -> CacheCleanupReport {
        try await db.evictManagedCache(maxBytes: maxBytes, maxAgeDays: maxAgeDays)
    }
}
