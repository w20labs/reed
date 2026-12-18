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

    @MainActor
    func testRecordingUpdatesTheStatusAndSurvivesARestart() {
        let before = UserDefaults.standard.array(forKey: QwenTimings.key)
        defer { UserDefaults.standard.set(before, forKey: QwenTimings.key) }
        UserDefaults.standard.removeObject(forKey: QwenTimings.key)
        let status = CleanupModelStatus()
        for ms in [1800.0, 2200, 2000] { status.recordQwen(ms: ms) }
        XCTAssertEqual(status.qwenMs, 2000)
        XCTAssertEqual(CleanupModelStatus().qwenMs, 2000, "a new launch reads the stored timings")
    }
}
