import SwiftUI

/// Settings › Cleanup › Model (P19, decided 2026-12-15): Apple Intelligence
/// or Qwen 3.5 (4B). Qwen cleans better but is slower — how much depends on
/// the chip (P21) — and downloads 3.1 GB and holds about 3 GB of memory. The
/// choice is the user's; the row says which suits this Mac and what the
/// chosen model is doing.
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
                               mac: .current), id: \.text) { note in
                noteView(note)
            }
        }
    }

    static func subtitle(_ choice: CleanupModelChoice) -> String {
        switch choice {
        case .apple: return "Built into macOS - quick, nothing to download."
        case .qwen: return "More accurate with corrections and false starts, but slower. "
            + "\(gigabytes(MLXCleanup.totalBytes)) download, about 3\u{00A0}GB of memory while in use."
        }
    }

    enum NoteAction: Equatable { case retry, remove, download, useApple }

    struct Note: Equatable {
        let text: String
        var amber = false
        var progress: Double?
        var action: NoteAction?
    }

    /// Everything the row says below the picker, in order. Pure, so every
    /// state is tested without drawing the view.
    static func notes(choice: CleanupModelChoice, phase: QwenPhase, cleanupOn: Bool = true, mac: ThisMac) -> [Note] {
        guard cleanupOn else {
            return choice == .apple && phase == .downloaded ? [removeNote] : []
        }
        switch choice {
        case .apple:
            var notes = [appleAdvice(phase: phase, mac: mac)]
            if phase == .downloaded { notes.append(removeNote) }
            return notes
        case .qwen:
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
            if let speed = qwenSpeed(mac) { notes.append(speed) }
            if mac.memory < CleanupModelChoice.qwenDefaultMemory {
                notes.append(Note(text: "This Mac has \(mac.memory >> 30)\u{00A0}GB of memory - Qwen may slow other apps down. "
                    + "Apple Intelligence is lighter.", amber: true, action: .useApple))
            }
            return notes
        }
    }

    private static var removeNote: Note {
        Note(text: "Qwen's download (\(gigabytes(MLXCleanup.totalBytes))) is still on this Mac.", action: .remove)
    }

    /// With Apple's model chosen: what this Mac would gain or pay with Qwen
    /// (P21), from Qwen's measured time when there is one. Where Qwen is
    /// advised and absent, the download is offered here, which is also where
    /// the P20 offer stays after What's New is dismissed.
    private static func appleAdvice(phase: QwenPhase, mac: ThisMac) -> Note {
        let here = CleanupModelAdvice.thisMac(mac.chip)
        if let ms = mac.qwenMs {
            let took = CleanupModelAdvice.measured(ms)
            let added = ms < CleanupModelAdvice.noticeableMs ? "Qwen added no noticeable wait" : "Qwen added \(took) to each dictation"
            return CleanupModelAdvice.advisesQwen(mac)
                ? Note(text: "\(added) on \(here): more accurate, and quick enough here.",
                       action: phase == .absent ? .download : nil)
                : Note(text: "Recommended for \(here). \(added) here.")
        }
        if CleanupModelAdvice.advisesQwen(mac) {
            let speed = CleanupModelAdvice.expectedQwen(mac.chip).map { ", adding \($0) to each dictation" } ?? ""
            return Note(text: "Qwen is recommended for \(here): more accurate\(speed).",
                        action: phase == .absent ? .download : nil)
        }
        let speed = CleanupModelAdvice.expectedQwen(mac.chip).map { "adds \($0) to each dictation here" } ?? "can be slow here"
        return Note(text: "Recommended for \(here). Qwen is more accurate but \(speed).")
    }

    /// With Qwen chosen: how long it takes here, measured once it has
    /// cleaned a few dictations, estimated from the chip until then. Under
    /// 16 GB the memory note says what matters, and one amber note is
    /// enough (PR #38 review: three notes pushed setup's introduction out).
    private static func qwenSpeed(_ mac: ThisMac) -> Note? {
        guard mac.memory >= CleanupModelChoice.qwenDefaultMemory else { return nil }
        let here = CleanupModelAdvice.thisMac(mac.chip)
        if let ms = mac.qwenMs {
            let text = ms < CleanupModelAdvice.noticeableMs
                ? "Qwen typically adds no noticeable wait on \(here)."
                : "Qwen adds \(CleanupModelAdvice.measured(ms)) to each dictation on \(here)."
            return CleanupModelAdvice.advisesQwen(mac)
                ? Note(text: text)
                : Note(text: text + " Apple Intelligence is faster.", amber: true, action: .useApple)
        }
        if CleanupModelAdvice.advisesQwen(mac) {
            return CleanupModelAdvice.expectedQwen(mac.chip).map { Note(text: "Recommended for \(here): Qwen adds \($0) to each dictation.") }
        }
        let speed = CleanupModelAdvice.expectedQwen(mac.chip).map { "adds \($0) to each dictation" } ?? "can be slow"
        return Note(text: "Qwen \(speed) on \(here). Apple Intelligence is faster.", amber: true, action: .useApple)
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
                case .useApple: Button("Use Apple Intelligence") { status.choose(.apple) }.buttonStyle(SecondaryButtonStyle())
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
