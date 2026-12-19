import Foundation

/// Source identity stays independent of translated labels and unsaved control values.
public enum EffectSourceSelection: Equatable, Sendable {
    case none
    case node(String)

    public init(effect: LiveEffectItem?, parameter: String) {
        if let effect, !effect.nullParameterKeys.contains(parameter), let id = effect.params[parameter] {
            self = .node(id)
        } else { self = .none }
    }

    public var foundation: Any {
        switch self { case .none: return NSNull(); case .node(let id): return id }
    }

    public func label(nodes: [(String, String)], none: String) -> String {
        switch self {
        case .none: return none
        case .node(let id): return nodes.first(where: { $0.0 == id }).map { "\($0.1) [\(id)]" } ?? id
        }
    }

    public static func chosen(_ label: String, nodes: [(String, String)], none: String) -> Self? {
        if label == none { return .some(.none) }
        return nodes.first(where: { "\($0.1) [\($0.0)]" == label }).map { .node($0.0) }
    }
}

extension StudioUIState {
    public var liveProjectDurationSec: Double {
        guard liveProjectSampleRate > 0 else { return 0 }
        return max(0, liveTracks.map {
            Double($0.offsetFrames)/Double(liveProjectSampleRate) + $0.durationSec
        }.max() ?? 0)
    }
    public var canDismissActiveDialog:Bool {
        !(liveIntentApplying && (activeDialog == .a33_advanced_processing || activeDialog == .a34_reference))
    }
    public func dismissActiveDialog() {
        guard canDismissActiveDialog else { return }
        if activeDialog == .a31_track_classify { cancelRoleDraft() }
        else { activeDialog=nil }
    }
    public static func automationPoint(time:String,value:String,sampleRate:Int,duration:Double) -> (frame:Int64,value:Double)? {
        let text=time.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:".")
        let parts=text.split(separator:":",omittingEmptySubsequences:false)
        let seconds:Double?
        if parts.count==2,let minutes=Double(parts[0]),let rest=Double(parts[1]),minutes>=0,minutes.rounded()==minutes,rest>=0,rest<60 { seconds=minutes*60+rest }
        else if parts.count==1 { seconds=Double(text) }
        else { seconds=nil }
        guard let seconds,seconds.isFinite,seconds>=0,seconds<=duration,sampleRate>0,
              let frame=Int64(exactly:(seconds*Double(sampleRate)).rounded()),
              let value=EffectParamCodec.parsePhysicalNumber(value),value.isFinite,(-24...24).contains(value) else { return nil }
        return (frame,value)
    }
}
