import AppKit
import EQAppCore
import SwiftUI

/// One band column: precision vertical fader with monospaced dB readout and frequency label.
///
/// Drag vertically to adjust (hold Option for 0.1× fine control), scroll to nudge, or double-click to reset.
struct EQSliderView: View {
    static let captionHeight: Double = 30

    let label: String
    let gainDb: Float
    let isActive: Bool
    let setGain: (Float) -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                FaderTrackView(
                    gainDb: gainDb,
                    isActive: isActive,
                    isHighlighted: isHovered || isDragging
                )
                .overlay {
                    FaderInputView(
                        gainDb: gainDb,
                        travel: proxy.size.height - FaderTrackView.thumbSize.height,
                        setGain: setGain,
                        onDraggingChanged: { isDragging = $0 }
                    )
                }
            }
            .onHover { isHovered = $0 }

            VStack(spacing: 1) {
                Text(gainDb.signedDecibels)
                    .font(Theme.readout)
                    .foregroundStyle(valueColor)
                Text(label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isActive ? Theme.inkDim : Theme.inkMuted)
            }
            .lineLimit(1)
            .frame(height: Self.captionHeight)
        }
        .help("\(label): drag, scroll, or double-click to reset. Option for fine steps.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(gainDb.signedDecibels) decibels")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setGain(gainDb + 0.5)
            case .decrement: setGain(gainDb - 0.5)
            @unknown default: break
            }
        }
    }

    private var valueColor: Color {
        if isDragging { return isActive ? Theme.acc : Theme.ink }
        return isActive && gainDb != 0 ? Theme.ink : Theme.inkDim
    }
}

// MARK: - Fader geometry & scale

private enum FaderGeometry {
    static func fraction(for gainDb: Float) -> Double {
        let range = EQBands.gainRange
        return Double((gainDb - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    static func y(for gainDb: Float, height: Double, thumbHeight: Double) -> Double {
        thumbHeight / 2 + (1 - fraction(for: gainDb)) * (height - thumbHeight)
    }
}

/// dB legend beside the faders, aligned with their exact thumb travel.
struct FaderScaleView: View {
    private let marks: [Float] = [1, 0.5, 0, -0.5, -1].map { $0 * EQBands.gainRange.upperBound }

    var body: some View {
        GeometryReader { proxy in
            ForEach(marks, id: \.self) { mark in
                Text(mark, format: .number.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
                    .font(Theme.micro)
                    .foregroundStyle(mark == 0 ? Theme.ink : Theme.inkMuted)
                    .padding(.trailing, 4)
                    .frame(width: proxy.size.width, alignment: .trailing)
                    .position(
                        x: proxy.size.width / 2,
                        y: FaderGeometry.y(
                            for: mark,
                            height: proxy.size.height,
                            thumbHeight: FaderTrackView.thumbSize.height
                        )
                    )
            }
        }
        // Matches the caption block under each fader.
        .padding(.bottom, EQSliderView.captionHeight + 4)
        .accessibilityHidden(true)
    }
}

// MARK: - Fader track canvas

private struct FaderTrackView: View {
    nonisolated static let thumbSize = CGSize(width: 26, height: 14)
    private static let tickStepDb: Float = 6

    let gainDb: Float
    let isActive: Bool
    let isHighlighted: Bool

    var body: some View {
        Canvas { context, size in
            let midX = size.width / 2
            func y(_ db: Float) -> Double {
                FaderGeometry.y(for: db, height: size.height, thumbHeight: Self.thumbSize.height)
            }

            // Calibration ticks every 6 dB, with a wider accent tick at 0 dB.
            for db in stride(from: EQBands.gainRange.lowerBound, through: EQBands.gainRange.upperBound, by: Self.tickStepDb) {
                let isZero = db == 0
                let width: Double = isZero ? 30 : 16
                let tick = CGRect(x: midX - width / 2, y: y(db) - 0.5, width: width, height: 1)
                context.fill(Path(tick), with: .color(isZero ? Theme.accLine : Theme.line))
            }

            // Recessed groove & active excursion bar from 0 dB.
            let top = y(EQBands.gainRange.upperBound)
            let bottom = y(EQBands.gainRange.lowerBound)
            let groove = CGRect(x: midX - 1.5, y: top, width: 3, height: bottom - top)
            context.fill(Path(roundedRect: groove, cornerRadius: 1.5), with: .color(Theme.bgDim))

            let level = CGRect(x: midX - 1.5, y: min(y(0), y(gainDb)), width: 3, height: abs(y(gainDb) - y(0)))
            context.fill(
                Path(roundedRect: level, cornerRadius: 1.5),
                with: .color(isActive ? Theme.acc.opacity(isHighlighted ? 0.72 : 0.55) : Theme.line)
            )

            // Studio fader cap with drop shadow and crisp border.
            let thumb = CGRect(
                x: midX - Self.thumbSize.width / 2,
                y: y(gainDb) - Self.thumbSize.height / 2,
                width: Self.thumbSize.width,
                height: Self.thumbSize.height
            )
            let thumbPath = Path(roundedRect: thumb, cornerRadius: 4)
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: Theme.shadow, radius: 3, y: 2))
                layer.fill(thumbPath, with: .color(Theme.bgRaised))
            }
            let borderColor = isHighlighted
                ? (isActive ? Theme.accLine : Theme.inkMuted.opacity(0.8))
                : Theme.inkMuted.opacity(0.45)
            context.stroke(thumbPath, with: .color(borderColor), lineWidth: 1)

            // Illuminated center indicator bar on the cap.
            let centerLine = CGRect(x: thumb.minX + 5, y: thumb.midY - 1, width: thumb.width - 10, height: 2)
            context.drawLayer { layer in
                if isActive {
                    layer.addFilter(.shadow(color: Theme.acc.opacity(isHighlighted ? 1 : 0.85), radius: isHighlighted ? 4 : 3))
                }
                layer.fill(
                    Path(roundedRect: centerLine, cornerRadius: 1),
                    with: .color(isActive ? Theme.acc : Theme.inkMuted)
                )
            }
        }
    }
}

// MARK: - Native AppKit pointer & scroll input

/// Bridges AppKit mouse/scroll events so faders get live Option-key precision, scroll nudges,
/// and instant double-click reset without SwiftUI gesture latency.
private struct FaderInputView: NSViewRepresentable {
    let gainDb: Float
    let travel: Double
    let setGain: (Float) -> Void
    let onDraggingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> FaderInputNSView {
        FaderInputNSView()
    }

    func updateNSView(_ view: FaderInputNSView, context: Context) {
        view.gainDb = gainDb
        view.travel = travel
        view.setGain = setGain
        view.onDraggingChanged = onDraggingChanged
    }
}

private final class FaderInputNSView: NSView {
    private static let fineFactor: Float = 0.1
    private static let dbPerScrollPoint: Float = 0.1
    private static let dbPerWheelNotch: Float = 0.5

    var gainDb: Float = 0
    var travel: Double = 1
    var setGain: (Float) -> Void = { _ in }
    var onDraggingChanged: (Bool) -> Void = { _ in }

    /// Unrounded accumulators so slow Option drags and trackpad scrolls move smoothly below 0.1 dB.
    private var dragValue: Float?
    private var scrollValue: Float?
    private var lastDragY: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        scrollValue = nil
        if event.clickCount >= 2 {
            dragValue = nil
            onDraggingChanged(false)
            commit(0)
            return
        }
        dragValue = gainDb
        lastDragY = event.locationInWindow.y
        onDraggingChanged(true)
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, dragValue != nil {
            dragValue = nil
            onDraggingChanged(false)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragValue = nil
        onDraggingChanged(false)
    }

    override func scrollWheel(with event: NSEvent) {
        // Ignore trackpad momentum so faders stop the instant fingers lift.
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }

        let raw = Float(event.scrollingDeltaY)
        let upward = event.isDirectionInvertedFromDevice ? -raw : raw
        let fine = event.modifierFlags.contains(.option)

        let delta: Float
        if event.hasPreciseScrollingDeltas {
            delta = upward * Self.dbPerScrollPoint * (fine ? Self.fineFactor : 1)
        } else {
            delta = (upward > 0 ? 1 : -1) * (fine ? 0.1 : Self.dbPerWheelNotch)
        }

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
        let normalized = stepped == 0 ? 0 : stepped
        guard normalized != gainDb else { return }
        gainDb = normalized
        setGain(normalized)
    }
}
