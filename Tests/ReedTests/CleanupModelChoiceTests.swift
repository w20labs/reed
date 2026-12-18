import XCTest
@testable import Reed

/// P19: the cleanup model choice — its default, what the Settings row says
/// in every state, and that a chosen, loaded Qwen runs the model tier even
/// with Apple Intelligence off.
final class CleanupModelChoiceTests: XCTestCase {
    private var savedChoice: String?
    private var savedTier: String?

    override func setUp() {
        savedChoice = UserDefaults.standard.string(forKey: CleanupModelChoice.key)
        savedTier = UserDefaults.standard.string(forKey: LocalCleanup.tierKey)
    }

    override func tearDown() {
        restore(savedChoice, CleanupModelChoice.key)
        restore(savedTier, LocalCleanup.tierKey)
        LocalCleanup.modelCallOverrideForTests = nil
        LocalCleanup.qwenServesOverrideForTests = nil
        LocalCleanup.appleServesOverrideForTests = nil
        QwenLoaded.set(false)
    }

    private func restore(_ value: String?, _ key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    // MARK: default and stored choice

    func testTheDefaultFollowsTheAdvice() {
        XCTAssertEqual(CleanupModelChoice.defaultChoice(.max(8 << 30)), .apple)
        XCTAssertEqual(CleanupModelChoice.defaultChoice(.max((16 << 30) - 1)), .apple)
        XCTAssertEqual(CleanupModelChoice.defaultChoice(.max(16 << 30)), .qwen)
        XCTAssertEqual(CleanupModelChoice.defaultChoice(.base(64 << 30)), .apple, "P21: a base chip is too slow for Qwen by default")
    }

    func testAStoredChoiceWinsAndAnUnknownOneFallsBackToTheDefault() {
        UserDefaults.standard.set("apple", forKey: CleanupModelChoice.key)
        XCTAssertEqual(CleanupModelChoice.current, .apple)
        UserDefaults.standard.set("qwen35-4b", forKey: CleanupModelChoice.key)
        XCTAssertEqual(CleanupModelChoice.current, .qwen)
        UserDefaults.standard.set("gemma", forKey: CleanupModelChoice.key)
        XCTAssertEqual(CleanupModelChoice.current,
                       CleanupModelChoice.defaultChoice(ThisMac(chip: .current, memory: ProcessInfo.processInfo.physicalMemory)))
    }

    /// A fresh install (no tier stored, read as `.basic`) never downloads
    /// at launch: onboarding's Cleanup step starts it, in view.
    func testLaunchLoadsQwenOnlyForAnInstallWithCleanupOn() {
        UserDefaults.standard.removeObject(forKey: LocalCleanup.tierKey)
        XCTAssertFalse(CleanupModelChoice.keepsQwenLoaded(choice: .qwen, tier: LocalCleanup.tier, modelsRun: true), "fresh install")
    }

    func testQwenServesOnlyWhenChosenAndLoaded() {
        QwenLoaded.set(true)
        UserDefaults.standard.set("apple", forKey: CleanupModelChoice.key)
        XCTAssertFalse(LocalCleanup.qwenServes, "loaded but not chosen: Apple's model was picked")
        UserDefaults.standard.set("qwen35-4b", forKey: CleanupModelChoice.key)
        XCTAssertTrue(LocalCleanup.qwenServes)
        QwenLoaded.set(false)
        XCTAssertFalse(LocalCleanup.qwenServes, "chosen but not loaded (downloading)")
    }

    // MARK: routing

    /// Apple Intelligence off: only a chosen, loaded Qwen keeps the model
    /// tier; otherwise the rules pass, labelled as before.
    func testQwenRunsTheModelTierWithAppleIntelligenceOff() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("the model tier needs macOS 26") }
        LocalCleanup.setTier(.ai)
        LocalCleanup.appleServesOverrideForTests = false
        LocalCleanup.modelCallOverrideForTests = { text, _ in .text(text.replacingOccurrences(of: "um ", with: "")) }

        LocalCleanup.qwenServesOverrideForTests = false
        let rules = await LocalCleanup.applyWithPath(to: "so um the meeting is at noon.")
        XCTAssertEqual(rules.path, .basic)
        XCTAssertEqual(rules.reason, "ai-unavailable")

        LocalCleanup.qwenServesOverrideForTests = true
        let model = await LocalCleanup.applyWithPath(to: "so um the meeting is at noon.")
        XCTAssertEqual(model.path, .ai)
    }

    // MARK: the Settings row

    private let big = ThisMac.max(32 << 30)
    private let small = ThisMac.max(8 << 30)

    func testAppleChosenOffersToRemoveALeftoverDownloadOnly() {
        // P20: on a Mac where Qwen would be the default, Apple chosen and Qwen
        // absent offers the download instead (CleanupModelUpdateTests).
        XCTAssertEqual(CleanupModelRow.notes(choice: .apple, phase: .absent, mac: small).map(\.action), [nil])
        let notes = CleanupModelRow.notes(choice: .apple, phase: .downloaded, mac: small)
        XCTAssertEqual(notes.map(\.action), [nil, .remove])
        XCTAssertTrue(notes[1].text.contains("3.1\u{00A0}GB"), notes[1].text)
    }

    func testQwenDownloadingShowsProgress() throws {
        let notes = CleanupModelRow.notes(choice: .qwen, phase: .downloading(received: 1_200_000_000, total: 3_000_000_000),
                                          mac: big)
        XCTAssertEqual(notes.count, 2, "progress, then the speed on this Mac")
        XCTAssertEqual(try XCTUnwrap(notes[0].progress), 0.4, accuracy: 0.001)
        XCTAssertTrue(notes[0].text.hasPrefix("Downloading - 1.2 of 3.0\u{00A0}GB."), notes[0].text)
    }

    func testQwenFailureIsAmberWithRetry() {
        let notes = CleanupModelRow.notes(choice: .qwen, phase: .failed, mac: big)
        XCTAssertEqual(notes.first?.action, .retry)
        XCTAssertTrue(notes[0].amber)
    }

    func testQwenReadySaysOnlyHowFastItIsUnlessMemoryIsShort() {
        let ready = CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: big)
        XCTAssertEqual(ready.map(\.text), ["Recommended for this Mac (M3 Max): Qwen adds under a second to each dictation."])
        let notes = CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: small)
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].amber)
        XCTAssertTrue(notes[0].text.hasPrefix("This Mac has 8\u{00A0}GB of memory"), notes[0].text)
    }

    func testCleanupOffLeavesTheQwenRowQuiet() {
        for phase in [QwenPhase.absent, .downloaded, .failed] {
            XCTAssertEqual(CleanupModelRow.notes(choice: .qwen, phase: phase, cleanupOn: false, mac: small), [])
        }
    }

    func testEveryQwenPhaseBeforeReadySaysCleanupContinues() {
        for phase in [QwenPhase.absent, .downloaded, .loading, .downloading(received: 0, total: 1), .failed] {
            let first = CleanupModelRow.notes(choice: .qwen, phase: phase, mac: big).first
            XCTAssertTrue(first?.text.contains("Reed cleans dictations as before") ?? false, "\(phase): \(String(describing: first))")
        }
    }
}

extension ThisMac {
    static func max(_ memory: UInt64, qwenMs: Double? = nil) -> ThisMac {
        ThisMac(chip: .parse(brand: "Apple M3 Max"), memory: memory, qwenMs: qwenMs)
    }

    static func base(_ memory: UInt64, qwenMs: Double? = nil) -> ThisMac {
        ThisMac(chip: .parse(brand: "Apple M2"), memory: memory, qwenMs: qwenMs)
    }
}
