import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

struct DictionaryView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @State private var newTerm: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Dictionary")
                        .font(.system(size: 22, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(FlowTheme.textPrimary)

                    Text(
                        "Add names, acronyms, or technical terms to guide spelling on models that support vocabulary hints."
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(FlowTheme.textSecondary)
                }

                // Add term bar
                HStack(spacing: 10) {
                    TextField("e.g., Supabase, TypeScript, Kubernetes…", text: $newTerm)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("dictionary-term-input")
                        .font(.system(size: 13.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(FlowTheme.warmCard)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(FlowTheme.border, lineWidth: 1)
                        )
                        .onSubmit(addTerm)

                    Button("Add Term", action: addTerm)
                        .buttonStyle(DarkPrimaryButtonStyle())
                        .disabled(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                // Saved terms list
                if coordinator.settings.customDictionary.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "text.book.closed")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(FlowTheme.textMuted)
                        Text("No custom terms yet")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                        Text("Terms added here are sent as a short spelling hint in your dictation prompt.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(FlowTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 340)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 42)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(FlowTheme.warmCard.opacity(0.65))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(FlowTheme.border, lineWidth: 1)
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(coordinator.settings.customDictionary.enumerated()), id: \.element) { idx, term in
                            HStack {
                                Text(term)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(FlowTheme.textPrimary)

                                Spacer()

                                Button {
                                    coordinator.removeDictionaryTerm(term)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(FlowTheme.textMuted)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .help("Remove term")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)

                            if idx < coordinator.settings.customDictionary.count - 1 {
                                Divider().background(FlowTheme.divider)
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(FlowTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(FlowTheme.border, lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        }
        .background(FlowTheme.surface)
    }

    private func addTerm() {
        let trimmed = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.addDictionaryTerm(trimmed)
        newTerm = ""
    }
}
