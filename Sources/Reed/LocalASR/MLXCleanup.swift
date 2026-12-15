import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Which model cleans dictations on the AI tier (trial, 2026-12-15).
/// `qwen` = Qwen3.5-4B on the GPU through MLX, the cleanup model bench's
/// winner (CleanupModelBenchTests: 66/78 vs Apple's 49/78); `apple` =
/// Foundation Models, as before. Switch with
///   defaults write com.local.reed reed.cleanupModel -string apple
enum CleanupModelChoice: String {
    case qwen = "qwen35-4b"
    case apple

    static let key = "reed.cleanupModel"
    static var current: CleanupModelChoice {
        UserDefaults.standard.string(forKey: key).flatMap(CleanupModelChoice.init(rawValue:)) ?? .qwen
    }
}

/// Qwen3.5-4B (4-bit MLX) as the cleanup model. Same prompts, same chunks,
/// same gate as Apple's model: only the call that turns a chunk into a
/// proposal changes. Until the model is downloaded and loaded the caller
/// gets nil and uses Apple's model, so a dictation never waits on the
/// 2.9 GB first download.
actor MLXCleanup {
    static let shared = MLXCleanup()

    static let repo = "mlx-community/Qwen3.5-4B-4bit"
    /// The snapshot the bench measured. Pinned: a moved `main` must not
    /// change what cleans a dictation.
    static let revision = "0e7ffd5c629ef7719d4cbc04069232580bfa9d9c"
    /// Every file the loader reads, with its size at `revision` — a
    /// truncated download is caught before it is loaded.
    static let files: [(name: String, bytes: Int)] = [
        ("config.json", 3366), ("model.safetensors.index.json", 101_944), ("tokenizer.json", 19_989_343),
        ("tokenizer_config.json", 1139), ("chat_template.jinja", 7756), ("model.safetensors", 3_034_300_695)
    ]

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Reed/CleanupModels/qwen3.5-4b-4bit-\(revision.prefix(8))", directoryHint: .isDirectory)
    }

    private let log = Log(category: "cleanup-mlx")
    private var container: ModelContainer?
    private var preparing: Task<Void, Never>?

    /// Download (once) and load, in the background. Cheap when already
    /// loaded or under way.
    func prepare() {
        guard container == nil, preparing == nil else { return }
        preparing = Task {
            let start = Date()
            do {
                try await Self.download()
                // Keep MLX's buffer cache small: the app sits beside whatever
                // the user is working in.
                MLX.GPU.set(cacheLimit: 256 * 1024 * 1024)
                let loaded = try await LLMModelFactory.shared.loadContainer(from: Self.directory, using: TransformersTokenizerLoader())
                container = loaded
                log.notice(String(format: "qwen3.5-4b ready in %.1fs", Date().timeIntervalSince(start)))
            } catch {
                log.notice("qwen3.5-4b unavailable: \(error.localizedDescription)")
            }
            preparing = nil
        }
    }

    /// Whether the model is loaded, waiting for a load under way (the bench).
    func waitUntilReady() async -> Bool {
        prepare()
        await preparing?.value
        return container != nil
    }

    /// The proposal for one chunk, or nil when the model is not loaded yet
    /// (the caller falls back to Apple's model).
    func cleanIfReady(instructions: String, user: String, chunkChars: Int) async -> LocalCleanup.ModelReply? {
        guard let container else {
            prepare()
            return nil
        }
        let start = Date()
        do {
            let text = try await withDeadline(CleanupStats.ceilingDeadline) {
                try await Self.generate(container, instructions: instructions, user: user, budget: 2 * chunkChars / 3 + 64)
            }
            log.info(String(format: "qwen cleanup %.0f ms, %d chars", Date().timeIntervalSince(start) * 1000, chunkChars))
            return .text(text)
        } catch is TimeoutError {
            return .failed(String(format: "timeout %.1fs", CleanupStats.ceilingDeadline))
        } catch {
            log.notice("qwen cleanup failed: \(error.localizedDescription)")
            return .failed("error")
        }
    }

    /// Greedy, thinking off, the system prompt and user turn AICleanup sends.
    private static func generate(_ container: ModelContainer, instructions: String, user: String, budget: Int) async throws -> String {
        try await container.perform { context in
            let tokens = try context.tokenizer.applyChatTemplate(
                messages: [["role": "system", "content": instructions], ["role": "user", "content": user]],
                tools: nil, additionalContext: ["enable_thinking": false])
            let parameters = GenerateParameters(maxTokens: budget, temperature: 0)
            var text = ""
            for await item in try MLXLMCommon.generate(input: LMInput(tokens: MLXArray(tokens)), parameters: parameters, context: context) {
                if let chunk = item.chunk { text += chunk }
            }
            for marker in ["<think>", "</think>", "<|im_end|>"] { text = text.replacingOccurrences(of: marker, with: "") }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Fetch whatever is missing or the wrong size, file by file, from the
    /// pinned revision (huggingface.co and its CDN pass the network gate).
    private static func download() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in files {
            let target = directory.appending(path: file.name)
            if (try? fm.attributesOfItem(atPath: target.path)[.size] as? Int) == file.bytes { continue }
            let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file.name)")!
            let (temporary, response) = try await URLSession.shared.download(from: url)
            let size = (try? fm.attributesOfItem(atPath: temporary.path)[.size] as? Int) ?? -1
            guard (response as? HTTPURLResponse)?.statusCode == 200, size == file.bytes else {
                try? fm.removeItem(at: temporary)
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.name])
            }
            try? fm.removeItem(at: target)
            try fm.moveItem(at: temporary, to: target)
        }
    }
}

/// swift-transformers' tokenizer behind mlx-swift-lm's protocol (what the
/// MLXHuggingFace macro generates, without the macro package).
struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(upstream: try await Tokenizers.AutoTokenizer.from(modelFolder: directory))
    }

    private struct TokenizerBridge: MLXLMCommon.Tokenizer {
        let upstream: any Tokenizers.Tokenizer
        func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
        func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
        func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
        func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
        var bosToken: String? { upstream.bosToken }
        var eosToken: String? { upstream.eosToken }
        var unknownToken: String? { upstream.unknownToken }
        func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                               additionalContext: [String: any Sendable]?) throws -> [Int] {
            do {
                return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
            } catch Tokenizers.TokenizerError.missingChatTemplate {
                throw MLXLMCommon.TokenizerError.missingChatTemplate
            }
        }
    }
}
