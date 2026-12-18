import Foundation
import os

/// Turns one chunk into a cleanup proposal. `MLXGenerator` is Qwen; a test
/// supplies its own, so the lifecycle below runs without a 3 GB model.
protocol CleanupGenerator: Sendable {
    func generate(instructions: String, user: String, budget: Int) async throws -> String
}

/// Qwen3.5-4B (4-bit MLX) as the cleanup model. Same prompts, same chunks,
/// same gate as Apple's model: only the call that turns a chunk into a
/// proposal changes. Until the model is downloaded and loaded the caller
/// gets nil and uses Apple's model, so a dictation never waits on the
/// 2.9 GB first download.
///
/// Whether it is in memory follows one rule, `CleanupModelChoice.keepsQwenLoaded`,
/// applied by `reconcile()` whenever the choice or the cleanup setting
/// changes and at launch. A dictation never starts a load (PR #33 review: a
/// failed load was retried, download and all, on every dictation).
actor MLXCleanup {
    static let shared = MLXCleanup(directory: MLXCleanup.directory, seams: .live)

    static let repo = "mlx-community/Qwen3.5-4B-4bit"
    /// The snapshot the bench measured. Pinned: a moved `main` must not
    /// change what cleans a dictation.
    static let revision = "0e7ffd5c629ef7719d4cbc04069232580bfa9d9c"
    /// Every file the loader reads: its size and SHA-256 at `revision`.
    /// The digests match Hugging Face's at that revision (LFS SHA-256 for
    /// the two large files, the git blob SHA-1 for the rest, checked
    /// 2026-12-15). A file that does not match is fetched again before any
    /// load, so wrong bytes of the right length never reach the GPU.
    struct PinnedFile: Sendable {
        let name: String
        let bytes: Int
        let sha256: String
    }

    static let files: [PinnedFile] = [
        PinnedFile(name: "config.json", bytes: 3366,
                   sha256: "f3efc81b2ea8d96a45301037d3ccccbcccdef44a961845c87f286aaddbc6eaaa"),
        PinnedFile(name: "model.safetensors.index.json", bytes: 101_944,
                   sha256: "52e534c41f7b97708329c85f762e5882bf48bd5955a422c6ae74eba321e6048a"),
        PinnedFile(name: "tokenizer.json", bytes: 19_989_343,
                   sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
        PinnedFile(name: "tokenizer_config.json", bytes: 1139,
                   sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
        PinnedFile(name: "chat_template.jinja", bytes: 7756,
                   sha256: "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715"),
        PinnedFile(name: "model.safetensors", bytes: 3_034_300_695,
                   sha256: "5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db")
    ]

    static let totalBytes = Int64(files.reduce(0) { $0 + $1.bytes })

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Reed/CleanupModels/qwen3.5-4b-4bit-\(revision.prefix(8))", directoryHint: .isDirectory)
    }

    /// Every file present at its pinned size: what Settings shows as
    /// "downloaded" and offers to remove. Cheap, so not a proof: a load
    /// verifies every digest first (`ensureFiles`).
    static func isDownloaded(in directory: URL) -> Bool {
        files.allSatisfy { file in
            (try? FileManager.default.attributesOfItem(atPath: directory.appending(path: file.name).path)[.size] as? Int) == file.bytes
        }
    }

    static var isDownloaded: Bool { isDownloaded(in: directory) }

    /// What the lifecycle touches outside itself.
    struct Seams: Sendable {
        /// Makes the directory hold exactly the pinned files, reporting progress.
        var fetch: @Sendable (_ directory: URL, _ report: @escaping @Sendable (QwenPhase) async -> Void) async throws -> Void
        var load: @Sendable (_ directory: URL) async throws -> any CleanupGenerator
        /// A phase for Settings, stamped with the load it belongs to.
        var publish: @Sendable (_ phase: QwenPhase, _ generation: Int) async -> Void
        /// Whether the model should be in memory now (read when acted on).
        var wanted: @Sendable () -> Bool
        var loaded: @Sendable (Bool) -> Void
        /// Each successful cleanup's time in milliseconds, for the row's
        /// "about 2.4 s on this Mac" (P21). Must not block the dictation.
        var timed: @Sendable (Double) -> Void = { _ in }
    }

    private let log = Log(category: "cleanup-mlx")
    private let directory: URL
    private let seams: Seams
    private var generator: (any CleanupGenerator)?
    private var preparing: Task<Void, Never>?
    /// Every worker still running, cancelled ones included, until it ends:
    /// `unload` forgets `preparing`, but a cancelled loader can still be
    /// reading the files (PR #33 review, round 2).
    private var workers: [Int: Task<Void, Never>] = [:]
    private var nextWorker = 0
    /// Bumped by `unload` and by each new load. A load started before an
    /// unload installs nothing and publishes nothing afterwards (the user
    /// switched away mid-load); a phase from before a load is stale.
    private var generation = 0

    init(directory: URL, seams: Seams) {
        self.directory = directory
        self.seams = seams
    }

    /// Loads or frees the model to match `CleanupModelChoice.keepsQwenLoaded`,
    /// read now: calls that arrive out of order still end in the state the
    /// settings describe.
    func reconcile() async {
        if seams.wanted() { prepare() } else { await unload() }
    }

    /// Download (once), verify and load, in the background. Cheap when
    /// already loaded or under way.
    func prepare() {
        guard generator == nil, preparing == nil else { return }
        // Each load is a generation of its own, so a phase an older call is
        // still publishing (an unload's) cannot land over this one's (round 4).
        generation += 1
        let started = generation
        let seams = seams, directory = directory
        let report: @Sendable (QwenPhase) async -> Void = { await seams.publish($0, started) }
        let id = nextWorker
        nextWorker += 1
        preparing = Task {
            defer { workers[id] = nil }
            let start = Date()
            do {
                try await seams.fetch(directory, report)
                try Task.checkCancellation()
                await report(.loading)
                let loaded = try await seams.load(directory)
                guard started == generation else { return }
                generator = loaded
                seams.loaded(true)
                await report(.ready)
                log.notice(String(format: "qwen3.5-4b ready in %.1fs", Date().timeIntervalSince(start)))
                // The first generation compiles its GPU kernels (~2 s): pay it
                // now, not on the user's first dictation.
                _ = try? await loaded.generate(instructions: "Repeat the text.", user: "warm up", budget: 4)
            } catch {
                guard started == generation else { return }
                await report(.failed)
                log.notice("qwen3.5-4b unavailable: \(error.localizedDescription)")
            }
            if started == generation { preparing = nil }
        }
        workers[id] = preparing
    }

    /// Frees the model. Files stay on disk.
    func unload() async {
        let wasActive = generator != nil || preparing != nil
        generation += 1
        let current = generation
        preparing?.cancel()
        preparing = nil
        generator = nil
        seams.loaded(false)
        await seams.publish(Self.isDownloaded(in: directory) ? .downloaded : .absent, current)
        if wasActive { log.notice("qwen3.5-4b unloaded") }
    }

    /// Unloads, waits for every cancelled load to let go of the files, then
    /// deletes them, unless a load started meanwhile (PR #33 review: Remove
    /// deleted the weights under a load still reading them; round 2: also
    /// after a switch had forgotten it; round 3: after Qwen was chosen again).
    func removeDownload() async {
        // Captured before the first await, the unload's included: a load
        // started after it means Qwen was chosen again, which voids this
        // Remove even if that load already ended (round 3: a failed newer
        // load let it delete and publish .absent; round 4: one started while
        // the unload was still publishing).
        let started = nextWorker
        await unload()
        for worker in Array(workers.values) { await worker.value }
        // A load started while that one wound down owns the files now.
        guard nextWorker == started, preparing == nil, generator == nil, workers.isEmpty else { return }
        try? FileManager.default.removeItem(at: directory)
        await seams.publish(.absent, generation)
        log.notice("qwen3.5-4b download removed")
    }

    /// Whether the model is loaded, waiting for a load under way (the bench).
    func waitUntilReady() async -> Bool {
        prepare()
        await preparing?.value
        return generator != nil
    }

    /// The proposal for one chunk, or nil when the model is not loaded (the
    /// caller falls back to Apple's model).
    func cleanIfReady(instructions: String, user: String, chunkChars: Int) async -> LocalCleanup.ModelReply? {
        guard let generator else { return nil }
        let start = Date()
        do {
            let text = try await withDeadline(CleanupStats.ceilingDeadline) {
                try await generator.generate(instructions: instructions, user: user, budget: 2 * chunkChars / 3 + 64)
            }
            let ms = Date().timeIntervalSince(start) * 1000
            log.info(String(format: "qwen cleanup %.0f ms, %d chars", ms, chunkChars))
            seams.timed(ms)
            return .text(text)
        } catch is TimeoutError {
            return .failed(String(format: "timeout %.1fs", CleanupStats.ceilingDeadline))
        } catch {
            log.notice("qwen cleanup failed: \(error.localizedDescription)")
            return .failed("error")
        }
    }
}
