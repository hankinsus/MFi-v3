import SwiftUI

struct MFiCredentialSection: View {
    @ObservedObject var viewModel: RelocViewModel
    @Environment(\.locale) private var locale
    @State private var showPaste = false
    @State private var pasteText = ""
    @State private var showRemoveConfirm = false

    var body: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("mfi.source.label"))
                    Text(sourceTitle)
                        .font(.caption)
                        .foregroundStyle(sourceColor)
                }
            } icon: {
                SettingsIconBadge(systemName: "checkmark.shield.fill", color: sourceColor)
            }

            if let summary = viewModel.mfiAvailability.summary {
                labeledValue(L10n.tr("mfi.subject"), summary.subject.isEmpty ? L10n.tr("mfi.subject.unknown") : summary.subject)
                labeledValue(L10n.tr("mfi.serial"), summary.serialHex, monospaced: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("mfi.validity"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(L10n.format("mfi.validity.range", dateText(summary.notBefore), dateText(summary.notAfter)))
                        .font(.subheadline)
                    if summary.validity(at: Date()) == .expired {
                        Text(L10n.tr("mfi.validity.expired"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RelocTheme.crimson)
                    } else if summary.validity(at: Date()) == .notYetValid {
                        Text(L10n.tr("mfi.validity.not_yet"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RelocTheme.amber)
                    }
                }
                .padding(.vertical, 2)
            }

            if viewModel.mfiImportPendingCertificate || viewModel.mfiImportPendingPrivateKey {
                if viewModel.mfiImportPendingCertificate != viewModel.mfiImportPendingPrivateKey {
                    Text(viewModel.mfiImportPendingPrivateKey ? L10n.tr("mfi.pending.key") : L10n.tr("mfi.pending.certificate"))
                        .font(.caption)
                        .foregroundStyle(RelocTheme.amber)
                }
                Button(L10n.tr("mfi.action.clear_pending")) {
                    viewModel.clearPendingMFiImport()
                }
            }

            importButton("mfi.action.certificate", icon: "doc.badge.plus", color: RelocTheme.accent) {
                RelocDocumentPicker.present(kind: .mfiCredential) { url in
                    viewModel.importMFiFile(from: url)
                }
            }
            importButton("mfi.action.key", icon: "key.fill", color: .purple) {
                RelocDocumentPicker.present(kind: .mfiCredential) { url in
                    viewModel.importMFiFile(from: url)
                }
            }
            importButton("mfi.action.bundle", icon: "doc.zipper", color: RelocTheme.emerald) {
                RelocDocumentPicker.present(kind: .mfiCredential) { url in
                    viewModel.importMFiFile(from: url)
                }
            }
            Button {
                RelocTheme.hapticLight()
                pasteText = ""
                showPaste = true
            } label: {
                rowLabel(L10n.tr("mfi.action.paste"), icon: "doc.on.clipboard", color: .indigo)
            }
            .tint(.primary)

            if viewModel.mfiAvailability.importedStored {
                Button(role: .destructive) {
                    showRemoveConfirm = true
                } label: {
                    rowLabel(L10n.tr("mfi.action.remove"), icon: "trash", color: RelocTheme.crimson)
                }
            }
        } header: {
            Text(L10n.tr("mfi.section"))
        } footer: {
            Text(footerText)
        }
        .confirmationDialog(L10n.tr("mfi.remove.title"), isPresented: $showRemoveConfirm, titleVisibility: .visible) {
            Button(L10n.tr("mfi.remove.action"), role: .destructive) {
                viewModel.removeImportedMFiCredentials()
            }
            Button(L10n.tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("mfi.remove.message"))
        }
        .sheet(isPresented: $showPaste) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("mfi.paste.help"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $pasteText)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding()
                .navigationTitle(L10n.tr("mfi.paste.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.tr("common.cancel")) {
                            pasteText = ""
                            showPaste = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.tr("mfi.paste.import")) {
                            let text = pasteText
                            pasteText = ""
                            showPaste = false
                            viewModel.importMFiPastedText(text)
                        }
                        .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private var sourceTitle: String {
        switch viewModel.mfiAvailability.source {
        case .imported: return L10n.tr("mfi.source.imported")
        case .bundled: return L10n.tr("mfi.source.bundled")
        case .none: return L10n.tr("mfi.source.none")
        }
    }

    private var sourceColor: Color {
        switch viewModel.mfiAvailability.source {
        case .imported: return RelocTheme.emerald
        case .bundled: return RelocTheme.accent
        case .none: return RelocTheme.amber
        }
    }

    private var footerText: String {
        let availability = viewModel.mfiAvailability
        if availability.importedStored && !availability.importedUsable {
            return L10n.tr("mfi.unusable.body")
        }
        switch availability.source {
        case .none: return L10n.tr("mfi.none.body")
        case .imported: return L10n.tr("mfi.imported.body")
        case .bundled: return L10n.tr("mfi.bundled.body")
        }
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private func labeledValue(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(monospaced ? .system(.subheadline, design: .monospaced) : .subheadline)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private func importButton(_ key: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button {
            RelocTheme.hapticLight()
            action()
        } label: {
            rowLabel(L10n.tr(key), icon: icon, color: color)
        }
        .tint(.primary)
    }

    private func rowLabel(_ title: String, icon: String, color: Color) -> some View {
        HStack {
            Label {
                Text(title)
                    .foregroundStyle(.primary)
            } icon: {
                SettingsIconBadge(systemName: icon, color: color)
            }
            Spacer()
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }
}
