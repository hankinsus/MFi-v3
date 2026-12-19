import AppIntents
import BackgroundTasks
import SwiftUI
import UIKit

final class RelocAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let model = RelocViewModel.shared
        model.registerBackgroundRefresh()
        application.setMinimumBackgroundFetchInterval(UIApplication.backgroundFetchIntervalMinimum)
        model.syncBackgroundRefreshSchedule()
        return true
    }

    func application(
        _ application: UIApplication,
        performFetchWithCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        Task { @MainActor in
            RelocViewModel.shared.handleBackgroundFetch(completion: completionHandler)
        }
    }
}

/// Ensures `setTaskCompleted` runs once when both the handler and the expiration fire.
final class BackgroundRefreshCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func finish(_ task: BGTask, success: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        task.setTaskCompleted(success: success)
    }
}

@main
struct RelocApp: App {
    @UIApplicationDelegateAdaptor(RelocAppDelegate.self) private var appDelegate
    @ObservedObject private var viewModel = RelocViewModel.shared

    init() {
        RelocAppShortcuts.updateAppShortcutParameters()
        RelocViewModel.applyLayoutDirection(isRTL: RelocViewModel.shared.appLanguage.isRTL)
    }

    var body: some Scene {
        let isRTL = viewModel.appLanguage.isRTL
        WindowGroup {
            ContentView(viewModel: viewModel)
                .id(viewModel.appLanguage.rawValue)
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
            viewModel.resumeInterruptedSessionIfNeeded()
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
        .relocPopoverSurface()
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
