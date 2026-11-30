import EQCoreC
import Foundation

extension EQProfile {
    public static let ap6S15ID = UUID(uuid: (0xE9, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00,
                                             0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01))
    public static let macBookSpeakersID = UUID(uuid: (0xE9, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00,
                                                      0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02))
    public static let flatID = UUID(uuid: (0xE9, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00,
                                           0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03))

    /// Letshuoer S15 planar IEMs on the AP6 DAC.
    public static let ap6S15 = EQProfile(
        id: ap6S15ID,
        name: "AP6 · Letshuoer S15",
        params: eq_params_default_s15_ap6(),
        isBuiltIn: true
    )

    /// Starts flat so laptop speakers can be tuned on their own.
    public static let macBookSpeakers = EQProfile(
        id: macBookSpeakersID,
        name: "MacBook Speakers",
        params: eq_params_default_flat(),
        isBuiltIn: true
    )

    /// The immutable reference profile. It can't be edited, renamed or deleted.
    public static let flat = EQProfile(
        id: flatID,
        name: "Flat",
        params: eq_params_default_flat(),
        isBuiltIn: true
    )

    public static let builtIns = [ap6S15, macBookSpeakers, flat]

    /// Whether this is the protected Flat profile.
    public var isProtected: Bool { id == Self.flatID }
}
