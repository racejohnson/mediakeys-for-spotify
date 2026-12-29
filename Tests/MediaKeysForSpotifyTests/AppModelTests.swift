import Foundation
import SwiftUI
import Testing
@testable import MediaKeysForSpotify

private final class FakeTap: MediaKeyTapping {
    var canStart = true
    private(set) var isRunning = false

    func start() -> Bool {
        isRunning = canStart
        return canStart
    }

    func stop() { isRunning = false }
}

private final class FakeSpotify: SpotifyControlling {
    var isInstalled = true
    var isRunning = false
    var status: AutomationStatus?
    var statusWhenAsked: AutomationStatus?
    var launchSucceeds = true
    private(set) var launches = 0
    private(set) var keys: [MediaKey] = []

    func handle(_ key: MediaKey, launchIfClosed: Bool) -> Task<Void, Never> {
        if launchIfClosed || isRunning { keys.append(key) }
        return Task {}
    }

    func automationStatus(askingIfNeeded: Bool) async -> AutomationStatus? {
        askingIfNeeded ? statusWhenAsked : status
    }

    func launchInBackground() async -> Bool {
        launches += 1
        isRunning = launchSucceeds
        return launchSucceeds
    }
}

private final class FakeAccessibility: AccessibilityChecking {
    var isTrusted = false
    private(set) var prompts = 0
    func prompt() { prompts += 1 }
}

private final class FakeLoginItem: LoginItemManaging {
    var state = LoginItemState.off
    /// Turned off in System Settings: adding it again only gets as far as "needs approval".
    var needsApproval = false
    /// False for a copy outside Applications, which macOS will not add.
    var isFound = true
    private(set) var calls: [Bool] = []
    private(set) var settingsOpened = 0

    func setEnabled(_ enabled: Bool) -> Bool {
        calls.append(enabled)
        guard enabled else {
            state = .off
            return true
        }
        guard isFound else {
            state = .notFound
            return false
        }
        state = needsApproval ? .needsApproval : .enabled
        return true
    }

    func openSystemSettings() { settingsOpened += 1 }
}

/// One model wired to fakes, with its own throwaway UserDefaults.
private final class Harness {
    let defaults: UserDefaults
    let tap = FakeTap()
    let spotify = FakeSpotify()
    let accessibility = FakeAccessibility()
    let loginItem = FakeLoginItem()
    private(set) var openedPanes: [SettingsPane] = []

    init() {
        let suite = "AppModelTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    func makeModel() -> AppModel {
        AppModel(
            defaults: defaults,
            tap: tap,
            spotify: spotify,
            accessibility: accessibility,
            loginItem: loginItem,
            openSettings: { self.openedPanes.append($0) }
        )
    }

    /// Everything allowed.
    func grantAll() {
        accessibility.isTrusted = true
        spotify.status = .granted
    }
}

struct AppModelTests {
    @Test func routeDescriptionTracksWhetherPlayCanOpenSpotify() async {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(model.spotifyDetail == "Finish setup to use Spotify")
        harness.grantAll()
        await model.refresh()
        #expect(model.spotifyDetail == "Opens when you press Play")
        model.isEnabled = false
        #expect(model.spotifyDetail == "Closed")
        harness.spotify.isRunning = true
        await model.refresh()
        #expect(model.spotifyDetail == "Running")
        harness.spotify.isInstalled = false
        await model.refresh()
        #expect(model.spotifyDetail == "Not installed")
    }

    @Test func setupAndRecoveryFitTheSameWidthAsTheActivePanel() async {
        let harness = Harness()
        let model = harness.makeModel()
        func size() -> CGSize {
            let content = PanelView(model: model).environment(\.drawsSwitchesForPictures, true)
            return NSHostingView(rootView: content).fittingSize
        }

        let initial = size()
        model.requestAccessibility()
        harness.spotify.launchSucceeds = false
        await model.requestAutomation()
        let recovery = size()
        #expect(model.automationRequestFailed)
        #expect(recovery.height > initial.height)

        harness.grantAll()
        await model.refresh()
        let ready = size()
        #expect(initial.height > ready.height)
        #expect([initial, recovery, ready].allSatisfy { $0.width == PanelMetrics.width })
    }

    @Test func shortcutsRespectPermissionsAndNeverToggleTheCurrentRoute() async {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(model.chooseShortcut(2))
        #expect(!model.isEnabled)
        #expect(!model.chooseShortcut(1))
        #expect(!model.isEnabled)
        harness.grantAll()
        await model.refresh()
        #expect(model.chooseShortcut(1))
        #expect(model.chooseShortcut(1))
        #expect(!model.chooseShortcut(3))
        #expect(model.isEnabled && harness.tap.isRunning)
        #expect(model.chooseShortcut(2))
        #expect(!model.isEnabled && !harness.tap.isRunning)
        #expect(harness.spotify.launches == 0)
    }

    @Test func playbackControlsFollowTheLiveRouteAndNeverLaunchForASkip() async {
        let harness = Harness()
        let model = harness.makeModel()
        model.sendFromPanel(.playPause)
        #expect(harness.spotify.keys.isEmpty)
        harness.grantAll()
        await model.refresh()
        #expect(model.canSend(.playPause))
        #expect(!model.canSend(.previous))
        model.sendFromPanel(.next)
        model.sendFromPanel(.playPause)
        #expect(harness.spotify.keys == [.playPause])

        harness.spotify.isRunning = true
        await model.refresh()
        model.sendFromPanel(.previous)
        model.sendFromPanel(.next)
        harness.spotify.isRunning = false
        model.sendFromPanel(.next)
        #expect(harness.spotify.keys == [.playPause, .previous, .next])

        harness.spotify.isRunning = true
        model.isEnabled = false
        model.sendFromPanel(.playPause)
        model.isEnabled = true
        model.automationWasDenied()
        model.sendFromPanel(.playPause)
        #expect(harness.spotify.keys.count == 3)
    }

    @Test func keyFeedbackIsBriefAndLocalToTheOpenSpotifyPanel() async {
        let harness = Harness()
        harness.grantAll()
        harness.spotify.isRunning = true
        let model = harness.makeModel()
        await model.refresh()
        model.highlight(.next)
        #expect(model.highlightedKey == nil)
        model.isPanelVisible = true
        model.highlight(.previous)
        #expect(model.highlightedKey == .previous)
        model.sendFromPanel(.next)
        #expect(model.highlightedKey == .next)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.highlightedKey == nil)
        model.highlight(.previous)
        model.isPanelVisible = false
        #expect(model.highlightedKey == nil)
        model.isPanelVisible = true
        model.highlight(.playPause)
        model.isEnabled = false
        #expect(model.highlightedKey == nil)
        model.isPanelVisible = false
    }

    @Test func panelKeepsItsHeightWhenRoutingOrShowingHints() async {
        let harness = Harness()
        harness.grantAll()
        let model = harness.makeModel()
        await model.refresh()
        var sizes: [CGSize] = []
        for active in [true, false] {
            for hints in [true, false] {
                model.isEnabled = active
                let panel = PanelView(model: model, shortcuts: PanelShortcuts(pinned: hints))
                sizes.append(NSHostingView(rootView: panel).fittingSize)
            }
        }
        #expect(sizes.allSatisfy { $0 == sizes.first && $0.width == PanelMetrics.width })
    }

    @Test func enabledByDefaultAndPersisted() {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(model.isEnabled)

        model.isEnabled = false
        #expect(harness.defaults.bool(forKey: "isEnabled") == false)
        #expect(harness.makeModel().isEnabled == false)
    }

    @Test func tapRunsOnlyWhenEnabledAndAccessibilityGranted() async {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(!harness.tap.isRunning)

        harness.accessibility.isTrusted = true
        await model.refresh()
        #expect(harness.tap.isRunning)

        model.isEnabled = false
        #expect(!harness.tap.isRunning)

        model.isEnabled = true
        #expect(harness.tap.isRunning)

        harness.accessibility.isTrusted = false
        await model.refresh()
        #expect(!harness.tap.isRunning)
    }

    @Test func tapStopsWhenAutomationIsDenied() async {
        let harness = Harness()
        harness.accessibility.isTrusted = true
        let model = harness.makeModel()
        #expect(harness.tap.isRunning) // not determined yet: the first press asks

        harness.spotify.status = .denied
        await model.refresh()
        #expect(!harness.tap.isRunning)
        #expect(model.status == .needsSetup)

        harness.spotify.status = .granted
        await model.refresh()
        #expect(harness.tap.isRunning)
    }

    @Test func tapStopsWhenSpotifyIsNotInstalled() async {
        let harness = Harness()
        harness.grantAll()
        harness.spotify.isInstalled = false
        let model = harness.makeModel()
        await model.refresh()
        #expect(!harness.tap.isRunning)
        #expect(model.status == .needsSetup)
        #expect(!model.needsPermission) // nothing the panel can ask for
        #expect(!model.canChooseSpotify)

        harness.spotify.isInstalled = true
        await model.refresh()
        #expect(harness.tap.isRunning)
        #expect(model.status == .active)
    }

    @Test func deniedSendStopsTap() async {
        let harness = Harness()
        harness.grantAll()
        let model = harness.makeModel()
        await model.refresh()
        #expect(harness.tap.isRunning)

        model.automationWasDenied()
        #expect(model.automation == .denied)
        #expect(!harness.tap.isRunning)
    }

    @Test func statusFollowsPermissionsAndChoice() async {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(model.status == .needsSetup)

        harness.accessibility.isTrusted = true
        await model.refresh()
        #expect(model.status == .needsSetup) // Spotify not allowed yet

        harness.spotify.status = .granted
        await model.refresh()
        #expect(model.status == .active)
        #expect(model.canChooseSpotify)

        model.isEnabled = false
        #expect(model.status == .paused)
    }

    @Test func tapStartFailureNeedsSetup() async {
        let harness = Harness()
        harness.grantAll()
        harness.tap.canStart = false
        let model = harness.makeModel()
        await model.refresh()
        #expect(model.status == .needsSetup)
        #expect(!model.isTapRunning)
    }

    @Test func unknownAutomationKeepsLastAnswer() async {
        let harness = Harness()
        harness.grantAll()
        let model = harness.makeModel()
        await model.refresh()
        #expect(model.automation == .granted)

        harness.spotify.status = nil // Spotify quit
        await model.refresh()
        #expect(model.automation == .granted)
        #expect(harness.makeModel().automation == .granted) // and across launches
    }

    @Test func requestingAutomationOpensSpotifyThenAsks() async {
        let harness = Harness()
        harness.spotify.statusWhenAsked = .granted
        let model = harness.makeModel()
        await model.requestAutomation()
        #expect(harness.spotify.launches == 1)
        #expect(model.automation == .granted)
        #expect(model.isSpotifyRunning) // the panel's Spotify row now says "Open"
    }

    @Test func spotifyCannotBeChosenUntilEverythingIsAllowed() async {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(!model.canChooseSpotify)

        harness.accessibility.isTrusted = true
        await model.refresh()
        #expect(!model.canChooseSpotify) // Spotify not allowed yet

        harness.spotify.status = .granted
        await model.refresh()
        #expect(model.canChooseSpotify)

        model.isEnabled = false // off is a choice, not something missing
        #expect(model.canChooseSpotify)
    }

    @Test func refreshTracksWhetherSpotifyIsOpen() async {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(!model.isSpotifyRunning)

        harness.spotify.isRunning = true
        await model.refresh()
        #expect(model.isSpotifyRunning)

        harness.spotify.isRunning = false
        await model.refresh()
        #expect(!model.isSpotifyRunning)
    }

    @Test func secondAccessibilityRequestOpensSettings() {
        let harness = Harness()
        let model = harness.makeModel()
        model.requestAccessibility()
        model.requestAccessibility()
        #expect(harness.accessibility.prompts == 1)
        #expect(harness.openedPanes == [.accessibility])
    }

    @Test func registersLoginItemOnlyOnFirstLaunch() {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(model.opensAtLogin)

        model.setOpensAtLogin(false)
        #expect(!model.opensAtLogin)

        let relaunched = harness.makeModel()
        #expect(!relaunched.opensAtLogin)
        #expect(harness.loginItem.calls == [true, false])
    }

    @Test func refreshPicksUpLoginItemChangedElsewhere() async {
        let harness = Harness()
        let model = harness.makeModel()
        #expect(model.opensAtLogin)

        harness.loginItem.state = .off // removed in System Settings
        await model.refresh()
        #expect(!model.opensAtLogin)
    }

    @Test func blockedLoginItemSaysItNeedsApproval() async {
        let harness = Harness()
        let model = harness.makeModel()
        model.setOpensAtLogin(false)
        harness.loginItem.needsApproval = true
        model.setOpensAtLogin(true)
        #expect(model.opensAtLogin) // on, and waiting
        #expect(model.loginItemIssue == .needsApproval)
        #expect(harness.loginItem.settingsOpened == 0) // the panel offers the link; nothing opens by itself

        model.openLoginItems()
        #expect(harness.loginItem.settingsOpened == 1)

        harness.loginItem.state = .enabled // approved in System Settings
        await model.refresh()
        #expect(model.opensAtLogin)
        #expect(model.loginItemIssue == nil)
    }

    @Test func loginItemOutsideApplicationsIsExplained() async {
        let harness = Harness()
        harness.loginItem.isFound = false
        let model = harness.makeModel()
        #expect(!model.opensAtLogin)
        #expect(model.loginItemIssue == nil) // the first launch's own try is not the person's

        model.setOpensAtLogin(true)
        #expect(!model.opensAtLogin)
        #expect(model.loginItemIssue == .notInApplications)

        await model.refresh() // the poll must not wipe the reason
        #expect(model.loginItemIssue == .notInApplications)

        model.setOpensAtLogin(false)
        #expect(model.loginItemIssue == nil)
    }

    @Test func failedSpotifyLaunchIsReported() async {
        let harness = Harness()
        harness.spotify.launchSucceeds = false
        let model = harness.makeModel()
        await model.requestAutomation()
        #expect(model.automationRequestFailed)
        #expect(model.automation == .notDetermined)
        #expect(!model.isRequestingAutomation)

        harness.spotify.launchSucceeds = true
        harness.spotify.statusWhenAsked = .granted
        await model.requestAutomation()
        #expect(!model.automationRequestFailed)
        #expect(model.automation == .granted)
    }

    @Test func unansweredAutomationRequestIsReported() async {
        let harness = Harness()
        harness.spotify.statusWhenAsked = nil // Spotify opened, but macOS could not say
        let model = harness.makeModel()
        await model.requestAutomation()
        #expect(model.automationRequestFailed)
    }

    @Test func openingAutomationSettingsOpensSpotifySoTheAnswerCanBeRead() async {
        let harness = Harness()
        harness.accessibility.isTrusted = true
        harness.defaults.set("denied", forKey: "spotifyAutomation")
        let model = harness.makeModel()
        #expect(model.automation == .denied)
        await model.refresh() // Spotify is closed, so macOS cannot say otherwise
        #expect(model.automation == .denied)

        harness.spotify.status = .granted // switched back on in System Settings
        await model.openAutomationSettings()
        #expect(harness.openedPanes == [.automation])
        #expect(harness.spotify.launches == 1)
        #expect(model.automation == .granted)
        #expect(model.status == .active)
    }

    @Test func respectsVersionOneLoginOptOut() {
        let harness = Harness()
        harness.defaults.set(false, forKey: "launchAtLogin")
        #expect(!harness.makeModel().opensAtLogin)
        #expect(harness.loginItem.calls.isEmpty)
    }
}
