import SwiftUI
import UIKit

struct ConfigurationView: View {
    @ObservedObject var viewModel: RelocViewModel
    @Environment(\.openURL) private var openURL
    @State private var copiedPrefsURL = false
    @State private var showProxyRulesSheet = false
    @State private var sharedFileItem: SharedFileItem?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $viewModel.intervalAuto) {
                        Label {
                            Text(L10n.tr("settings.nmea_interval.auto"))
                        } icon: {
                            SettingsIconBadge(systemName: "timer", color: RelocTheme.accent)
                        }
                    }
                    if !viewModel.intervalAuto {
                        Stepper(value: $viewModel.intervalSeconds, in: 1.0...10.0, step: 0.5) {
                            Label {
                                Text(L10n.format("settings.nmea_interval", viewModel.intervalSeconds))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            } icon: {
                                SettingsIconBadge(systemName: "timer", color: RelocTheme.accent)
                            }
                        }
                    }

                    Picker(selection: $viewModel.durationSeconds) {
                        Text(L10n.tr("settings.duration.continuous")).tag(0.0)
                        Text(L10n.format("settings.duration.seconds", 60)).tag(60.0)
                        Text(L10n.format("settings.duration.seconds", 180)).tag(180.0)
                        Text(L10n.format("settings.duration.seconds", 600)).tag(600.0)
                        Text(L10n.format("settings.duration.seconds", 1800)).tag(1800.0)
                        Text(L10n.format("settings.duration.hours", 1)).tag(3600.0)
                        Text(L10n.format("settings.duration.hours", 2)).tag(7200.0)
                        Text(L10n.format("settings.duration.hours", 4)).tag(14400.0)
                        Text(L10n.format("settings.duration.hours", 8)).tag(28800.0)
                    } label: {
                        Label {
                            Text(L10n.tr("settings.duration"))
                        } icon: {
                            SettingsIconBadge(systemName: "hourglass", color: .purple)
                        }
                    }
                    .pickerStyle(.menu)

                    Toggle(isOn: $viewModel.gcj02CorrectionEnabled) {
                        Label {
                            Text(L10n.tr("settings.gcj02"))
                        } icon: {
                            SettingsIconBadge(systemName: "globe.asia.australia.fill", color: RelocTheme.emerald)
                        }
                    }

                    Toggle(isOn: $viewModel.microJitterEnabled) {
                        Label {
                            Text(L10n.tr("settings.micro_jitter"))
                        } icon: {
                            SettingsIconBadge(systemName: "dot.radiowaves.left.and.right", color: RelocTheme.amber)
                        }
                    }

                    Picker(selection: $viewModel.wifiModeSetting) {
                        ForEach(WifiModeSetting.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    } label: {
                        Label {
                            Text(L10n.tr("settings.wifi_mode"))
                        } icon: {
                            SettingsIconBadge(systemName: "airplane", color: RelocTheme.amber)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker(selection: $viewModel.locationServicesJump) {
                        ForEach(LocationServicesJumpSetting.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    } label: {
                        Label {
                            Text(L10n.tr("settings.location_jump"))
                        } icon: {
                            SettingsIconBadge(systemName: "location.fill", color: RelocTheme.accent)
                        }
                    }
                    .pickerStyle(.menu)

                    Toggle(isOn: $viewModel.showDiagnosticsTab) {
                        Label {
                            Text(L10n.tr("settings.diagnostics_tab"))
                        } icon: {
                            SettingsIconBadge(systemName: "waveform.path.ecg", color: RelocTheme.accent)
                        }
                    }

                    Toggle(isOn: $viewModel.backgroundLocationIndicatorEnabled) {
                        Label {
                            Text(L10n.tr("settings.dynamic_island.title"))
                        } icon: {
                            SettingsIconBadge(systemName: "platter.filled.top.iphone", color: .cyan)
                        }
                    }

                    Picker(selection: $viewModel.refreshCountdownPreset) {
                        ForEach(RefreshCountdownPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    } label: {
                        Label {
                            Text(L10n.tr("settings.refresh_countdown.title"))
                        } icon: {
                            SettingsIconBadge(systemName: "clock.arrow.circlepath", color: .orange)
                        }
                    }
                    .pickerStyle(.menu)

                    Button {
                        RelocTheme.hapticLight()
                        showProxyRulesSheet = true
                    } label: {
                        HStack {
                            Label {
                                Text(L10n.tr("settings.proxy_rules.title"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(systemName: "shield.lefthalf.filled", color: RelocTheme.emerald)
                            }
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)

                    Button {
                        RelocTheme.hapticLight()
                        viewModel.openAppSettings()
                    } label: {
                        HStack(spacing: 10) {
                            Label {
                                Text(L10n.tr("settings.background_mode.title"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(
                                    systemName: "bolt.shield.fill",
                                    color: viewModel.isAlwaysLocationAuthorized ? RelocTheme.emerald : RelocTheme.amber
                                )
                            }
                            Spacer()
                            if !viewModel.isAlwaysLocationAuthorized {
                                Text(L10n.tr("settings.background_mode.action"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(RelocTheme.accent)
                            }
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)
                } header: {
                    Text(L10n.tr("settings.section.location"))
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("settings.wifi_mode.footer"))
                        Text(L10n.tr("settings.location_jump.footer"))
                    }
                    .font(.footnote)
                }

                Section {
                    Label {
                        Text(L10n.tr("intent.start_favorite.title"))
                    } icon: {
                        SettingsIconBadge(systemName: "location.north.circle.fill", color: RelocTheme.accent)
                    }

                    Label {
                        Text(L10n.tr("intent.start_coord.title"))
                    } icon: {
                        SettingsIconBadge(systemName: "number.circle.fill", color: .teal)
                    }

                    Label {
                        Text(L10n.tr("intent.stop.title"))
                    } icon: {
                        SettingsIconBadge(systemName: "stop.circle.fill", color: RelocTheme.crimson)
                    }

                    Button {
                        RelocTheme.hapticLight()
                        viewModel.openAirplaneLocationShortcutInstaller()
                    } label: {
                        HStack {
                            Label {
                                Text(L10n.tr("settings.shortcuts.add_airplane_location"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(systemName: "airplane", color: RelocTheme.amber)
                            }
                            Spacer()
                            ShortcutTrailingMark(systemName: "arrow.up.forward")
                        }
                    }

                    Button {
                        RelocTheme.hapticLight()
                        viewModel.openLocationServicesShortcutInstaller()
                    } label: {
                        HStack {
                            Label {
                                Text(L10n.tr("settings.shortcuts.add_location_services"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(systemName: "location.fill", color: RelocTheme.accent)
                            }
                            Spacer()
                            ShortcutTrailingMark(systemName: "arrow.up.forward")
                        }
                    }

                    Button {
                        if let url = URL(string: "shortcuts://") {
                            openURL(url)
                        }
                    } label: {
                        HStack {
                            Label {
                                Text(L10n.tr("settings.shortcuts.open_app"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(systemName: "square.stack.3d.up.fill", color: .indigo)
                            }
                            Spacer()
                            ShortcutTrailingMark(systemName: "arrow.up.forward")
                        }
                    }

                    Button {
                        UIPasteboard.general.string = "prefs:root=Privacy&path=LOCATION"
                        RelocTheme.hapticLight()
                        copiedPrefsURL = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            copiedPrefsURL = false
                        }
                    } label: {
                        HStack {
                            Label {
                                Text(L10n.tr("settings.shortcuts.copy_prefs_title"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(systemName: "link", color: .gray)
                            }
                            Spacer()
                            if copiedPrefsURL {
                                Text(L10n.tr("settings.shortcuts.copied"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RelocTheme.emerald)
                            }
                            ShortcutTrailingMark(systemName: copiedPrefsURL ? "checkmark" : "doc.on.doc", tint: copiedPrefsURL ? RelocTheme.emerald : RelocTheme.accent)
                        }
                    }
                } header: {
                    Text(L10n.tr("settings.section.shortcuts"))
                }

                Section {
                    Picker(selection: $viewModel.appLanguage) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.title).tag(lang)
                        }
                    } label: {
                        Label {
                            Text(L10n.tr("settings.language"))
                        } icon: {
                            SettingsIconBadge(systemName: "character.bubble.fill", color: .indigo)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker(selection: $viewModel.appearanceMode) {
                        ForEach(AppAppearanceMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    } label: {
                        Label {
                            Text(L10n.tr("settings.appearance"))
                        } icon: {
                            SettingsIconBadge(systemName: "circle.lefthalf.filled", color: .gray)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker(selection: $viewModel.mapSource) {
                        ForEach(MapSource.allCases) { src in
                            Text(src.title).tag(src)
                        }
                    } label: {
                        Label {
                            Text(L10n.tr("settings.map_source"))
                        } icon: {
                            SettingsIconBadge(systemName: "globe.americas.fill", color: RelocTheme.accent)
                        }
                    }
                    .pickerStyle(.menu)

                    if viewModel.mapSource == .appleNative {
                        Picker(selection: $viewModel.mapStyle) {
                            ForEach(MapDisplayStyle.allCases) { s in
                                Text(s.title).tag(s)
                            }
                        } label: {
                            Label {
                                Text(L10n.tr("settings.apple_map_style"))
                            } icon: {
                                SettingsIconBadge(systemName: "map.fill", color: RelocTheme.accent)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                } header: {
                    Text(L10n.tr("settings.section.appearance"))
                }
                MFiCredentialSection(viewModel: viewModel)

                Section {
                    Button {
                        RelocTheme.hapticLight()
                        if let url = viewModel.exportBackupArchive() {
                            sharedFileItem = SharedFileItem(url: url)
                        }
                    } label: {
                        HStack {
                            Label {
                                Text(L10n.tr("backup.action.export"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(systemName: "square.and.arrow.up", color: RelocTheme.accent)
                            }
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)

                    Button {
                        RelocTheme.hapticLight()
                        RelocDocumentPicker.present(kind: .jsonBackup) { url in
                            if viewModel.importDataFile(from: url) {
                                RelocTheme.hapticSuccess()
                            }
                        }
                    } label: {
                        HStack {
                            Label {
                                Text(L10n.tr("backup.action.import_any"))
                                    .foregroundStyle(.primary)
                            } icon: {
                                SettingsIconBadge(systemName: "square.and.arrow.down", color: RelocTheme.emerald)
                            }
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)
                } header: {
                    Text(L10n.tr("settings.section.backup"))
                }

                Section {
                    HStack(alignment: .center, spacing: 10) {
                        Label {
                            Text(L10n.tr("settings.about"))
                        } icon: {
                            SettingsIconBadge(systemName: "info.circle.fill", color: RelocTheme.accent)
                        }
                        Spacer(minLength: 8)
                        Text(Self.appVersionText)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                } header: {
                    Text(L10n.tr("settings.section.other"))
                }

                Section {
                    Color.clear
                        .frame(height: 12)
                        .listRowBackground(Color.clear)
                        .accessibilityHidden(true)
                }
            }
            .navigationTitle(L10n.tr("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.defaultMinListRowHeight, 52)
            .toolbarBackground(.visible, for: .navigationBar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: 8)
            }
            .sheet(item: $sharedFileItem) { item in
                ActivityShareSheet(url: item.url)
            }
            .sheet(isPresented: $showProxyRulesSheet) {
                AntiSnapbackRulesSheet()
            }
        }
    }
}

private extension ConfigurationView {
    static var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0.9"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}

private struct ShortcutTrailingMark: View {
    let systemName: String
    var tint: Color = RelocTheme.accent

    var body: some View {
        Image(systemName: systemName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
    }
}
