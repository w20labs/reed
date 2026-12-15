import FluidAudio
import Foundation

/// Moves an install that runs the previous default (Parakeet v3) onto the
/// current one (Ultra) with no gap in dictation (2026-12-14):
///
/// 1. fetch Ultra's files in the background — v3 keeps serving;
/// 2. load Ultra beside v3 and swap it in (`ParakeetClient.swapIn`), which
///    records it as proven, so `ParakeetFlag.variant` now resolves to it;
/// 3. delete v3's folder.
///
/// Any failure leaves v3 serving and is retried next launch. Silent by
/// design: there is nothing for the user to decide, and the HUD's download
/// states belong to installs that cannot dictate yet.
enum SpeechModelUpgrade {
    @MainActor private static var running = false
    private static let ulog = Log(category: "modelupgrade")

    /// Whether this install should move: it runs the legacy variant and the
    /// flag does not pin it there.
    static func isNeeded(pinned: String?, running variant: String) -> Bool {
        pinned == nil && variant == ParakeetFlag.legacyVariant
    }

    enum LaunchAction: Equatable { case upgrade, finishRemovingLegacy, none }

    /// What launch does. A quit or a failed delete after the swap leaves the
    /// legacy folder behind with the new model already proven, so `isNeeded`
    /// is false from then on: removal is retried on its own (PR #32 review).
    static func launchAction(pinned: String?, running variant: String, legacyOnDisk: Bool) -> LaunchAction {
        if isNeeded(pinned: pinned, running: variant) { return .upgrade }
        if pinned == nil, variant == ParakeetFlag.defaultVariant, legacyOnDisk { return .finishRemovingLegacy }
        return .none
    }

    /// The same, reading the legacy folder where launch does: anything left
    /// counts, a partial delete included (PR #32 review, round 2).
    static func launchAction(pinned: String?, running variant: String,
                             legacyDirectory: URL = ParakeetClient.modelDirectory(for: ParakeetFlag.legacyVariant)) -> LaunchAction {
        launchAction(pinned: pinned, running: variant, legacyOnDisk: ModelStore.legacySpeechModelOnDisk(directory: legacyDirectory))
    }

    /// Launch, after the prewarm. Idempotent.
    @MainActor static func runIfNeeded() {
        // Never from a test process: a 600 MB download is not a unit test's
        // business, and CI has no model on purpose.
        guard NSClassFromString("XCTestCase") == nil, !running,
              UserDefaults.standard.bool(forKey: OnboardingState.completedKey) else { return }
        switch launchAction(pinned: ParakeetFlag.pinned, running: ParakeetFlag.variant) {
        case .none: return
        case .finishRemovingLegacy:
            if removeLegacyIfSwitched() { ulog.info("removed \(ParakeetFlag.legacyVariant) left by an earlier upgrade") }
            return
        case .upgrade: break
        }
        running = true
        Task.detached(priority: .utility) {
            await perform(fetch: { variant in
                _ = try await AsrModels.download(version: ParakeetClient.version(for: variant))
            })
            await MainActor.run { running = false }
        }
    }

    /// The three steps. `fetch` (the download) and `removeLegacy` are seams:
    /// a test must never delete a real model folder.
    static func perform(client: ParakeetClient = .shared,
                        fetch: @Sendable (String) async throws -> Void,
                        removeLegacy: @Sendable () -> Bool = removeLegacyIfSwitched) async {
        let target = ParakeetFlag.defaultVariant
        do {
            ulog.info("fetching \(target) in the background; \(ParakeetFlag.legacyVariant) keeps serving")
            try await fetch(target)
            try await client.swapIn(variant: target)
        } catch {
            ulog.error("upgrade to \(target) failed, \(ParakeetFlag.legacyVariant) keeps serving: \(error.localizedDescription)")
            return
        }
        if removeLegacy() {
            ulog.info("upgraded to \(target); removed \(ParakeetFlag.legacyVariant)")
        }
    }

    /// Deletes the old files only once nothing can still reach them: the
    /// resolver must already name the new model.
    static func removeLegacyIfSwitched() -> Bool {
        guard ParakeetFlag.variant == ParakeetFlag.defaultVariant else { return false }
        return ModelStore.removeLegacySpeechModel()
    }
}
