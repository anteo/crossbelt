import Foundation
import Observation
import Sparkle

@MainActor @Observable
final class UpdateChecker: NSObject, SPUUpdaterDelegate {
    static let shared = UpdateChecker()
    static let repo = "anteo/filetor-plus"
    static var installedVersionLabel: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    private(set) var isAvailable = false
    private(set) var canCheckForUpdates = false
    private(set) var automaticallyChecksForUpdates = false
    private(set) var automaticallyDownloadsUpdates = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    func start() {
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
        )
        self.controller = controller
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
                guard let enabled = change.newValue else { return }
                MainActor.assumeIsolated { self?.canCheckForUpdates = enabled }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] _, change in
                guard let enabled = change.newValue else { return }
                MainActor.assumeIsolated { self?.automaticallyChecksForUpdates = enabled }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.initial, .new]) { [weak self] _, change in
                guard let enabled = change.newValue else { return }
                MainActor.assumeIsolated { self?.automaticallyDownloadsUpdates = enabled }
            },
        ]
        controller.startUpdater()
    }

    func check() {
        guard canCheckForUpdates else { return }
        controller?.updater.checkForUpdates()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = enabled
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        isAvailable = true
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        isAvailable = false
    }
}
