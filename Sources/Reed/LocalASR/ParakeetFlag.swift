import Foundation

/// Which Parakeet variant dictation runs on. The debug flag pins one so the
/// bench can compare variants without a rebuild:
///
///   defaults write com.local.reed reed.debugParakeet -string v3   # ultra | v3 | v2 | ctc110m
///   defaults delete com.local.reed reed.debugParakeet             # back to the default
///
/// History: `ctc110m` won the 2026-08-13 round on stress-set WER; `v3` was
/// the default from 2026-08-29 (names, jargon, technical terms: 4.5% against
/// v2's 10.4% and Whisper large-v3's 9.5%) and the one model from P15
/// (2026-09-02). Ultra replaced it on 2026-12-14: a post-training of v3 with
/// the same architecture, tokenizer and decode contract, better on every
/// published set (LibriSpeech test-clean 2.13% against 2.27%, test-other
/// 3.81% against 4.12%, FLEURS 11.67% against 14.81%) at the same ANE speed.
enum ParakeetFlag {
    static let key = "reed.debugParakeet"

    /// The model a fresh install downloads and every install ends up on.
    static let defaultVariant = "ultra"
    /// The previous default. An install that has it and has not yet proven
    /// Ultra keeps dictating on it while `SpeechModelUpgrade` fetches Ultra
    /// in the background — never a gap where dictation waits on a download.
    static let legacyVariant = "v3"
    /// Every variant the client can load. The one list the benches validate
    /// against too (review 2026-09-01): an unknown name used to load the
    /// default and report its numbers under the made-up label, ungated.
    static let supportedVariants: Set<String> = ["ultra", "v3", "v2", "ctc110m"]

    /// The variant the debug flag pins, when it names a supported one. An
    /// unknown persisted value (the retired "off" pin included) pins nothing.
    static var pinned: String? {
        guard let raw = UserDefaults.standard.string(forKey: key), supportedVariants.contains(raw) else { return nil }
        return raw
    }

    /// The variant to run: the pin, else what this install can run now. The
    /// label the app reports is always the model that actually ran.
    static var variant: String {
        if let pinned { return pinned }
        return resolve(
            defaultReady: ParakeetClient.isInstalled(variant: defaultVariant)
                && ModelStore.wasProvenToLoad(variant: defaultVariant),
            legacyInstalled: ParakeetClient.isInstalled(variant: legacyVariant))
    }

    /// The default once it is on disk AND proven to load; until then the
    /// legacy model if it is on disk; otherwise the default (a fresh
    /// install, whose onboarding downloads it). "Proven" rather than
    /// "downloaded": the switch must not happen between the bytes landing
    /// and the hot swap, or a dictation in that window would drop the warm
    /// legacy model and wait on a cold compile.
    static func resolve(defaultReady: Bool, legacyInstalled: Bool) -> String {
        if defaultReady { return defaultVariant }
        return legacyInstalled ? legacyVariant : defaultVariant
    }
}
