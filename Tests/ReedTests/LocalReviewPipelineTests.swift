import XCTest
@testable import Reed

/// P16 through the coordinator: a local press begins a collector, a
/// segment's cleanup is recorded under its index with timings and a
/// not-attempted chunk on the default tier, delivery takes the injector's
/// receipt and yields the counts, a fallback discards speculative work,
/// and a cloud press has no collector. Transcription is the test seam;
/// nothing is written to disk (this process has no review directory).
@MainActor
final class LocalReviewPipelineTests: XCTestCase {
    private var coordinator: Coordinator!
    private var savedOnboarding: Any?
    private var savedTier: String?
    private let wav = WAVWriter.wrap(pcm: Data(count: 3_200), sampleRate: 16_000, channels: 1, bitsPerSample: 16)

    override func setUp() {
        super.setUp()
        savedOnboarding = UserDefaults.standard.object(forKey: OnboardingState.completedKey)
        UserDefaults.standard.set(true, forKey: OnboardingState.completedKey)
        // The default tier on any Mac: rules only, the model never asked.
        savedTier = UserDefaults.standard.string(forKey: LocalCleanup.tierKey)
        LocalCleanup.setTier(.basic)
        coordinator = Coordinator()
    }

    override func tearDown() {
        Coordinator.transcribeOverride = nil
        if let savedOnboarding { UserDefaults.standard.set(savedOnboarding, forKey: OnboardingState.completedKey) }
        else { UserDefaults.standard.removeObject(forKey: OnboardingState.completedKey) }
        if let savedTier { UserDefaults.standard.set(savedTier, forKey: LocalCleanup.tierKey) }
        else { UserDefaults.standard.removeObject(forKey: LocalCleanup.tierKey) }
        super.tearDown()
    }

    private let receipt = TextInjector.Receipt(text: "Hello from the segment.", target: "org.tabby", method: "paste")

    func testAPressCollectsItsSegmentWithTimingsAndDeliveryYieldsCounts() async throws {
        Coordinator.transcribeOverride = { _ in "hello from the segment" }
        coordinator.beginReview()
        let collector = try XCTUnwrap(coordinator.review)
        XCTAssertFalse(collector.keepsContent, "no review key in this process: content is not kept")
        XCTAssertNil(LocalCleanup.observer, "the collector is never held anywhere global")

        let text = await coordinator.cleanSegment(wav: wav, rmsDB: -20, index: 2, boundary: .pause, into: collector)
        XCTAssertNotNil(text)
        let counts = try XCTUnwrap(coordinator.deliverReview(injection: receipt, timings: .init(totalSeconds: 0.5), releasedAt: Date()))
        XCTAssertEqual(counts.chunks, 1, "the basic tier never asks the model, and that is counted as one chunk")
        XCTAssertEqual(counts.notAttempted, ["tier-basic": 1])
        let record = collector.finish(.init(injection: .init(text: "", target: nil, method: "ax"),
                                            timings: .init(totalSeconds: 0.5), mode: "localOnly", engine: "parakeet"))
        XCTAssertEqual(record.segments.map(\.index), [2])
        XCTAssertEqual(record.segments[0].boundary, .pause)
        XCTAssertEqual(record.segments[0].audioMs, 100, "3 200 bytes of 16 kHz int16 is 100 ms")
        XCTAssertNotNil(record.segments[0].asrMs)
        XCTAssertNotNil(record.segments[0].cleanupPath)
        XCTAssertEqual(record.chunks.map(\.outcome), [.notAttempted])
        XCTAssertEqual(record.segments[0].raw, "", "without the key the recognizer's words are not retained")

        coordinator.endReview()
        XCTAssertNil(coordinator.review)
    }

    /// P21, PR #38 review round 2: an overlapped press cleans each segment
    /// on its own; Qwen's time is recorded once per press, at delivery, and
    /// only when Qwen did every segment's model work.
    func testAnOverlappedPressRecordsOneQwenTiming() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("the model tier needs macOS 26") }
        let timed = CleanupModelAdviceTests.Timings()
        let before = LocalCleanup.qwenTimed
        LocalCleanup.qwenTimed = { timed.add($0) }
        LocalCleanup.qwenServesOverrideForTests = true
        LocalCleanup.setTier(.ai)
        let apple = CleanupModelAdviceTests.Timings()
        LocalCleanup.modelCallOverrideForTests = { chunk, _ in
            LocalCleanup.served?.note(apple.values.isEmpty ? .qwen : .apple)
            return .text(chunk)
        }
        defer {
            LocalCleanup.qwenTimed = before
            LocalCleanup.qwenServesOverrideForTests = nil
            LocalCleanup.modelCallOverrideForTests = nil
        }
        Coordinator.transcribeOverride = { _ in "so um send the notes to alice" }
        for spoiled in [false, true] {
            if spoiled { apple.add(0) }                                   // Apple serves this press
            coordinator.beginReview()
            let collector = try XCTUnwrap(coordinator.review)
            for (index, boundary) in [(0, ReviewRecord.Boundary.pause), (1, .pause), (2, .tail)] {
                _ = await coordinator.cleanSegment(wav: wav, rmsDB: -20, index: index, boundary: boundary, into: collector)
            }
            // Released after all the work: every segment was cleaned while
            // the user was still talking, so Qwen added no wait.
            _ = coordinator.deliverReview(injection: receipt, timings: .init(totalSeconds: 0.5), releasedAt: Date() + 60)
            coordinator.endReview()
        }
        XCTAssertEqual(timed.values.count, 1, "three segments, one press, one timing; the Apple press none")
        XCTAssertEqual(timed.values.first, 0, "work before the release is not waited for")
    }

    /// The re-clean across a pause is part of the press's model work too.
    func testTheReCleanAcrossAPauseCountsTowardThePress() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("the model tier needs macOS 26") }
        LocalCleanup.qwenServesOverrideForTests = true
        LocalCleanup.setTier(.ai)
        LocalCleanup.modelCallOverrideForTests = { chunk, _ in LocalCleanup.served?.note(.apple); return .text(chunk) }
        defer { LocalCleanup.qwenServesOverrideForTests = nil; LocalCleanup.modelCallOverrideForTests = nil }
        let collector = DictationReview(keepsContent: false)
        let start = Date()
        collector.modelPass(LocalCleanup.Outcome(text: "x", path: .ai, reason: nil, modelUse: .qwen(start: start, end: start + 0.4)))
        XCTAssertEqual(try XCTUnwrap(collector.qwenMs(releasedAt: start)), 400, accuracy: 0.01)
        _ = await LocalCleanup.$observer.withValue(collector) {
            await Coordinator.recleanAcrossPause("send it to bob, no", "to alice.")
        }
        XCTAssertNil(collector.qwenMs(releasedAt: start), "Apple re-cleaned the seam: not all Qwen's")
    }

    /// Round 3: Qwen work done while the user was still talking cost no
    /// wait; only the part after the release counts.
    func testOnlyQwenWorkAfterTheReleaseIsTheWait() throws {
        let collector = DictationReview(keepsContent: false)
        let t0 = Date()
        collector.modelPass(.init(text: "", path: .ai, reason: nil, modelUse: .qwen(start: t0, end: t0 + 0.9)))        // a head, mid-speech
        collector.modelPass(.init(text: "", path: .ai, reason: nil, modelUse: .qwen(start: t0 + 0.8, end: t0 + 1.79))) // spans the release
        collector.modelPass(.init(text: "", path: .ai, reason: nil, modelUse: .qwen(start: t0 + 1.8, end: t0 + 1.94))) // the tail
        XCTAssertEqual(try XCTUnwrap(collector.qwenMs(releasedAt: t0 + 1.65)), 140 + 140, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(collector.qwenMs(releasedAt: t0 + 5)), 0, accuracy: 0.01, "all done before the release")
    }

    /// Round 4: a head still finishing while the tail runs is one wait,
    /// not two.
    func testOverlappingQwenPassesAreOneWait() throws {
        let collector = DictationReview(keepsContent: false)
        let release = Date()
        collector.modelPass(.init(text: "", path: .ai, reason: nil, modelUse: .qwen(start: release - 1, end: release + 0.8)))
        collector.modelPass(.init(text: "", path: .ai, reason: nil, modelUse: .qwen(start: release + 0.05, end: release + 0.92)))
        collector.modelPass(.init(text: "", path: .ai, reason: nil, modelUse: .qwen(start: release + 1.0, end: release + 1.1)))
        XCTAssertEqual(try XCTUnwrap(collector.qwenMs(releasedAt: release)), 920 + 100, accuracy: 1)
    }

    /// Round 3: a failed Apple call still spoils an all-Qwen press, even
    /// though its pass fell back to the rules.
    func testAFailedAppleCallStillSpoilsTheQwenTiming() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("the model tier needs macOS 26") }
        LocalCleanup.qwenServesOverrideForTests = true
        LocalCleanup.setTier(.ai)
        LocalCleanup.modelCallOverrideForTests = { _, _ in LocalCleanup.served?.note(.apple); return .failed("error") }
        defer { LocalCleanup.qwenServesOverrideForTests = nil; LocalCleanup.modelCallOverrideForTests = nil }
        let tail = await LocalCleanup.applyWithPath(to: "so um ship it on friday")
        XCTAssertNotEqual(tail.path, .ai, "the failed call fell back to the rules")
        XCTAssertEqual(tail.modelUse, .other)
        let collector = DictationReview(keepsContent: false)
        let t0 = Date()
        collector.modelPass(.init(text: "", path: .ai, reason: nil, modelUse: .qwen(start: t0, end: t0 + 0.5)))
        collector.modelPass(tail)
        XCTAssertNil(collector.qwenMs(releasedAt: t0))
    }

    /// The recording rides delivery to the store only while content is kept.
    func testDeliveryPassesTheRecordingAlongWithTheReceipt() {
        coordinator.beginReview()
        let collector = coordinator.review!
        XCTAssertFalse(collector.keepsContent)
        _ = coordinator.deliverReview(injection: receipt, timings: .init(totalSeconds: 0.1), releasedAt: Date(), audio: wav)
        // No key in this process: nothing is written (the store has no directory), and
        // the record itself never carries audio bytes — only the store names the file.
        let record = collector.finish(.init(injection: .init(text: "", target: nil, method: "ax"),
                                            timings: .init(totalSeconds: 0.1), mode: "localOnly", engine: "parakeet"))
        XCTAssertNil(record.audioFile)
    }

    func testDeliveryRecordsTheReceiptNotThePipelinesString() {
        coordinator.beginReview()
        let collector = coordinator.review!
        _ = coordinator.deliverReview(injection: .init(text: "sanitized text", target: "com.apple.Terminal", method: "paste"),
                                      timings: .init(totalSeconds: 0.1), releasedAt: Date())
        let record = collector.finish(.init(injection: .init(text: "sanitized text", target: "com.apple.Terminal", method: "paste"),
                                            timings: .init(totalSeconds: 0.1), mode: "localOnly", engine: "parakeet"))
        XCTAssertEqual(record.finalText, "", "content is not kept without the key")
        XCTAssertEqual(record.injectionMethod, "paste", "but the path that reached the destination is")
    }

    func testAFallbackReplacesTheCollectorBeforeSinglePass() async throws {
        Coordinator.transcribeOverride = { _ in "speculative words" }
        coordinator.beginReview()
        let speculative = try XCTUnwrap(coordinator.review)
        _ = await coordinator.cleanSegment(wav: wav, rmsDB: -20, index: 0, boundary: .pause, into: speculative)
        XCTAssertEqual(speculative.counts.chunks, 1)
        coordinator.abandonOverlapForSinglePass()
        let fresh = try XCTUnwrap(coordinator.review, "a collector stays for the single-pass result")
        XCTAssertFalse(fresh === speculative)
        XCTAssertEqual(fresh.counts, CleanupCounts())
        XCTAssertEqual(coordinator.overlap.segmentCount, 0, "the session was reset in the same step")
    }

    func testAnAbortedPressEndsTheReview() {
        coordinator.beginReview()
        XCTAssertNotNil(coordinator.review)
        coordinator.abortPress()
        XCTAssertNil(coordinator.review)
    }

    func testNotAttemptedReasonsNameTheTier() {
        XCTAssertEqual(Coordinator.notAttemptedReason(.init(text: "", path: .raw, reason: nil)), "tier-off")
        XCTAssertEqual(Coordinator.notAttemptedReason(.init(text: "", path: .basic, reason: nil)), "tier-basic")
        XCTAssertEqual(Coordinator.notAttemptedReason(.init(text: "", path: .basic, reason: "ai-unavailable")), "ai-unavailable")
        XCTAssertEqual(Coordinator.notAttemptedReason(.init(text: "", path: .fast, reason: "fast")), "fast-path")
    }
}
