import XCTest
@testable import Reed

/// Which cleanup model (2026-12-15): Apple's on-device model against open
/// models served by scripts/cleanup_model_server.py, every arm through the
/// SAME production path — TailCorrection, sentence chunking, prompt
/// routing, the faithfulness backstop, CleanupGate, the rules fallback and
/// polish. Only the model call is swapped, through the existing test seam.
///
/// Gated: REED_CLEANUP_MODEL_BENCH=1 swift test --filter CleanupModelBenchTests
///        REED_CLEANUP_ARMS=afm,lvw,qwen35-2b,qwen35-4b,gemma4-e2b  (default: afm)
///        REED_CLEANUP_SERVER=http://127.0.0.1:8798                  (open-model arms)
///        REED_CLEANUP_BENCH_OUT=<file.jsonl>                        (per-case rows)
/// Lines: CM|<arm>|<set>|<name>|<ok>|<verdicts>|<ms>|<output>
///        CM|summary|<arm>|<set>|ok=<n>/<total> exact=<n> ...
/// "ok" = the inserted text has the reference's words (case and punctuation
/// aside); "exact" = byte-identical. Sets marked * carry proposed references.
final class CleanupModelBenchTests: XCTestCase {
    static let openArms: Set<String> = ["lvw", "qwen35-2b", "qwen35-4b", "gemma4-e2b"]
    /// The app's own MLX path (MLXCleanup) rather than the Python server —
    /// proves the shipped integration produces what the bench measured.
    static let inAppArm = "qwen-inapp"

    /// Collects every attempt of one case (the observer is task-local, so
    /// one collector per case sees only that case).
    final class Collector: CleanupObserver, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [ReviewRecord.Attempt] = []
        var attempts: [ReviewRecord.Attempt] { lock.withLock { stored } }
        func chunkStarted(input: String, repairHint: String?) {}
        func attempt(_ attempt: ReviewRecord.Attempt) { lock.withLock { stored.append(attempt) } }
        func chunkDelivered(_ text: String, outcome: ReviewRecord.ChunkOutcome, reason: String?) {}
    }

    struct Row: Codable {
        let arm, set, name, input, expected, output, path: String
        let ok, exact: Bool
        let verdicts: [String]
        let seconds: [Double]
    }

    /// Words only: lowercased, split on anything but letters, digits and
    /// in-word apostrophes, so "double-check" and "double check" agree.
    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    static func serverCall(arm: String, server: URL) -> @Sendable (String, Bool) async -> LocalCleanup.ModelReply {
        { chunk, repair in
            guard #available(macOS 26.0, *) else { return .failed("unavailable") }
            var request = URLRequest(url: server.appending(path: "clean"), timeoutInterval: 60)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body = ["arm": arm, "text": chunk, "user": AICleanup.wrap(chunk),
                        "instructions": repair ? AICleanup.repairInstructions : AICleanup.instructions]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            do {
                let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let text = reply["text"] as? String else { return .failed("server") }
                return .text(text)
            } catch {
                return .failed("server")
            }
        }
    }

    @MainActor
    func testCleanupModelsOnTheProductionPath() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["REED_CLEANUP_MODEL_BENCH"] == "1" else { throw XCTSkip("set REED_CLEANUP_MODEL_BENCH=1") }
        // Validate before any model runs: a bench that measures nothing must not pass.
        let arms = (env["REED_CLEANUP_ARMS"] ?? "afm").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let unknown = arms.filter { $0 != "afm" && $0 != Self.inAppArm && !Self.openArms.contains($0) }
        guard !arms.isEmpty, unknown.isEmpty, Set(arms).count == arms.count else {
            XCTFail("REED_CLEANUP_ARMS must name distinct arms from afm, \(Self.openArms.sorted()); got \(arms)")
            return
        }
        // Apple's model is needed only by the arm that measures it; the other
        // arms route to the model tier as Qwen does (PR #33 review: an
        // unconditional check skipped Qwen-only runs).
        guard #available(macOS 26.0, *) else { throw XCTSkip("cleanup models need macOS 26") }
        if arms.contains("afm"), !AICleanup.isAvailable { throw XCTSkip("no Foundation Models for the afm arm") }
        let server = URL(string: env["REED_CLEANUP_SERVER"] ?? "http://127.0.0.1:8798")!
        setvbuf(stdout, nil, _IOLBF, 0)
        let savedTier = UserDefaults.standard.string(forKey: LocalCleanup.tierKey)
        UserDefaults.standard.set(LocalCleanupTier.ai.rawValue, forKey: LocalCleanup.tierKey)
        defer {
            LocalCleanup.modelCallOverrideForTests = nil
            LocalCleanup.qwenServesOverrideForTests = nil
            if let savedTier { UserDefaults.standard.set(savedTier, forKey: LocalCleanup.tierKey) }
            else { UserDefaults.standard.removeObject(forKey: LocalCleanup.tierKey) }
        }
        let cases = CleanupModelBenchCases.all
        print("CM|env|\(ProcessInfo.processInfo.operatingSystemVersionString)|arms=\(arms.joined(separator: ","))|cases=\(cases.count)")
        var rows: [Row] = []
        for arm in arms {
            // Each arm states who serves: with no override the app's own
            // routing would hand the afm arm to a loaded Qwen (PR #33 review:
            // both arms scored the same 66/78 because both ran Qwen).
            LocalCleanup.qwenServesOverrideForTests = arm != "afm"
            if arm == "afm" {
                LocalCleanup.modelCallOverrideForTests = nil
                AICleanup.prewarm()
                _ = await AICleanup.clean("warm up call one two three")
            } else if arm == Self.inAppArm {
                guard await MLXCleanup.shared.waitUntilReady() else {
                    XCTFail("MLXCleanup did not load from \(MLXCleanup.directory.path)")
                    return
                }
                let call: @Sendable (String, Bool) async -> LocalCleanup.ModelReply = { chunk, repair in
                    await MLXCleanup.shared.cleanIfReady(
                        instructions: repair ? AICleanup.repairInstructions : AICleanup.instructions,
                        user: AICleanup.wrap(chunk), chunkChars: chunk.count) ?? .failed("not-ready")
                }
                _ = await call("warm up call one two three", false)
                LocalCleanup.modelCallOverrideForTests = call
            } else {
                let call = Self.serverCall(arm: arm, server: server)
                // Fail fast on a server that is not there, and pay the model
                // load and prefix prefill outside the timings.
                for repair in [false, true] {
                    guard case .text = await call("warm up call one two three", repair) else {
                        XCTFail("arm \(arm): no answer from \(server) — start scripts/cleanup_model_server.py")
                        return
                    }
                }
                LocalCleanup.modelCallOverrideForTests = call
            }
            for item in cases {
                let collector = Collector()
                let outcome = await LocalCleanup.$observer.withValue(collector) {
                    await LocalCleanup.applyWithPath(to: item.input)
                }
                let attempts = collector.attempts
                let row = Row(arm: arm, set: item.set, name: item.name, input: item.input, expected: item.expected,
                              output: outcome.text, path: outcome.path.rawValue,
                              ok: Self.words(outcome.text) == Self.words(item.expected),
                              exact: outcome.text == item.expected,
                              verdicts: attempts.map(\.verdict), seconds: attempts.map(\.seconds))
                rows.append(row)
                let ms = row.seconds.map { String(Int(($0 * 1000).rounded())) }.joined(separator: "+")
                print("CM|\(arm)|\(item.set)|\(item.name)|\(row.ok ? "ok" : "MISS")|\(row.verdicts.joined(separator: ","))|\(ms)|\(row.output.replacingOccurrences(of: "\n", with: "⏎"))")
            }
        }
        LocalCleanup.modelCallOverrideForTests = nil
        for line in Self.summary(rows, arms: arms) { print(line) }
        if let out = env["REED_CLEANUP_BENCH_OUT"], !out.isEmpty {
            let encoder = JSONEncoder()
            let lines = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(rows.count, arms.count * cases.count, "every arm must score every case")
    }

    static func summary(_ rows: [Row], arms: [String]) -> [String] {
        var lines: [String] = []
        let sets = ["reviewed", "clips", "stumbles*", "corrections*"]
        for arm in arms {
            let mine = rows.filter { $0.arm == arm }
            for set in sets + ["all"] {
                let part = set == "all" ? mine : mine.filter { $0.set == set }
                let edits = part.filter { $0.input != $0.expected }
                let keeps = part.filter { $0.input == $0.expected }
                let verdicts = part.flatMap(\.verdicts)
                let rejected = verdicts.filter { $0 != "accepted" }
                let reasons = Dictionary(grouping: rejected, by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted()
                let seconds = part.flatMap(\.seconds).sorted()
                let p50 = seconds.isEmpty ? 0 : seconds[seconds.count / 2]
                let p90 = seconds.isEmpty ? 0 : seconds[min(seconds.count - 1, Int(Double(seconds.count) * 0.9))]
                lines.append("CM|summary|\(arm)|\(set)|ok=\(part.filter(\.ok).count)/\(part.count)"
                    + " edits_ok=\(edits.filter(\.ok).count)/\(edits.count) keeps_ok=\(keeps.filter(\.ok).count)/\(keeps.count)"
                    + " exact=\(part.filter(\.exact).count) calls=\(verdicts.count) refused=\(rejected.count)"
                    + " [\(reasons.joined(separator: " "))] p50_ms=\(Int(p50 * 1000)) p90_ms=\(Int(p90 * 1000))")
            }
        }
        return lines
    }
}
