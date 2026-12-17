import Foundation

private let ulog = Log(category: "cleanup-update")

/// P20 (decided 2026-12-16): an update keeps the cleanup a user already
/// had. Qwen is the default only for installs that meet it in setup, where
/// the 3.1 GB download is shown and Apple Intelligence can be chosen
/// instead. A set-up install that never saved a model choice (everyone on
/// 0.3.5) is pinned to Apple Intelligence once, so cleanup goes on as
/// before: Apple Intelligence when it is on, the rules otherwise. Cleanup
/// off and any saved choice are left alone. Where Qwen would have been the
/// default, What's New offers it with an explicit download button, and
/// Settings › Cleanup keeps offering it after that is dismissed.
enum CleanupModelUpdate {
    /// Set at the first launch of a build that has this check, on every
    /// install, so it runs once: a fresh install finishing setup later is
    /// never mistaken for an update.
    static let checkedKey = "reed.cleanupModel.updateChecked"
    /// What's New owes this install the Qwen offer.
    static let offerKey = "reed.cleanupModel.qwenOffer"

    struct Decision: Equatable {
        /// The choice to save, nil to leave the choice as it is.
        var store: CleanupModelChoice?
        var offer: Bool
    }

    /// Pure, so every case is tested. nil: already checked, nothing to do.
    static func decide(alreadyChecked: Bool, onboarded: Bool, stored: CleanupModelChoice?,
                       cleanupOn: Bool, qwenEligible: Bool) -> Decision? {
        guard !alreadyChecked else { return nil }
        guard onboarded, stored == nil else { return Decision(store: nil, offer: false) }
        return Decision(store: .apple, offer: cleanupOn && qwenEligible)
    }

    /// Runs from `ReedApp.init`, before anything reads the choice
    /// (`CleanupModelStatus`, the launch reconcile that would fetch Qwen).
    static func runOnce(defaults: UserDefaults = .standard, qwenEligible: Bool = qwenWouldBeDefault) {
        let stored = defaults.string(forKey: CleanupModelChoice.key).flatMap(CleanupModelChoice.init(rawValue:))
        let tier = LocalCleanupTier(rawValue: defaults.string(forKey: LocalCleanup.tierKey) ?? "") ?? .basic
        guard let decision = decide(alreadyChecked: defaults.bool(forKey: checkedKey),
                                    onboarded: defaults.bool(forKey: OnboardingState.completedKey),
                                    stored: stored, cleanupOn: tier == .ai, qwenEligible: qwenEligible)
        else { return }
        defaults.set(true, forKey: checkedKey)
        if let choice = decision.store {
            defaults.set(choice.rawValue, forKey: CleanupModelChoice.key)
            ulog.info("updated install keeps its cleanup: \(choice.rawValue); Qwen offered: \(decision.offer)")
        }
        if decision.offer { defaults.set(true, forKey: offerKey) }
    }

    /// Where a fresh install would start on Qwen: macOS 26 and 16 GB.
    static var qwenWouldBeDefault: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return CleanupModelChoice.defaultChoice(physicalMemory: ProcessInfo.processInfo.physicalMemory) == .qwen
    }

    /// The offer is still owed and still makes sense: Apple chosen, Qwen
    /// not on disk.
    static func offerShows(pending: Bool, choice: CleanupModelChoice, qwenOnDisk: Bool) -> Bool {
        pending && choice == .apple && !qwenOnDisk
    }

    static var offerPending: Bool {
        get { UserDefaults.standard.bool(forKey: offerKey) }
        set { UserDefaults.standard.set(newValue, forKey: offerKey) }
    }
}
