import Foundation

public enum TimelineProjection {
    public static func peaks(_ source:[Double],offset:Double,duration:Double,visibleDuration:Double,bins:Int=64) -> [Double] {
        guard !source.isEmpty,duration>0,visibleDuration>0,bins>0 else { return [] }
        return (0..<bins).map { i in
            let start=(Double(i)*visibleDuration/Double(bins)-offset)/duration
            let end=(Double(i+1)*visibleDuration/Double(bins)-offset)/duration
            guard start<1,end>0 else { return 0 }
            let lo=max(0,min(source.count-1,Int(floor(max(0,start)*Double(source.count)))))
            let hi=max(lo+1,min(source.count,Int(ceil(min(1,end)*Double(source.count)))))
            return source[lo..<hi].map(abs).max() ?? 0
        }
    }
    public static func selection(start:Double,end:Double,visibleDuration:Double) -> (start:Double,width:Double)? {
        guard start.isFinite,end.isFinite,visibleDuration>0,end>start else { return nil }
        let a=max(0,min(1,start/visibleDuration)),b=max(0,min(1,end/visibleDuration))
        return b>a ? (a,b-a):nil
    }
}
