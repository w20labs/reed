import FluidAudio
import XCTest
@testable import Reed

/// The v3 → Ultra upgrade (2026-12-14): v3 serves until Ultra is loaded
/// beside it and swapped in, an unload racing the swap wins, a failed fetch
/// leaves v3 alone, and only v3's own folder is ever deleted. Driven through
/// the client's seams on a private client — no CoreML, no real folders.
final class SpeechModelUpgradeTests: XCTestCase {
    private let provenKey = "parakeet.loaded.ultra"
    private var savedProven: Any?
    private var savedPin: Any?

    override func setUp() {
        super.setUp()
        savedProven = UserDefaults.standard.object(forKey: provenKey)
        savedPin = UserDefaults.standard.object(forKey: ParakeetFlag.key)
        UserDefaults.standard.removeObject(forKey: provenKey)
        UserDefaults.standard.removeObject(forKey: ParakeetFlag.key)
        ParakeetClient.swapLoaderOverride = { _ in AsrManager(config: .default) }
    }

    override func tearDown() {
        ParakeetClient.swapLoaderOverride = nil
        ParakeetClient.afterLoadForTests = nil
        restore(savedProven, provenKey)
        restore(savedPin, ParakeetFlag.key)
        super.tearDown()
    }

    private func restore(_ value: Any?, _ key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func servingV3() async -> ParakeetClient {
        let client = ParakeetClient()
        await client.installForTests(AsrManager(config: .default), variant: "v3")
        return client
    }

    func testOnlyAnUnpinnedInstallOnTheLegacyModelUpgrades() {
        XCTAssertTrue(SpeechModelUpgrade.isNeeded(pinned: nil, running: "v3"))
        XCTAssertFalse(SpeechModelUpgrade.isNeeded(pinned: nil, running: "ultra"))
        XCTAssertFalse(SpeechModelUpgrade.isNeeded(pinned: "v3", running: "v3"), "a debug pin stays put")
    }

    func testTheSwapPutsUltraInPlaceAndProvesIt() async throws {
        let client = await servingV3()
        try await client.swapIn(variant: "ultra")
        let resident = await client.residentVariant
        XCTAssertEqual(resident, "ultra")
        XCTAssertTrue(ModelStore.wasProvenToLoad(variant: "ultra"))
    }

    /// While Ultra loads, v3 is the resident model and Ultra is not proven,
    /// so the resolver still names v3: a dictation in that window runs warm.
    func testV3ServesWhileUltraLoads() async throws {
        let client = await servingV3()
        let (entered, enter) = AsyncStream<Void>.makeStream()
        let (release, open) = AsyncStream<Void>.makeStream()
        ParakeetClient.swapLoaderOverride = { _ in
            enter.yield()
            for await _ in release { break }
            return AsrManager(config: .default)
        }
        let swap = Task { try await client.swapIn(variant: "ultra") }
        for await _ in entered { break }
        let during = await client.residentVariant
        XCTAssertEqual(during, "v3")
        XCTAssertFalse(ModelStore.wasProvenToLoad(variant: "ultra"))
        open.yield()
        try await swap.value
        let after = await client.residentVariant
        XCTAssertEqual(after, "ultra")
    }

    /// An unload landing after the load and before the commit wins: nothing
    /// is made resident. Ultra is still proven, so the next use loads it.
    func testAnUnloadDuringTheSwapCommitsNothing() async throws {
        let client = await servingV3()
        ParakeetClient.afterLoadForTests = { await client.unload() }
        try await client.swapIn(variant: "ultra")
        let resident = await client.residentVariant
        XCTAssertNil(resident, "the overtaken swap must not leave a model resident")
        XCTAssertTrue(ModelStore.wasProvenToLoad(variant: "ultra"))
    }

    func testACleanFetchFailureLeavesV3ServingAndOnDisk() async {
        let client = await servingV3()
        let removed = expectation(description: "legacy removal")
        removed.isInverted = true
        await SpeechModelUpgrade.perform(client: client,
                                         fetch: { _ in throw URLError(.notConnectedToInternet) },
                                         removeLegacy: { removed.fulfill(); return true })
        await fulfillment(of: [removed], timeout: 0.1)
        let resident = await client.residentVariant
        XCTAssertEqual(resident, "v3")
        XCTAssertFalse(ModelStore.wasProvenToLoad(variant: "ultra"))
    }

    func testASuccessfulUpgradeRemovesTheLegacyModelAfterTheSwap() async {
        let client = await servingV3()
        let removed = expectation(description: "legacy removal")
        await SpeechModelUpgrade.perform(client: client, fetch: { _ in },
                                         removeLegacy: { removed.fulfill(); return true })
        await fulfillment(of: [removed], timeout: 1)
        let resident = await client.residentVariant
        XCTAssertEqual(resident, "ultra")
    }

    func testLegacyRemovalTakesOnlyItsFolderAndRefusesWhilePinned() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "reed-legacy-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: "parakeet-tdt-0.6b-v3", directoryHint: .isDirectory)
        let sibling = root.appending(path: "parakeet-ultra", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "reed-tests-\(UUID().uuidString)"))
        defaults.set(true, forKey: "parakeet.loaded.v3")

        UserDefaults.standard.set("v3", forKey: ParakeetFlag.key)
        XCTAssertFalse(ModelStore.removeLegacySpeechModel(directory: folder, defaults: defaults))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), "a v3 pin keeps v3")

        UserDefaults.standard.removeObject(forKey: ParakeetFlag.key)
        XCTAssertTrue(ModelStore.removeLegacySpeechModel(directory: folder, defaults: defaults))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path), "only the legacy folder goes")
        XCTAssertFalse(defaults.bool(forKey: "parakeet.loaded.v3"))
    }

    // MARK: - Launch decision (PR #32 review: a stranded legacy folder)

    func testLaunchFinishesRemovingALegacyFolderLeftAfterTheSwap() {
        // Quit (or a failed delete) after the swap: the new model is proven
        // and running, the legacy folder is still there.
        XCTAssertEqual(SpeechModelUpgrade.launchAction(pinned: nil, running: ParakeetFlag.defaultVariant, legacyOnDisk: true),
                       .finishRemovingLegacy)
    }

    /// Round 2: a delete that stopped part-way leaves an incomplete folder;
    /// it is still on disk and still removed.
    func testAPartlyDeletedLegacyFolderIsStillFinished() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reed-partial-v3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("x".utf8).write(to: folder.appendingPathComponent("leftover.mlmodelc"))
        XCTAssertFalse(AsrModels.modelsExist(at: folder, version: ParakeetClient.version(for: ParakeetFlag.legacyVariant)))
        XCTAssertEqual(SpeechModelUpgrade.launchAction(pinned: nil, running: ParakeetFlag.defaultVariant,
                                                       legacyDirectory: folder),
                       .finishRemovingLegacy)
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(SpeechModelUpgrade.launchAction(pinned: nil, running: ParakeetFlag.defaultVariant,
                                                       legacyDirectory: folder), .none)
    }

    func testLaunchUpgradesALegacyInstallAndOtherwiseDoesNothing() {
        XCTAssertEqual(SpeechModelUpgrade.launchAction(pinned: nil, running: ParakeetFlag.legacyVariant, legacyOnDisk: true), .upgrade)
        XCTAssertEqual(SpeechModelUpgrade.launchAction(pinned: nil, running: ParakeetFlag.defaultVariant, legacyOnDisk: false), .none)
        // A pin is the user's: never upgraded, never cleaned.
        XCTAssertEqual(SpeechModelUpgrade.launchAction(pinned: ParakeetFlag.legacyVariant, running: ParakeetFlag.legacyVariant,
                                                       legacyOnDisk: true), .none)
        XCTAssertEqual(SpeechModelUpgrade.launchAction(pinned: ParakeetFlag.defaultVariant, running: ParakeetFlag.defaultVariant,
                                                       legacyOnDisk: true), .none)
    }
}
