import AppIntents
import SwiftUI
import UIKit

@main
struct RelocApp: App {
    @ObservedObject private var viewModel = RelocViewModel.shared

    init() {
        RelocAppShortcuts.updateAppShortcutParameters()
        RelocViewModel.applyLayoutDirection(isRTL: RelocViewModel.shared.appLanguage.isRTL)
    }

    var body: some Scene {
        let isRTL = viewModel.appLanguage.isRTL
        WindowGroup {
            ContentView(viewModel: viewModel)
                .id(isRTL)
                .tint(RelocTheme.accent)
                .preferredColorScheme(viewModel.appearanceMode.colorScheme)
                .environment(\.locale, viewModel.appLanguage.locale)
                .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                .onAppear {
                    RelocViewModel.applyLayoutDirection(isRTL: isRTL)
                }
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
        }
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: RelocViewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            page(0) {
                MapPickerView(viewModel: viewModel, switchToConfig: { viewModel.selectedTab = 2 })
            }
            page(1) {
                ProtocolLogsView(viewModel: viewModel)
            }
            page(2) {
                ConfigurationView(viewModel: viewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            floatingTabBar
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)
        }
        .onAppear {
            viewModel.processPendingInboxFiles()
            viewModel.pauseIdleLocationIfNeeded(visibleTab: viewModel.selectedTab)
        }
        .relocOnChange(of: viewModel.selectedTab) { tab in
            viewModel.pauseIdleLocationIfNeeded(visibleTab: tab)
        }
        .relocOnChange(of: scenePhase) { phase in
            if phase == .active {
                viewModel.processPendingInboxFiles()
            }
        }
        .alert(L10n.tr("common.alert.title"), isPresented: Binding(
            get: { viewModel.alertMessage != nil },
            set: { if !$0 { viewModel.alertMessage = nil } }
        )) {
            Button(L10n.tr("common.ok"), role: .cancel) {
                viewModel.alertMessage = nil
            }
        } message: {
            Text(viewModel.alertMessage ?? "")
        }
    }

    private func page<Content: View>(_ tag: Int, @ViewBuilder content: () -> Content) -> some View {
        let active = viewModel.selectedTab == tag
        return content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
            .zIndex(active ? 1 : 0)
    }

    private var floatingTabBar: some View {
        HStack(spacing: 0) {
            tabButton(tag: 0, title: L10n.tr("tab.map"), systemImage: "map.fill")
            tabButton(tag: 1, title: L10n.tr("tab.logs"), systemImage: "waveform.path.ecg")
            tabButton(tag: 2, title: L10n.tr("tab.settings"), systemImage: "gearshape.fill")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .background {
            TranslucentTabBlur()
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.7)
        }
        .accessibilityElement(children: .contain)
    }

    private func tabButton(tag: Int, title: String, systemImage: String) -> some View {
        let selected = viewModel.selectedTab == tag
        return Button {
            guard viewModel.selectedTab != tag else { return }
            RelocTheme.hapticLight()
            viewModel.selectedTab = tag
        } label: {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(selected ? RelocTheme.accent : Color(uiColor: .secondaryLabel))
            .frame(maxWidth: .infinity)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Lighter than `ultraThinMaterial`, which reads as a solid white capsule in light mode.
/// Frosted capsule: enough fill to read the labels, enough blur that the page still shows through.
private struct TranslucentTabBlur: UIViewRepresentable {
    func makeUIView(context: Context) -> FrostedCapsuleView {
        FrostedCapsuleView()
    }

    func updateUIView(_ uiView: FrostedCapsuleView, context: Context) {
        uiView.applyStyle()
    }
}

private final class FrostedCapsuleView: UIView {
    private let tint = UIView()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        tint.isUserInteractionEnabled = false
        blur.isUserInteractionEnabled = false
        addSubview(tint)
        addSubview(blur)
        applyStyle()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        tint.frame = bounds
        blur.frame = bounds
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyStyle()
    }

    func applyStyle() {
        let dark = traitCollection.userInterfaceStyle == .dark
        tint.backgroundColor = dark
            ? UIColor(white: 0.08, alpha: 0.82)
            : UIColor(white: 1.0, alpha: 0.90)
        blur.effect = UIBlurEffect(style: dark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        blur.alpha = 1
    }
}
