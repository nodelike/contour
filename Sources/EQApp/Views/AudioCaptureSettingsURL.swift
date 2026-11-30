import Foundation

extension URL {
    /// The Audio Capture pane in System Settings › Privacy & Security.
    static let audioCaptureSettings = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
    )!
}
