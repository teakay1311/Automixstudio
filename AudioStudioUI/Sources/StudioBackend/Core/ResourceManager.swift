import Darwin
import Foundation

public enum ResourceProfile: String, CaseIterable, Sendable {
    case eco = "Tiết kiệm"
    case balanced = "Cân bằng"
    case performance = "Hiệu năng"

    public var budgetBytes: Int64 {
        switch self {
        case .eco: 4 * 1_073_741_824
        case .balanced: 6 * 1_073_741_824
        case .performance: 8 * 1_073_741_824
        }
    }

    public var maxDSPWorkers: Int {
        switch self {
        case .eco: 2
        case .balanced: 4
        case .performance: 6
        }
    }
}

public enum ResourceThrottleAction: String, Sendable {
    case normal
    case throttleLoad // >85% budget
    case pauseAndUnload // >100% budget or critical thermal
}

/// Resource & Thermal Monitor (`OPS-01`):
/// Enforces <=1 heavy audio job + <=1 heavy AI model, RSS checks, thermal state, and SSD reserve.
public actor ResourceManager {
    public var profile: ResourceProfile = .balanced
    public private(set) var activeHeavyJobs: Int = 0
    public private(set) var activeHeavyModels: Int = 0
    private var consecutiveHighSamples: Int = 0
    private var configuredBudgetBytes: Int64?

    public init(profile: ResourceProfile = .balanced) {
        self.profile = profile
    }

    public func configure(profile: ResourceProfile, budgetGB: Int) throws {
        guard (4...8).contains(budgetGB) else { throw DatabaseError.invalidMutation("settings.invalidBudget") }
        self.profile = profile; configuredBudgetBytes = Int64(budgetGB) * 1_073_741_824
    }

    public nonisolated func currentProcessRSSBytes() -> Int64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kerr == KERN_SUCCESS ? Int64(info.resident_size) : 0
    }

    public nonisolated func availableDiskBytes(at url: URL) -> Int64 {
        let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        if let avail = vals?.volumeAvailableCapacityForImportantUsage { return avail }
        return 0
    }

    public nonisolated func hasSufficientDiskReserve(at url: URL, requiredBytes: Int64) -> Bool {
        let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let avail = vals?.volumeAvailableCapacityForImportantUsage ?? 0
        let total = Int64(vals?.volumeTotalCapacity ?? 0)
        let reserve = max(Int64(10) * 1_073_741_824, Int64(Double(total) * 0.05))
        return avail - requiredBytes >= reserve
    }

    public func evaluatePressure(rssBytes: Int64? = nil, thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> ResourceThrottleAction {
        if thermalState == .critical {
            return .pauseAndUnload
        }
        let used = rssBytes ?? currentProcessRSSBytes()
        let ratio = Double(used) / Double(max(1, configuredBudgetBytes ?? profile.budgetBytes))
        if ratio > 1.0 {
            return .pauseAndUnload
        }
        if ratio > 0.85 || thermalState == .serious {
            consecutiveHighSamples += 1
            if consecutiveHighSamples >= 3 || thermalState == .serious {
                return .throttleLoad
            }
        } else {
            consecutiveHighSamples = 0
        }
        return .normal
    }

    public func canStartHeavyJob() -> Bool {
        activeHeavyJobs == 0
    }

    public func acquireHeavyJobSlot() -> Bool {
        guard activeHeavyJobs == 0 else { return false }
        activeHeavyJobs = 1
        return true
    }

    public func releaseHeavyJobSlot() {
        activeHeavyJobs = 0
    }

    public func acquireHeavyModelSlot() -> Bool {
        guard activeHeavyModels == 0 else { return false }
        activeHeavyModels = 1
        return true
    }

    public func releaseHeavyModelSlot() {
        activeHeavyModels = 0
    }
}
