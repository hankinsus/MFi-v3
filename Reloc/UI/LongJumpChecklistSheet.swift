import SwiftUI

/// Steps that actually change whether `locationd` will accept a fix past the Wi-Fi screening radius.
/// Shown before a long jump, and again when a live fix snaps back to the real position.
struct LongJumpChecklistSheet: View {
    let prompt: LongJumpPrompt
    var onProceed: () -> Void
    var onClose: () -> Void
    var onProxyRules: () -> Void

    private var isRebound: Bool { prompt == .rebound }
    private var isBrowse: Bool { prompt == .browse }
    private var startsSession: Bool {
        switch prompt {
        case .startFixed, .startRoute, .startJoystick, .updatePin:
            return true
        case .browse, .rebound:
            return false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(isRebound ? L10n.tr("longjump.rebound.subtitle") : L10n.tr("longjump.subtitle"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 10) {
                        step(icon: "wifi.slash", text: L10n.tr("longjump.step.wifi"))
                        step(icon: "airplane", text: L10n.tr("longjump.step.airplane"))
                        step(icon: "location.slash", text: L10n.tr("longjump.step.gnss"))
                        step(icon: "arrow.triangle.2.circlepath", text: L10n.tr("longjump.step.refresh"))
                        step(icon: "shield.lefthalf.filled", text: L10n.tr("longjump.step.proxy"))
                    }

                    VStack(spacing: 8) {
                        Button {
                            RelocTheme.hapticMedium()
                            if isBrowse {
                                onClose()
                            } else {
                                onProceed()
                            }
                        } label: {
                            Text(primaryTitle)
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RelocTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        if startsSession {
                            Button {
                                RelocTheme.hapticLight()
                                onProceed()
                            } label: {
                                Text(L10n.tr("longjump.action.anyway"))
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            RelocTheme.hapticLight()
                            onProxyRules()
                        } label: {
                            Text(L10n.tr("longjump.action.rules"))
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(RelocTheme.accent)
                    }
                    .padding(.top, 4)
                }
                .padding(20)
            }
            .navigationTitle(isRebound ? L10n.tr("longjump.rebound.title") : L10n.tr("longjump.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("common.close")) {
                        onClose()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var primaryTitle: String {
        if isBrowse { return L10n.tr("longjump.action.got_it") }
        if isRebound { return L10n.tr("longjump.action.refresh") }
        return L10n.tr("longjump.action.proceed")
    }

    private func step(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(RelocTheme.amber)
                .frame(width: 22, height: 22)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RelocTheme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
