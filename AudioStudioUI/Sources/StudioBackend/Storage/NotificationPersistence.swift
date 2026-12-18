import Foundation

extension DatabaseStore {
    public func persistNotification(_ item: RenderedNotification) throws {
        let document = try CanonicalJSON.serialize([
            "code": item.code, "severity": item.severity, "message": item.message, "dedupKey": item.dedupKey,
        ])
        try inTransaction {
            let previous = try query("SELECT id,document FROM notifications WHERE dedup_key=? ORDER BY timestamp DESC,id LIMIT 1", params: [.text(item.dedupKey)])
            let timestamp = ISO8601DateFormatter().string(from: item.timestamp)
            if let row = previous.first, case .text(let id) = row[0] {
                try execute("UPDATE notifications SET code=?,timestamp=?,document=?,read=CASE WHEN document=? THEN read ELSE 0 END WHERE id=?",
                            params: [.text(item.code), .text(timestamp), .text(document), .text(document), .text(id)])
            } else {
                try execute("INSERT INTO notifications(id,code,dedup_key,read,timestamp,document) VALUES(?,?,?,0,?,?)",
                            params: [.text(item.id), .text(item.code), .text(item.dedupKey), .text(timestamp), .text(document)])
            }
        }
    }
}
