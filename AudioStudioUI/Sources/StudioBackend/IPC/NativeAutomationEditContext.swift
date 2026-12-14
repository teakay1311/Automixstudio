import Foundation

/// Native editor draft metadata. Never decoded from or encoded into public IPC.
public struct NativeAutomationEditContext: Sendable, Equatable {
    public let projectID: String
    public let expectedRevision: Int
    public let effectID: String
    public let targetParam: String
    public let interpolation: String?
    public let smoothingMs: Double?

    public init(projectID: String, expectedRevision: Int, effectID: String, targetParam: String,
                interpolation: String? = nil, smoothingMs: Double? = nil) {
        self.projectID = projectID; self.expectedRevision = expectedRevision
        self.effectID = effectID; self.targetParam = targetParam
        self.interpolation = interpolation; self.smoothingMs = smoothingMs
    }

    var semanticValue: [String: Any] {
        ["projectId": projectID, "revision": expectedRevision, "effectId": effectID,
         "targetParam": targetParam, "interpolation": interpolation as Any? ?? NSNull(),
         "smoothingMs": smoothingMs as Any? ?? NSNull()]
    }
}
