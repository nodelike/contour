/// The engine buffer sizes the app offers.
public enum BufferFrames: Int, CaseIterable, Identifiable, Sendable {
    case frames64 = 64
    case frames128 = 128
    case frames256 = 256

    public static let `default` = BufferFrames.frames64

    public var id: Self { self }
}
