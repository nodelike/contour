import AppKit
import Combine
import Foundation
import Sparkle

/// Manages Sparkle 2 automatic updates strictly inside real bundled `.app` runs.
///
/// Unbundled invocations (`swift run`, `swift test`, offscreen SwiftUI renders) keep Sparkle
/// inactive so local tests and CLI launches never spawn update sheets or network checks.
@MainActor
final class UpdateController: ObservableObject {
    let isAvailable: Bool
    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates: Bool {
        didSet {
            guard automaticallyChecksForUpdates != oldValue else { return }
            updaterController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    private let updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: AnyCancellable?

    init(bundle: Bundle = .main) {
        let isAppBundle = bundle.bundleURL.pathExtension == "app"
        let hasFeed = Self.nonEmptyInfoString("SUFeedURL", in: bundle) != nil
        let hasPublicKey = Self.nonEmptyInfoString("SUPublicEDKey", in: bundle) != nil

        guard isAppBundle, hasFeed, hasPublicKey else {
            self.isAvailable = false
            self.updaterController = nil
            self.automaticallyChecksForUpdates = false
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.updaterController = controller
        self.isAvailable = true
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates

        self.canCheckObservation = controller.updater
            .publisher(for: \.canCheckForUpdates, options: [.initial, .new])
            .receive(on: RunLoop.main)
            .sink { [weak self] canCheck in
                self?.canCheckForUpdates = canCheck
            }
    }

    /// Reads `CFBundleShortVersionString` and `CFBundleVersion` from `Bundle.main`, e.g. `v0.1.0 (1)`.
    var versionDescription: String {
        Self.formatVersion(in: .main)
    }

    func checkForUpdates() {
        guard let updaterController, canCheckForUpdates else { return }
        NSApp.activate(ignoringOtherApps: true)
        updaterController.checkForUpdates(nil)
    }

    private static func formatVersion(in bundle: Bundle) -> String {
        let short = nonEmptyInfoString("CFBundleShortVersionString", in: bundle)
        let build = nonEmptyInfoString("CFBundleVersion", in: bundle)
        switch (short, build) {
        case let (short?, build?):
            return "v\(short) (\(build))"
        case let (short?, nil):
            return "v\(short)"
        default:
            return "dev"
        }
    }

    private static func nonEmptyInfoString(_ key: String, in bundle: Bundle) -> String? {
        guard let value = bundle.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
