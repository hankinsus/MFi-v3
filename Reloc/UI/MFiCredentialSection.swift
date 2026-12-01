import SwiftUI

struct MFiCredentialSection: View {
    @ObservedObject var viewModel: RelocViewModel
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
