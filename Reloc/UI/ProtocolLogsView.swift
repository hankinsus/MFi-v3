import SwiftUI
import UIKit

struct ProtocolLogsView: View {
    @ObservedObject var viewModel: RelocViewModel
    @ObservedObject private var monitor: LiveCoreLocationMonitor
    @State private var filterText = ""
    @State private var categoryFilter: LogCategory = .all
    @State private var copiedBanner = false
    @State private var scrollTask: Task<Void, Never>?

    enum LogCategory: String, CaseIterable, Identifiable {
        case all
        case nmea
        case keepAlive
        case errors
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return L10n.tr("logs.category.all")
            case .nmea: return L10n.tr("logs.category.nmea")
            case .keepAlive: return L10n.tr("logs.category.keepalive")
            case .errors: return L10n.tr("logs.category.errors")
            }
        }
    }

    init(viewModel: RelocViewModel) {
        self.viewModel = viewModel
        self._monitor = ObservedObject(wrappedValue: viewModel.coreLocation)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private var filteredEvents: [ProtocolEvent] {
        let base: [ProtocolEvent]
        switch categoryFilter {
        case .all:
            base = viewModel.events
        case .nmea:
            base = viewModel.events.filter {
                $0.name.localizedCaseInsensitiveContains("location")
                    || $0.name.localizedCaseInsensitiveContains("nmea")
                    || $0.detail.localizedCaseInsensitiveContains("GP")
                    || $0.detail.localizedCaseInsensitiveContains("FFFA")
                    || $0.detail.localizedCaseInsensitiveContains("FFFB")
            }
        case .keepAlive:
            base = viewModel.events.filter { Self.keepAliveEventNames.contains($0.name) }
        case .errors:
            base = viewModel.events.filter(\.isError)
        }

        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(q) || $0.detail.lowercased().contains(q)
        }
    }

    private static let keepAliveEventNames: Set<String> = [
        "accessory_session_started",
        "accessory_session_stopped",
        "accessory_effect_started",
        "accessory_effect_lost",
        "keepalive_audio_started",
        "keepalive_audio_stopped",
        "keepalive_audio_failed",
        "keepalive_audio_interrupted",
        "keepalive_audio_looped",
        "nmea_ack_quiet",
        "nmea_ack_resumed",
        "background_refresh_woke",
        "location_stopped",
        "location_requested",
    ]

    private static let bottomAnchorID = "reloc-logs-bottom-anchor"

    var body: some View {
        let events = filteredEvents
        let latestEventID = events.last?.id

        NavigationStack {
            VStack(spacing: 0) {
                telemetryDashboard
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 10)

                HStack(spacing: 8) {
                    ForEach(LogCategory.allCases) { cat in
                        let selected = categoryFilter == cat
                        Button {
                            RelocTheme.hapticLight()
                            categoryFilter = cat
                        } label: {
                            Text(cat.title)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(selected ? RelocTheme.accent : Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(selected ? .white : .primary)
                        }
                    }
                    Spacer()
                    Text(viewModel.showDiagnosticsTab
                         ? L10n.format("logs.events_count", events.count)
                         : L10n.tr("logs.recording_off.title"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 28)
                .padding(.trailing, 14)
                .padding(.bottom, 8)

                Divider()

                if !viewModel.showDiagnosticsTab {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform.path.ecg.rectangle")
                            .font(.system(size: 40))
                            .foregroundStyle(Color.secondary.opacity(0.7))
                        Text(L10n.tr("logs.recording_off.title"))
                            .font(.headline)
                        Text(L10n.tr("logs.recording_off.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if events.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "waveform.path.ecg.rectangle")
                            .font(.system(size: 40))
                            .foregroundStyle(RelocTheme.accent.opacity(0.6))
                        Text(L10n.tr("logs.empty.title"))
                            .font(.headline)
                        Text(L10n.tr("logs.empty.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Use ScrollView + LazyVStack with a static bottom sentinel and debounced scrolling
                    // instead of List + synchronous withAnimation(scrollTo), avoiding an iOS 16.0 SwiftUI
                    // UICollectionView ListCoreCoordinator Collection.endIndex SIGTRAP crash under bursts.
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(events) { event in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 8) {
                                            Circle()
                                                .fill(event.isError ? RelocTheme.crimson : RelocTheme.accent)
                                                .frame(width: 6, height: 6)
                                            Text(event.name)
                                                .font(.caption.monospaced().weight(.semibold))
                                                .foregroundStyle(event.isError ? RelocTheme.crimson : RelocTheme.accent)
                                            Spacer()
                                            Text(Self.timeFormatter.string(from: event.timestamp))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(event.detail)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(event.isError ? RelocTheme.crimson : .primary)
                                            .textSelection(.enabled)
                                            .padding(8)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .environment(\.layoutDirection, .leftToRight)
                                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                    .padding(.horizontal, 14)
                                }

                                Color.clear
                                    .frame(height: 108)
                                    .id(Self.bottomAnchorID)
                            }
                            .padding(.vertical, 10)
                        }
                        .background(Color(.systemBackground))
                        .relocOnChange(of: latestEventID) { newID in
                            guard newID != nil else { return }
                            scrollTask?.cancel()
                            scrollTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 80_000_000)
                                guard !Task.isCancelled else { return }
                                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                            }
                        }
                        .onDisappear {
                            scrollTask?.cancel()
                            scrollTask = nil
                        }
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(L10n.tr("logs.title"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filterText, prompt: L10n.tr("logs.search.prompt"))
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        UIPasteboard.general.string = viewModel.exportedLogsText()
                        RelocTheme.hapticLight()
                        copiedBanner = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedBanner = false
                        }
                    } label: {
                        Image(systemName: copiedBanner ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(viewModel.events.isEmpty)

                    Button(role: .destructive) {
                        viewModel.clearLogs()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(viewModel.events.isEmpty)
                }
            }
        }
    }

    private var telemetryDashboard: some View {
        let locating = viewModel.snapshot.isRunning
        let sample = displayedTelemetrySample(locating: locating)
        return Button {
            guard !monitor.isReadingOnce else { return }
            RelocTheme.hapticLight()
            monitor.readOnce()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SettingsIconBadge(
                        systemName: locating ? "location.fill" : "location.circle.fill",
                        color: RelocTheme.accent
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(telemetryTitle(locating: locating, sample: sample))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                        if sample == nil, monitor.isReadingOnce {
                            Text(L10n.tr("logs.telemetry.reading"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.primary)
                        }
                    }
                    Spacer()
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelocTheme.accent)
                        .frame(width: 28, height: 28)
                }

                if let sample {
                    HStack(alignment: .center, spacing: 8) {
                        telemetryMetric(
                            label: L10n.tr("logs.telemetry.coords"),
                            value: String(format: "%.5f, %.5f", sample.latitude, sample.longitude)
                        )
                        telemetryMetric(
                            label: L10n.tr("logs.telemetry.acc_alt"),
                            value: sample.horizontalAccuracy >= 0
                                ? String(format: "±%.1fm · %.0fm", sample.horizontalAccuracy, sample.altitude)
                                : String(format: "— · %.0fm", sample.altitude)
                        )
                    }

                    HStack(spacing: 8) {
                        flagBadge(
                            title: L10n.tr("logs.telemetry.simulated"),
                            value: sample.isSimulatedBySoftware,
                            goodWhen: false,
                            word: simulatedWord
                        )
                        flagBadge(
                            title: L10n.tr("logs.telemetry.accessory"),
                            value: sample.isProducedByAccessory,
                            goodWhen: true,
                            word: accessoryWord
                        )
                    }
                } else if !monitor.isReadingOnce {
                    Text(L10n.tr("logs.telemetry.empty"))
                        .font(.caption)
                        .foregroundStyle(Color.primary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("logs.telemetry.refresh"))
    }

    /// The card shows the latest Core Location sample, coordinates and flags together.
    /// Mixing the spoofed target with a later non-accessory flag made the map say 100%
    /// while this card said 未生效.
    private func displayedTelemetrySample(locating: Bool) -> LiveLocationTelemetry? {
        _ = locating
        return monitor.latest
    }

    /// 「真实位置」 only when the sample is the phone's own fix. An accessory sample is 「外设位置」.
    private func telemetryTitle(locating: Bool, sample: LiveLocationTelemetry?) -> String {
        if sample?.isProducedByAccessory == true {
            return L10n.tr("logs.telemetry.accessory_place")
        }
        if let sample, sample.isProducedByAccessory != true, sample.isSimulatedBySoftware != true {
            return L10n.tr("map.status.real")
        }
        if sample == nil, !locating {
            return L10n.tr("map.status.real")
        }
        return L10n.tr("logs.telemetry.locate_title")
    }

    private func simulatedWord(_ value: Bool) -> String {
        L10n.tr(value ? "logs.flag.yes" : "logs.flag.no")
    }

    private func accessoryWord(_ value: Bool) -> String {
        L10n.tr(value ? "logs.flag.active" : "logs.flag.inactive")
    }

    private func telemetryMetric(label: String, value: String) -> some View {
        VStack(alignment: .center, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .environment(\.layoutDirection, .leftToRight)
        }
        .frame(maxWidth: .infinity)
        .padding(9)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func flagBadge(title: String, value: Bool?, goodWhen: Bool, word: (Bool) -> String) -> some View {
        let text = value.map(word) ?? L10n.tr("logs.flag.unknown")
        let tint: Color = {
            guard let v = value else { return .secondary }
            return (v == goodWhen) ? RelocTheme.emerald : RelocTheme.crimson
        }()
        return HStack(spacing: 5) {
            Image(systemName: value == goodWhen ? "checkmark.circle.fill" : (value == nil ? "questionmark.circle" : "exclamationmark.triangle.fill"))
                .font(.caption2)
            Text("\(title): \(text)")
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .foregroundStyle(tint)
    }
}
