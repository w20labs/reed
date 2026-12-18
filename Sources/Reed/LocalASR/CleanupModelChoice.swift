import Foundation
import os

/// Which model cleans dictations on the AI tier, chosen in Settings › Cleanup
/// (P19, decided 2026-12-15). `qwen` = Qwen3.5-4B on the GPU through MLX,
/// the cleanup model bench's winner (CleanupModelBenchTests: 66/78 vs
/// Apple's 49/78); `apple` = Foundation Models. Qwen is slower, and how much
/// depends on the chip, so the default follows `CleanupModelAdvice` (P21);
/// the user can switch either way.
enum CleanupModelChoice: String, CaseIterable {
    case qwen = "qwen35-4b"
    case apple

    static let key = "reed.cleanupModel"
    /// The memory a Mac needs for Qwen to be recommended: it holds about 3 GB.
    static let qwenDefaultMemory: UInt64 = 16 << 30

    static var current: CleanupModelChoice {
        UserDefaults.standard.string(forKey: key).flatMap(CleanupModelChoice.init(rawValue:))
            ?? defaultChoice(ThisMac(chip: .current, memory: ProcessInfo.processInfo.physicalMemory))
    }

    /// The one rule for Qwen being in memory (PR #33 review: launch, the
    /// pickers and the debug menu each had their own, and they disagreed):
    /// Qwen chosen, cleanup on (`.ai`), and a macOS that can run cleanup
    /// models (26). A fresh install has no tier yet (it reads as `.basic`),
    /// so Qwen's 3.1 GB download starts in onboarding's Cleanup step, where
    /// the user sees it and can pick Apple's model instead.
    static func keepsQwenLoaded(choice: CleanupModelChoice, tier: LocalCleanupTier, modelsRun: Bool) -> Bool {
        modelsRun && choice == .qwen && tier == .ai
    }

    static var keepsQwenLoaded: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return keepsQwenLoaded(choice: current, tier: LocalCleanup.tier, modelsRun: true)
    }

    static func defaultChoice(_ mac: ThisMac) -> CleanupModelChoice {
        CleanupModelAdvice.recommended(mac)
    }

    /// Saves the choice in effect when nothing is saved yet, so a later
    /// change to the default never moves a set-up user to another model
    /// (PR #38 review: a 16 GB M2 that 0.4.0 put on Qwen moved to Apple).
    /// Called when setup completes.
    static func pinCurrent(defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: key).flatMap(CleanupModelChoice.init(rawValue:)) == nil else { return }
        defaults.set(defaultChoice(ThisMac(chip: .current, memory: ProcessInfo.processInfo.physicalMemory)).rawValue, forKey: key)
    }

    var label: String {
        switch self {
        case .qwen: return "Qwen 3.5 (4B)"
        case .apple: return "Apple Intelligence"
        }
    }
}

/// Where the Qwen model is, for the Settings row. Pure data: the actor
/// (`MLXCleanup`) owns the transitions and publishes them here.
enum QwenPhase: Equatable {
    /// Not on disk.
    case absent
    /// On disk, not loaded (Apple's model chosen, or not yet asked for).
    case downloaded
    case downloading(received: Int64, total: Int64)
    case loading
    case ready
    case failed

    /// How far one load has got. Within a load the phase only moves
    /// forward: a progress report that arrives late must not undo Ready
    /// (PR #33 review, round 5).
    var step: Int {
        switch self {
        case .absent, .downloaded: 0
        case .downloading: 1
        case .loading: 2
        case .ready, .failed: 3
        }
    }
}

/// What Settings observes. Written only on the main actor; `MLXCleanup`
/// hops here for every change.
@MainActor
final class CleanupModelStatus: ObservableObject {
    static let shared = CleanupModelStatus()

    @Published private(set) var choice = CleanupModelChoice.current
    @Published private(set) var phase: QwenPhase = MLXCleanup.isDownloaded ? .downloaded : .absent
    /// The newest load a phase came from. A cancelled load's late phase is
    /// older and is dropped (PR #33 review: it turned "downloaded" back into
    /// "loading" after the user had switched away).
    private var phaseGeneration = 0
    /// The cleanup setting, as last synced.
    @Published private(set) var tier = LocalCleanup.tier
    /// Qwen's typical cleanup time here (`QwenTimings`), nil until measured.
    @Published private(set) var qwenMs = QwenTimings.median(QwenTimings.samples())
    /// Whether a model may load: `.ai` only, the same rule as
    /// `keepsQwenLoaded`. Under `.off` or `.basic` Qwen never loads, so the
    /// row has no progress to report (PR #36 review: `.basic` showed
    /// "Getting ready" for good).
    var cleanupOn: Bool { tier == .ai }

    /// How a settings change reaches the model. A test swaps it to count
    /// calls; under XCTest it does nothing by default, so no test process
    /// starts a 3 GB download.
    static var reconcileModel: @MainActor () -> Void = {
        guard NSClassFromString("XCTestCase") == nil else { return }
        Task { await MLXCleanup.shared.reconcile() }
    }

    /// Stores the choice, then loads or frees Qwen to match (`sync`).
    /// "Try again" lands here too.
    func choose(_ choice: CleanupModelChoice) {
        UserDefaults.standard.set(choice.rawValue, forKey: CleanupModelChoice.key)
        self.choice = choice
        // A choice is the answer to the P20 offer: it is no longer owed.
        CleanupModelUpdate.offerPending = false
        // Choosing Qwen is choosing model cleanup: a `.basic` tier (an older
        // install, the debug menu) shows the checkbox on but loads no model,
        // so Qwen would never come (PR #36 review). Off stays off.
        if choice == .qwen, LocalCleanup.tier == .basic {
            LocalCleanup.setTier(.ai)
        }
        sync()
    }

    /// After any change to the choice or the cleanup setting
    /// (`LocalCleanup.setTier` calls it): the model follows
    /// `CleanupModelChoice.keepsQwenLoaded`, re-read by the actor itself.
    func sync() {
        choice = CleanupModelChoice.current
        tier = LocalCleanup.tier
        Self.reconcileModel()
    }

    /// One dictation's Qwen cleanup, timed by `LocalCleanup.applyWithPath`.
    func recordQwen(ms: Double) {
        qwenMs = QwenTimings.median(QwenTimings.record(ms))
    }

    func apply(_ phase: QwenPhase, generation: Int) {
        guard generation > phaseGeneration || (generation == phaseGeneration && phase.step >= self.phase.step) else { return }
        phaseGeneration = generation
        self.phase = phase
    }

    /// Deletes Qwen's 3.1 GB download. Only offered while Apple's model is
    /// chosen, so nothing is using it.
    func removeDownload() {
        guard choice == .apple else { return }
        Task { await MLXCleanup.shared.removeDownload() }
    }
}

/// Whether Qwen is loaded, readable from any thread without awaiting the
/// actor: the cleanup tier asks it before choosing between the model and the
/// rules pass (`LocalCleanup.applyWithPath`).
enum QwenLoaded {
    private static let state = OSAllocatedUnfairLock(initialState: false)
    static var value: Bool { state.withLock { $0 } }
    static func set(_ loaded: Bool) { state.withLock { $0 = loaded } }
}
