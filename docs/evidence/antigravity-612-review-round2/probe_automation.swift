import Foundation
import StudioFixtures
@main struct Probe {
 @MainActor static func main() throws {
 let input=25.0, clipDuration=10.0, offset=20.0
 let dialog=StudioUIState.automationPoint(time:String(input), value:"-3", sampleRate:48000, duration:clipDuration)
 let timeline=StudioUIState.automationPoint(time:String(input), value:"-3", sampleRate:48000, duration:offset+clipDuration)
 let result:[String:Any] = ["sampleRate":48000,"clipDurationSec":clipDuration,"offsetSec":offset,"requestedSec":input,"currentDialogAccepted":dialog != nil,"projectTimeAccepted":timeline != nil,"expectedFrame":1200000]
 print(String(data:try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys,.prettyPrinted]),encoding:.utf8)!)
 }
}
