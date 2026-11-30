import AppKit
import EQAppCore

final class FaderInputNSView: NSView {
    private static let fineFactor: Float = 0.1
    private static let dbPerScrollPoint: Float = 0.1
    private static let dbPerWheelNotch: Float = 0.5

    var gainDb: Float = 0
    var travel: Double = 1
    var setGain: (Float) -> Void = { _ in }

    /// Unrounded value, so slow drags and scrolls accumulate below the 0.1 dB step.
    private var dragValue: Float?
    private var scrollValue: Float?
    private var lastDragY: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        scrollValue = nil
        if event.clickCount == 2 {
            dragValue = nil
            commit(0)
            return
        }
        dragValue = gainDb
        lastDragY = event.locationInWindow.y
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragValue, travel > 0 else { return }
        let y = event.locationInWindow.y
        let points = Float(y - lastDragY)
        lastDragY = y

        let span = EQBands.gainRange.upperBound - EQBands.gainRange.lowerBound
        let fine = event.modifierFlags.contains(.option) ? Self.fineFactor : 1
        let value = clamp(start + points / Float(travel) * span * fine)
        dragValue = value
        commit(value)
    }

    override func mouseUp(with event: NSEvent) {
        dragValue = nil
    }

    override func scrollWheel(with event: NSEvent) {
        // Momentum would keep moving the fader after the fingers have lifted.
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }

        // Scrolling the fingers (or wheel) away from you raises the band.
        let raw = Float(event.scrollingDeltaY)
        let upward = event.isDirectionInvertedFromDevice ? -raw : raw
        let fine = event.modifierFlags.contains(.option)

        var delta: Float
        if event.hasPreciseScrollingDeltas {
            delta = upward * Self.dbPerScrollPoint * (fine ? Self.fineFactor : 1)
        } else {
            delta = (upward > 0 ? 1 : -1) * (fine ? 0.1 : Self.dbPerWheelNotch)
        }

        // Resume from the unrounded value unless something else moved the band.
        let start = scrollValue.flatMap { abs($0 - gainDb) < 0.1 ? $0 : nil } ?? gainDb
        let value = clamp(start + delta)
        scrollValue = value
        commit(value)
    }

    private func clamp(_ value: Float) -> Float {
        min(max(value, EQBands.gainRange.lowerBound), EQBands.gainRange.upperBound)
    }

    private func commit(_ value: Float) {
        let stepped = (value * 10).rounded() / 10
        guard stepped != gainDb else { return }
        gainDb = stepped
        setGain(stepped)
    }
}
