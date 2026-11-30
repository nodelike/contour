import Foundation

extension Float {
    /// One decimal with an explicit sign, such as `+13.4`, `-2.0` or `0.0`.
    var signedDecibels: String {
        let rounded = (self * 10).rounded() / 10
        return Double(rounded == 0 ? 0 : rounded).formatted(
            .number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))
        )
    }
}
