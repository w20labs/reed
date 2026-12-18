import XCTest
@testable import Reed

/// P20 (decided 2026-12-16): an update keeps the cleanup a user already
/// had; Qwen is offered, never fetched on its own. Runs `runOnce` against a
/// private defaults suite, the same path `ReedApp.init` takes.
final class CleanupModelUpdateTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "reed-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func installed035(tier: LocalCleanupTier?, choice: CleanupModelChoice? = nil) {
        defaults.set(true, forKey: OnboardingState.completedKey)
        if let tier { defaults.set(tier.rawValue, forKey: LocalCleanup.tierKey) }
        if let choice { defaults.set(choice.rawValue, forKey: CleanupModelChoice.key) }
    }

    private var storedChoice: String? { defaults.string(forKey: CleanupModelChoice.key) }
    private var offerOwed: Bool { defaults.bool(forKey: CleanupModelUpdate.offerKey) }

    // MARK: - The update keeps what the user had

    func testAnUpdatedInstallWithCleanupOnKeepsAppleAndIsOfferedQwen() {
        installed035(tier: .ai)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)
        XCTAssertEqual(storedChoice, CleanupModelChoice.apple.rawValue, "no 3.1 GB download on update")
        XCTAssertTrue(offerOwed)
        XCTAssertEqual(defaults.string(forKey: LocalCleanup.tierKey), LocalCleanupTier.ai.rawValue)
    }

    func testCleanupOffStaysOffWithNoOffer() {
        installed035(tier: .off)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)
        XCTAssertEqual(defaults.string(forKey: LocalCleanup.tierKey), LocalCleanupTier.off.rawValue)
        XCTAssertEqual(storedChoice, CleanupModelChoice.apple.rawValue, "turning cleanup on later stays on Apple")
        XCTAssertFalse(offerOwed)
    }

    func testASavedChoiceIsKept() {
        for choice in CleanupModelChoice.allCases {
            setUp()
            installed035(tier: .ai, choice: choice)
            CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)
            XCTAssertEqual(storedChoice, choice.rawValue)
            XCTAssertFalse(offerOwed, "a saved choice is the user's answer")
            tearDown()
        }
    }

    func testAMacWhereQwenIsNotTheDefaultIsNotOffered() {
        installed035(tier: .ai)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: false, qwenStarted: true)
        XCTAssertEqual(storedChoice, CleanupModelChoice.apple.rawValue)
        XCTAssertFalse(offerOwed)
    }

    func testAnUpdatePausedInEarlierSetupKeepsAppleWithNoOffer() {
        // 0.3.5 saved the tier at its Cleanup step; the user quit before Done.
        defaults.set(LocalCleanupTier.ai.rawValue, forKey: LocalCleanup.tierKey)
        defaults.set(OnboardingState.Step.cleanup.rawValue, forKey: OnboardingState.savedStepKey)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)
        XCTAssertEqual(storedChoice, CleanupModelChoice.apple.rawValue, "launch must not fetch Qwen before an opt-in")
        XCTAssertFalse(offerOwed, "setup resumes with the picker")
    }

    func testAnUpdatePausedBeforeTheCleanupStepIsAnUpdateToo() {
        defaults.set(OnboardingState.Step.cleanup.rawValue - 3, forKey: OnboardingState.savedStepKey)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)
        XCTAssertEqual(storedChoice, CleanupModelChoice.apple.rawValue)
    }

    // MARK: - New installs keep the Qwen default

    func testAFreshInstallIsLeftOnItsDefaultEvenAfterSetup() {
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)     // first launch: setup ahead
        XCTAssertNil(storedChoice)
        defaults.set(true, forKey: OnboardingState.completedKey)               // setup finishes
        defaults.set(LocalCleanupTier.ai.rawValue, forKey: LocalCleanup.tierKey)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)     // next launch
        // Not taken for an update (P20 would pin Apple); the default it set up
        // on is kept (P21 pin; setup itself saves it via markComplete).
        XCTAssertEqual(storedChoice, CleanupModelChoice.qwen.rawValue, "a fresh install is never taken for an update")
        XCTAssertFalse(offerOwed)
    }

    /// PR #38 review: 0.4.0 put a 16 GB base-chip Mac on Qwen by default
    /// without saving it; P21's default would move it to Apple.
    func testA040InstallOnQwenStaysOnQwen() {
        defaults.set(true, forKey: CleanupModelUpdate.checkedKey)              // 0.4.0 ran its P20 check
        defaults.set(true, forKey: OnboardingState.completedKey)
        defaults.set(LocalCleanupTier.ai.rawValue, forKey: LocalCleanup.tierKey)
        // Round 2: whether or not its download finished (its folder exists).
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: false, qwenStarted: true)
        XCTAssertEqual(storedChoice, CleanupModelChoice.qwen.rawValue)
        XCTAssertFalse(offerOwed)
    }

    /// Round 3: 0.4.0 set up on macOS 15 (no picker, rules cleanup), then
    /// macOS 26 and P21 arrive together: no Qwen, no download.
    func testA040InstallThatNeverHadQwenStaysOff() {
        defaults.set(true, forKey: CleanupModelUpdate.checkedKey)
        defaults.set(true, forKey: OnboardingState.completedKey)
        defaults.set(LocalCleanupTier.ai.rawValue, forKey: LocalCleanup.tierKey)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: false, qwenStarted: false)
        XCTAssertEqual(storedChoice, CleanupModelChoice.apple.rawValue)
        XCTAssertFalse(offerOwed)
    }

    func testItRunsOnce() {
        installed035(tier: .ai)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)
        defaults.set(CleanupModelChoice.qwen.rawValue, forKey: CleanupModelChoice.key)   // the user opts in
        defaults.set(false, forKey: CleanupModelUpdate.offerKey)
        CleanupModelUpdate.runOnce(defaults: defaults, qwenEligible: true, qwenStarted: true)
        XCTAssertEqual(storedChoice, CleanupModelChoice.qwen.rawValue)
        XCTAssertFalse(offerOwed)
    }

    // MARK: - The offer

    func testTheOfferShowsOnlyWhileAppleIsChosenAndQwenIsAbsent() {
        XCTAssertTrue(CleanupModelUpdate.offerShows(pending: true, choice: .apple, qwenOnDisk: false, eligible: true))
        XCTAssertFalse(CleanupModelUpdate.offerShows(pending: false, choice: .apple, qwenOnDisk: false, eligible: true))
        XCTAssertFalse(CleanupModelUpdate.offerShows(pending: true, choice: .qwen, qwenOnDisk: false, eligible: true))
        XCTAssertFalse(CleanupModelUpdate.offerShows(pending: true, choice: .apple, qwenOnDisk: true, eligible: true))
    }

    func testWhatsNewOffersAnExplicitDownload() {
        XCTAssertNil(WhatsNew.qwenOffer(shows: false))
        XCTAssertEqual(WhatsNew.qwenOffer(shows: true)?.action, .downloadQwen)
    }

    func testClosingTheOfferStopsWhatsNewButNotSettings() {
        let key = CleanupModelUpdate.offerKey, before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        CleanupModelUpdate.offerPending = true
        WhatsNew.closed(WhatsNew.qwenOffer(shows: true)!)
        XCTAssertFalse(CleanupModelUpdate.offerPending)
        XCTAssertEqual(CleanupModelRow.notes(choice: .apple, phase: .absent, mac: .max(16 << 30)).first?.action, .download,
                       "Settings › Cleanup keeps the offer")
    }

    func testSettingsOffersQwenOnlyWhereItWouldBeTheDefault() {
        XCTAssertEqual(CleanupModelRow.notes(choice: .apple, phase: .absent, mac: .max(16 << 30)).map(\.action), [.download])
        XCTAssertEqual(CleanupModelRow.notes(choice: .apple, phase: .absent, mac: .max(8 << 30)).map(\.action), [nil])
        XCTAssertEqual(CleanupModelRow.notes(choice: .apple, phase: .absent, mac: .base(16 << 30)).map(\.action), [nil], "P21")
        XCTAssertEqual(CleanupModelRow.notes(choice: .apple, phase: .absent, cleanupOn: false, mac: .max(16 << 30)), [])
        XCTAssertEqual(CleanupModelRow.notes(choice: .apple, phase: .downloaded, mac: .max(16 << 30)).map(\.action), [nil, .remove])
    }
}

/// Choosing a model is the answer to the offer, and choosing Qwen gives it a
/// tier that loads it. Drives the real `CleanupModelStatus.choose`.
@MainActor
final class CleanupModelChooseTests: XCTestCase {
    private var saved: [String: Any?] = [:]
    private let keys = [CleanupModelChoice.key, LocalCleanup.tierKey, CleanupModelUpdate.offerKey]

    override func setUp() async throws {
        for key in keys { saved[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() async throws {
        for key in keys {
            if let value = saved[key] ?? nil { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    func testChoosingQwenOnABasicTierTurnsModelCleanupOn() {
        LocalCleanup.setTier(.basic)
        CleanupModelStatus.shared.choose(.qwen)
        XCTAssertEqual(LocalCleanup.tier, .ai)
        XCTAssertTrue(CleanupModelChoice.keepsQwenLoaded(choice: .qwen, tier: LocalCleanup.tier, modelsRun: true),
                      "the download the button promised now starts")
    }

    func testChoosingQwenLeavesCleanupOffAlone() {
        LocalCleanup.setTier(.off)
        CleanupModelStatus.shared.choose(.qwen)
        XCTAssertEqual(LocalCleanup.tier, .off)
    }

    func testAnyChoiceAnswersTheOffer() {
        for choice in CleanupModelChoice.allCases {
            CleanupModelUpdate.offerPending = true
            CleanupModelStatus.shared.choose(choice)
            XCTAssertFalse(CleanupModelUpdate.offerPending, "\(choice)")
        }
    }
}

/// Round 2 of the PR #36 review: the UI never promises a download or a load
/// the cleanup setting prevents.
@MainActor
final class CleanupModelTierPromiseTests: XCTestCase {
    private var savedTier: Any?

    override func setUp() async throws { savedTier = UserDefaults.standard.object(forKey: LocalCleanup.tierKey) }

    override func tearDown() async throws {
        if let savedTier { UserDefaults.standard.set(savedTier, forKey: LocalCleanup.tierKey) }
        else { UserDefaults.standard.removeObject(forKey: LocalCleanup.tierKey) }
        CleanupModelStatus.shared.sync()
    }

    func testWhatsNewDownloadWaitsWhileCleanupIsOff() {
        XCTAssertFalse(WhatsNewView.canDownloadQwen(tier: .off))
        XCTAssertTrue(WhatsNewView.canDownloadQwen(tier: .basic), "choosing Qwen raises .basic")
        XCTAssertTrue(WhatsNewView.canDownloadQwen(tier: .ai))
    }

    func testABasicTierReportsNoQwenProgress() {
        UserDefaults.standard.set(LocalCleanupTier.basic.rawValue, forKey: LocalCleanup.tierKey)
        CleanupModelStatus.shared.sync()
        XCTAssertFalse(CleanupModelStatus.shared.cleanupOn, "no model loads under .basic")
        XCTAssertEqual(CleanupModelRow.notes(choice: .qwen, phase: .downloaded, cleanupOn: CleanupModelStatus.shared.cleanupOn,
                                             mac: .max(32 << 30)), [], "no endless Getting ready")
        UserDefaults.standard.set(LocalCleanupTier.ai.rawValue, forKey: LocalCleanup.tierKey)
        CleanupModelStatus.shared.sync()
        XCTAssertTrue(CleanupModelStatus.shared.cleanupOn)
    }
}
