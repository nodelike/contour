import AppKit
import SwiftUI

/// Pointer input for a fader. AppKit supplies the click count, live modifier
/// flags and scroll-wheel events that SwiftUI gestures don't.
struct FaderInputView: NSViewRepresentable {
    let gainDb: Float
    let travel: Double
    let setGain: (Float) -> Void

    func makeNSView(context: Context) -> FaderInputNSView {
        FaderInputNSView()
    }

    func updateNSView(_ view: FaderInputNSView, context: Context) {
        view.gainDb = gainDb
        view.travel = travel
        view.setGain = setGain
    }
}
