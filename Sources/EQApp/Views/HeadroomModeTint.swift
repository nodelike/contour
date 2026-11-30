import EQAppCore
import SwiftUI

extension HeadroomMode {
    var tint: Color {
        switch self {
        case .clean: Theme.live
        case .punch: Theme.warn
        case .manual: Theme.acc
        }
    }
}
