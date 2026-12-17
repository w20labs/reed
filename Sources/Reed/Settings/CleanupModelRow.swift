import SwiftUI

/// Settings › Cleanup › Model (P19, decided 2026-12-15): Apple Intelligence
/// or Qwen 3.5 (4B). Qwen cleans better but downloads 3.1 GB and holds about
/// 3 GB of memory, which a smaller Mac may not spare — so the choice is the
/// user's, and the row always says what the chosen model is doing.
struct CleanupModelRow: View {
    @ObservedObject var status = CleanupModelStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpace.sm) {
            PaneRow(icon: "cpu", title: "Model", subtitle: Self.subtitle(status.choice)) {
                Picker("", selection: Binding(get: { status.choice }, set: { status.choose($0) })) {
                    ForEach(CleanupModelChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 180)
            }
            ForEach(Self.notes(choice: status.choice, phase: status.phase, cleanupOn: status.cleanupOn,
                               physicalMemory: ProcessInfo.processInfo.physicalMemory), id: \.text) { note in
                noteView(note)
            }
        }
    }

    static func subtitle(_ choice: CleanupModelChoice) -> String {
        switch choice {
        case .apple: return "Built into macOS - nothing to download."
        case .qwen: return "Better with corrections and false starts. \(gigabytes(MLXCleanup.totalBytes)) download, "
            + "about 3\u{00A0}GB of memory while in use."
        }
    }

    enum NoteAction: Equatable { case retry, remove, download }

    struct Note: Equatable {
        let text: String
        var amber = false
        var progress: Double?
        var action: NoteAction?
    }

    /// Everything the row says below the picker, in order. Pure, so every
    /// state is tested without drawing the view.
    static func notes(choice: CleanupModelChoice, phase: QwenPhase, cleanupOn: Bool = true,
                      physicalMemory: UInt64) -> [Note] {
        switch choice {
        case .apple:
            if phase == .downloaded {
                return [Note(text: "Qwen's download (\(gigabytes(MLXCleanup.totalBytes))) is still on this Mac.", action: .remove)]
            }
            // P20: where Qwen would be the default, the offer stays here
            // after What's New is dismissed.
            guard phase == .absent, cleanupOn, physicalMemory >= CleanupModelChoice.qwenDefaultMemory else { return [] }
            return [Note(text: "Qwen 3.5 resolves corrections and false starts more often, on this Mac.", action: .download)]
        case .qwen:
            guard cleanupOn else { return [] }
            var notes: [Note] = []
            switch phase {
            case let .downloading(received, total):
                notes.append(Note(text: "Downloading - \(gigabytes(received, unit: false)) of \(gigabytes(total)). "
                    + "Until it's ready, Reed cleans dictations as before.",
                                  progress: total > 0 ? Double(received) / Double(total) : 0))
            case .absent, .downloaded, .loading:
                notes.append(Note(text: "Getting ready - until then, Reed cleans dictations as before."))
            case .failed:
                notes.append(Note(text: "Qwen couldn't be downloaded or loaded. Reed cleans dictations as before.",
                                  amber: true, action: .retry))
            case .ready:
                break
            }
            if physicalMemory < CleanupModelChoice.qwenDefaultMemory {
                notes.append(Note(text: "This Mac has \(physicalMemory >> 30)\u{00A0}GB of memory - Qwen may slow other apps down. "
                    + "Apple Intelligence is lighter.", amber: true))
            }
            return notes
        }
    }

    /// "3.1 GB", the unit held to its number by a no-break space;
    /// `unit: false` gives "1.2" for the first half of "1.2 of 3.1 GB".
    static func gigabytes(_ bytes: Int64, unit: Bool = true) -> String {
        String(format: unit ? "%.1f\u{00A0}GB" : "%.1f", Double(bytes) / 1_000_000_000)
    }

    private func noteView(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: SettingsSpace.xs) {
            HStack(spacing: SettingsSpace.sm) {
                if note.amber {
                    Image(systemName: "info.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SettingsStyle.amber)
                }
                Text(note.text)
                    .font(SettingsType.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                switch note.action {
                case .retry: Button("Try again") { status.choose(.qwen) }.buttonStyle(SecondaryButtonStyle())
                case .remove: Button("Remove") { status.removeDownload() }.buttonStyle(SecondaryButtonStyle())
                case .download:
                    Button("Download Qwen (\(Self.gigabytes(MLXCleanup.totalBytes)))") { status.choose(.qwen) }
                        .buttonStyle(SecondaryButtonStyle())
                case nil: EmptyView()
                }
            }
            if let progress = note.progress {
                ProgressView(value: progress).progressViewStyle(.linear).controlSize(.small)
            }
        }
        // Aligns under the row's title, as MicrophoneRow's note does.
        .padding(.leading, SettingsSpace.lg + 24 + SettingsSpace.md)
        .padding(.trailing, SettingsSpace.lg)
        .padding(.bottom, SettingsSpace.md)
    }
}
