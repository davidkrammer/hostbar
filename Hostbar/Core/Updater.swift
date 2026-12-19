import AppKit
import Observation
import Sparkle

/// Automatic updates through Sparkle. The feed (appcast.xml) is attached to every GitHub release and
/// signed with the maintainer's EdDSA key; `SUFeedURL` and `SUPublicEDKey` live in Info.plist.
@Observable
final class Updater: NSObject, SPUStandardUserDriverDelegate {
    static let shared = Updater()

    /// A newer version found by a background check that the user hasn't looked at yet.
    private(set) var availableVersion: String?
    private(set) var automaticallyChecks = false

    @ObservationIgnored private var controller: SPUStandardUpdaterController!

    private override init() {
        super.init()
        // Unit tests run inside the app; don't check for updates there.
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        controller = SPUStandardUpdaterController(startingUpdater: !testing, updaterDelegate: nil, userDriverDelegate: self)
        automaticallyChecks = controller.updater.automaticallyChecksForUpdates
    }

    var canCheck: Bool { controller.updater.canCheckForUpdates }

    func checkForUpdates() {
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    func setAutomaticallyChecks(_ on: Bool) {
        controller.updater.automaticallyChecksForUpdates = on
        automaticallyChecks = on
    }

    // MARK: Gentle reminders (Hostbar has no Dock icon, so an update window could appear behind other apps)

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        // Show it right away only if Hostbar is already in front; otherwise wait for the menu bar badge.
        immediateFocus || NSApp.isActive
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if handleShowingUpdate {
            NSApp.activate()
        } else if !state.userInitiated {
            availableVersion = update.displayVersionString
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        availableVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
