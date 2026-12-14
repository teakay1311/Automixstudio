import Foundation
import StudioDesignSystem
import StudioFixtures

public struct RenderedNotification: Identifiable, Sendable, Equatable {
    public let id: String
    public let code: String
    public let dedupKey: String
    public let severity: String
    public let message: String
    public let isBlockingModal: Bool
    public let timestamp: Date
    public var isRead: Bool
}

/// Manages all 151 events from `registries/notifications.json`:
/// - VI/EN template rendering with escaped variables (never raw stack traces)
/// - Per-scope deduplication (replaces progress, does not stack)
/// - Severity priority ordering, max 1 blocking modal, max 3 visible toasts (T16-01)
@MainActor
public final class NotificationEngine {
    private let eventsByCode: [String: NotificationEventEntry]
    private var activeNotifications: [RenderedNotification] = []
    private var blockingModalQueue: [RenderedNotification] = []

    public init(repoRoot: URL = RegistryLoader.locateRepoRoot()) {
        let reg = try? RegistryLoader.loadNotificationsRegistry(repoRoot: repoRoot)
        self.eventsByCode = Dictionary(uniqueKeysWithValues: (reg?.events ?? []).map { ($0.code, $0) })
    }

    private func severityRank(_ sev: String) -> Int {
        switch sev {
        case "error", "danger": 0
        case "warn", "warning": 1
        case "info": 2
        default: 3
        }
    }

    public func emit(
        code: String,
        scopeKey: String,
        variables: [String: String] = [:],
        language: StudioLanguage = .vi,
        isBlockingModal: Bool = false
    ) -> RenderedNotification {
        let entry = eventsByCode[code]
        let severity = entry?.severity ?? "info"
        let template: String = {
            if language == .en {
                return entry?.text?.en ?? entry?.text?.vi ?? code
            }
            return entry?.text?.vi ?? entry?.text?.en ?? code
        }()

        var rendered = template
        for (k, v) in variables {
            let safeVal = v.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            rendered = rendered.replacingOccurrences(of: "{\(k)}", with: safeVal)
        }
        // Replace any unresolved placeholder safely (01_EXECUTION_RULES §9)
        if let regex = try? NSRegularExpression(pattern: "\\{[a-zA-Z0-9_]+\\}") {
            let range = NSRange(rendered.startIndex..<rendered.endIndex, in: rendered)
            rendered = regex.stringByReplacingMatches(in: rendered, range: range, withTemplate: language == .en ? "unknown" : "không rõ")
        }

        let dedupKey = "\(code)::\(scopeKey)"
        let item = RenderedNotification(
            id: UUID().uuidString,
            code: code,
            dedupKey: dedupKey,
            severity: severity,
            message: rendered,
            isBlockingModal: isBlockingModal,
            timestamp: Date(),
            isRead: false
        )

        if isBlockingModal {
            blockingModalQueue.removeAll { $0.dedupKey == dedupKey }
            blockingModalQueue.append(item)
        } else {
            activeNotifications.removeAll { $0.dedupKey == dedupKey }
            activeNotifications.append(item)
            activeNotifications.sort {
                let r0 = severityRank($0.severity)
                let r1 = severityRank($1.severity)
                if r0 != r1 { return r0 < r1 }
                return $0.timestamp > $1.timestamp
            }
        }
        return item
    }

    public func visibleToasts() -> [RenderedNotification] {
        Array(activeNotifications.filter { !$0.isRead }.prefix(3))
    }

    public func currentBlockingModal() -> RenderedNotification? {
        blockingModalQueue.first
    }

    public func dismissBlockingModal(id: String) {
        blockingModalQueue.removeAll { $0.id == id }
    }

    public func markRead(id: String) {
        if let idx = activeNotifications.firstIndex(where: { $0.id == id }) {
            activeNotifications[idx].isRead = true
        }
    }

    public func markAllRead() {
        for idx in activeNotifications.indices {
            activeNotifications[idx].isRead = true
        }
    }

    public func allNotifications() -> [RenderedNotification] {
        activeNotifications
    }
}
