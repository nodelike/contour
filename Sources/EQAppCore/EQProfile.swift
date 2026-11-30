import EQCoreC
import Foundation

/// A named EQ setting that can be bound to any number of output devices.
public struct EQProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Always one value per band, each within `EQBands.gainRange`.
    public var gainsDb: [Float] {
        didSet { gainsDb = EQBands.sanitizeGains(gainsDb) }
    }
    public var bandwidthOct: Float {
        didSet {
            bandwidthOct = EQBands.sanitize(
                bandwidthOct,
                in: EQBands.bandwidthRange,
                fallback: EQBands.defaultBandwidthOct
            )
        }
    }
    public var headroomMode: HeadroomMode
    public var manualPreampDb: Float {
        didSet { manualPreampDb = EQBands.sanitize(manualPreampDb, in: EQBands.manualPreampRange) }
    }
    public var safetyCeilingEnabled: Bool
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        gainsDb: [Float] = [],
        bandwidthOct: Float = EQBands.defaultBandwidthOct,
        headroomMode: HeadroomMode = .clean,
        manualPreampDb: Float = 0,
        safetyCeilingEnabled: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.gainsDb = EQBands.sanitizeGains(gainsDb)
        self.bandwidthOct = EQBands.sanitize(
            bandwidthOct,
            in: EQBands.bandwidthRange,
            fallback: EQBands.defaultBandwidthOct
        )
        self.headroomMode = headroomMode
        self.manualPreampDb = EQBands.sanitize(manualPreampDb, in: EQBands.manualPreampRange)
        self.safetyCeilingEnabled = safetyCeilingEnabled
        self.isBuiltIn = isBuiltIn
    }

    /// Adopts a parameter block from the C core, such as its built-in defaults.
    init(id: UUID, name: String, params: EqParams, isBuiltIn: Bool) {
        self.init(
            id: id,
            name: name,
            gainsDb: floats(fromCArray: params.gains_db),
            bandwidthOct: params.bandwidth_oct,
            headroomMode: HeadroomMode(params.headroom_mode),
            manualPreampDb: params.manual_preamp_db,
            safetyCeilingEnabled: params.safety_ceiling_enabled,
            isBuiltIn: isBuiltIn
        )
    }

    /// Tolerates missing optional keys and re-applies every clamp to hand-edited files.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            name: try values.decode(String.self, forKey: .name),
            gainsDb: try values.decodeIfPresent([Float].self, forKey: .gainsDb) ?? [],
            bandwidthOct: try values.decodeIfPresent(Float.self, forKey: .bandwidthOct)
                ?? EQBands.defaultBandwidthOct,
            headroomMode: try values.decodeIfPresent(HeadroomMode.self, forKey: .headroomMode) ?? .clean,
            manualPreampDb: try values.decodeIfPresent(Float.self, forKey: .manualPreampDb) ?? 0,
            safetyCeilingEnabled: try values.decodeIfPresent(Bool.self, forKey: .safetyCeilingEnabled) ?? true,
            isBuiltIn: try values.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        )
    }

    /// The parameter block handed to the C engine.
    public func toCParams(bypass: Bool) -> EqParams {
        var params = eq_params_default_flat()
        withUnsafeMutableBytes(of: &params.gains_db) { raw in
            let gains = raw.bindMemory(to: Float.self)
            for (index, gain) in gainsDb.prefix(gains.count).enumerated() {
                gains[index] = gain
            }
        }
        params.bandwidth_oct = bandwidthOct
        params.manual_preamp_db = manualPreampDb
        params.headroom_mode = headroomMode.cValue
        params.bypass = bypass
        params.safety_ceiling_enabled = safetyCeilingEnabled
        return params
    }
}
