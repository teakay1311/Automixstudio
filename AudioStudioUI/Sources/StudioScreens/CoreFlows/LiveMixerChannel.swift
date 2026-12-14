import SwiftUI
import StudioDesignSystem
import StudioFixtures

struct LiveMixerChannel: View {
    var state: StudioUIState
    let track: LiveTrackItem
    @State private var gain: Double
    @State private var pan: Double

    init(state: StudioUIState, track: LiveTrackItem) {
        self.state = state; self.track = track
        _gain = State(initialValue: track.gainDb); _pan = State(initialValue: track.pan)
    }

    var body: some View {
        VStack(spacing: 10) {
            Text(track.name).studioFont(13, weight: .semibold).lineLimit(1)
            Text(track.role).studioFont(11).foregroundStyle(StudioColors.muted)
            StudioButton("FX", kind: .secondary, width: 120, height: 32) {
                state.liveSelectedTrackID = track.id
                state.currentRoute = .trackInspector
            }
            Text(String(format: "Pan: %.2f", pan)).studioFont(12)
            Slider(value: $pan, in: -1...1, step: 0.01) { editing in
                if !editing { state.dispatchAction("track.setPan", payload: ["trackId": track.id, "pan": String(pan)]) }
            }.accessibilityLabel("Pan · \(track.name)")
            HStack(spacing: 8) {
                StudioButton("M", kind: track.muted ? .danger : .secondary, width: 50, height: 30) {
                    state.dispatchAction("track.setMute", payload: ["trackId": track.id, "renderMute": track.muted ? "false" : "true"])
                }.accessibilityLabel(state.t("Tắt tiếng render") + " · " + track.name)
                StudioButton("S",kind:state.trackSoloStates[track.id,default:false] ? .primary:.secondary,width:50,height:30) {
                    state.dispatchAction("playback.setAudition",payload:["targetId":track.id,"mode":state.trackSoloStates[track.id,default:false] ? "normal":"solo"])
                }.accessibilityLabel(state.t("Solo nguồn") + " · " + track.name).help(state.t("Nghe riêng tệp nguồn; không thay thông số render."))
            }
            Spacer(minLength: 4)
            Text(String(format: "%.1f dB", gain)).studioFont(14, weight: .medium)
            Slider(value: $gain, in: -24...24, step: 0.1) { editing in
                // One mutation per completed gesture also gives undo one logical edit.
                if !editing { state.dispatchAction("track.setGain", payload: ["trackId": track.id, "gainDb": String(gain)]) }
            }.accessibilityLabel("Gain · \(track.name)")
            let activePeak = track.muted ? -120.0 : state.liveMeterPeakDB
            let meterNorm = min(1.0, max(0.0, (activePeak + 60.0) / 60.0))
            VStack(spacing: 3) {
                StudioProgressBar(progress: (state.isPlaying && !track.muted) ? meterNorm : 0.0, height: 6)
                Text(state.isPlaying
                     ? (track.muted ? "Muted" : String(format: "Master Peak %.1f dBFS", state.liveMeterPeakDB))
                     : "\(track.sampleRate) Hz")
                    .studioFont(10).foregroundStyle(StudioColors.muted)
            }
        }
        .padding(16).frame(width: 180, height: 430)
        .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.soft))
        .onChange(of: track.gainDb) { _, value in gain = value }
        .onChange(of: track.pan) { _, value in pan = value }
    }
}
