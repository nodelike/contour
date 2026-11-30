import EQCoreC
import Foundation

/// The opaque `ctx` handed to the C engine. The engine holds one retain on it
/// until it is destroyed, and it only weakly references the controller.
final class EngineCallbackContext: @unchecked Sendable {
    /// Only touched on the main actor.
    @MainActor weak var controller: AudioController?
}

// These are file-scope so they carry no actor isolation: the engine may call them on any thread.

let engineDeviceDidChange: @convention(c) (UnsafePointer<EqDeviceInfo>?, UnsafeMutableRawPointer?) -> Void = {
    devicePointer, opaque in
    guard let opaque else { return }
    let context = Unmanaged<EngineCallbackContext>.fromOpaque(opaque).takeUnretainedValue()
    // The pointer is only valid for the duration of this call, so copy before hopping.
    let device = devicePointer.map { OutputDevice($0.pointee) }

    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            context.controller?.engineDidChangeDevice(device)
        }
    }
}

let engineStatusDidChange: @convention(c) (EqEngineStatus, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = {
    status, messagePointer, opaque in
    guard let opaque else { return }
    let context = Unmanaged<EngineCallbackContext>.fromOpaque(opaque).takeUnretainedValue()
    let message = messagePointer.map { String(cString: $0) } ?? ""
    let newStatus = EngineStatus(status)

    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            context.controller?.engineDidChangeStatus(newStatus, message: message)
        }
    }
}
