import Foundation

/// The Apple chip, read from `machdep.cpu.brand_string` ("Apple M3 Ultra").
/// Qwen's speed follows the chip's memory bandwidth, which follows its tier:
/// about 100–120 GB/s for a base chip, 150–273 for Pro, 400–546 for Max and
/// 800 for Ultra (P21, 2026-12-17).
struct MacChip: Equatable {
    enum Tier { case base, pro, max, ultra, unknown }

    /// "M3 Ultra"; empty when the brand string is not an Apple M chip.
    let name: String
    let tier: Tier

    static func parse(brand: String) -> MacChip {
        let words = brand.split(separator: " ").map(String.init)
        guard words.count >= 2, words[0] == "Apple", words[1].hasPrefix("M") else { return MacChip(name: "", tier: .unknown) }
        let name = words.dropFirst().joined(separator: " ")
        switch words.count == 2 ? "" : words[2] {
        case "": return MacChip(name: name, tier: .base)
        case "Pro": return MacChip(name: name, tier: .pro)
        case "Max": return MacChip(name: name, tier: .max)
        case "Ultra": return MacChip(name: name, tier: .ultra)
        default: return MacChip(name: name, tier: .unknown)
        }
    }

    static let current: MacChip = {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return parse(brand: "") }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return parse(brand: "") }
        return parse(brand: String(cString: bytes))
    }()
}

/// What the cleanup model row knows about this Mac: its chip, its memory and,
/// once Qwen has cleaned a few dictations, how long that typically took.
struct ThisMac: Equatable {
    var chip: MacChip
    var memory: UInt64
    /// The median of Qwen's recent cleanups, in milliseconds; nil until
    /// `QwenTimings.minimumSamples` have been measured.
    var qwenMs: Double?

    @MainActor static var current: ThisMac {
        ThisMac(chip: .current, memory: ProcessInfo.processInfo.physicalMemory, qwenMs: CleanupModelStatus.shared.qwenMs)
    }
}

/// P21: which model to recommend, and what to say about Qwen's speed.
enum CleanupModelAdvice {
    /// A measured cleanup this slow or slower earns the "Apple Intelligence
    /// is faster" suggestion.
    static let slowMs: Double = 1500

    /// Qwen where it is quick enough to wait for: a Max or Ultra chip, with
    /// the memory to hold it. Everywhere else Apple's model, which answers
    /// in well under a second; Qwen stays one pick away.
    static func recommended(_ mac: ThisMac) -> CleanupModelChoice {
        guard mac.memory >= CleanupModelChoice.qwenDefaultMemory else { return .apple }
        switch mac.chip.tier {
        case .max, .ultra: return .qwen
        case .base, .pro, .unknown: return .apple
        }
    }

    /// Qwen's expected time per dictation on this chip, before any is measured.
    static func expectedQwen(_ chip: MacChip) -> String? {
        switch chip.tier {
        case .ultra, .max: return "under a second"
        case .pro: return "about 1\u{2060}–\u{2060}2\u{00A0}seconds"
        case .base: return "about 2\u{2060}–\u{2060}4\u{00A0}seconds"
        case .unknown: return nil
        }
    }

    /// "about 2.4 s", from a measured median.
    static func measured(_ ms: Double) -> String {
        String(format: "about %.1f\u{00A0}s", ms / 1000)
    }

    /// "this Mac (M2)", or "this Mac" when the chip is unknown.
    static func thisMac(_ chip: MacChip) -> String {
        chip.name.isEmpty ? "this Mac" : "this Mac (\(chip.name))"
    }
}

/// Qwen's recent cleanup times, kept across launches so the row can say how
/// long Qwen really takes here rather than what the chip suggests.
enum QwenTimings {
    static let key = "reed.cleanupModel.qwenRecentMs"
    static let kept = 10
    static let minimumSamples = 3

    static func adding(_ ms: Double, to samples: [Double]) -> [Double] {
        Array((samples + [ms]).suffix(kept))
    }

    static func median(_ samples: [Double]) -> Double? {
        guard samples.count >= minimumSamples else { return nil }
        let sorted = samples.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
