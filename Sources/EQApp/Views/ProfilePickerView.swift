import EQAppCore
import SwiftUI

/// Frame of the top bar's profile trigger, published so the picker can drop down from it.
struct ProfileTriggerBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Presents the profile picker under the published trigger frame while `overlay` is `.profilePicker`.
    /// Clicking anywhere else, pressing Escape, or choosing a profile closes it.
    func profilePicker(controller: AudioController, overlay: Binding<PopoverOverlay?>) -> some View {
        overlayPreferenceValue(ProfileTriggerBoundsKey.self) { anchor in
            if overlay.wrappedValue == .profilePicker, let anchor {
                GeometryReader { proxy in
                    let trigger = proxy[anchor]
                    let width = max(trigger.width, ProfilePickerView.minWidth)

                    ZStack(alignment: .topLeading) {
                        Button {
                            overlay.wrappedValue = nil
                        } label: {
                            Color.clear.contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close profile picker")

                        ProfilePickerView(
                            controller: controller,
                            overlay: overlay,
                            maxListHeight: Double(proxy.size.height - trigger.maxY) - 4 - Theme.padding
                                - ProfilePickerView.chromeHeight
                        )
                        .frame(width: width)
                        .offset(
                            x: min(trigger.minX, proxy.size.width - Theme.padding - width),
                            y: trigger.maxY + 4
                        )
                    }
                }
                .transition(.opacity)
            }
        }
    }
}

/// Aura Noir profile dropdown: your profiles first, then the built-in presets, each with a miniature
/// of its curve. The active row carries its own rename, duplicate, reset, and delete actions.
/// Arrow keys move the cursor, Return selects, and Escape closes.
struct ProfilePickerView: View {
    static let minWidth: Double = 300
    /// Height of everything around the scrolling list: panel padding, divider, and the New Profile row.
    static let chromeHeight = 2 * inset + dividerHeight + rowHeight

    fileprivate static let rowHeight: Double = 28
    fileprivate static let rowPadding: Double = 8
    private static let inset: Double = 4
    private static let dividerHeight: Double = 9
    private static let sectionHeight: Double = 22

    @ObservedObject var controller: AudioController
    @Binding var overlay: PopoverOverlay?
    let maxListHeight: Double

    /// Row under the pointer or keyboard cursor.
    @State private var highlightedID: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !customProfiles.isEmpty {
                            section("Your Profiles", profiles: customProfiles)
                            divider
                        }
                        section("Presets", profiles: builtInProfiles)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(listHeight, maxListHeight))

                divider

                Button {
                    overlay = .panel(.newProfile)
                } label: {
                    Label("New Profile…", systemImage: "plus")
                        .font(Theme.label)
                        .padding(.horizontal, Self.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: Self.rowHeight)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverHighlight(in: .rect(cornerRadius: Theme.controlRadius))
            }
            .padding(Self.inset)
            .card()
            .shadow(color: Theme.shadow, radius: 18, y: 8)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                moveHighlight(by: press.key == .upArrow ? -1 : 1)
                if let highlightedID {
                    scroll.scrollTo(highlightedID)
                }
                return .handled
            }
            .onKeyPress(.return) {
                guard let highlightedID else { return .ignored }
                select(highlightedID)
                return .handled
            }
            .onKeyPress(.escape) {
                overlay = nil
                return .handled
            }
            .onAppear {
                isFocused = true
            }
            // Follows the active profile on open, after Duplicate, and across device switches.
            .onChange(of: controller.activeProfile.id, initial: true) { _, id in
                highlightedID = id
                scroll.scrollTo(id, anchor: .center)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Profiles")
    }

    // MARK: - Sections

    private var customProfiles: [EQProfile] { controller.profileStore.customProfiles }
    private var builtInProfiles: [EQProfile] { controller.profileStore.builtInProfiles }

    private var listHeight: Double {
        let sections: Double = customProfiles.isEmpty ? 1 : 2
        let rows = Double(customProfiles.count + builtInProfiles.count)
        return sections * Self.sectionHeight + rows * Self.rowHeight
            + (customProfiles.isEmpty ? 0 : Self.dividerHeight)
    }

    private func section(_ title: String, profiles: [EQProfile]) -> some View {
        Group {
            Text(title)
                .caption()
                .padding(.horizontal, Self.rowPadding)
                .frame(height: Self.sectionHeight)
                .accessibilityAddTraits(.isHeader)

            ForEach(profiles) { profile in
                let isActive = profile.id == controller.activeProfile.id
                ProfileRowView(
                    profile: profile,
                    isActive: isActive,
                    isHighlighted: profile.id == highlightedID,
                    select: { select(profile.id) }
                ) {
                    if isActive {
                        activeProfileActions
                    }
                }
                .onHover { isHovered in
                    if isHovered {
                        highlightedID = profile.id
                    } else if highlightedID == profile.id {
                        highlightedID = nil
                    }
                }
                .id(profile.id)
            }
        }
    }

    private var divider: some View {
        Theme.line
            .frame(height: 1)
            .padding(.horizontal, Self.inset)
            .frame(height: Self.dividerHeight)
    }

    /// The controller edits only the active profile, so these live on its row alone.
    @ViewBuilder
    private var activeProfileActions: some View {
        if !controller.activeProfile.isProtected {
            Button("Rename…", systemImage: "pencil") {
                overlay = .panel(.renameProfile)
            }
            .help("Rename…")
        }
        Button("Duplicate", systemImage: "plus.square.on.square", action: controller.duplicateActiveProfile)
            .help("Duplicate")
        if !controller.activeProfile.isProtected {
            Button("Reset to Flat", systemImage: "arrow.counterclockwise", action: controller.resetActiveProfile)
                .help("Reset to Flat")
            Button("Delete…", systemImage: "trash", role: .destructive) {
                overlay = .panel(.confirmDelete)
            }
            .help("Delete…")
        }
    }

    // MARK: - Selection

    private func select(_ id: String) {
        controller.selectProfile(id: id)
        overlay = nil
    }

    private func moveHighlight(by step: Int) {
        let ids = (customProfiles + builtInProfiles).map(\.id)
        guard !ids.isEmpty else { return }
        guard let current = highlightedID.flatMap(ids.firstIndex) else {
            highlightedID = step > 0 ? ids.first : ids.last
            return
        }
        highlightedID = ids[min(max(current + step, 0), ids.count - 1)]
    }
}

// MARK: - Row

/// One selectable profile: active check, name, optional trailing actions, and its curve miniature.
private struct ProfileRowView<Actions: View>: View {
    let profile: EQProfile
    let isActive: Bool
    let isHighlighted: Bool
    let select: () -> Void
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 6) {
            Button(action: select) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.acc)
                        .opacity(isActive ? 1 : 0)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Text(profile.name)
                        .font(Theme.label)
                        .foregroundStyle(isActive ? Theme.ink : Theme.inkDim)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(profile.name)
            .accessibilityAddTraits(isActive ? .isSelected : [])

            HStack(spacing: 0) {
                actions
            }
            .buttonStyle(IconButtonStyle())
            .opacity(isHighlighted ? 1 : 0.55)

            ProfileSparklineView(gainsDb: profile.gainsDb, tint: isActive ? Theme.acc : Theme.inkDim)
        }
        .padding(.horizontal, ProfilePickerView.rowPadding)
        .frame(height: ProfilePickerView.rowHeight)
        .background(isHighlighted ? Theme.hl : .clear, in: .rect(cornerRadius: Theme.controlRadius))
    }
}

/// Miniature of a profile's curve, drawn straight from its band gains around a 0 dB hairline.
private struct ProfileSparklineView: View {
    /// Gentle curves stay gentle: the plot never zooms in past ±6 dB.
    private static let minimumSpanDb: Float = 6

    let gainsDb: [Float]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let midY = size.height / 2
            context.fill(Path(CGRect(x: 0, y: midY - 0.5, width: size.width, height: 1)), with: .color(Theme.line))

            guard gainsDb.count > 1 else { return }
            let span = max(gainsDb.map(abs).max() ?? 0, Self.minimumSpanDb)
            let points = gainsDb.enumerated().map { index, gain in
                CGPoint(
                    x: 1 + Double(index) / Double(gainsDb.count - 1) * (size.width - 2),
                    y: midY - Double(gain / span) * (midY - 1.5)
                )
            }

            // Catmull-Rom spline through every band so peaks keep their true height.
            var curve = Path()
            curve.move(to: points[0])
            for index in 0..<points.count - 1 {
                let previous = points[max(index - 1, 0)]
                let start = points[index]
                let end = points[index + 1]
                let next = points[min(index + 2, points.count - 1)]
                curve.addCurve(
                    to: end,
                    control1: CGPoint(x: start.x + (end.x - previous.x) / 6, y: start.y + (end.y - previous.y) / 6),
                    control2: CGPoint(x: end.x - (next.x - start.x) / 6, y: end.y - (next.y - start.y) / 6)
                )
            }
            context.stroke(curve, with: .color(tint), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 44, height: 14)
        .accessibilityHidden(true)
    }
}
