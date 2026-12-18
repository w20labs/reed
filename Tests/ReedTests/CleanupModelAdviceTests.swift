import XCTest
@testable import Reed

/// P21: the model recommended for this Mac, and what the row says about
/// Qwen's speed here.
final class CleanupModelAdviceTests: XCTestCase {
    func testTheChipTierComesFromTheBrandString() {
        XCTAssertEqual(MacChip.parse(brand: "Apple M3 Ultra"), MacChip(name: "M3 Ultra", tier: .ultra))
        XCTAssertEqual(MacChip.parse(brand: "Apple M4 Max"), MacChip(name: "M4 Max", tier: .max))
        XCTAssertEqual(MacChip.parse(brand: "Apple M1 Pro"), MacChip(name: "M1 Pro", tier: .pro))
        XCTAssertEqual(MacChip.parse(brand: "Apple M2"), MacChip(name: "M2", tier: .base))
        XCTAssertEqual(MacChip.parse(brand: "Apple M9 Hyper"), MacChip(name: "M9 Hyper", tier: .unknown))
        XCTAssertEqual(MacChip.parse(brand: ""), MacChip(name: "", tier: .unknown))
        XCTAssertEqual(MacChip.parse(brand: "Intel(R) Core(TM) i9"), MacChip(name: "", tier: .unknown))
        XCTAssertEqual(MacChip.parse(brand: "Apple M12 Max"), MacChip(name: "M12 Max", tier: .max))
    }

    /// PR #38 review: names that merely contain Max or Ultra read as them.
    func testOnlyAnExactChipNameEarnsATier() {
        for brand in ["Apple Magic Max", "Apple M Max", "Apple M4 Max Pro", "Apple M4 Ultra Engineering Sample", "Apple Mx Ultra"] {
            XCTAssertEqual(MacChip.parse(brand: brand).tier, .unknown, brand)
            XCTAssertEqual(CleanupModelAdvice.recommended(ThisMac(chip: .parse(brand: brand), memory: 64 << 30)), .apple, brand)
        }
    }

    func testThisMacsChipIsReadable() {
        XCTAssertNotEqual(MacChip.current.tier, .unknown, "sysctl brand: \(MacChip.current)")
    }

    func testQwenIsRecommendedOnlyOnMaxAndUltraWithTheMemory() {
        func mac(_ brand: String, _ gb: UInt64) -> ThisMac { ThisMac(chip: .parse(brand: brand), memory: gb << 30) }
        XCTAssertEqual(CleanupModelAdvice.recommended(mac("Apple M3 Ultra", 256)), .qwen)
        XCTAssertEqual(CleanupModelAdvice.recommended(mac("Apple M2 Max", 32)), .qwen)
        XCTAssertEqual(CleanupModelAdvice.recommended(mac("Apple M4 Pro", 48)), .apple)
        XCTAssertEqual(CleanupModelAdvice.recommended(mac("Apple M2", 16)), .apple)
        XCTAssertEqual(CleanupModelAdvice.recommended(mac("Apple M9 Hyper", 64)), .apple, "unknown chips get the fast model")
        XCTAssertEqual(CleanupModelAdvice.recommended(mac("Apple M3 Max", 8)), .apple)
    }

    // MARK: the row's words

    func testOnABaseChipAppleChosenNamesTheTradeOff() {
        let notes = CleanupModelRow.notes(choice: .apple, phase: .absent, mac: .base(16 << 30))
        XCTAssertEqual(notes.map(\.text),
                       ["Recommended for this Mac (M2). Qwen is more accurate but takes about 2\u{2060}–\u{2060}4\u{00A0}seconds per dictation here."])
        XCTAssertEqual(notes.map(\.action), [nil], "no download offered where Qwen is not recommended")
    }

    func testOnABaseChipQwenChosenWarnsAndOffersApple() {
        let notes = CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: .base(16 << 30))
        XCTAssertEqual(notes.map(\.text), ["Qwen takes about 2\u{2060}–\u{2060}4\u{00A0}seconds per dictation on this Mac (M2). Apple Intelligence is faster."])
        XCTAssertEqual(notes.map(\.action), [.useApple])
        XCTAssertTrue(notes[0].amber)
    }

    func testAMeasuredTimeReplacesTheEstimate() {
        let slow = CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: .max(32 << 30, qwenMs: 2400))
        XCTAssertEqual(slow.map(\.text), ["Qwen takes about 2.4\u{00A0}s per dictation on this Mac (M3 Max). Apple Intelligence is faster."])
        XCTAssertEqual(slow.map(\.action), [.useApple])
        let quick = CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: .base(16 << 30, qwenMs: 900))
        XCTAssertEqual(quick.map(\.text), ["Qwen takes about 0.9\u{00A0}s per dictation on this Mac (M2)."])
        XCTAssertEqual(quick.map(\.action), [nil])
        XCTAssertFalse(quick[0].amber)
    }

    func testTheSlowLineIsDrawnAtOneAndAHalfSeconds() {
        XCTAssertEqual(CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: .max(32 << 30, qwenMs: 1499)).map(\.action), [nil])
        XCTAssertEqual(CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: .max(32 << 30, qwenMs: 1500)).map(\.action), [.useApple])
    }

    func testSetupShowsTheSameWordsWithoutButtons() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("the setup card needs macOS 26") }
        for (choice, mac) in [(CleanupModelChoice.qwen, ThisMac.base(16 << 30)), (.apple, .max(32 << 30))] {
            let row = CleanupModelRow.notes(choice: choice, phase: choice == .qwen ? .ready : .absent, mac: mac)
            let setup = CleanupModelCard.notes(row)
            XCTAssertEqual(setup.map(\.text), row.map(\.text))
            XCTAssertNotEqual(row.compactMap(\.action), [], "the row has a button to drop")
            XCTAssertEqual(setup.compactMap(\.action), [])
        }
    }

    // MARK: timings

    func testTimingsKeepTheLastTenAndNeedThree() {
        var samples: [Double] = []
        for ms in [500.0, 700] { samples = QwenTimings.adding(ms, to: samples) }
        XCTAssertNil(QwenTimings.median(samples))
        samples = QwenTimings.adding(4000, to: samples)
        XCTAssertEqual(QwenTimings.median(samples), 700, "one slow cleanup does not set the median")
        for _ in 0..<12 { samples = QwenTimings.adding(2000, to: samples) }
        XCTAssertEqual(samples.count, 10)
        XCTAssertEqual(QwenTimings.median(samples), 2000)
    }

    /// PR #38 review: timings measured on another Mac or model revision
    /// (restored preferences, a model update) are not this Mac's.
    func testTimingsBelongToTheChipAndRevisionTheyWereMeasuredOn() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "qwen-timings-\(UUID())"))
        for ms in [450.0, 500, 550] { _ = QwenTimings.record(ms, in: defaults, for: "M3 Ultra|rev1") }
        XCTAssertEqual(QwenTimings.median(QwenTimings.samples(in: defaults, for: "M3 Ultra|rev1")), 500)
        XCTAssertEqual(QwenTimings.samples(in: defaults, for: "M2|rev1"), [], "another chip")
        XCTAssertEqual(QwenTimings.samples(in: defaults, for: "M3 Ultra|rev2"), [], "another model revision")
        _ = QwenTimings.record(2000, in: defaults, for: "M2|rev1")
        XCTAssertEqual(QwenTimings.samples(in: defaults, for: "M2|rev1"), [2000], "starts afresh, not on top")
        XCTAssertTrue(QwenTimings.identity.hasSuffix(MLXCleanup.revision))
    }

    @MainActor
    func testRecordingUpdatesTheStatusAndSurvivesARestart() {
        let before = UserDefaults.standard.object(forKey: QwenTimings.key)
        defer { UserDefaults.standard.set(before, forKey: QwenTimings.key) }
        UserDefaults.standard.removeObject(forKey: QwenTimings.key)
        let status = CleanupModelStatus()
        for ms in [1800.0, 2200, 2000] { status.recordQwen(ms: ms) }
        XCTAssertEqual(status.qwenMs, 2000)
        XCTAssertEqual(CleanupModelStatus().qwenMs, 2000, "a new launch reads the stored timings")
    }

    /// PR #38 review: each model call was timed, so one long dictation
    /// filled the sample. Drives the production cleanup path.
    func testOneDictationIsOneTiming() async throws {
        guard #available(macOS 26.0, *), AICleanup.isAvailable else { throw XCTSkip("needs Apple Intelligence for the model path") }
        let timed = Timings()
        let before = LocalCleanup.qwenTimed
        let tierBefore = UserDefaults.standard.string(forKey: LocalCleanup.tierKey)
        LocalCleanup.qwenServesOverrideForTests = true
        LocalCleanup.qwenTimed = { timed.add($0) }
        UserDefaults.standard.set(LocalCleanupTier.ai.rawValue, forKey: LocalCleanup.tierKey)
        defer {
            LocalCleanup.qwenTimed = before
            LocalCleanup.qwenServesOverrideForTests = nil
            UserDefaults.standard.set(tierBefore, forKey: LocalCleanup.tierKey)
        }
        let text = "so um the meeting is at noon. i mean we can move it.\nuh send the notes to bob, no, to alice.\nand um ship it friday."
        let outcome = await LocalCleanup.applyWithPath(to: text)
        XCTAssertEqual(outcome.path, .ai)
        XCTAssertEqual(timed.values.count, 1, "three paragraphs, one dictation")
        LocalCleanup.qwenServesOverrideForTests = false
        _ = await LocalCleanup.applyWithPath(to: text)
        XCTAssertEqual(timed.values.count, 1, "Apple's model is not timed as Qwen")
    }

    final class Timings: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Double] = []
        var values: [Double] { lock.withLock { stored } }
        func add(_ ms: Double) { lock.withLock { stored.append(ms) } }
    }

    // MARK: advice after a measurement

    /// PR #38 review: Qwen's row measured 2.5 s and offered Apple; after the
    /// switch Apple's row recommended Qwen "under a second".
    func testAMeasuredSlowQwenIsNotRecommendedAfterSwitching() {
        let mac = ThisMac.max(32 << 30, qwenMs: 2500)
        XCTAssertEqual(CleanupModelRow.notes(choice: .qwen, phase: .ready, mac: mac).map(\.action), [.useApple])
        let apple = CleanupModelRow.notes(choice: .apple, phase: .downloaded, mac: mac)
        XCTAssertEqual(apple.first?.text, "Recommended for this Mac (M3 Max). Qwen took about 2.5\u{00A0}s per dictation here.")
        XCTAssertFalse(apple.contains { $0.action == .download })
        let quick = CleanupModelRow.notes(choice: .apple, phase: .downloaded, mac: .base(16 << 30, qwenMs: 800))
        XCTAssertEqual(quick.first?.text, "Qwen took about 0.8\u{00A0}s per dictation on this Mac (M2): more accurate, and quick enough here.")
        XCTAssertEqual(CleanupModelAdvice.recommended(.max(32 << 30, qwenMs: 2500)), .qwen, "the default never moves on a measurement")
    }

    func testUnderSixteenGigabytesOneAmberNoteIsEnough() {
        let notes = CleanupModelRow.notes(choice: .qwen, phase: .failed, mac: .base(8 << 30, qwenMs: 2400))
        XCTAssertEqual(notes.count, 2, "the failure and the memory note, no speed line")
        XCTAssertTrue(notes[1].text.hasPrefix("This Mac has 8\u{00A0}GB"))
        XCTAssertEqual(notes[1].action, .useApple)
    }

    // MARK: no one is moved

    func testASetUpInstallOnQwenWithNoSavedChoiceStaysOnQwen() {
        XCTAssertEqual(CleanupModelUpdate.pinned(stored: nil, onboarded: true, alreadyChecked: true, qwenOnDisk: true), .qwen)
        XCTAssertNil(CleanupModelUpdate.pinned(stored: nil, onboarded: true, alreadyChecked: true, qwenOnDisk: false))
        XCTAssertNil(CleanupModelUpdate.pinned(stored: .apple, onboarded: true, alreadyChecked: true, qwenOnDisk: true))
        XCTAssertNil(CleanupModelUpdate.pinned(stored: nil, onboarded: false, alreadyChecked: true, qwenOnDisk: true), "setup will pin")
        XCTAssertNil(CleanupModelUpdate.pinned(stored: nil, onboarded: true, alreadyChecked: false, qwenOnDisk: true),
                     "an update from 0.3.5 is P20's to decide")
    }

    func testFinishingSetupSavesTheChoiceItShowed() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "pin-\(UUID())"))
        CleanupModelChoice.pinCurrent(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: CleanupModelChoice.key),
                       CleanupModelChoice.defaultChoice(ThisMac(chip: .current, memory: ProcessInfo.processInfo.physicalMemory)).rawValue)
        defaults.set("apple", forKey: CleanupModelChoice.key)
        CleanupModelChoice.pinCurrent(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: CleanupModelChoice.key), "apple", "a saved choice is never overwritten")
    }

    func testCompletingSetupPinsTheChoice() {
        let keys = [CleanupModelChoice.key, OnboardingState.completedKey, OnboardingState.savedStepKey]
        let before = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { UserDefaults.standard.set(value, forKey: key) } }
        UserDefaults.standard.removeObject(forKey: CleanupModelChoice.key)
        OnboardingState.markComplete()
        XCTAssertNotNil(UserDefaults.standard.string(forKey: CleanupModelChoice.key))
    }

    func testAPendingOfferLapsesWhereQwenIsNoLongerRecommended() {
        XCTAssertTrue(CleanupModelUpdate.offerShows(pending: true, choice: .apple, qwenOnDisk: false, eligible: true))
        XCTAssertFalse(CleanupModelUpdate.offerShows(pending: true, choice: .apple, qwenOnDisk: false, eligible: false))
    }
}
