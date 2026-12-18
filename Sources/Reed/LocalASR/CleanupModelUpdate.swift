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
    /// `earlierVersionRan`: an earlier version left setup state behind,
    /// finished or not. 0.3.5 saves the cleanup tier and the setup step as
    /// it goes, so an install paused mid-setup is an update too: left on the
    /// default, launch would fetch Qwen before any opt-in (PR #36 review).
    /// Only a finished setup is offered Qwen in What's New; a paused one
    /// meets the picker when setup resumes.
    struct Install {
        var alreadyChecked: Bool
        var earlierVersionRan: Bool
        var onboarded: Bool
        var stored: CleanupModelChoice?
        var cleanupOn: Bool
    }

    static func decide(_ install: Install, qwenEligible: Bool) -> Decision? {
        guard !install.alreadyChecked else { return nil }
        guard install.earlierVersionRan || install.onboarded, install.stored == nil else {
            return Decision(store: nil, offer: false)
        }
        return Decision(store: .apple, offer: install.onboarded && install.cleanupOn && qwenEligible)
    }

    /// Runs from `ReedApp.init`, before anything reads the choice
    /// (`CleanupModelStatus`, the launch reconcile that would fetch Qwen).
    static func runOnce(defaults: UserDefaults = .standard, qwenEligible: Bool = qwenWouldBeDefault,
                        qwenStarted: Bool = Self.qwenStarted()) {
        let stored = defaults.string(forKey: CleanupModelChoice.key).flatMap(CleanupModelChoice.init(rawValue:))
        let tier = LocalCleanupTier(rawValue: defaults.string(forKey: LocalCleanup.tierKey) ?? "") ?? .basic
        let earlier = defaults.object(forKey: LocalCleanup.tierKey) != nil
            || defaults.object(forKey: OnboardingState.savedStepKey) != nil
        let install = Install(alreadyChecked: defaults.bool(forKey: checkedKey), earlierVersionRan: earlier,
                              onboarded: defaults.bool(forKey: OnboardingState.completedKey),
                              stored: stored, cleanupOn: tier == .ai)
        if let pin = pinned(stored: stored, onboarded: install.onboarded, alreadyChecked: install.alreadyChecked,
                            qwenStarted: qwenStarted) {
            defaults.set(pin.rawValue, forKey: CleanupModelChoice.key)
            ulog.info("set-up install keeps its cleanup model: \(pin.rawValue)")
        }
        guard let decision = decide(install, qwenEligible: qwenEligible) else { return }
        defaults.set(true, forKey: checkedKey)
        if let choice = decision.store {
            defaults.set(choice.rawValue, forKey: CleanupModelChoice.key)
            ulog.info("updated install keeps its cleanup: \(choice.rawValue); Qwen offered: \(decision.offer)")
        }
        if decision.offer { defaults.set(true, forKey: offerKey) }
    }

    /// An install that finished setup in a version with the model picker
    /// (0.4.0: P20 already checked) but never saved a choice keeps the
    /// model it was on; P21's default must not move it. Qwen's folder is
    /// the evidence: 0.4.0 creates it only when it chose Qwen and started
    /// the download, finished or not (review round 2). Without it the
    /// install was on Apple Intelligence or the rules (macOS before 26 then,
    /// under 16 GB), and stays there even if macOS has since been updated
    /// (review round 3: today's OS reconstructed a default it never had).
    /// Since P21, finishing setup saves the choice, so this meets only
    /// 0.4.0 installs.
    static func pinned(stored: CleanupModelChoice?, onboarded: Bool, alreadyChecked: Bool,
                       qwenStarted: Bool) -> CleanupModelChoice? {
        guard stored == nil, onboarded, alreadyChecked else { return nil }
        return qwenStarted ? .qwen : .apple
    }

    /// Whether Qwen's download was ever started here: the download creates
    /// the folder before its first file (`filesToFetch`) and moves each file
    /// in only once complete, so an early interruption leaves it empty but
    /// present. Only a folder counts (review round 4: a stray file at the
    /// path is not a download). Remove deletes it, but is offered only with
    /// Apple saved.
    static func qwenStarted(in directory: URL = MLXCleanup.directory) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Where a fresh install would start on Qwen: macOS 26, a Max or Ultra chip and 16 GB (P21).
    static var qwenWouldBeDefault: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return CleanupModelChoice.defaultChoice(ThisMac(chip: .current, memory: ProcessInfo.processInfo.physicalMemory)) == .qwen
    }

    /// The offer is still owed and still makes sense: Apple chosen, Qwen
    /// not on disk, and Qwen still recommended here (P21 review: an offer
    /// owed under the 16 GB rule outlived it on a base chip).
    static func offerShows(pending: Bool, choice: CleanupModelChoice, qwenOnDisk: Bool, eligible: Bool = qwenWouldBeDefault) -> Bool {
        pending && eligible && choice == .apple && !qwenOnDisk
    }

    static var offerPending: Bool {
        get { UserDefaults.standard.bool(forKey: offerKey) }
        set { UserDefaults.standard.set(newValue, forKey: offerKey) }
    }
}
