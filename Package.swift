// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Reed",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Reed", targets: ["Reed"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.0.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.0"),
        // Runs the bundled FastEnhancer denoise model (Local Only pre-ASR
        // noise suppression) — see Sources/Reed/LocalASR/DenoiserModel.swift.
        .package(url: "https://github.com/microsoft/onnxruntime-swift-package-manager", from: "1.24.2"),
        // The speech model: NVIDIA Parakeet (CoreML on the ANE), the one
        // recognizer since P15 (2026-09-02). Apache 2.0, macOS 14+.
        .package(url: "https://github.com/FluidInference/FluidAudio", from: "0.1.0"),
        // Local cleanup model (Qwen3.5-4B, MLX on the GPU) — see
        // Sources/Reed/LocalASR/MLXCleanup.swift. mlx-swift is pinned EXACTLY:
        // SwiftPM cannot compile MLX's Metal kernels, so build-app.sh ships the
        // default.metallib of the same release, and the two must match.
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.31.4"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.31.4"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        // Obj-C shim: Swift cannot catch NSExceptions, and AVAudioEngine
        // raises them for inherently racy conditions (see ObjCExceptionCatcher.h).
        .target(name: "ReedObjC", path: "Sources/ReedObjC"),
        .executableTarget(
            name: "Reed",
            dependencies: [
                "ReedObjC",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "onnxruntime", package: "onnxruntime-swift-package-manager"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            path: "Sources/Reed"
        ),
        .testTarget(
            name: "ReedTests",
            dependencies: ["Reed"],
            path: "Tests/ReedTests"
        ),
    ]
)
