import Foundation
import os

/// Which model cleans dictations on the AI tier, chosen in Settings › Cleanup
/// (P19, decided 2026-12-15). `qwen` = Qwen3.5-4B on the GPU through MLX,
/// the cleanup model bench's winner (CleanupModelBenchTests: 66/78 vs
/// Apple's 49/78); `apple` = Foundation Models. Qwen needs about 3 GB of
/// memory while loaded, so a Mac under 16 GB starts on Apple's model; the
/// user can switch either way.
enum CleanupModelChoice: String, CaseIterable {
    case qwen = "qwen35-4b"
    case apple

    static let key = "reed.cleanupModel"
    /// The memory a Mac needs for Qwen to be the default.
    static let qwenDefaultMemory: UInt64 = 16 << 30

    static var current: CleanupModelChoice {
        UserDefaults.standard.string(forKey: key).flatMap(CleanupModelChoice.init(rawValue:))
            ?? defaultChoice(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    }

    /// Whether launch loads Qwen. Only for an install that already turned
    /// cleanup on: a fresh install has no tier yet (it reads as `.basic`),
    /// so Qwen's 3.1 GB download starts in onboarding's Cleanup step, where
    /// the user sees it and can pick Apple's model instead.
    static func loadsAtLaunch(choice: CleanupModelChoice, tier: LocalCleanupTier) -> Bool {
        choice == .qwen && tier == .ai
    }

    static func defaultChoice(physicalMemory: UInt64) -> CleanupModelChoice {
        physicalMemory >= qwenDefaultMemory ? .qwen : .apple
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
}

/// What Settings observes. Written only on the main actor; `MLXCleanup`
/// hops here for every change.
@MainActor
final class CleanupModelStatus: ObservableObject {
    static let shared = CleanupModelStatus()

    @Published private(set) var choice = CleanupModelChoice.current
    @Published var phase: QwenPhase = MLXCleanup.isDownloaded ? .downloaded : .absent
    /// Whether cleanup is on; with it off Qwen is never loaded, so the row
    /// has no progress to report.
    @Published private(set) var cleanupOn = LocalCleanup.tier != .off

    /// Stores the choice and starts or stops the model to match it:
    /// choosing Apple's model, or turning cleanup off (`load: false`), frees
    /// Qwen's memory at once.
    func choose(_ choice: CleanupModelChoice, load: Bool = true) {
        UserDefaults.standard.set(choice.rawValue, forKey: CleanupModelChoice.key)
        self.choice = choice
        cleanupOn = LocalCleanup.tier != .off
        Task {
            if choice == .qwen, load { await MLXCleanup.shared.prepare() } else { await MLXCleanup.shared.unload() }
        }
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
