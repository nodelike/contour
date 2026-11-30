/// The panels that can cover the popover. Inline panels avoid sheets and alerts,
/// which would dismiss a transient popover.
enum PopoverOverlay: Equatable {
    case settings
    case newProfile
    case renameProfile
    case confirmDelete
}
