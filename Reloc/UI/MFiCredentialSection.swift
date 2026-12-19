import SwiftUI

struct MFiCredentialSection: View {
    @ObservedObject var viewModel: RelocViewModel
    @State private var showRemoveConfirm = false

    var body: some View {
        Section {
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
