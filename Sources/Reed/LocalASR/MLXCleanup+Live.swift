import CryptoKit
import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers
import os

/// The real model behind `MLXCleanup`: the pinned download, its digest
/// checks, and the MLX load.
extension MLXCleanup.Seams {
    static let live = MLXCleanup.Seams(
        fetch: { directory, report in try await MLXCleanup.ensureFiles(in: directory, report: report) },
        load: { directory in try await MLXCleanup.loadModel(from: directory) },
        publish: { phase, generation in
            await MainActor.run { CleanupModelStatus.shared.apply(phase, generation: generation) }
        },
        wanted: { CleanupModelChoice.keepsQwenLoaded },
        loaded: { loaded in
            QwenLoaded.set(loaded)
            if !loaded { MLX.GPU.clearCache() }
        },
        timed: { ms in Task { @MainActor in CleanupModelStatus.shared.recordQwen(ms: ms) } })
}

extension MLXCleanup {
    /// Leaves `directory` holding exactly the pinned files, each matching its
    /// SHA-256: a file of the right size with the wrong bytes is fetched
    /// again, and anything else in the folder is deleted, since the loader
    /// reads every `.safetensors` it finds (PR #33 review). Fetches from the
    /// pinned revision (huggingface.co and its CDN pass the network gate),
    /// publishing progress twice a second.
    static func ensureFiles(in directory: URL, report: @escaping @Sendable (QwenPhase) async -> Void) async throws {
        let fm = FileManager.default
        let missing = Set(try filesToFetch(files, in: directory).map(\.name))
        let total = totalBytes
        var done: Int64 = 0
        for file in files {
            guard missing.contains(file.name) else {
                done += Int64(file.bytes)
                continue
            }
            try Task.checkCancellation()
            let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file.name)")!
            let capture = TaskCapture()
            let base = done
            let ticker = Task {
                while !Task.isCancelled {
                    await report(.downloading(received: base + capture.received, total: total))
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            // Stopped and waited out before going on, so none of its reports
            // can land after a later phase (round 5).
            let result: Result<(URL, URLResponse), Error>
            do { result = .success(try await URLSession.shared.download(from: url, delegate: capture)) } catch { result = .failure(error) }
            ticker.cancel()
            await ticker.value
            let (temporary, response) = try result.get()
            guard (response as? HTTPURLResponse)?.statusCode == 200, try sha256(of: temporary) == file.sha256 else {
                try? fm.removeItem(at: temporary)
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.name])
            }
            let target = directory.appending(path: file.name)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: temporary, to: target)
            done += Int64(file.bytes)
        }
    }

    /// The pinned files `directory` lacks: absent, or not matching their
    /// size and SHA-256. Deletes everything else in it first.
    static func filesToFetch(_ files: [PinnedFile], in directory: URL) throws -> [PinnedFile] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let pinned = Set(files.map(\.name))
        for extra in try fm.contentsOfDirectory(atPath: directory.path) where !pinned.contains(extra) {
            try fm.removeItem(at: directory.appending(path: extra))
        }
        return try files.filter { file in
            let target = directory.appending(path: file.name)
            guard (try? fm.attributesOfItem(atPath: target.path)[.size] as? Int) == file.bytes else { return true }
            return try sha256(of: target) != file.sha256
        }
    }

    /// Streams the file through SHA-256 (the weights are 3 GB).
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func loadModel(from directory: URL) async throws -> any CleanupGenerator {
        // Keep MLX's buffer cache small: the app sits beside whatever the
        // user is working in.
        MLX.GPU.set(cacheLimit: 256 * 1024 * 1024)
        return MLXGenerator(container: try await LLMModelFactory.shared.loadContainer(
            from: directory, using: TransformersTokenizerLoader()))
    }
}

/// Qwen through MLX.
struct MLXGenerator: CleanupGenerator {
    let container: ModelContainer

    /// Greedy, thinking off, the system prompt and user turn AICleanup sends.
    func generate(instructions: String, user: String, budget: Int) async throws -> String {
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
}

/// Hands the download's task to the progress ticker.
private final class TaskCapture: NSObject, URLSessionTaskDelegate, Sendable {
    private let task = OSAllocatedUnfairLock<URLSessionTask?>(initialState: nil)
    var received: Int64 { task.withLock { $0?.countOfBytesReceived ?? 0 } }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        self.task.withLock { $0 = task }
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
