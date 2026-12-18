import XCTest
@testable import Reed

/// The Qwen lifecycle (PR #33 review), driven through `MLXCleanup.Seams`:
/// the production actor, with the download and the MLX load replaced by
/// gates a test can hold open, so each interleaving the review reproduced
/// runs here deterministically.
final class MLXCleanupLifecycleTests: XCTestCase {
    /// A suspension point a seam waits in until the test opens it.
    actor Gate {
        private(set) var entered = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var open = false

        func pass() async {
            entered += 1
            if open { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func release() {
            open = true
            waiting.forEach { $0.resume() }
            waiting.removeAll()
        }

        func waitEntered(_ count: Int = 1) async {
            while entered < count { await Task.yield() }
        }
    }

    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        var get: T { lock.withLock { value } }
        func set(_ new: T) { lock.withLock { value = new } }
        func update(_ change: (inout T) -> Void) { lock.withLock { change(&value) } }
    }

    struct Echo: CleanupGenerator {
        func generate(instructions: String, user: String, budget: Int) async throws -> String { user }
    }

    struct Failure: Error {}

    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "mlx-lifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: directory.appending(path: "model.safetensors"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func seams(fetch: @escaping @Sendable (URL, @escaping @Sendable (QwenPhase) async -> Void) async throws -> Void = { _, _ in },
                       load: @escaping @Sendable (URL) async throws -> any CleanupGenerator = { _ in Echo() },
                       status: CleanupModelStatus? = nil,
                       wanted: Box<Bool> = Box(true),
                       loads: Box<Int> = Box(0)) -> MLXCleanup.Seams {
        MLXCleanup.Seams(
            fetch: fetch,
            load: { loads.update { $0 += 1 }; return try await load($0) },
            publish: { phase, generation in
                if let status { await MainActor.run { status.apply(phase, generation: generation) } }
            },
            wanted: { wanted.get },
            loaded: { _ in })
    }

    // MARK: - Timing (P21)

    func testOnlyRealCleanupsAreTimedNotTheWarmUpOrAFailure() async {
        let timed = Box<[Double]>([])
        var seams = seams()
        seams.timed = { ms in timed.update { $0.append(ms) } }
        let cleanup = MLXCleanup(directory: directory, seams: seams)
        let ready = await cleanup.waitUntilReady()
        XCTAssertTrue(ready)
        XCTAssertEqual(timed.get.count, 0, "the warm-up is not a dictation")
        _ = await cleanup.cleanIfReady(instructions: "i", user: "hello", chunkChars: 5)
        _ = await cleanup.cleanIfReady(instructions: "i", user: "again", chunkChars: 5)
        XCTAssertEqual(timed.get.count, 2)

        let failing = MLXCleanup(directory: directory, seams: {
            var broken = self.seams(load: { _ in Broken() })
            broken.timed = { ms in timed.update { $0.append(ms) } }
            return broken
        }())
        _ = await failing.waitUntilReady()
        _ = await failing.cleanIfReady(instructions: "i", user: "x", chunkChars: 1)
        XCTAssertEqual(timed.get.count, 2, "a failed cleanup is not timed")
    }

    struct Broken: CleanupGenerator {
        func generate(instructions: String, user: String, budget: Int) async throws -> String { throw Failure() }
    }

    // MARK: - A cancelled load reports nothing and installs nothing

    @MainActor
    func testALoadCancelledMidDownloadNeitherLoadsNorPublishesAfterTheSwitch() async {
        let gate = Gate()
        let status = CleanupModelStatus()
        let loads = Box(0)
        let cleanup = MLXCleanup(directory: directory, seams: seams(
            fetch: { _, report in
                await gate.pass()
                // What the download's progress ticker does after a cancel.
                await report(.downloading(received: 1, total: 2))
            },
            status: status, loads: loads))
        await cleanup.prepare()
        await gate.waitEntered()
        await cleanup.unload()                  // the user picked Apple's model
        XCTAssertEqual(status.phase, .absent)
        await gate.release()
        for _ in 0..<50 { await Task.yield() }  // the old worker runs to its end
        XCTAssertEqual(status.phase, .absent, "a cancelled worker's progress replaced the newer state")
        XCTAssertEqual(loads.get, 0)
    }

    @MainActor
    func testACancelledWorkerNeverReachesTheLoader() async {
        let gate = Gate()
        let loads = Box(0)
        let cleanup = MLXCleanup(directory: directory, seams: seams(fetch: { _, _ in await gate.pass() }, loads: loads))
        await cleanup.prepare()
        await gate.waitEntered()
        await cleanup.unload()
        await gate.release()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(loads.get, 0, "the cancelled worker went on to load the model")
        let reply = await cleanup.cleanIfReady(instructions: "", user: "x", chunkChars: 1)
        XCTAssertNil(reply)
    }

    // MARK: - Remove waits for a load still reading the files

    func testRemoveWaitsForACancelledLoadBeforeDeletingTheWeights() async throws {
        let gate = Gate()
        let filesWhenLoadEnded = Box<Bool?>(nil)
        let weights = directory.appending(path: "model.safetensors")
        let cleanup = MLXCleanup(directory: directory, seams: seams(load: { _ in
            await gate.pass()
            filesWhenLoadEnded.set(FileManager.default.fileExists(atPath: weights.path))
            return Echo()
        }))
        await cleanup.prepare()
        await gate.waitEntered()
        let removal = Task { await cleanup.removeDownload() }
        // Give the removal real time to run; it must still be waiting.
        for _ in 0..<100 where FileManager.default.fileExists(atPath: weights.path) {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: weights.path), "Remove deleted the weights under a running load")
        await gate.release()
        await removal.value
        XCTAssertEqual(filesWhenLoadEnded.get, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "Remove kept the download")
    }

    /// Round 2: switching to Apple first (an unload) used to forget the
    /// cancelled loader, so the Remove the picker then offered did not wait.
    func testRemoveAfterSwitchingAwayStillWaitsForTheLoader() async throws {
        let gate = Gate()
        let filesWhenLoadEnded = Box<Bool?>(nil)
        let weights = directory.appending(path: "model.safetensors")
        let cleanup = MLXCleanup(directory: directory, seams: seams(load: { _ in
            await gate.pass()
            filesWhenLoadEnded.set(FileManager.default.fileExists(atPath: weights.path))
            return Echo()
        }))
        await cleanup.prepare()
        await gate.waitEntered()
        await cleanup.unload()                       // the switch to Apple
        let removal = Task { await cleanup.removeDownload() }
        for _ in 0..<100 where FileManager.default.fileExists(atPath: weights.path) {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: weights.path), "Remove deleted the weights under a running load")
        await gate.release()
        await removal.value
        XCTAssertEqual(filesWhenLoadEnded.get, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "Remove kept the download")
    }

    /// Round 3: Remove pressed, then Qwen chosen again and its new load
    /// failed while Remove still waited on the old one. Qwen is the choice
    /// again, so Remove is void: the files and the "failed" state stay.
    @MainActor
    func testRemoveIsVoidWhenQwenIsChosenAgainWhileItWaits() async throws {
        let gate = Gate()
        let status = CleanupModelStatus()
        let calls = Box(0)
        let weights = directory.appending(path: "model.safetensors")
        let cleanup = MLXCleanup(directory: directory, seams: seams(load: { _ in
            calls.update { $0 += 1 }
            if calls.get == 1 { await gate.pass(); return Echo() }
            throw Failure()
        }, status: status))
        await cleanup.prepare()
        await gate.waitEntered()
        await cleanup.unload()                                   // switch to Apple
        let removal = Task { await cleanup.removeDownload() }    // press Remove
        for _ in 0..<50 { await Task.yield() }
        await cleanup.prepare()                                  // choose Qwen again
        while status.phase != .failed { try await Task.sleep(for: .milliseconds(1)) }
        await gate.release()                                     // the old loader returns
        await removal.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: weights.path), "Remove deleted the files Qwen was chosen again for")
        XCTAssertEqual(status.phase, .failed, "Remove replaced the retry state")
    }

    /// Round 4: Qwen chosen again while Remove's own unload was still
    /// publishing. The new load must void Remove however early it starts.
    @MainActor
    func testRemoveIsVoidWhenQwenIsChosenAgainDuringItsUnload() async throws {
        let loader = Gate(), publishing = Gate()
        let status = CleanupModelStatus()
        let calls = Box(0)
        let holdNextUnloadPublish = Box(false)
        let weights = directory.appending(path: "model.safetensors")
        let cleanup = MLXCleanup(directory: directory, seams: MLXCleanup.Seams(
            fetch: { _, _ in },
            load: { _ in
                calls.update { $0 += 1 }
                if calls.get == 1 { await loader.pass(); return Echo() }
                throw Failure()
            },
            publish: { phase, generation in
                if phase == .absent || phase == .downloaded, holdNextUnloadPublish.get {
                    holdNextUnloadPublish.set(false)
                    await publishing.pass()
                }
                await MainActor.run { status.apply(phase, generation: generation) }
            },
            wanted: { true },
            loaded: { _ in }))
        await cleanup.prepare()
        await loader.waitEntered()
        holdNextUnloadPublish.set(true)
        let removal = Task { await cleanup.removeDownload() }   // Remove, held inside its unload
        await publishing.waitEntered()
        await cleanup.prepare()                                 // Qwen chosen again
        while status.phase != .failed { try await Task.sleep(for: .milliseconds(1)) }
        await publishing.release()
        await loader.release()
        await removal.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: weights.path), "Remove deleted the files Qwen was chosen again for")
        XCTAssertEqual(status.phase, .failed, "Remove replaced the retry state")
    }

    /// Round 5: a progress report of the same load, held until after the
    /// load reached Ready, must not take the phase back to downloading.
    @MainActor
    func testALateProgressReportDoesNotUndoReady() async throws {
        let held = Gate()
        let status = CleanupModelStatus()
        let late = Box<Task<Void, Never>?>(nil)
        let cleanup = MLXCleanup(directory: directory, seams: seams(
            fetch: { _, report in
                late.set(Task { await held.pass(); await report(.downloading(received: 1, total: 2)) })
                await held.waitEntered()
            },
            status: status))
        let ready = await cleanup.waitUntilReady()
        XCTAssertTrue(ready)
        while status.phase != .ready { try await Task.sleep(for: .milliseconds(1)) }
        await held.release()
        await late.get?.value
        XCTAssertEqual(status.phase, .ready, "a late progress report undid Ready")
    }

    @MainActor
    func testEachLoadStartsItsPhasesAfresh() {
        let status = CleanupModelStatus()
        status.apply(.ready, generation: 1)
        status.apply(.loading, generation: 1)
        XCTAssertEqual(status.phase, .ready)
        status.apply(.downloaded, generation: 2)                 // unloaded
        status.apply(.downloading(received: 0, total: 1), generation: 3)   // chosen again
        XCTAssertEqual(status.phase, .downloading(received: 0, total: 1))
    }

    // MARK: - A dictation never starts a load

    func testAFailedLoadIsRetriedOnlyWhenAsked() async {
        let loads = Box(0)
        let cleanup = MLXCleanup(directory: directory, seams: seams(load: { _ in throw Failure() }, loads: loads))
        let ready = await cleanup.waitUntilReady()
        XCTAssertFalse(ready)
        for _ in 0..<3 {
            let reply = await cleanup.cleanIfReady(instructions: "", user: "x", chunkChars: 1)
            XCTAssertNil(reply)
        }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(loads.get, 1, "a dictation retried the failed load")
        await cleanup.reconcile()               // "Try again"
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(loads.get, 2)
    }

    // MARK: - Residency follows the one rule

    func testReconcileLoadsAndFreesTheModelWithTheRule() async {
        let wanted = Box(false)
        let loads = Box(0)
        let cleanup = MLXCleanup(directory: directory, seams: seams(wanted: wanted, loads: loads))
        await cleanup.reconcile()
        XCTAssertEqual(loads.get, 0, "loaded while the rule says no (cleanup off, or Apple's model chosen)")
        wanted.set(true)
        await cleanup.reconcile()
        _ = await cleanup.waitUntilReady()
        let served = await cleanup.cleanIfReady(instructions: "", user: "x", chunkChars: 1)
        XCTAssertNotNil(served)
        wanted.set(false)
        await cleanup.reconcile()
        let freed = await cleanup.cleanIfReady(instructions: "", user: "x", chunkChars: 1)
        XCTAssertNil(freed, "still loaded after the rule turned it off")
    }

    func testTheRuleNeedsQwenCleanupOnAndAMacOSThatRunsModels() {
        for choice in CleanupModelChoice.allCases {
            for tier in [LocalCleanupTier.off, .basic, .ai] {
                for modelsRun in [false, true] {
                    XCTAssertEqual(CleanupModelChoice.keepsQwenLoaded(choice: choice, tier: tier, modelsRun: modelsRun),
                                   choice == .qwen && tier == .ai && modelsRun, "\(choice) \(tier) modelsRun=\(modelsRun)")
                }
            }
        }
    }

    // MARK: - Every writer of the tier reaches the model

    @MainActor
    func testEveryTierWriteAndChoiceReachesTheModel() async {
        let calls = Box(0)
        let saved = CleanupModelStatus.reconcileModel
        let savedTier = UserDefaults.standard.string(forKey: LocalCleanup.tierKey)
        let savedChoice = UserDefaults.standard.string(forKey: CleanupModelChoice.key)
        defer {
            CleanupModelStatus.reconcileModel = saved
            UserDefaults.standard.set(savedTier, forKey: LocalCleanup.tierKey)
            UserDefaults.standard.set(savedChoice, forKey: CleanupModelChoice.key)
        }
        CleanupModelStatus.reconcileModel = { calls.update { $0 += 1 } }
        // The debug menu, Settings and onboarding all write through setTier.
        LocalCleanup.setTier(.off)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(calls.get, 1, "a tier change left the model as it was")
        XCTAssertFalse(CleanupModelStatus.shared.cleanupOn)
        CleanupModelStatus.shared.choose(.qwen)
        XCTAssertEqual(calls.get, 2)
    }

    // MARK: - Only the pinned bytes are loaded

    func testRightSizedWrongBytesAreFetchedAgainAndExtraFilesGo() throws {
        let good = Data("pinned weights".utf8)
        let file = MLXCleanup.PinnedFile(name: "model.safetensors", bytes: good.count,
                                         sha256: try sha256(good))
        try Data(count: good.count).write(to: directory.appending(path: file.name))   // zero-filled, right size
        try Data("stray".utf8).write(to: directory.appending(path: "model-00002.safetensors"))
        XCTAssertEqual(try MLXCleanup.filesToFetch([file], in: directory).map(\.name), ["model.safetensors"],
                       "zero-filled weights of the pinned size passed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "model-00002.safetensors").path),
                       "an unpinned .safetensors file stayed where the loader reads it")
        try good.write(to: directory.appending(path: file.name))
        XCTAssertTrue(try MLXCleanup.filesToFetch([file], in: directory).isEmpty)
    }

    private func sha256(_ data: Data) throws -> String {
        let url = directory.appending(path: "hash-me")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try MLXCleanup.sha256(of: url)
    }
}
