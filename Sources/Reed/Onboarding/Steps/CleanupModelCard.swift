import SwiftUI

/// Onboarding › Cleanup's model choice (P19): the same choice, defaults and
/// words as Settings › Cleanup › Model — the text comes from
/// `CleanupModelRow.subtitle` and `.notes`, so the two never disagree —
/// drawn in the onboarding card style.
@available(macOS 26.0, *)
struct CleanupModelCard: View {
    @ObservedObject var status = CleanupModelStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cleanup model")
                        .font(ReedFont.ui(13.5, 600))
                        .foregroundStyle(Onb.ink)
                    Text(CleanupModelRow.subtitle(status.choice))
                        .font(ReedFont.ui(12))
                        .foregroundStyle(Onb.slate)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Picker("", selection: Binding(get: { status.choice }, set: { status.choose($0) })) {
                    ForEach(CleanupModelChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            ForEach(Self.notes(CleanupModelRow.notes(choice: status.choice, phase: status.phase, cleanupOn: status.cleanupOn,
                                                     mac: .current)), id: \.text) { note in
                noteView(note)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Onb.card)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Onb.hair, lineWidth: 1)
        }
    }

    /// The row's notes, minus the Download and Use Apple buttons: the picker
    /// right above is the way to switch here (P20, P21). The words stay.
    static func notes(_ notes: [CleanupModelRow.Note]) -> [CleanupModelRow.Note] {
        notes.map { $0.action == .download || $0.action == .useApple
            ? CleanupModelRow.Note(text: $0.text, amber: $0.amber, progress: $0.progress) : $0 }
    }

    private func noteView(_ note: CleanupModelRow.Note) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if note.amber {
                    Image(systemName: "info.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Onb.orange)
                }
                Text(note.text)
                    .font(ReedFont.ui(12))
                    .foregroundStyle(Onb.slate)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                switch note.action {
                case .retry: Button("Try again") { status.choose(.qwen) }.buttonStyle(.bordered).controlSize(.small)
                case .remove: Button("Remove") { status.removeDownload() }.buttonStyle(.bordered).controlSize(.small)
                case .download, .useApple, nil: EmptyView()
                }
            }
            if let progress = note.progress {
                ProgressView(value: progress).progressViewStyle(.linear).controlSize(.small).tint(Onb.ink)
            }
        }
    }
}
