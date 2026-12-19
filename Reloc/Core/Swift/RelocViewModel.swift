import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import MapKit
import Network
import SwiftUI
import UIKit

public enum InjectionPhase: Equatable, Sendable {
    case idle
    case connecting
    case waitingSubscription
    case injectingPendingLock
    case activeConfirmed
}

@MainActor
public final class RelocViewModel: ObservableObject {
    public static let shared = RelocViewModel()

    public let store = CredentialStore()
    public let coreLocation = LiveCoreLocationMonitor()
    private let keepAlive = BackgroundKeepAlive()
    private let geocoder = CLGeocoder()
    private var cancellables = Set<AnyCancellable>()

    @Published public var selectedTab: Int = 0
    @Published public private(set) var mfiAvailability: MFiCredentialAvailability = .empty
    @Published public private(set) var mfiImportPendingCertificate = false
    @Published public private(set) var mfiImportPendingPrivateKey = false

    @Published public var intervalSeconds: Double {
        didSet {
            store.intervalSeconds = intervalSeconds
            applySendCadence()
        }
    }
    @Published public var intervalAuto: Bool {
        didSet {
            store.intervalAuto = intervalAuto
            applySendCadence()
        }
    }
    @Published public var durationSeconds: Double {
        didSet { store.durationSeconds = durationSeconds }
    }
    @Published public var gcj02CorrectionEnabled: Bool {
        didSet {
            store.gcj02CorrectionEnabled = gcj02CorrectionEnabled
            rebuildCachedRouteMapCoordinates()
        }
    }
    @Published public var microJitterEnabled: Bool {
        didSet {
            store.microJitterEnabled = microJitterEnabled
            session?.setMicroJitterEnabled(microJitterEnabled)
        }
    }
    @Published public var backgroundLocationIndicatorEnabled: Bool {
        didSet {
            store.backgroundLocationIndicatorEnabled = backgroundLocationIndicatorEnabled
            keepAlive.setBackgroundIndicatorEnabled(backgroundLocationIndicatorEnabled)
        }
    }
    @Published public var wifiModeSetting: WifiModeSetting {
        didSet { store.wifiModeSetting = wifiModeSetting }
    }
    @Published public var locationServicesJump: LocationServicesJumpSetting {
        didSet { store.locationServicesJump = locationServicesJump }
    }
    @Published public var showDiagnosticsTab: Bool {
        didSet {
            store.showDiagnosticsTab = showDiagnosticsTab
            keepAlive.recordsDiagnostics = showDiagnosticsTab
            session?.setRecordsEvents(showDiagnosticsTab)
            if !showDiagnosticsTab {
                diagnosticsPersistTask?.cancel()
                diagnosticsPersistTask = nil
                events.removeAll()
                Self.deletePersistedDiagnostics()
            }
        }
    }
    @Published public var appearanceMode: AppAppearanceMode {
        didSet { store.appearanceMode = appearanceMode }
    }
    @Published public var appLanguage: AppLanguage {
        didSet {
            store.appLanguage = appLanguage
            Self.applyLayoutDirection(isRTL: appLanguage.isRTL)
            if !isCurrentInspectedFavorite {
                reverseGeocode(wgsLocation: inspectedLocation)
            }
        }
    }

    public static func applyLayoutDirection(isRTL: Bool) {
        let semantic: UISemanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight
        UIView.appearance().semanticContentAttribute = semantic
        UINavigationBar.appearance().semanticContentAttribute = semantic
        UITabBar.appearance().semanticContentAttribute = semantic
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.semanticContentAttribute = semantic
                window.rootViewController?.view.semanticContentAttribute = semantic
            }
        }
    }
    @Published public var mapStyle: MapDisplayStyle {
        didSet { store.mapStyle = mapStyle }
    }
    @Published public var mapSource: MapSource {
        didSet {
            store.mapSource = mapSource
            rebuildCachedRouteMapCoordinates()
        }
    }
    @Published public var refreshCountdownPreset: RefreshCountdownPreset {
        didSet { store.refreshCountdownPreset = refreshCountdownPreset }
    }

    // MARK: - Target & Selected Location (WGS-84)
    /// The location currently being sent to the iPhone (or ready to send).
    @Published public var targetLocation: TargetLocation {
        didSet {
            if !isApplyingRealPlace {
                store.lastTargetLocation = targetLocation
                store.hasUserSelectedTarget = true
            }
            pushLocationToSession()
        }
    }
    /// Candidate pin dropped on the map while a session is already active (allows browsing before tapping Update).
    @Published public var pendingLocation: TargetLocation?
    @Published public var selectedPlaceName: String = L10n.tr("map.selected_place")
    @Published public var selectedPlaceAddress: String = ""

    // MARK: - Favorites, Recents (30), Saved Routes, & Recovery
    @Published public var favorites: [FavoriteLocation] = []
    @Published public var recents: [RecentLocation] = []
    @Published public var savedRoutes: [SavedRoute] = []
    @Published public var interruptedSession: InterruptedSessionRecord?

    // MARK: - Trajectory / Route Simulation State
    @Published public var controlMode: LocationControlMode = .fixed {
        didSet {
            if controlMode != .route {
                isFreehandDrawing = false
            }
        }
    }
    @Published public var routeCreationMode: RouteCreationMode = .road {
        didSet {
            if routeCreationMode == .road {
                isFreehandDrawing = false
            } else if routeCreationMode == .freehand && !isRouteSessionActive && plannedRoutePoints.count < 2 {
                isFreehandDrawing = true
            }
        }
    }
    @Published public var isFreehandDrawing = false {
        didSet {
            if !isFreehandDrawing {
                isFreehandAppending = false
            }
        }
    }
    @Published public var isFreehandAppending = false
    @Published public var activeSavedRouteID: UUID? = nil
    @Published public var routeWaypoints: [RouteWaypoint] = [] {
        didSet { rebuildCachedRouteMapCoordinates() }
    }
    @Published public var plannedRoutePoints: [RoutePoint] = [] {
        didSet { rebuildCachedRouteMapCoordinates() }
    }
    @Published public var plannedRouteDistanceMeters: Double = 0
    @Published public var isPlanningRoute = false
    @Published public var routePlanningNotice: String?
    @Published public var importedRouteTitle: String?
    @Published public var pendingCameraFocus: CLLocationCoordinate2D?
    /// When set, the next camera focus also zooms to this neighborhood span.
    @Published public var pendingCameraNeighborhood: MapNeighborhoodSpan?
    private var freehandBasePoints: [RoutePoint] = []
    private var freehandUndoStack: [[RoutePoint]] = []
    private var isCurrentRouteImportedGPX = false
    private var importedGPXWaypoints: [RouteWaypoint] = []
    private var cachedRouteMapPolyline: [CLLocationCoordinate2D] = []
    private var cachedRouteMapWaypoints: [CLLocationCoordinate2D] = []
    public var isCurrentRouteFreehand: Bool {
        routeCreationMode == .freehand || !freehandBasePoints.isEmpty
    }
    public var canUndoFreehandRoute: Bool {
        !freehandBasePoints.isEmpty || !freehandUndoStack.isEmpty
    }
    public var canContinueFreehandRoute: Bool {
        !isRouteSessionActive && !freehandBasePoints.isEmpty
    }
    public var freehandContinuationHeadMapCoordinate: CLLocationCoordinate2D? {
        guard isFreehandDrawing, isFreehandAppending, let first = freehandBasePoints.first else {
            return nil
        }
        return toMapCoordinate(first.coordinate)
    }
    public var freehandContinuationTailMapCoordinate: CLLocationCoordinate2D? {
        guard isFreehandDrawing, isFreehandAppending, freehandBasePoints.count >= 2 else {
            return nil
        }
        if freehandBasePoints.count >= 3,
           let first = freehandBasePoints.first,
           let last = freehandBasePoints.last,
           RouteGeometry.distanceMeters(from: first, to: last) < 2.5 {
            return toMapCoordinate(freehandBasePoints[freehandBasePoints.count - 2].coordinate)
        }
        return freehandBasePoints.last.map { toMapCoordinate($0.coordinate) }
    }
    @Published public var routePreset: RouteTransportPreset {
        didSet {
            store.routePreset = routePreset
            if oldValue != routePreset {
                if !suppressRouteReplan {
                    routeSpeedMps = routePreset.defaultSpeedMps
                }
                session?.setTrajectoryPreset(routePreset)
                if !suppressRouteReplan && !isRouteSessionActive && freehandBasePoints.isEmpty && routeWaypoints.count >= 2 && !oldValue.hasSameRoadTopology(as: routePreset) {
                    replanCurrentRoute()
                }
            }
        }
    }
    @Published public var routeSpeedMps: Double {
        didSet {
            scheduleSpeedPersistence()
            session?.setTrajectorySpeed(routeSpeedMps)
        }
    }
    @Published public var routeLoopMode: RouteLoopMode {
        didSet {
            store.routeLoopMode = routeLoopMode
            session?.setTrajectoryLoopMode(routeLoopMode)
            if !suppressRouteReplan && !isRouteSessionActive {
                if !freehandBasePoints.isEmpty {
                    rebuildFreehandRouteForLoopMode()
                } else if routeWaypoints.count >= 3 && (oldValue == .loop || routeLoopMode == .loop) {
                    replanCurrentRoute()
                }
            }
        }
    }
    @Published public var routeRealisticMotionEnabled: Bool {
        didSet {
            store.routeRealisticMotionEnabled = routeRealisticMotionEnabled
            session?.setTrajectoryRealisticMotion(routeRealisticMotionEnabled)
        }
    }
    @Published public var routeStopGoalKind: RouteStopGoalKind {
        didSet { store.routeStopGoalKind = routeStopGoalKind }
    }
    @Published public var routeTargetDistanceKm: Double {
        didSet { store.routeTargetDistanceKm = routeTargetDistanceKm }
    }
    @Published public var routeTargetLaps: Int {
        didSet { store.routeTargetLaps = routeTargetLaps }
    }
    @Published public var routeBriefStopsEnabled: Bool {
        didSet {
            store.routeBriefStopsEnabled = routeBriefStopsEnabled
            session?.setTrajectoryBriefStops(routeBriefStopsEnabled)
        }
    }
    @Published public var routeStartProgress: Double = 0.0
    @Published public var trajectoryProgress: TrajectoryProgress?
    @Published public var isRouteSessionActive = false

    // MARK: - Joystick (Free-Roam) Simulation State
    @Published public var joystickSpeedMps: Double {
        didSet {
            scheduleSpeedPersistence()
            session?.setJoystickSpeed(joystickSpeedMps)
        }
    }
    @Published public var joystickCruiseLocked = false
    @Published public var isJoystickSessionActive = false
    @Published public var joystickProgress: JoystickProgress?

    // MARK: - Altitude Resolution
    @Published public var isResolvingAltitude = false

    // MARK: - Session & Diagnostics
    @Published public var snapshot = SessionSnapshot()
    @Published public var injectionPhase: InjectionPhase = .idle
    @Published public var isAccessoryLocationConfirmed = false
    @Published public var needsLocationServiceRefresh = false
    /// Non-nil while the long-jump checklist should be presented.
    /// In-app start/update past 15 km: run the one-tap refresh once MFi auth succeeds.
    private var pendingDistantRefreshAfterAuth = false
    private var pendingInAppLockGuide = false
    private var didAutoResumeInterruptedSession = false
    private var pendingDistantRefreshSkipsSettingsJump = false
    private var pendingDistantRefreshSkipsGuide = false
    private var accessoryMatchSince: Date?
    private var stableConfirmTask: Task<Void, Never>?
    private var lastTargetUpdatedAt: Date?
    private var targetBeforeLastUpdate: TargetLocation?
    private var userChosePlaceAfterRestore = false
    private var isApplyingRealPlace = false
    private var lastGeocodedRealLatitude: Double?
    private var lastGeocodedRealLongitude: Double?
    private var resumeMapFollowOnForeground = false
    /// One idle Core Location sample requested by cold launch or the compass button.
    private var pendingExplicitMapLocationSample = false
    private var pendingExplicitMapRecenter = false
    private var settingsJumpToken = 0
    private var settingsJumpArmed = false
    @Published public var isLocationRefreshGuideActive = false
    @Published public var isRestoringRealLocation = false
    @Published public var needsRestoreLocationRefresh = false
    @Published public var realLocationRestoredNotice = false
    /// True while the locate button is centering and following a non-accessory GPS fix.
    @Published public var isFollowingRealLocation = false
    /// Idle map is showing a user-picked point rather than the real-position card.
    @Published public var isViewingSelection = false
    /// Map-space coordinate of the latest real fix, drawn as the blue user dot while idle.
    @Published public var displayedUserMapCoordinate: CLLocationCoordinate2D?
    /// Last non-accessory fix for the idle status row. Never the selected virtual pin.
    @Published public var realStatusFix: TargetLocation?
    /// The Settings jump stayed inside Reloc, so the user needs the manual path.
    @Published public var locationServicesJumpNeedsManual = false
    @Published public private(set) var locationAuthorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published public private(set) var isLocationReducedAccuracy = false
    @Published public var events: [ProtocolEvent] = []
    @Published public var alertMessage: String?

    private var mfiSigner: RLMFiSigner?
    private var pendingMFiCertificate: Data?
    private var pendingMFiPrivateKey: Data?
    private var session: AccessoryLocationSession?
    private var lastKnownRealLocation: TargetLocation?
    /// Real coordinate captured when the current spoof session started. Restore uses this
    /// when a fresh non-accessory fix cannot be read. Later spoofs must not replace it.
    private var realLocationBeforeSession: TargetLocation?
    /// Every target used in the current session, including each 更新到此位置.
    private var sessionSpoofTargets: [TargetLocation] = []
    /// Coordinate restore is sending. Used only to ignore a lagged spoof sample.
    private var restoreSentCoordinate: TargetLocation?
    /// Set only after a fresh non-accessory sample confirms the accessory is no longer in effect.
    private var restoreConfirmedByPhoneFix = false
    private var lastPersistedRealLocation: TargetLocation?
    private let networkPathMonitor = NWPathMonitor()
    private var pathUsesWifi = false
    /// nil until the probe finishes. true means gs-loc failed while www.apple.com answered.
    private var gsLocShieldActive: Bool?
    private var gsLocShieldCheckedAt: Date?
    private var gsLocProbeTask: Task<Void, Never>?
    private var diagnosticsPersistTask: Task<Void, Never>?
    private var nearLockJumpTask: Task<Void, Never>?
    private let networkPathQueue = DispatchQueue(label: "com.reloc.netpath", qos: .utility)
    private var lastNetworkSatisfied: Bool?
    private var isAppInForeground = true
    private var pendingBackgroundSnapshot: SessionSnapshot?
    private var pendingBackgroundTrajectoryProgress: TrajectoryProgress?
    private var pendingBackgroundJoystickProgress: JoystickProgress?
    private var routePlanningTask: Task<Void, Never>?
    private var routePlanningGeneration: Int = 0
    private var suppressRouteReplan = false
    private var speedPersistTask: Task<Void, Never>?
    private var incomingURLTask: Task<Void, Never>?
    private var subscriptionPulseTask: Task<Void, Never>?
    private var lockWatchdogTask: Task<Void, Never>?
    private var postRefreshRecoveryTask: Task<Void, Never>?
    private var unexpectedStopRecoveryTask: Task<Void, Never>?
    private var refreshCountdownTask: Task<Void, Never>?
    private var locationStopDebounceTask: Task<Void, Never>?
    private var locationRefreshSawDisabled = false
    private var locationServicesPollTask: Task<Void, Never>?
    private var locationRefreshSawServicesOff = false
    private var locationRefreshRetryCount = 0
    /// Id of the countdown pass currently open. 0 means no pass has started for this guide.
    private var openLocationRefreshPassID = 0
    /// Pass id already scored as "ended without the location change taking effect".
    private var scoredLocationRefreshPassID = 0
    private var consecutiveLockLossCount = 0
    private var didReassertUnconfirmedScreening = false
    private var distantSnapbackCount = 0
    private var lastAccessoryVerticalAccuracy: Double?
    private var consecutiveVertAccIncreases = 0
    private var lastAccessoryReportedCoordinate: CLLocationCoordinate2D?
    /// Newest Core Location sample that iOS marked as coming from the accessory.
    /// A parallel device-GPS sample must not replace this while a session is running.
    private var lastSessionAccessoryTelemetry: LiveLocationTelemetry?
    private var lastAutoReconnectAt: TimeInterval = 0
    private let autoReconnectCooldownSeconds: TimeInterval = 90.0
    private var loggedReducedAccuracyForSession = false
    private var restoreTask: Task<Void, Never>?
    private var restoreHandoffTask: Task<Void, Never>?
    private var restoreHandoffGeneration = 0
    private var pendingRestoreSession: AccessoryLocationSession?
    private var restoreNoticeTask: Task<Void, Never>?
    private var isRestoreRefreshGuideActive = false
    private var lastRestoreAuthStatus: CLAuthorizationStatus = .notDetermined
    private var geocodeTask: Task<Void, Never>?
    private var geocodeGeneration: Int = 0
    private var elevationTask: Task<Void, Never>?
    private var elevationGeneration: Int = 0

    public var isAlwaysLocationAuthorized: Bool {
        locationAuthorizationStatus == .authorizedAlways
    }

    /// Distance in meters between the device's last known real location and the inspected/active target.
    public var distanceFromRealLocationMeters: Double? {
        let real: TargetLocation?
        if let cached = lastKnownRealLocation {
            real = cached
        } else if let latest = coreLocation.latest, latest.isProducedByAccessory == false {
            real = TargetLocation(latitude: latest.latitude, longitude: latest.longitude, altitude: latest.altitude)
        } else {
            real = nil
        }
        guard let real else { return nil }
        let target: TargetLocation
        if snapshot.isRunning {
            target = session?.currentComparisonLocation() ?? targetLocation
        } else if controlMode == .route, let startPt = RouteGeometry.samplePoint(along: plannedRoutePoints, atProgress: routeStartProgress) {
            target = TargetLocation(latitude: startPt.latitude, longitude: startPt.longitude, altitude: startPt.altitude)
        } else {
            target = inspectedLocation
        }
        return RouteGeometry.distanceMeters(
            lat1: real.latitude,
            lon1: real.longitude,
            lat2: target.latitude,
            lon2: target.longitude
        )
    }

    /// True when the inspected pre-start target is > 15 km from the device's known real location.
    public var isInspectedLocationDistant: Bool {
        (distanceFromRealLocationMeters ?? 0) > 15_000.0
    }

    /// True when the active target is > 15 km from the device's last known real location,
    /// where iOS `CLNmeaScreener` will reject accessory NMEA whenever Wi-Fi/Cell scanning runs.
    public var isDistantFromRealLocation: Bool {
        guard let real = lastKnownRealLocation else { return false }
        let expected = session?.currentComparisonLocation() ?? targetLocation
        let dist = RouteGeometry.distanceMeters(
            lat1: real.latitude,
            lon1: real.longitude,
            lat2: expected.latitude,
            lon2: expected.longitude
        )
        return dist > 15_000.0
    }

    /// Effective PiP refresh countdown seconds (honoring Auto distant escalation or user override).
    public var effectiveRefreshCountdownSeconds: Int {
        let distant = isDistantFromRealLocation || isInspectedLocationDistant
        switch refreshCountdownPreset {
        case .auto:
            return LongJumpPlanner.locationServicesCountdownSeconds(
                isDistant: distant,
                attempt: locationRefreshRetryCount
            )
        case .off:
            return 0
        case .sec3, .sec6, .sec10, .sec15:
            return refreshCountdownPreset.rawValue
        }
    }

    public var effectiveRouteTargetDistanceMeters: Double? {
        routeStopGoalKind == .distance ? max(200.0, routeTargetDistanceKm * 1000.0) : nil
    }

    public var effectiveRouteTargetLaps: Int? {
        routeStopGoalKind == .laps && routeLoopMode != .once ? max(1, routeTargetLaps) : nil
    }

    public init() {
        self.intervalSeconds = store.intervalSeconds
        self.intervalAuto = store.intervalAuto
        self.durationSeconds = store.durationSeconds
        self.gcj02CorrectionEnabled = store.gcj02CorrectionEnabled
        self.microJitterEnabled = store.microJitterEnabled
        self.backgroundLocationIndicatorEnabled = store.backgroundLocationIndicatorEnabled
        self.wifiModeSetting = store.wifiModeSetting
        self.locationServicesJump = store.locationServicesJump
        self.showDiagnosticsTab = store.showDiagnosticsTab
        self.appearanceMode = store.appearanceMode
        self.appLanguage = store.appLanguage
        self.mapStyle = store.mapStyle
        self.mapSource = store.mapSource
        self.refreshCountdownPreset = store.refreshCountdownPreset
        self.targetLocation = store.lastTargetLocation
        let initialPreset = store.routePreset
        self.routePreset = initialPreset
        self.routeSpeedMps = store.routeSpeedMps
        self.routeLoopMode = store.routeLoopMode
        self.routeRealisticMotionEnabled = store.routeRealisticMotionEnabled
        self.routeStopGoalKind = store.routeStopGoalKind
        self.routeTargetDistanceKm = store.routeTargetDistanceKm
        self.routeTargetLaps = store.routeTargetLaps
        self.routeBriefStopsEnabled = store.routeBriefStopsEnabled
        self.joystickSpeedMps = store.joystickSpeedMps
        self.favorites = store.loadFavorites()
        self.recents = store.loadRecents()
        self.savedRoutes = store.loadSavedRoutes()
        self.interruptedSession = store.loadInterruptedSession()
        self.locationAuthorizationStatus = coreLocation.authorizationStatus
        self.isLocationReducedAccuracy = coreLocation.isReducedAccuracy
        self.isAppInForeground = UIApplication.shared.applicationState != .background

        self.lastKnownRealLocation = store.loadCachedRealLocation()
        self.lastPersistedRealLocation = self.lastKnownRealLocation
        self.realStatusFix = self.lastKnownRealLocation
        self.keepAlive.setBackgroundIndicatorEnabled(self.backgroundLocationIndicatorEnabled)
        self.keepAlive.recordsDiagnostics = self.showDiagnosticsTab
        self.refreshMFiCredentials()

        LocationRefreshPresenter.shared.onGuideClosed = { [weak self] in
            self?.handleRefreshGuideClosed()
        }

        // Detect offline / Airplane Mode transitions so unconfirmed distant sessions immediately
        // boost NMEA acquisition and nudge CoreLocation without requiring manual retry.
        networkPathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            let wifi = path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pathUsesWifi = wifi
                self.refreshDomainShieldProbe(force: true)
                let wasSatisfied = self.lastNetworkSatisfied
                self.lastNetworkSatisfied = satisfied
                if wasSatisfied == false && satisfied {
                    self.retryPlaceLabelGeocodeIfNeeded()
                }
                if wasSatisfied == true && !satisfied,
                   self.snapshot.isRunning,
                   !self.isAccessoryLocationConfirmed,
                   !self.isLocationRefreshGuideActive {
                    self.appendEvent(ProtocolEvent(
                        name: "network_offline_lock_boost",
                        detail: "{\"event\":\"network_offline_lock_boost\"}"
                    ))
                    self.session?.triggerFastBurst(seconds: 15.0)
                    if self.snapshot.activeSentences.isEmpty {
                        self.keepAlive.refreshAfterLocationToggle()
                    } else {
                        self.keepAlive.nudgeLocationSubscription()
                    }
                }
            }
        }
        networkPathMonitor.start(queue: networkPathQueue)

        self.keepAlive.onDiagnostic = { [weak self] event, details in
            guard let self, self.showDiagnosticsTab else { return }
            var payload = details
            payload["event"] = event
            let detailText: String
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                detailText = str
            } else {
                detailText = "{\"event\":\"\(event)\"}"
            }
            self.appendEvent(ProtocolEvent(name: event, detail: detailText))
        }

        self.keepAlive.onLocationUpdate = { [weak self] loc in
            guard let self else { return }
            self.coreLocation.ingestExternalLocation(loc, publishToUI: self.isAppInForeground)
        }

        self.keepAlive.onAuthorizationChange = { [weak self] status, accuracy in
            guard let self else { return }
            self.coreLocation.syncAuthorization(status: status, accuracy: accuracy)
        }

        self.coreLocation.onTelemetryUpdate = { [weak self] telemetry in
            self?.evaluateCoreLocationConfirmation(telemetry)
            self?.noteRealFix(telemetry)
        }

        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.noteLocationShortcutResignActive()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.isAppInForeground = false
                self.noteLocationShortcutResignActive()
                self.pauseMapFollowForBackground()
                // A long lock suspends a cold stream. Push a fresh burst as the screen locks
                // so locationd still has accessory fixes while the process is allowed to run.
                if self.snapshot.isRunning {
                    self.session?.triggerFastBurst(seconds: 20)
                    self.keepAlive.nudgeLocationSubscription()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleAppEnteredForeground()
            }
            .store(in: &cancellables)

        self.coreLocation.$authorizationStatus
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self else { return }
                if self.locationAuthorizationStatus != status {
                    self.locationAuthorizationStatus = status
                }
                self.isLocationReducedAccuracy = self.coreLocation.isReducedAccuracy
                self.handleCoreLocationAuthChangeForRestore(status)
            }
            .store(in: &cancellables)

        self.coreLocation.$accuracyAuthorization
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.isLocationReducedAccuracy = self.coreLocation.isReducedAccuracy
            }
            .store(in: &cancellables)

        isViewingSelection = store.hasUserSelectedTarget
        if store.hasUserSelectedTarget {
            if let real = lastKnownRealLocation {
                displayedUserMapCoordinate = toMapCoordinate(
                    CLLocationCoordinate2D(latitude: real.latitude, longitude: real.longitude)
                )
                realStatusFix = real
            }
            reverseGeocode(wgsLocation: targetLocation)
            coreLocation.requestOneShot()
        } else {
            isFollowingRealLocation = true
            if let real = lastKnownRealLocation {
                isApplyingRealPlace = true
                selectWGSLocation(real, resolveAltitude: false)
                isApplyingRealPlace = false
            } else {
                selectedPlaceName = L10n.tr("map.status.real_waiting")
                selectedPlaceAddress = ""
            }
            pendingExplicitMapLocationSample = true
            pendingExplicitMapRecenter = true
            coreLocation.requestOneShot()
        }
        if showDiagnosticsTab {
            events = Self.loadPersistedDiagnostics()
        }
    }

    deinit {
        networkPathMonitor.cancel()
    }

    private var accessorySessionOpen = false
    private var lastAccessoryEffect: Bool?
    private var lastNMEAPacketCount = -1
    private var nmeaAckQuiet = false
    private var nmeaQuietTask: Task<Void, Never>?

    private func noteAccessorySessionStarted() {
        guard !accessorySessionOpen else { return }
        accessorySessionOpen = true
        lastAccessoryEffect = nil
        appendEvent(ProtocolEvent(
            name: "accessory_session_started",
            detail: "{\"event\":\"accessory_session_started\"}"
        ))
    }

    private func noteAccessorySessionStopped(reason: String) {
        guard accessorySessionOpen else { return }
        accessorySessionOpen = false
        lastAccessoryEffect = nil
        nmeaQuietTask?.cancel()
        nmeaQuietTask = nil
        appendEvent(ProtocolEvent(
            name: "accessory_session_stopped",
            detail: "{\"event\":\"accessory_session_stopped\",\"reason\":\"\(reason)\"}"
        ))
    }

    private func noteAccessoryEffect(_ telemetry: LiveLocationTelemetry) {
        guard snapshot.isRunning else { return }
        let produced = telemetry.isProducedByAccessory == true
        if lastAccessoryEffect == produced { return }
        let wasProduced = lastAccessoryEffect
        lastAccessoryEffect = produced
        if produced {
            appendEvent(ProtocolEvent(
                name: "accessory_effect_started",
                detail: String(
                    format: "{\"event\":\"accessory_effect_started\",\"lat\":%.5f,\"lon\":%.5f}",
                    telemetry.latitude,
                    telemetry.longitude
                )
            ))
        } else if wasProduced == true {
            appendEvent(ProtocolEvent(
                name: "accessory_effect_lost",
                detail: String(
                    format: "{\"event\":\"accessory_effect_lost\",\"lat\":%.5f,\"lon\":%.5f,\"accuracy_m\":%.1f}",
                    telemetry.latitude,
                    telemetry.longitude,
                    telemetry.horizontalAccuracy
                ),
                isError: true
            ))
        }
    }

    private func noteNMEAProgress(packets: Int, running: Bool, subscribed: Bool) {
        if packets != lastNMEAPacketCount {
            lastNMEAPacketCount = packets
            if nmeaAckQuiet {
                nmeaAckQuiet = false
                appendEvent(ProtocolEvent(
                    name: "nmea_ack_resumed",
                    detail: "{\"event\":\"nmea_ack_resumed\",\"packets\":\(packets)}"
                ))
            }
        }
        nmeaQuietTask?.cancel()
        guard running, subscribed, showDiagnosticsTab else { return }
        let wait = max(50.0, intervalSeconds * 20.0)
        nmeaQuietTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard self.snapshot.isRunning, !self.snapshot.activeSentences.isEmpty else { return }
            guard !self.nmeaAckQuiet else { return }
            self.nmeaAckQuiet = true
            self.appendEvent(ProtocolEvent(
                name: "nmea_ack_quiet",
                detail: "{\"event\":\"nmea_ack_quiet\",\"packets\":\(self.lastNMEAPacketCount)}",
                isError: true
            ))
        }
    }

    nonisolated private struct StoredDiagnosticEvent: Codable, Sendable {
        var timestamp: Date
        var name: String
        var detail: String
        var isError: Bool
    }

    nonisolated private static var diagnosticLogURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("reloc-diagnostics.json")
    }

    private static func loadPersistedDiagnostics() -> [ProtocolEvent] {
        guard let data = try? Data(contentsOf: diagnosticLogURL),
              let stored = try? JSONDecoder().decode([StoredDiagnosticEvent].self, from: data) else {
            return []
        }
        return stored.map {
            ProtocolEvent(timestamp: $0.timestamp, name: $0.name, detail: $0.detail, isError: $0.isError)
        }
    }

    nonisolated private static func savePersistedDiagnostics(_ events: [ProtocolEvent]) {
        let stored = events.map {
            StoredDiagnosticEvent(timestamp: $0.timestamp, name: $0.name, detail: $0.detail, isError: $0.isError)
        }
        let url = diagnosticLogURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func deletePersistedDiagnostics() {
        try? FileManager.default.removeItem(at: diagnosticLogURL)
    }

    private func appendEvent(_ event: ProtocolEvent) {
        guard showDiagnosticsTab else { return }
        events.append(event)
        if events.count > 500 {
            events.removeFirst(events.count - 500)
        }
        scheduleDiagnosticsPersist()
    }

    private func scheduleDiagnosticsPersist() {
        diagnosticsPersistTask?.cancel()
        let snapshot = events
        diagnosticsPersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, self.showDiagnosticsTab else { return }
            await Task.detached(priority: .utility) {
                Self.savePersistedDiagnostics(snapshot)
            }.value
        }
    }

    private func scheduleSpeedPersistence() {
        speedPersistTask?.cancel()
        let routeSpeed = routeSpeedMps
        let joySpeed = joystickSpeedMps
        speedPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.store.routeSpeedMps = routeSpeed
            self.store.joystickSpeedMps = joySpeed
        }
    }

    private func handleAppEnteredForeground() {
        isAppInForeground = true
        if let pending = pendingBackgroundSnapshot {
            pendingBackgroundSnapshot = nil
            snapshot = pending
            updateInjectionPhase()
        }
        if let pendingProg = pendingBackgroundTrajectoryProgress {
            pendingBackgroundTrajectoryProgress = nil
            trajectoryProgress = pendingProg
        }
        if let pendingJoy = pendingBackgroundJoystickProgress {
            pendingBackgroundJoystickProgress = nil
            joystickProgress = pendingJoy
        }
        coreLocation.flushLatestToUI()
        resumeMapFollowOnForeground = false
        if snapshot.isRunning {
            session?.wakeForImmediateReconnect()
            // Unlock and return-from-Settings both need a fresh accessory burst.
            // This does not open Location Services again.
            session?.triggerFastBurst(seconds: 12)
            keepAlive.nudgeLocationSubscription()
        }
        if isLocationRefreshGuideActive || isRestoreRefreshGuideActive {
            LocationRefreshPresenter.shared.restoreInlineGuideIfNeeded()
            reconcileLocationGuideAfterReturn()
        }
        if awaitingShortcutInstallReturn {
            awaitingShortcutInstallReturn = false
            // A resign after the shortcut opened means the user already reached Location Services
            // (or the installer). Screen mirroring bounces the app active and must not open it again.
            if !didLeaveForLocationServicesPage && !shortcutDidLeaveApp {
                attemptLocationServicesShortcut(
                    token: settingsJumpToken,
                    allowInstallFallback: false,
                    armOverlay: shortcutJumpWantsOverlay
                )
            }
        }
    }

    /// Idle GPS is only for an explicit map action. Logs and Settings must not keep a stream running.
    public func pauseIdleLocationIfNeeded(visibleTab: Int) {
        guard !snapshot.isRunning, !isRestoringRealLocation else { return }
        guard visibleTab != 0 else { return }
        coreLocation.stopMapFollow()
    }

    // MARK: - Coordinate Mapping Helpers

    /// True only when displaying Apple's native MapKit with Mainland China GCJ-02 correction enabled.
    /// Pure WGS-84 tile sources (CARTO / OSM / Esri) never apply GCJ-02 display shift.
    public var usesGCJ02MapCoordinates: Bool {
        !mapSource.isPureWGS84 && gcj02CorrectionEnabled
    }

    public func toMapCoordinate(_ wgs: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if usesGCJ02MapCoordinates {
            return CoordinateTransform.wgs84ToGCJ02(lat: wgs.latitude, lon: wgs.longitude)
        }
        return wgs
    }

    public func fromMapCoordinate(_ mapCoord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if usesGCJ02MapCoordinates {
            return CoordinateTransform.gcj02ToWGS84(lat: mapCoord.latitude, lon: mapCoord.longitude)
        }
        return mapCoord
    }

    /// Converts a search result coordinate into canonical WGS-84.
    /// Apple's `MKLocalSearch` returns GCJ-02 for Mainland China POIs regardless of custom tile overlays,
    /// while Hong Kong, Macau, Taiwan, Japan, Korea, all overseas POIs, and OSM Nominatim results are pure WGS-84.
    public func selectSearchResultCoordinate(
        _ searchCoord: CLLocationCoordinate2D,
        isoCountryCode: String? = nil,
        isPureWGS84: Bool = false,
        name: String? = nil,
        address: String? = nil
    ) {
        let wgs = resolveSearchCoordinateToWGS84(
            searchCoord,
            isoCountryCode: isoCountryCode,
            isPureWGS84: isPureWGS84
        )
        selectWGSLocation(
            TargetLocation(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: name,
            address: address,
            resolveAltitude: true
        )
    }

    private func resolveSearchCoordinateToWGS84(
        _ searchCoord: CLLocationCoordinate2D,
        isoCountryCode: String?,
        isPureWGS84: Bool
    ) -> CLLocationCoordinate2D {
        guard !isPureWGS84 && gcj02CorrectionEnabled else { return searchCoord }
        if let code = isoCountryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !code.isEmpty,
           code != "CN" {
            return searchCoord
        }
        // Let gcj02ToWGS84 validate Mainland China membership in canonical WGS-84 space so
        // border POIs near Shenzhen/HK or Zhuhai/Macau whose GCJ-02 shift crosses a polygon edge invert cleanly.
        return CoordinateTransform.gcj02ToWGS84(lat: searchCoord.latitude, lon: searchCoord.longitude)
    }

    private func rebuildCachedRouteMapCoordinates() {
        cachedRouteMapPolyline = plannedRoutePoints.map { toMapCoordinate($0.coordinate) }
        cachedRouteMapWaypoints = routeWaypoints.map { toMapCoordinate($0.coordinate) }
    }

    public var activeMapCoordinate: CLLocationCoordinate2D {
        if isRouteSessionActive, let loc = trajectoryProgress?.currentLocation {
            return toMapCoordinate(CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude))
        }
        if isJoystickSessionActive, let loc = joystickProgress?.currentLocation {
            return toMapCoordinate(CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude))
        }
        if controlMode == .route {
            if let preview = routeStartPreviewCoordinate {
                return preview
            }
            if let first = routeWaypoints.first {
                return toMapCoordinate(first.coordinate)
            }
        }
        return toMapCoordinate(CLLocationCoordinate2D(latitude: targetLocation.latitude, longitude: targetLocation.longitude))
    }

    /// Forward movement heading (0° = North, clockwise) for rotating the internal map arrow
    /// during trajectory simulation, joystick motion, or route start preview.
    public var activeHeadingDegrees: Double? {
        if isRouteSessionActive, let prog = trajectoryProgress {
            return prog.bearingDegrees
        }
        if isJoystickSessionActive, let prog = joystickProgress {
            return prog.headingDegrees
        }
        if controlMode == .route, routeStartPreviewCoordinate != nil, plannedRoutePoints.count >= 2 {
            return RouteGeometry.sampleBearing(along: plannedRoutePoints, atProgress: routeStartProgress)
        }
        return nil
    }

    /// Preview pin coordinate along the planned polyline when starting from mid-route (`routeStartProgress > 0`).
    public var routeStartPreviewCoordinate: CLLocationCoordinate2D? {
        guard controlMode == .route,
              !isRouteSessionActive,
              plannedRoutePoints.count >= 2,
              routeStartProgress > 0.005,
              let pt = RouteGeometry.samplePoint(along: plannedRoutePoints, atProgress: routeStartProgress) else {
            return nil
        }
        return toMapCoordinate(pt.coordinate)
    }

    public var routeMapPolylineCoordinates: [CLLocationCoordinate2D] {
        guard controlMode == .route || isRouteSessionActive else { return [] }
        return cachedRouteMapPolyline
    }

    public var routeMapWaypointCoordinates: [CLLocationCoordinate2D] {
        guard controlMode == .route || isRouteSessionActive else { return [] }
        return cachedRouteMapWaypoints
    }

    public var canDragRouteWaypoints: Bool {
        controlMode == .route && !isRouteSessionActive && !isFreehandDrawing && freehandBasePoints.isEmpty && !routeWaypoints.isEmpty
    }

    public var canStartRouteSession: Bool {
        mfiSigner != nil
            && !snapshot.isRunning
            && !isPlanningRoute
            && plannedRoutePoints.count >= 2
            && plannedRouteDistanceMeters >= 1.0
    }

    public var currentLiveCoordinateSummary: TargetLocation {
        if isRouteSessionActive, let loc = trajectoryProgress?.currentLocation {
            return loc
        }
        if isJoystickSessionActive, let loc = joystickProgress?.currentLocation {
            return loc
        }
        return targetLocation
    }

    // MARK: - Trajectory Route Planning & Saved Routes

    public func addRouteWaypoint(fromMapCoordinate mapCoord: CLLocationCoordinate2D, name: String? = nil) {
        guard !isRouteSessionActive else { return }
        let wgs = fromMapCoordinate(mapCoord)
        let defaultName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (defaultName?.isEmpty == false)
            ? defaultName!
            : String(format: "%.5f, %.5f", wgs.latitude, wgs.longitude)
        addRouteWaypointWGS(
            RoutePoint(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: resolvedName
        )
    }

    public func addRouteWaypoint(
        fromSearchCoordinate searchCoord: CLLocationCoordinate2D,
        isoCountryCode: String? = nil,
        isPureWGS84: Bool = false,
        name: String? = nil
    ) {
        guard !isRouteSessionActive else { return }
        let wgs = resolveSearchCoordinateToWGS84(
            searchCoord,
            isoCountryCode: isoCountryCode,
            isPureWGS84: isPureWGS84
        )
        let defaultName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (defaultName?.isEmpty == false)
            ? defaultName!
            : String(format: "%.5f, %.5f", wgs.latitude, wgs.longitude)
        addRouteWaypointWGS(
            RoutePoint(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: resolvedName
        )
    }

    /// Moves an existing road-route waypoint after dragging its pin on the map and replans the route.
    public func moveRouteWaypoint(at index: Int, toMapCoordinate mapCoord: CLLocationCoordinate2D) {
        guard !isRouteSessionActive,
              freehandBasePoints.isEmpty,
              routeWaypoints.indices.contains(index) else { return }
        let wgs = fromMapCoordinate(mapCoord)
        var updated = routeWaypoints[index]
        updated.latitude = wgs.latitude
        updated.longitude = wgs.longitude
        updated.name = String(format: "%.5f, %.5f", wgs.latitude, wgs.longitude)
        routeWaypoints[index] = updated
        routeStartProgress = 0.0
        if routeWaypoints.count >= 2 {
            replanCurrentRoute()
        } else {
            plannedRoutePoints = [updated.routePoint]
            plannedRouteDistanceMeters = 0
        }
    }

    public func addRouteWaypointWGS(_ point: RoutePoint, name: String) {
        guard !isRouteSessionActive else { return }
        if !freehandBasePoints.isEmpty {
            freehandBasePoints = []
            freehandUndoStack = []
            isCurrentRouteImportedGPX = false
            importedGPXWaypoints = []
            importedRouteTitle = nil
            routeWaypoints = []
            plannedRoutePoints = []
            plannedRouteDistanceMeters = 0
        }
        activeSavedRouteID = nil
        routeCreationMode = .road
        let wp = RouteWaypoint(
            name: name,
            latitude: point.latitude,
            longitude: point.longitude,
            altitude: point.altitude
        )
        routeWaypoints.append(wp)
        if routeWaypoints.count >= 2 {
            replanCurrentRoute()
        } else {
            plannedRoutePoints = [point]
            plannedRouteDistanceMeters = 0
            routePlanningNotice = nil
        }
    }

    private func pushFreehandUndoSnapshot(_ points: [RoutePoint]) {
        guard !points.isEmpty else { return }
        freehandUndoStack.append(points)
        if freehandUndoStack.count > 20 {
            freehandUndoStack.removeFirst(freehandUndoStack.count - 20)
        }
    }

    public func beginFreehandDrawing(append: Bool = false) {
        guard !isRouteSessionActive else { return }
        controlMode = .route
        routeCreationMode = .freehand
        isFreehandAppending = append && !freehandBasePoints.isEmpty
        isFreehandDrawing = true
    }

    public func resetFreehandStrokeForRedraw() {
        guard !isRouteSessionActive else { return }
        routePlanningTask?.cancel()
        routePlanningTask = nil
        isPlanningRoute = false
        pushFreehandUndoSnapshot(freehandBasePoints)
        freehandBasePoints = []
        isCurrentRouteImportedGPX = false
        importedGPXWaypoints = []
        importedRouteTitle = nil
        activeSavedRouteID = nil
        routeWaypoints = []
        plannedRoutePoints = []
        plannedRouteDistanceMeters = 0
        routeStartProgress = 0.0
        routePlanningNotice = nil
        isFreehandAppending = false
        isFreehandDrawing = true
    }

    public func cancelFreehandDrawing() {
        isFreehandDrawing = false
    }

    /// Commits a user-drawn map-coordinate stroke as a smooth freehand trajectory,
    /// either starting a new path or appending onto the previous stroke's tail.
    public func commitFreehandStroke(mapCoordinates: [CLLocationCoordinate2D]) {
        guard !isRouteSessionActive else { return }
        let wgsCoords = mapCoordinates.map { fromMapCoordinate($0) }
        let shouldAppend = isFreehandAppending && !freehandBasePoints.isEmpty
        let result: FreehandRouteResult?
        if shouldAppend {
            result = FreehandRouteProcessor.appendStroke(
                to: freehandBasePoints,
                rawCoordinates: wgsCoords,
                defaultAltitude: inspectedLocation.altitude,
                preferredLoopMode: routeLoopMode
            )
        } else {
            result = FreehandRouteProcessor.processStroke(
                rawCoordinates: wgsCoords,
                defaultAltitude: inspectedLocation.altitude,
                preferredLoopMode: routeLoopMode
            )
        }
        guard let result else { return }

        routePlanningTask?.cancel()
        routePlanningGeneration += 1
        let gen = routePlanningGeneration

        pushFreehandUndoSnapshot(freehandBasePoints)
        freehandBasePoints = result.basePoints
        isCurrentRouteImportedGPX = false
        importedGPXWaypoints = []
        importedRouteTitle = nil
        activeSavedRouteID = nil
        routeCreationMode = .freehand
        routePlanningNotice = nil
        routeStartProgress = 0.0

        if result.detectedClosedLoop {
            if routeLoopMode != .loop {
                suppressRouteReplan = true
                routeLoopMode = .loop
                suppressRouteReplan = false
            }
            isFreehandDrawing = false
            isFreehandAppending = false
        } else {
            // Stay in drawing mode ready to continue from the tail after 2-finger panning/zooming.
            isFreehandDrawing = true
            isFreehandAppending = true
        }

        applyFreehandPoints(result.points, closed: result.isClosedLoop)

        // Enrich freehand vertices with smooth real terrain elevation in the background.
        let snapshotBase = freehandBasePoints
        routePlanningTask = Task { @MainActor [weak self] in
            let enrichedBase = await RoadRoutePlanner.enrichElevationProfile(for: snapshotBase)
            guard !Task.isCancelled,
                  let self,
                  !self.isRouteSessionActive,
                  !self.isCurrentRouteImportedGPX,
                  self.routePlanningGeneration == gen,
                  !self.freehandBasePoints.isEmpty else {
                return
            }
            self.freehandBasePoints = enrichedBase
            let closed = self.routeLoopMode == .loop
            let rebuilt = FreehandRouteProcessor.buildPolyline(fromBase: enrichedBase, closed: closed)
            self.applyFreehandPoints(rebuilt, closed: closed)
        }
    }

    private func buildExactPolyline(from base: [RoutePoint], closed: Bool) -> [RoutePoint] {
        guard base.count >= 2 else { return base }
        if closed,
           let first = base.first,
           let last = base.last,
           RouteGeometry.distanceMeters(from: first, to: last) > 1.0 {
            return base + [first]
        }
        return base
    }

    private func rebuildFreehandRouteForLoopMode() {
        guard !freehandBasePoints.isEmpty else { return }
        let closed = routeLoopMode == .loop
        if isCurrentRouteImportedGPX {
            let rebuilt = buildExactPolyline(from: freehandBasePoints, closed: closed)
            applyFreehandPoints(rebuilt, closed: closed, customWaypoints: importedGPXWaypoints)
        } else {
            let rebuilt = FreehandRouteProcessor.buildPolyline(fromBase: freehandBasePoints, closed: closed)
            applyFreehandPoints(rebuilt, closed: closed)
        }
    }

    private func applyFreehandPoints(
        _ points: [RoutePoint],
        closed: Bool,
        customWaypoints: [RouteWaypoint]? = nil
    ) {
        plannedRoutePoints = points
        plannedRouteDistanceMeters = RouteGeometry.totalDistance(of: points)
        if let customWaypoints, !customWaypoints.isEmpty {
            routeWaypoints = customWaypoints
            return
        }
        guard let first = points.first, let last = points.last else {
            routeWaypoints = []
            return
        }
        let startWP = RouteWaypoint(
            name: L10n.tr("route.pin.start"),
            latitude: first.latitude,
            longitude: first.longitude,
            altitude: first.altitude
        )
        if closed || RouteGeometry.distanceMeters(from: first, to: last) <= 20.0 {
            routeWaypoints = [startWP]
        } else {
            let endWP = RouteWaypoint(
                name: L10n.tr("route.pin.end"),
                latitude: last.latitude,
                longitude: last.longitude,
                altitude: last.altitude
            )
            routeWaypoints = [startWP, endWP]
        }
    }

    public func undoLastRouteWaypoint() {
        guard !isRouteSessionActive else { return }
        if !freehandBasePoints.isEmpty || !freehandUndoStack.isEmpty {
            routePlanningTask?.cancel()
            routePlanningTask = nil
            isPlanningRoute = false
            activeSavedRouteID = nil
            if let prev = freehandUndoStack.popLast(), !prev.isEmpty {
                freehandBasePoints = prev
                isCurrentRouteImportedGPX = false
                importedGPXWaypoints = []
                if isFreehandDrawing {
                    isFreehandAppending = true
                }
                rebuildFreehandRouteForLoopMode()
            } else {
                clearRoute()
            }
            return
        }
        guard !routeWaypoints.isEmpty else { return }
        activeSavedRouteID = nil
        routeWaypoints.removeLast()
        if routeWaypoints.count >= 2 {
            replanCurrentRoute()
        } else {
            routePlanningTask?.cancel()
            routePlanningTask = nil
            isPlanningRoute = false
            plannedRoutePoints = routeWaypoints.map(\.routePoint)
            plannedRouteDistanceMeters = 0
            routePlanningNotice = nil
        }
    }

    public func reverseRouteWaypoints() {
        guard !isRouteSessionActive else { return }
        routeStartProgress = 0.0
        if !freehandBasePoints.isEmpty {
            freehandBasePoints.reverse()
            rebuildFreehandRouteForLoopMode()
            return
        }
        guard routeWaypoints.count >= 2 else { return }
        routeWaypoints.reverse()
        replanCurrentRoute()
    }

    public func clearRoute() {
        guard !isRouteSessionActive else { return }
        routePlanningTask?.cancel()
        routePlanningTask = nil
        isPlanningRoute = false
        freehandBasePoints = []
        freehandUndoStack = []
        isFreehandAppending = false
        isCurrentRouteImportedGPX = false
        importedGPXWaypoints = []
        importedRouteTitle = nil
        activeSavedRouteID = nil
        routeWaypoints = []
        plannedRoutePoints = []
        plannedRouteDistanceMeters = 0
        routeStartProgress = 0.0
        routePlanningNotice = nil
        if routeCreationMode == .freehand {
            isFreehandDrawing = true
        }
    }

    public func replanCurrentRoute() {
        routePlanningTask?.cancel()
        routePlanningGeneration += 1
        let gen = routePlanningGeneration
        let waypoints = routeWaypoints
        let preset = routePreset
        let loopMode = routeLoopMode
        let gcj02 = gcj02CorrectionEnabled

        guard waypoints.count >= 2 else {
            isPlanningRoute = false
            plannedRoutePoints = waypoints.map(\.routePoint)
            plannedRouteDistanceMeters = 0
            routePlanningNotice = nil
            return
        }

        isPlanningRoute = true
        routePlanningNotice = nil
        routePlanningTask = Task { @MainActor [weak self] in
            let result = await RoadRoutePlanner.planRoute(
                waypoints: waypoints,
                preset: preset,
                loopMode: loopMode,
                gcj02CorrectionEnabled: gcj02
            )
            guard !Task.isCancelled, let self, self.routePlanningGeneration == gen else { return }
            self.isPlanningRoute = false
            self.plannedRoutePoints = result.points
            self.plannedRouteDistanceMeters = result.totalDistanceMeters
            if result.usedStraightFallback && !result.usedRoadRouting {
                self.routePlanningNotice = L10n.tr("route.notice.straight_fallback")
            } else if result.usedStraightFallback {
                self.routePlanningNotice = L10n.tr("route.notice.partial_fallback")
            } else {
                self.routePlanningNotice = nil
            }
        }
    }

    public func saveCurrentRoute(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, plannedRoutePoints.count >= 2 else { return }
        let route = SavedRoute(
            name: trimmed,
            waypoints: routeWaypoints,
            points: plannedRoutePoints,
            preset: routePreset,
            speedMetersPerSecond: routeSpeedMps,
            loopMode: routeLoopMode,
            totalDistanceMeters: plannedRouteDistanceMeters,
            isFreehand: !freehandBasePoints.isEmpty,
            targetDistanceMeters: effectiveRouteTargetDistanceMeters,
            targetLaps: effectiveRouteTargetLaps
        )
        savedRoutes.insert(route, at: 0)
        activeSavedRouteID = route.id
        store.saveSavedRoutes(savedRoutes)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func renameSavedRoute(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = savedRoutes.firstIndex(where: { $0.id == id }) else { return }
        savedRoutes[idx].name = trimmed
        store.saveSavedRoutes(savedRoutes)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func deleteSavedRoute(id: UUID) {
        savedRoutes.removeAll { $0.id == id }
        if activeSavedRouteID == id {
            activeSavedRouteID = nil
        }
        store.saveSavedRoutes(savedRoutes)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func loadSavedRoute(_ route: SavedRoute) {
        guard !snapshot.isRunning else { return }
        routePlanningTask?.cancel()
        routePlanningTask = nil
        isPlanningRoute = false
        suppressRouteReplan = true
        defer { suppressRouteReplan = false }
        controlMode = .route
        isFreehandDrawing = false
        isFreehandAppending = false
        routeCreationMode = route.isFreehand ? .freehand : .road
        freehandBasePoints = route.isFreehand ? route.points : []
        isCurrentRouteImportedGPX = route.isFreehand
        importedGPXWaypoints = route.isFreehand ? route.waypoints : []
        freehandUndoStack = []
        importedRouteTitle = route.isFreehand ? route.name : nil
        activeSavedRouteID = route.id
        routeWaypoints = route.waypoints
        plannedRoutePoints = route.points
        plannedRouteDistanceMeters = route.totalDistanceMeters
        routePreset = route.preset
        routeSpeedMps = route.speedMetersPerSecond
        routeLoopMode = route.loopMode
        routeStartProgress = 0.0
        if let distGoal = route.targetDistanceMeters, distGoal >= 200.0 {
            routeStopGoalKind = .distance
            routeTargetDistanceKm = (distGoal / 100.0).rounded() / 10.0
        } else if let lapGoal = route.targetLaps, lapGoal >= 1 {
            routeStopGoalKind = .laps
            routeTargetLaps = lapGoal
        } else {
            routeStopGoalKind = .none
        }
        routePlanningNotice = nil
    }

    // MARK: - GPX Import & Export

    /// Imports a `.gpx` file (track, route, or waypoint) into Reloc without overwriting coordinates via road routing.
    @discardableResult
    public func importGPXFile(from url: URL) -> Bool {
        defer { cleanupImportedCopyIfOwned(url) }
        guard !isRouteSessionActive && !isJoystickSessionActive else {
            alertMessage = L10n.tr("gpx.error.stop_session_first")
            return false
        }
        do {
            let result = try GPXCodec.parse(fileURL: url, defaultAltitude: inspectedLocation.altitude)
            if result.isSinglePoint, let pt = result.points.first {
                selectedTab = 0
                controlMode = .fixed
                isFreehandDrawing = false
                selectWGSLocation(
                    TargetLocation(latitude: pt.latitude, longitude: pt.longitude, altitude: pt.altitude),
                    name: result.name,
                    resolveAltitude: !result.hasElevation
                )
                pendingCameraFocus = pendingMapCoordinate ?? activeMapCoordinate
                return true
            }

            alertMessage = L10n.tr("gpx.error.routes_removed")
            return false

            guard !snapshot.isRunning else {
                alertMessage = L10n.tr("gpx.error.stop_session_first")
                return false
            }

            routePlanningTask?.cancel()
            routePlanningGeneration += 1
            let gen = routePlanningGeneration

            pushFreehandUndoSnapshot(freehandBasePoints)
            selectedTab = 0
            controlMode = .route
            isFreehandDrawing = false
            isFreehandAppending = false
            activeSavedRouteID = nil
            routeCreationMode = .freehand
            isCurrentRouteImportedGPX = true
            importedGPXWaypoints = result.waypoints
            freehandBasePoints = result.points
            importedRouteTitle = result.name
            routePlanningNotice = nil
            routeStartProgress = 0.0

            let shouldLoop = result.isClosedLoop
            suppressRouteReplan = true
            routeLoopMode = shouldLoop ? .loop : (routeLoopMode == .loop ? .once : routeLoopMode)
            suppressRouteReplan = false

            let activeClosed = routeLoopMode == .loop
            let finalPoints = buildExactPolyline(from: result.points, closed: activeClosed)
            applyFreehandPoints(finalPoints, closed: activeClosed, customWaypoints: result.waypoints)
            if let first = finalPoints.first {
                pendingCameraFocus = toMapCoordinate(first.coordinate)
            }

            if !result.hasElevation {
                let snapshotBase = freehandBasePoints
                let snapshotWaypoints = result.waypoints
                routePlanningTask = Task { @MainActor [weak self] in
                    let enrichedBase = await RoadRoutePlanner.enrichElevationProfile(for: snapshotBase)
                    guard !Task.isCancelled,
                          let self,
                          !self.isRouteSessionActive,
                          !self.snapshot.isRunning,
                          self.routePlanningGeneration == gen,
                          !self.freehandBasePoints.isEmpty else {
                        return
                    }
                    self.freehandBasePoints = enrichedBase
                    let closed = self.routeLoopMode == .loop
                    let rebuilt = self.buildExactPolyline(from: enrichedBase, closed: closed)
                    self.applyFreehandPoints(rebuilt, closed: closed, customWaypoints: snapshotWaypoints)
                }
            }
            return true
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
    }

    /// Exports the currently planned route (road, freehand, or imported GPX) to a temporary `.gpx` file URL.
    public func exportCurrentRouteToGPX(suggestedName: String) -> URL? {
        guard plannedRoutePoints.count >= 2 else { return nil }
        let data = GPXCodec.exportRoute(
            name: suggestedName,
            points: plannedRoutePoints,
            waypoints: routeWaypoints,
            speedMetersPerSecond: routeSpeedMps
        )
        do {
            return try GPXCodec.writeTemporaryFile(name: suggestedName, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Exports a saved route to a temporary `.gpx` file URL.
    public func exportSavedRouteToGPX(_ route: SavedRoute) -> URL? {
        guard route.points.count >= 2 else { return nil }
        let data = GPXCodec.exportRoute(
            name: route.name,
            points: route.points,
            waypoints: route.waypoints,
            speedMetersPerSecond: route.speedMetersPerSecond,
            startDate: route.createdAt
        )
        do {
            return try GPXCodec.writeTemporaryFile(name: route.name, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Exports the currently inspected fixed pin as a GPX 1.1 waypoint file.
    public func exportCurrentPinToGPX() -> URL? {
        let loc = inspectedLocation
        let name = selectedPlaceName.isEmpty ? "Reloc_Pin" : selectedPlaceName
        let data = GPXCodec.exportWaypoint(name: name, location: loc)
        do {
            return try GPXCodec.writeTemporaryFile(name: name, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Exports a specific favorite place as a GPX 1.1 waypoint file.
    public func exportFavoriteToGPX(_ favorite: FavoriteLocation) -> URL? {
        let loc = TargetLocation(latitude: favorite.latitude, longitude: favorite.longitude, altitude: favorite.altitude)
        let data = GPXCodec.exportWaypoint(name: favorite.name, location: loc)
        do {
            return try GPXCodec.writeTemporaryFile(name: favorite.name, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: - Favorites & Routes Backup (JSON Import / Export)

    /// Exports all saved places and saved routes as a versioned Reloc JSON backup file.
    public func exportBackupArchive() -> URL? {
        guard !favorites.isEmpty || !savedRoutes.isEmpty else {
            alertMessage = L10n.tr("backup.error.nothing_to_export")
            return nil
        }
        do {
            let data = try RelocBackupCodec.encode(favorites: favorites, savedRoutes: savedRoutes)
            return try RelocBackupCodec.writeTemporaryBackupFile(data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Imports a Reloc JSON backup archive, merging favorites and routes non-destructively without duplicates.
    @discardableResult
    public func importBackupArchive(from url: URL) -> RelocBackupImportSummary? {
        defer { cleanupImportedCopyIfOwned(url) }
        do {
            let archive = try RelocBackupCodec.decode(fileURL: url)
            var addedFavorites = 0
            var updatedFavorites = 0
            var mergedFavorites = favorites

            for incoming in archive.favorites {
                if let idx = mergedFavorites.firstIndex(where: { existing in
                    existing.id == incoming.id || (
                        existing.name == incoming.name
                        && RouteGeometry.distanceMeters(
                            lat1: existing.latitude, lon1: existing.longitude,
                            lat2: incoming.latitude, lon2: incoming.longitude
                        ) < 10.0
                    )
                }) {
                    if mergedFavorites[idx] != incoming {
                        mergedFavorites[idx] = incoming
                        updatedFavorites += 1
                    }
                } else {
                    mergedFavorites.append(incoming)
                    addedFavorites += 1
                }
            }

            var addedRoutes = 0
            var updatedRoutes = 0
            var mergedRoutes = savedRoutes

            for incoming in archive.savedRoutes {
                if let idx = mergedRoutes.firstIndex(where: { existing in
                    if existing.id == incoming.id { return true }
                    guard existing.name == incoming.name,
                          let eFirst = existing.points.first, let eLast = existing.points.last,
                          let iFirst = incoming.points.first, let iLast = incoming.points.last else {
                        return false
                    }
                    return abs(existing.totalDistanceMeters - incoming.totalDistanceMeters) < 5.0
                        && RouteGeometry.distanceMeters(from: eFirst, to: iFirst) < 10.0
                        && RouteGeometry.distanceMeters(from: eLast, to: iLast) < 10.0
                }) {
                    if mergedRoutes[idx] != incoming {
                        mergedRoutes[idx] = incoming
                        updatedRoutes += 1
                    }
                } else {
                    mergedRoutes.append(incoming)
                    addedRoutes += 1
                }
            }

            favorites = mergedFavorites
            savedRoutes = mergedRoutes
            store.saveFavorites(favorites)
            store.saveSavedRoutes(savedRoutes)
            RelocAppShortcuts.updateAppShortcutParameters()

            let summary = RelocBackupImportSummary(
                addedFavorites: addedFavorites,
                updatedFavorites: updatedFavorites,
                addedRoutes: addedRoutes,
                updatedRoutes: updatedRoutes
            )
            if updatedFavorites > 0 {
                alertMessage = L10n.format("backup.import.success_with_updates", addedFavorites, updatedFavorites)
            } else {
                alertMessage = L10n.format("backup.import.success", addedFavorites)
            }
            return summary
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Auto-dispatches an imported file URL to JSON backup restore or GPX import based on extension and content sniffing.
    @discardableResult
    public func importDataFile(from url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            return importBackupArchive(from: url) != nil
        }
        if ext == "gpx" {
            return importGPXFile(from: url)
        }
        if looksLikeJSONFile(url) {
            return importBackupArchive(from: url) != nil
        }
        return importGPXFile(from: url)
    }

    /// Imports any pending files that iOS copied into `Documents/Inbox` (e.g. via Share Sheet / "Open in Reloc")
    /// including cold launches before SwiftUI attaches `.onOpenURL`.
    public func processPendingInboxFiles() {
        let fm = FileManager.default
        guard let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let inboxDir = docsDir.appendingPathComponent("Inbox", isDirectory: true)
        guard let items = try? fm.contentsOfDirectory(
            at: inboxDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), !items.isEmpty else {
            return
        }
        let files = items
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
        for fileURL in files {
            importIncomingFile(from: fileURL)
        }
    }

    private func importIncomingFile(from url: URL) {
        if isOwnedInboxOrStagingFile(url) && !FileManager.default.fileExists(atPath: url.path) {
            return
        }
        if importDataFile(from: url) {
            RelocTheme.hapticSuccess()
        }
    }

    private func isOwnedInboxOrStagingFile(_ url: URL) -> Bool {
        let stdPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default
        let stagingPrefix = fm.temporaryDirectory
            .appendingPathComponent("RelocImport", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        if stdPath.hasPrefix(stagingPrefix + "/") {
            return true
        }
        if let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let inboxPrefix = docsDir
                .appendingPathComponent("Inbox", isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            if stdPath.hasPrefix(inboxPrefix + "/") {
                return true
            }
        }
        return false
    }

    private func cleanupImportedCopyIfOwned(_ url: URL) {
        guard isOwnedInboxOrStagingFile(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func looksLikeJSONFile(_ url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 64)) ?? Data()
        var idx = prefix.startIndex
        // Skip optional UTF-8 BOM (EF BB BF)
        if prefix.count >= 3,
           prefix[idx] == 0xEF,
           prefix[prefix.index(idx, offsetBy: 1)] == 0xBB,
           prefix[prefix.index(idx, offsetBy: 2)] == 0xBF {
            idx = prefix.index(idx, offsetBy: 3)
        }
        while idx < prefix.endIndex {
            let b = prefix[idx]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                idx = prefix.index(after: idx)
                continue
            }
            return b == UInt8(ascii: "{") || b == UInt8(ascii: "[")
        }
        return false
    }

    public func toggleTrajectoryPause() {
        guard isRouteSessionActive, let current = trajectoryProgress else { return }
        let nextPaused = !current.isPaused
        session?.setTrajectoryPaused(nextPaused)
        var updated = current
        updated.isPaused = nextPaused
        if nextPaused {
            updated.currentSpeedMps = 0
        }
        trajectoryProgress = updated
    }

    public var pendingMapCoordinate: CLLocationCoordinate2D? {
        guard let pending = pendingLocation else { return nil }
        return toMapCoordinate(CLLocationCoordinate2D(latitude: pending.latitude, longitude: pending.longitude))
    }

    /// Coordinate currently highlighted in the bottom card (pending selection if browsing, else active target).
    public var inspectedLocation: TargetLocation {
        pendingLocation ?? targetLocation
    }

    public var isCurrentInspectedFavorite: Bool {
        let loc = inspectedLocation
        return favorites.contains {
            abs($0.latitude - loc.latitude) < 1e-4 && abs($0.longitude - loc.longitude) < 1e-4
        }
    }

    public func selectLocationFromMap(_ mapCoord: CLLocationCoordinate2D, name: String? = nil, address: String? = nil) {
        let wgs = fromMapCoordinate(mapCoord)
        selectWGSLocation(
            TargetLocation(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: name,
            address: address,
            resolveAltitude: true
        )
    }

    public func selectWGSLocation(
        _ wgsLoc: TargetLocation,
        name: String? = nil,
        address: String? = nil,
        resolveAltitude: Bool = false
    ) {
        if !snapshot.isRunning && !isApplyingRealPlace {
            isFollowingRealLocation = false
            isViewingSelection = true
            userChosePlaceAfterRestore = true
            coreLocation.stopMapFollow()
        }
        if snapshot.isRunning {
            // Keep active reported location unchanged until user taps "更新到此位置".
            pendingLocation = wgsLoc
        } else {
            pendingLocation = nil
            targetLocation = wgsLoc
        }

        applyPlaceLabels(name: name, address: address, location: wgsLoc)
        if placeLabelsNeedGeocode(for: wgsLoc) {
            reverseGeocode(wgsLocation: wgsLoc)
        }

        if resolveAltitude {
            resolveElevation(for: wgsLoc)
        } else {
            cancelElevationResolution()
        }
    }

    public func clearPendingSelection() {
        pendingLocation = nil
        cancelElevationResolution()
        reverseGeocode(wgsLocation: targetLocation)
    }

    public func requestStartFixed() {
        guard store.hasUserSelectedTarget else {
            beginFollowingRealLocation()
            return
        }
        guard canStartSession else { return }
        isFollowingRealLocation = false
        isViewingSelection = true
        userChosePlaceAfterRestore = true
        coreLocation.stopMapFollow()
        let cached = store.lastTargetLocation
        if abs(targetLocation.latitude - cached.latitude) > 1e-7
            || abs(targetLocation.longitude - cached.longitude) > 1e-7 {
            targetLocation = cached
        }
        pendingInAppLockGuide = true
        pendingDistantRefreshSkipsSettingsJump = false
        pendingDistantRefreshSkipsGuide = false
        pendingDistantRefreshAfterAuth = LongJumpPlanner.inAppStartShouldRefreshAfterAuth(
            distanceFromRealMeters: distanceFromRealLocationMeters
        )
        start(mode: .send)
        if !snapshot.isRunning {
            pendingDistantRefreshAfterAuth = false
            pendingInAppLockGuide = false
        }
    }

    public func requestStartRoute() {
        guard canStartSession, plannedRoutePoints.count >= 2 else { return }
        pendingDistantRefreshAfterAuth = LongJumpPlanner.inAppStartShouldRefreshAfterAuth(
            distanceFromRealMeters: distanceFromRealLocationMeters
        )
        startRouteSession()
        if !snapshot.isRunning {
            pendingDistantRefreshAfterAuth = false
        }
    }

    public func requestStartJoystick() {
        guard canStartSession else { return }
        pendingDistantRefreshAfterAuth = LongJumpPlanner.inAppStartShouldRefreshAfterAuth(
            distanceFromRealMeters: distanceFromRealLocationMeters
        )
        startJoystickSession()
        if !snapshot.isRunning {
            pendingDistantRefreshAfterAuth = false
        }
    }

    /// Moves the live target. Unlike 开始定位, this does not open Location Services.
    public func requestApplyPendingUpdate() {
        guard pendingLocation != nil else { return }
        applyPendingLocationUpdate()
        pendingDistantRefreshAfterAuth = false
        pendingInAppLockGuide = false
        pendingDistantRefreshSkipsSettingsJump = true
        pendingDistantRefreshSkipsGuide = true
    }

    public func applyPendingLocationUpdate() {
        guard let pending = pendingLocation else { return }
        let origin = session?.currentComparisonLocation() ?? targetLocation
        let strategy = LongJumpPlanner.strategy(
            fromLatitude: origin.latitude,
            fromLongitude: origin.longitude,
            toLatitude: pending.latitude,
            toLongitude: pending.longitude
        )
        let distance = LongJumpPlanner.distanceMeters(
            fromLatitude: origin.latitude,
            fromLongitude: origin.longitude,
            toLatitude: pending.latitude,
            toLongitude: pending.longitude
        )
        let implied = LongJumpPlanner.impliedSpeedMps(
            distanceMeters: distance,
            intervalSeconds: max(0.2, intervalSeconds)
        )
        appendEvent(ProtocolEvent(
            name: "long_jump_plan",
            detail: String(
                format: "{\"event\":\"long_jump_plan\",\"strategy\":\"%@\",\"distance_m\":%.0f,\"implied_mps\":%.0f}",
                strategy.rawValue,
                distance.isFinite ? distance : -1,
                implied.isFinite ? implied : -1
            )
        ))
        let reestablish = strategy == .reestablishSession && snapshot.isRunning
        if snapshot.isRunning {
            sessionSpoofTargets.append(pending)
            if sessionSpoofTargets.count > 32 {
                sessionSpoofTargets.removeFirst(sessionSpoofTargets.count - 32)
            }
        }
        targetBeforeLastUpdate = origin
        lastTargetUpdatedAt = Date()
        targetLocation = pending
        pendingLocation = nil
        isAccessoryLocationConfirmed = false
        accessoryMatchSince = nil
        stableConfirmTask?.cancel()
        stableConfirmTask = nil
        lastSessionAccessoryTelemetry = nil
        session?.markCoreLocationConfirmed(false)
        consecutiveLockLossCount = 0
        didReassertUnconfirmedScreening = false
        distantSnapbackCount = 0
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        lastAutoReconnectAt = 0
        if reestablish {
            session?.armLongJumpAcquisition()
        }
        session?.notifyLocationUpdated(burstSeconds: reestablish ? 20 : 10, reestablishLink: reestablish)
        applySendCadence()
        recordRecent(name: selectedPlaceName, subtitle: selectedPlaceAddress, location: targetLocation)
        persistRecoveryRecord()
        store.lastTargetLocation = targetLocation
        pendingCameraFocus = activeMapCoordinate
        if snapshot.isRunning {
            updateInjectionPhase()
            scheduleLockWatchdog()
        }
    }

    // MARK: - Automatic Terrain Elevation Lookup

    private func cancelElevationResolution() {
        elevationTask?.cancel()
        elevationTask = nil
        elevationGeneration += 1
        isResolvingAltitude = false
    }

    private func resolveElevation(for wgsLocation: TargetLocation) {
        elevationTask?.cancel()
        elevationGeneration += 1
        let gen = elevationGeneration
        let lat = wgsLocation.latitude
        let lon = wgsLocation.longitude
        isResolvingAltitude = true

        elevationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.elevationGeneration == gen {
                    self.isResolvingAltitude = false
                }
            }

            var resolved = await self.fetchElevationWithOpenMeteo(latitude: lat, longitude: lon)
            if resolved == nil && !Task.isCancelled {
                resolved = await self.fetchElevationWithOpenTopoData(latitude: lat, longitude: lon)
            }
            guard !Task.isCancelled, self.elevationGeneration == gen, let altitude = resolved else { return }
            let rounded = (min(50_000.0, max(-500.0, altitude)) * 10.0).rounded() / 10.0
            self.applyResolvedAltitude(rounded, forLatitude: lat, longitude: lon)
        }
    }

    private func applyResolvedAltitude(_ altitude: Double, forLatitude lat: Double, longitude lon: Double) {
        if var pending = pendingLocation,
           abs(pending.latitude - lat) < 1e-6,
           abs(pending.longitude - lon) < 1e-6 {
            pending.altitude = altitude
            pendingLocation = pending
            return
        }
        if abs(targetLocation.latitude - lat) < 1e-6,
           abs(targetLocation.longitude - lon) < 1e-6 {
            var updated = targetLocation
            updated.altitude = altitude
            targetLocation = updated
            if isJoystickSessionActive {
                session?.updateJoystickAltitude(altitude)
            }
            if snapshot.isRunning {
                persistRecoveryRecord()
            }
        }
    }

    private func fetchElevationWithOpenMeteo(latitude: Double, longitude: Double) async -> Double? {
        let latStr = String(format: "%.6f", latitude)
        let lonStr = String(format: "%.6f", longitude)
        guard let url = URL(string: "https://api.open-meteo.com/v1/elevation?latitude=\(latStr)&longitude=\(lonStr)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        req.setValue("Reloc/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = json["elevation"] as? [NSNumber],
                  let first = values.first else {
                return nil
            }
            let alt = first.doubleValue
            return alt.isFinite ? alt : nil
        } catch {
            return nil
        }
    }

    private func fetchElevationWithOpenTopoData(latitude: Double, longitude: Double) async -> Double? {
        let latStr = String(format: "%.6f", latitude)
        let lonStr = String(format: "%.6f", longitude)
        guard let url = URL(string: "https://api.opentopodata.org/v1/aster30m?locations=\(latStr),\(lonStr)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        req.setValue("Reloc/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]],
                  let first = results.first,
                  let elev = first["elevation"] as? NSNumber else {
                return nil
            }
            let alt = elev.doubleValue
            return alt.isFinite ? alt : nil
        } catch {
            return nil
        }
    }

    private func reverseGeocode(wgsLocation: TargetLocation) {
        geocoder.cancelGeocode()
        geocodeTask?.cancel()
        geocodeGeneration += 1
        let gen = geocodeGeneration
        let coordText = String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)

        geocodeTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Try system CLGeocoder first (strict 2.0s non-blocking timeout so China GeoServices never hangs on overseas coords).
            if let resolved = await self.reverseGeocodeWithCLGeocoder(wgsLocation: wgsLocation, timeoutSeconds: 2.0, generation: gen) {
                guard !Task.isCancelled, self.geocodeGeneration == gen else { return }
                self.applyResolvedPlaceLabels(resolved, location: wgsLocation)
                return
            }
            guard !Task.isCancelled, self.geocodeGeneration == gen else { return }

            // 2. Fallback to free keyless OpenStreetMap Nominatim (pure WGS-84, street-level detail).
            if let resolved = await self.reverseGeocodeWithNominatim(wgsLocation: wgsLocation) {
                guard !Task.isCancelled, self.geocodeGeneration == gen else { return }
                self.applyResolvedPlaceLabels(resolved, location: wgsLocation)
                return
            }
            guard !Task.isCancelled, self.geocodeGeneration == gen else { return }

            // 3. Fallback to free keyless BigDataCloud reverse geocoder (CDN-backed, works reliably in China & globally).
            if let resolved = await self.reverseGeocodeWithBigDataCloud(wgsLocation: wgsLocation) {
                guard !Task.isCancelled, self.geocodeGeneration == gen else { return }
                self.applyResolvedPlaceLabels(resolved, location: wgsLocation)
                return
            }
            guard !Task.isCancelled, self.geocodeGeneration == gen else { return }

            // 4. Keep a shared place name. Never put the same coordinate string on both lines.
            if self.isCoordinateLabel(self.selectedPlaceName, location: wgsLocation)
                || self.selectedPlaceName == L10n.tr("map.geocoding") {
                self.selectedPlaceName = coordText
            }
            if self.selectedPlaceAddress.isEmpty
                || self.selectedPlaceAddress == self.selectedPlaceName
                || self.isCoordinateLabel(self.selectedPlaceAddress, location: wgsLocation)
                || self.selectedPlaceAddress == L10n.tr("map.geocoding") {
                self.selectedPlaceAddress = L10n.tr("map.wgs84_coord")
            }
        }
    }

    private func applyPlaceLabels(name: String?, address: String?, location: TargetLocation) {
        let coordText = String(format: "%.5f, %.5f", location.latitude, location.longitude)
        let cleanName = usablePlaceLabel(name, location: location)
        let cleanAddress = usablePlaceLabel(address, location: location)
        if let cleanName {
            selectedPlaceName = cleanName
        } else {
            selectedPlaceName = coordText
        }
        if let cleanAddress, cleanAddress != selectedPlaceName {
            selectedPlaceAddress = cleanAddress
        } else {
            selectedPlaceAddress = L10n.tr("map.geocoding")
        }
    }

    private func applyResolvedPlaceLabels(_ resolved: (title: String, address: String), location: TargetLocation) {
        if isCoordinateLabel(selectedPlaceName, location: location)
            || selectedPlaceName == L10n.tr("map.geocoding")
            || selectedPlaceName.isEmpty {
            if !isCoordinateLabel(resolved.title, location: location) {
                selectedPlaceName = resolved.title
            }
        }
        if !resolved.address.isEmpty,
           !isCoordinateLabel(resolved.address, location: location),
           resolved.address != selectedPlaceName {
            selectedPlaceAddress = resolved.address
        } else if selectedPlaceAddress.isEmpty
                    || selectedPlaceAddress == selectedPlaceName
                    || isCoordinateLabel(selectedPlaceAddress, location: location)
                    || selectedPlaceAddress == L10n.tr("map.geocoding") {
            selectedPlaceAddress = L10n.tr("map.wgs84_coord")
        }
    }

    private func usablePlaceLabel(_ raw: String?, location: TargetLocation) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCoordinateLabel(trimmed, location: location) else { return nil }
        return trimmed
    }

    private func isCoordinateLabel(_ text: String, location: TargetLocation) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let five = String(format: "%.5f, %.5f", location.latitude, location.longitude)
        let four = String(format: "%.4f, %.4f", location.latitude, location.longitude)
        if trimmed == five || trimmed == four { return true }
        let parts = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return false }
        return abs(lat - location.latitude) < 0.0002 && abs(lon - location.longitude) < 0.0002
    }

    private func placeLabelsNeedGeocode(for location: TargetLocation) -> Bool {
        isCoordinateLabel(selectedPlaceName, location: location)
            || selectedPlaceAddress.isEmpty
            || selectedPlaceAddress == selectedPlaceName
            || isCoordinateLabel(selectedPlaceAddress, location: location)
            || selectedPlaceAddress == L10n.tr("map.geocoding")
            || selectedPlaceAddress == L10n.tr("map.wgs84_coord")
    }

    private func retryPlaceLabelGeocodeIfNeeded() {
        let location = inspectedLocation
        guard placeLabelsNeedGeocode(for: location) else { return }
        reverseGeocode(wgsLocation: location)
    }

    private func reverseGeocodeWithCLGeocoder(
        wgsLocation: TargetLocation,
        timeoutSeconds: TimeInterval,
        generation: Int
    ) async -> (title: String, address: String)? {
            // Apple's China geocoder reads the coordinate in GCJ-02. Nominatim and BigDataCloud stay WGS-84.
            let lookup = CoordinateTransform.shouldApplyGCJ02(lat: wgsLocation.latitude, lon: wgsLocation.longitude)
                ? CoordinateTransform.wgs84ToGCJ02(lat: wgsLocation.latitude, lon: wgsLocation.longitude)
                : CLLocationCoordinate2D(latitude: wgsLocation.latitude, longitude: wgsLocation.longitude)
            let clLoc = CLLocation(latitude: lookup.latitude, longitude: lookup.longitude)
        let geocoder = self.geocoder
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            func finish(_ value: (String, String)?) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume {
                    continuation.resume(returning: value)
                }
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                lock.lock()
                let stillPending = !resumed
                lock.unlock()
                if stillPending {
                    if self?.geocodeGeneration == generation {
                        geocoder.cancelGeocode()
                    }
                    finish(nil)
                }
            }

            let preferredLocale: Locale? = L10n.currentLanguage == .system ? nil : L10n.currentLanguage.locale
            geocoder.reverseGeocodeLocation(clLoc, preferredLocale: preferredLocale) { placemarks, _ in
                guard let pm = placemarks?.first else {
                    finish(nil)
                    return
                }
                let title = pm.name ?? pm.locality ?? pm.administrativeArea
                    ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
                let parts = [pm.country, pm.administrativeArea, pm.locality, pm.subLocality, pm.thoroughfare, pm.subThoroughfare]
                    .compactMap { $0 }
                    .reduce(into: [String]()) { acc, item in
                        if !acc.contains(item) { acc.append(item) }
                    }
                let addr = parts.isEmpty
                    ? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
                    : parts.joined(separator: " ")
                finish((title, addr))
            }
        }
    }

    private static func cleanGeocodeComponent(_ raw: String?) -> String? {
        guard let raw else { return nil }
        // OSM Nominatim occasionally returns semicolon-delimited multi-script variants (e.g. "美国;美國").
        let primary = raw
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        return primary
    }

    private func reverseGeocodeWithNominatim(
        wgsLocation: TargetLocation
    ) async -> (title: String, address: String)? {
        let latStr = String(format: "%.6f", wgsLocation.latitude)
        let lonStr = String(format: "%.6f", wgsLocation.longitude)
        let acceptLang = L10n.nominatimAcceptLanguage
        guard let url = URL(string: "https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=\(latStr)&lon=\(lonStr)&zoom=18&addressdetails=1&accept-language=\(acceptLang)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        req.setValue("Reloc/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let addrDict = json["address"] as? [String: Any] ?? [:]
            let name = Self.cleanGeocodeComponent(json["name"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["road"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["neighbourhood"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["suburb"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["city"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["town"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["county"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["state"] as? String)

            let rawDisplay = (json["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = rawDisplay.map { text in
                text.split(separator: ",")
                    .compactMap { Self.cleanGeocodeComponent(String($0)) }
                    .joined(separator: ", ")
            }
            let parts = [
                addrDict["country"] as? String,
                addrDict["state"] as? String,
                (addrDict["city"] as? String) ?? (addrDict["town"] as? String) ?? (addrDict["county"] as? String),
                (addrDict["suburb"] as? String) ?? (addrDict["neighbourhood"] as? String),
                addrDict["road"] as? String,
                addrDict["house_number"] as? String,
            ].compactMap { Self.cleanGeocodeComponent($0) }.reduce(into: [String]()) { acc, item in
                if !acc.contains(item) { acc.append(item) }
            }

            let resolvedTitle = name ?? displayName ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
            let resolvedAddress = !parts.isEmpty
                ? parts.joined(separator: " ")
                : (displayName ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude))
            return (resolvedTitle, resolvedAddress)
        } catch {
            return nil
        }
    }

    private func reverseGeocodeWithBigDataCloud(
        wgsLocation: TargetLocation
    ) async -> (title: String, address: String)? {
        let latStr = String(format: "%.6f", wgsLocation.latitude)
        let lonStr = String(format: "%.6f", wgsLocation.longitude)
        let lang = L10n.bigDataCloudLanguage
        guard let url = URL(string: "https://api.bigdatacloud.net/data/reverse-geocode-client?latitude=\(latStr)&longitude=\(lonStr)&localityLanguage=\(lang)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let country = json["countryName"] as? String
            let subdivision = json["principalSubdivision"] as? String
            let city = json["city"] as? String
            let locality = json["locality"] as? String

            let parts = [country, subdivision, city, locality]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .reduce(into: [String]()) { acc, item in
                    if !item.isEmpty && !acc.contains(item) { acc.append(item) }
                }
            guard !parts.isEmpty else { return nil }
            let title = locality.flatMap { $0.isEmpty ? nil : $0 }
                ?? city.flatMap { $0.isEmpty ? nil : $0 }
                ?? subdivision.flatMap { $0.isEmpty ? nil : $0 }
                ?? parts.last!
            return (title, parts.joined(separator: " "))
        } catch {
            return nil
        }
    }

    // MARK: - Live Coordinate Sync

    private func pushLocationToSession() {
        session?.locationBox.set(targetLocation)
    }

    /// Auto mode bursts while the accessory is unconfirmed, faster when the phone's own GPS is strong,
    /// then settles to 2.5 s after the lock. Manual mode keeps the stepper value.
    private func applySendCadence() {
        guard let session else { return }
        if intervalAuto {
            let latest = coreLocation.latest
            let accuracy = latest?.isProducedByAccessory == true ? nil : latest?.horizontalAccuracy
            let burst: TimeInterval
            if let accuracy, accuracy >= 0, accuracy < 15 {
                burst = 0.25
            } else if let accuracy, accuracy >= 0, accuracy <= 65 {
                burst = 0.35
            } else {
                burst = 0.5
            }
            session.setSendCadence(intervalSeconds: 2.5, burstSeconds: burst, auto: true)
        } else {
            session.setSendCadence(intervalSeconds: intervalSeconds, burstSeconds: 0.25, auto: false)
        }
    }

    // MARK: - Interrupted Session Recovery

    public func resumeInterruptedSession() {
        guard let record = interruptedSession, !snapshot.isRunning else { return }
        targetLocation = TargetLocation(latitude: record.latitude, longitude: record.longitude, altitude: record.altitude)
        selectedPlaceName = record.placeName
        pendingLocation = nil
        pendingInAppLockGuide = true
        pendingDistantRefreshSkipsSettingsJump = false
        pendingDistantRefreshSkipsGuide = false
        start(mode: .send)
    }

    /// A killed process cannot keep the accessory session. On the next launch, start it again
    /// and open Location Services the same way a manual 恢复 does.
    public func resumeInterruptedSessionIfNeeded() {
        guard interruptedSession != nil, !snapshot.isRunning, !didAutoResumeInterruptedSession else { return }
        didAutoResumeInterruptedSession = true
        resumeInterruptedSession()
    }

    public func dismissInterruptedSession() {
        interruptedSession = nil
        store.saveInterruptedSession(nil)
        syncBackgroundRefreshSchedule()
    }

    public static let backgroundRefreshTaskIdentifier = "dev.reloc.ios.refresh"

    /// Registers the refresh handler. Call this before `application(_:didFinishLaunchingWithOptions:)` returns.
    public func registerBackgroundRefresh() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.backgroundRefreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let gate = BackgroundRefreshCompletion()
            refresh.expirationHandler = {
                gate.finish(refresh, success: false)
            }
            Task { @MainActor in
                RelocViewModel.shared.handleBackgroundAppRefresh()
                gate.finish(refresh, success: true)
            }
        }
    }

    /// Legacy background-fetch entry. Same check as `BGAppRefreshTask`.
    public func handleBackgroundFetch(completion: @escaping (UIBackgroundFetchResult) -> Void) {
        let result = handleBackgroundAppRefresh()
        completion(result)
    }

    @discardableResult
    public func handleBackgroundAppRefresh() -> UIBackgroundFetchResult {
        let running = snapshot.isRunning
        let sentenceCount = snapshot.activeSentences.count
        let restoring = isRestoringRealLocation
        let saved = spoofRecoveryRecordExists
        var action = "checked"
        var resumed = false
        if restoring || (!running && !saved) {
            action = restoring ? "skipped_restored" : "idle"
        } else if running && sentenceCount > 0 {
            action = "still_sending"
        } else if running {
            action = "resume_subscription"
            handleSessionAuthenticated(forceRestartLocation: false)
            resumed = true
        } else if resumeSpoofQuietlyFromRefresh() {
            action = "resume_session"
            resumed = true
        } else {
            action = "resume_unavailable"
        }
        let appState = UIApplication.shared.applicationState == .background ? "background" : "foreground"
        appendEvent(ProtocolEvent(
            name: "background_refresh_woke",
            detail: "{\"event\":\"background_refresh_woke\",\"action\":\"\(action)\",\"running\":\(running),\"sentences\":\(sentenceCount),\"packets\":\(snapshot.packetsAcknowledged),\"restoring\":\(restoring),\"app_state\":\"\(appState)\"}"
        ))
        syncBackgroundRefreshSchedule()
        return resumed ? .newData : .noData
    }

    /// A spoof the user has not restored. A restore clears the saved record and is not started again.
    private var spoofRecoveryRecordExists: Bool {
        if interruptedSession != nil { return true }
        return store.loadInterruptedSession() != nil
    }

    private func resumeSpoofQuietlyFromRefresh() -> Bool {
        guard !snapshot.isRunning, !isRestoringRealLocation else { return false }
        guard let record = interruptedSession ?? store.loadInterruptedSession() else { return false }
        targetLocation = TargetLocation(
            latitude: record.latitude,
            longitude: record.longitude,
            altitude: record.altitude
        )
        selectedPlaceName = record.placeName
        pendingLocation = nil
        pendingInAppLockGuide = false
        pendingDistantRefreshAfterAuth = false
        pendingDistantRefreshSkipsSettingsJump = true
        pendingDistantRefreshSkipsGuide = true
        start(mode: .send)
        return snapshot.isRunning
    }

    private var spoofShouldStayActive: Bool {
        if isRestoringRealLocation { return false }
        if snapshot.isRunning { return true }
        return spoofRecoveryRecordExists
    }

    func syncBackgroundRefreshSchedule() {
        let scheduler = BGTaskScheduler.shared
        guard spoofShouldStayActive else {
            scheduler.cancel(taskRequestWithIdentifier: Self.backgroundRefreshTaskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundRefreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? scheduler.submit(request)
    }

    private func persistRecoveryRecord() {
        let rec = InterruptedSessionRecord(
            placeName: selectedPlaceName,
            latitude: targetLocation.latitude,
            longitude: targetLocation.longitude,
            altitude: targetLocation.altitude
        )
        store.saveInterruptedSession(rec)
    }

    // MARK: - Session Readiness

    public var canStartSession: Bool {
        mfiSigner != nil && !snapshot.isRunning
    }

    // MARK: - Location Injection Session

    public func start(mode: SessionMode, durationOverrideSeconds: TimeInterval? = nil) {
        startSessionInternal(
            mode: mode,
            trajectoryDriver: nil,
            joystickDriver: nil,
            durationOverrideSeconds: durationOverrideSeconds
        )
    }

    public func startRouteSession(durationOverrideSeconds: TimeInterval? = nil) {
        guard !snapshot.isRunning, plannedRoutePoints.count >= 2 else { return }
        isFreehandDrawing = false
        guard let driver = TrajectoryDriver(
            points: plannedRoutePoints,
            preset: routePreset,
            speedMetersPerSecond: routeSpeedMps,
            loopMode: routeLoopMode,
            realisticMotionEnabled: routeRealisticMotionEnabled,
            waitForStartLock: true,
            initialProgress: routeStartProgress,
            targetTotalDistanceMeters: effectiveRouteTargetDistanceMeters,
            targetLaps: effectiveRouteTargetLaps,
            briefStopsEnabled: routeBriefStopsEnabled
        ) else { return }

        let startLoc = driver.currentTargetLocation()
        targetLocation = startLoc
        pendingLocation = nil
        if !freehandBasePoints.isEmpty {
            selectedPlaceName = importedRouteTitle ?? "\(L10n.tr("route.creation.freehand")) · \(RouteGeometry.formatDistance(plannedRouteDistanceMeters))"
        } else if let firstName = routeWaypoints.first?.name, let lastName = routeWaypoints.last?.name {
            selectedPlaceName = "\(firstName) → \(lastName)"
        }
        isRouteSessionActive = true
        isJoystickSessionActive = false
        joystickProgress = nil
        joystickCruiseLocked = false
        pendingBackgroundJoystickProgress = nil
        trajectoryProgress = driver.initialProgress()
        pendingBackgroundTrajectoryProgress = nil
        startSessionInternal(
            mode: .send,
            trajectoryDriver: driver,
            joystickDriver: nil,
            durationOverrideSeconds: durationOverrideSeconds
        )
    }

    public func startJoystickSession(durationOverrideSeconds: TimeInterval? = nil) {
        guard !snapshot.isRunning else { return }
        isFreehandDrawing = false
        if let pending = pendingLocation {
            targetLocation = pending
            pendingLocation = nil
        }
        let driver = JoystickDriver(
            initialLocation: targetLocation,
            maxSpeedMps: joystickSpeedMps,
            realisticMotionEnabled: routeRealisticMotionEnabled,
            waitForStartLock: true
        )
        controlMode = .joystick
        isRouteSessionActive = false
        trajectoryProgress = nil
        pendingBackgroundTrajectoryProgress = nil
        isJoystickSessionActive = true
        joystickCruiseLocked = false
        joystickProgress = driver.initialProgress()
        pendingBackgroundJoystickProgress = nil
        recordRecent(name: selectedPlaceName, subtitle: selectedPlaceAddress, location: targetLocation)
        persistRecoveryRecord()
        startSessionInternal(
            mode: .send,
            trajectoryDriver: nil,
            joystickDriver: driver,
            durationOverrideSeconds: durationOverrideSeconds
        )
    }

    public func updateJoystickInput(magnitude: Double, headingDegrees: Double?) {
        guard isJoystickSessionActive else { return }
        session?.setJoystickVector(magnitude: magnitude, headingDegrees: headingDegrees)
    }

    public func toggleJoystickCruiseLock() {
        guard isJoystickSessionActive else { return }
        joystickCruiseLocked.toggle()
        session?.setJoystickCruiseLocked(joystickCruiseLocked)
        if var prog = joystickProgress {
            prog.isCruiseLocked = joystickCruiseLocked
            joystickProgress = prog
        }
    }

    private func startSessionInternal(
        mode: SessionMode,
        trajectoryDriver: TrajectoryDriver?,
        joystickDriver: JoystickDriver?,
        durationOverrideSeconds: TimeInterval? = nil
    ) {
        guard !snapshot.isRunning else { return }
        abortRestoreHandoffForNewSession()
        refreshMFiCredentials()
        guard let mfiSigner else {
            alertMessage = L10n.tr("error.mfi_unavailable")
            isRouteSessionActive = false
            trajectoryProgress = nil
            isJoystickSessionActive = false
            joystickProgress = nil
            return
        }

        if trajectoryDriver == nil && joystickDriver == nil {
            isRouteSessionActive = false
            trajectoryProgress = nil
            pendingBackgroundTrajectoryProgress = nil
            isJoystickSessionActive = false
            joystickProgress = nil
            joystickCruiseLocked = false
            pendingBackgroundJoystickProgress = nil
            if let pending = pendingLocation {
                targetLocation = pending
                pendingLocation = nil
            }
            recordRecent(name: selectedPlaceName, subtitle: selectedPlaceAddress, location: targetLocation)
            persistRecoveryRecord()
        }
        interruptedSession = nil

        let effectiveDuration = durationOverrideSeconds ?? durationSeconds
        let config = SessionConfiguration(
            mode: mode,
            intervalSeconds: intervalAuto ? 2.5 : intervalSeconds,
            durationSeconds: mode == .probe ? max(20.0, effectiveDuration) : effectiveDuration
        )

        isAccessoryLocationConfirmed = false
        isFollowingRealLocation = false
        consecutiveLockLossCount = 0
        didReassertUnconfirmedScreening = false
        distantSnapbackCount = 0
        accessoryMatchSince = nil
        stableConfirmTask?.cancel()
        stableConfirmTask = nil
        lastTargetUpdatedAt = nil
        targetBeforeLastUpdate = nil
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        isLocationRefreshGuideActive = false
        lastSessionAccessoryTelemetry = nil
        displayedUserMapCoordinate = toMapCoordinate(
            CLLocationCoordinate2D(latitude: targetLocation.latitude, longitude: targetLocation.longitude)
        )
        pendingCameraFocus = activeMapCoordinate
        lastAutoReconnectAt = 0
        pendingBackgroundSnapshot = nil
        loggedReducedAccuracyForSession = false
        cancelRestoreRecovery()
        injectionPhase = .connecting
        cancelTriggerTasks()

        // Arm CoreLocation keep-alive and a volume-0 mixed audio loop so a locked screen
        // does not suspend the spoof session. The loop is not a Picture in Picture source.
        keepAlive.prepareForSession()
        noteAccessorySessionStarted()

        let sessionID = UUID()
        let newSession = AccessoryLocationSession(
            id: sessionID,
            initialLocation: targetLocation,
            microJitterEnabled: microJitterEnabled,
            trajectoryDriver: trajectoryDriver,
            joystickDriver: joystickDriver,
            onEvent: { [weak self] event in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.appendEvent(event)
                }
            },
            onSnapshot: { [weak self] snap in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    let stateChanged = self.snapshot.isRunning != snap.isRunning
                        || self.snapshot.linkReady != snap.linkReady
                        || self.snapshot.identified != snap.identified
                        || self.snapshot.authenticated != snap.authenticated
                        || self.snapshot.activeSentences != snap.activeSentences
                        || self.snapshot.lastError != snap.lastError

                    self.noteNMEAProgress(
                        packets: snap.packetsAcknowledged,
                        running: snap.isRunning,
                        subscribed: !snap.activeSentences.isEmpty
                    )
                    if self.isAppInForeground || stateChanged || !self.isAccessoryLocationConfirmed {
                        self.pendingBackgroundSnapshot = nil
                        self.snapshot = snap
                        self.updateInjectionPhase()
                    } else {
                        self.pendingBackgroundSnapshot = snap
                    }

                    if !snap.isRunning {
                        self.noteAccessorySessionStopped(reason: "session_ended")
                        self.session = nil
                        self.pendingBackgroundSnapshot = nil
                        self.pendingBackgroundTrajectoryProgress = nil
                        self.pendingBackgroundJoystickProgress = nil
                        self.isRouteSessionActive = false
                        self.trajectoryProgress = nil
                        self.isJoystickSessionActive = false
                        self.joystickProgress = nil
                        self.joystickCruiseLocked = false
                        self.cancelTriggerTasks()
                        self.keepAlive.stop()
                        self.coreLocation.setExternalFeedActive(false)
                        if snap.lastError == nil {
                            self.store.saveInterruptedSession(nil)
                            self.interruptedSession = nil
                        } else {
                            self.interruptedSession = self.store.loadInterruptedSession()
                        }
                        self.syncBackgroundRefreshSchedule()
                        if !self.isRestoringRealLocation {
                            self.coreLocation.stop()
                        }
                        self.isAccessoryLocationConfirmed = false
                        self.needsLocationServiceRefresh = false
                        self.pendingDistantRefreshAfterAuth = false
                        self.injectionPhase = .idle
                        if self.isLocationRefreshGuideActive {
                            self.isLocationRefreshGuideActive = false
                            LocationRefreshPresenter.shared.finishLocationRefresh(succeeded: false, message: L10n.tr("pip.finish.stopped.message"))
                        }
                    }
                }
            },
            onTrajectoryProgress: { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    let importantTransition = self.trajectoryProgress?.isCompleted != progress.isCompleted
                        || self.trajectoryProgress?.isWaitingForStartLock != progress.isWaitingForStartLock
                        || self.trajectoryProgress?.lapCount != progress.lapCount
                        || self.trajectoryProgress?.isPaused != progress.isPaused
                        || self.trajectoryProgress?.isBriefStopping != progress.isBriefStopping
                    if self.isAppInForeground || importantTransition {
                        self.pendingBackgroundTrajectoryProgress = nil
                        self.trajectoryProgress = progress
                    } else {
                        self.pendingBackgroundTrajectoryProgress = progress
                    }
                }
            },
            onJoystickProgress: { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    let importantTransition = self.joystickProgress?.isWaitingForStartLock != progress.isWaitingForStartLock
                        || self.joystickProgress?.isCruiseLocked != progress.isCruiseLocked
                        || self.joystickProgress?.isMoving != progress.isMoving
                    if self.isAppInForeground || importantTransition {
                        self.pendingBackgroundJoystickProgress = nil
                        self.joystickProgress = progress
                    } else {
                        self.pendingBackgroundJoystickProgress = progress
                    }
                }
            },
            onAuthenticated: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.handleSessionAuthenticated()
                }
            },
            onLocationRequested: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.handleLocationSubscribed()
                }
            },
            onLocationStopped: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.handleLocationStoppedBySystem()
                }
            },
            onSubscriptionRestarted: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.keepAlive.refreshAfterLocationToggle()
                }
            },
            onReconnecting: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.keepAlive.beginTransientBackgroundBridge(reason: "Reloc.Reconnect")
                }
            }
        )
        newSession.setRecordsEvents(showDiagnosticsTab)
        realLocationBeforeSession = lastKnownRealLocation
        sessionSpoofTargets = [targetLocation]
        if isInspectedLocationDistant {
            newSession.armLongJumpAcquisition()
        }
        self.session = newSession
        snapshot.isRunning = true
        applySendCadence()
        newSession.start(configuration: config, mfiSigner: mfiSigner)
        syncBackgroundRefreshSchedule()
    }

    public func stopAndRestore() {
        cancelTriggerTasks()
        let activeSession = session
        session = nil
        pendingBackgroundSnapshot = nil
        pendingBackgroundTrajectoryProgress = nil
        pendingBackgroundJoystickProgress = nil
        isRouteSessionActive = false
        trajectoryProgress = nil
        isJoystickSessionActive = false
        joystickProgress = nil
        joystickCruiseLocked = false
        restoreSentCoordinate = nil
        restoreConfirmedByPhoneFix = false
        noteAccessorySessionStopped(reason: "restore")
        activeSession?.suspendInjection()
        keepAlive.stop()
        coreLocation.setExternalFeedActive(false)
        coreLocation.requestAndStart()
        snapshot.isRunning = false
        snapshot.activeSentences = []
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        didReassertUnconfirmedScreening = false
        distantSnapbackCount = 0
        lastSessionAccessoryTelemetry = nil
        pendingDistantRefreshAfterAuth = false
        pendingInAppLockGuide = false
        accessoryMatchSince = nil
        stableConfirmTask?.cancel()
        stableConfirmTask = nil
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        injectionPhase = .idle
        if isLocationRefreshGuideActive {
            isLocationRefreshGuideActive = false
            LocationRefreshPresenter.shared.teardown()
        }
        store.saveInterruptedSession(nil)
        interruptedSession = nil
        syncBackgroundRefreshSchedule()
        isFollowingRealLocation = true
        isRestoringRealLocation = true
        userChosePlaceAfterRestore = false
        settingsJumpArmed = false
        settingsJumpToken += 1
        publishKnownRealPlaceOnCard()
        scheduleRestoreHandoff(activeSession)
    }

    /// Reads a non-accessory fix for up to two seconds, then sends that coordinate,
    /// or the coordinate saved when positioning started, and drops the link with no void sentence.
    private func scheduleRestoreHandoff(_ activeSession: AccessoryLocationSession?) {
        guard let activeSession else {
            if pendingRestoreSession == nil {
                beginRealLocationRecovery()
                beginRestoreLocationGuide()
            }
            return
        }
        if let previous = pendingRestoreSession {
            previous.prepareRestoreHandoff(realLocationBeforeSession)
            previous.stop()
            pendingRestoreSession = nil
        }
        restoreHandoffGeneration += 1
        let generation = restoreHandoffGeneration
        restoreHandoffTask?.cancel()
        pendingRestoreSession = activeSession
        restoreHandoffTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, self.restoreHandoffGeneration == generation else { return }
            let chosenPair = await self.chooseRestoreCoordinate()
            let chosen = chosenPair.location
            let source = chosenPair.source
            self.restoreSentCoordinate = chosen
            if let location = chosen {
                self.appendEvent(ProtocolEvent(
                    name: "restore_handoff",
                    detail: String(
                        format: "{\"event\":\"restore_handoff\",\"source\":\"%@\",\"lat\":%.5f,\"lon\":%.5f}",
                        source,
                        location.latitude,
                        location.longitude
                    )
                ))
            }
            await self.deliverRestoreSentences(activeSession, real: chosen)
            if self.pendingRestoreSession === activeSession {
                self.pendingRestoreSession = nil
            }
            guard self.restoreHandoffGeneration == generation, !self.snapshot.isRunning else { return }
            if self.restoreConfirmedByPhoneFix {
                self.beginRestoreLocationGuide()
                return
            }
            if let sample = self.phoneOwnRestoreSample() {
                self.markPhoneOwnRestore(sample)
                self.beginRestoreLocationGuide()
                return
            }
            self.beginRealLocationRecovery()
            self.beginRestoreLocationGuide()
        }
    }

    /// A live non-accessory fix that is not a spoof from this session, otherwise the
    /// coordinate saved when positioning started. A saved point is sent immediately.
    private func chooseRestoreCoordinate() async -> (location: TargetLocation?, source: String) {
        if let fresh = freshRealSample() {
            return (fresh, "live")
        }
        if realLocationBeforeSession != nil {
            return (realLocationBeforeSession, "saved")
        }
        let deadline = Date().addingTimeInterval(0.4)
        while !Task.isCancelled, Date() < deadline {
            if let fresh = freshRealSample() {
                return (fresh, "live")
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        return (nil, "none")
    }

    private func abortRestoreHandoffForNewSession() {
        restoreHandoffGeneration += 1
        restoreHandoffTask?.cancel()
        restoreHandoffTask = nil
        if let pending = pendingRestoreSession {
            pending.prepareRestoreHandoff(realLocationBeforeSession)
            pending.stop()
            pendingRestoreSession = nil
        }
    }

    /// A non-accessory sample produced after injection was paused. A reading that
    /// still sits on a far spoof is rejected, and no coordinate is invented.
    private func freshRealSample() -> TargetLocation? {
        guard let latest = coreLocation.latestRaw ?? coreLocation.latest,
              latest.isProducedByAccessory == false,
              latest.latitude.isFinite,
              latest.longitude.isFinite,
              latest.horizontalAccuracy >= 0,
              latest.horizontalAccuracy <= 500,
              abs(latest.timestamp.timeIntervalSinceNow) < 8 else { return nil }
        if coordinateIsSessionSpoof(latest.latitude, latest.longitude) { return nil }
        return TargetLocation(
            latitude: latest.latitude,
            longitude: latest.longitude,
            altitude: latest.altitude
        )
    }

    /// True when the candidate sits on a spoof from this session and not on the pre-start real point.
    private func coordinateIsSessionSpoof(_ latitude: Double, _ longitude: Double) -> Bool {
        for spoof in sessionSpoofTargets {
            let toSpoof = RouteGeometry.distanceMeters(
                lat1: latitude,
                lon1: longitude,
                lat2: spoof.latitude,
                lon2: spoof.longitude
            )
            guard toSpoof.isFinite, toSpoof < 800 else { continue }
            if let real = realLocationBeforeSession {
                let toReal = RouteGeometry.distanceMeters(
                    lat1: latitude,
                    lon1: longitude,
                    lat2: real.latitude,
                    lon2: real.longitude
                )
                if toReal.isFinite, toReal < 400 { return false }
            }
            return true
        }
        return false
    }

    /// Sends the real coordinate until the system is there, then a void sentence until
    /// the phone's own fix is back. Each phase stops on the first success and never exceeds 6.
    private func deliverRestoreSentences(_ session: AccessoryLocationSession, real: TargetLocation?) async {
        session.suspendInjection()
        let budget = Date().addingTimeInterval(1.6)
        if let real {
            for _ in 1...6 {
                if !isRestoringRealLocation || Date() >= budget { break }
                let sentAt = Date()
                let ticket = session.enqueueRestoreReal(real)
                await waitForRestoreTicket(session, ticket)
                try? await Task.sleep(nanoseconds: 150_000_000)
                if !isRestoringRealLocation || systemSampleIsNear(real, newerThan: sentAt) { break }
            }
        }
        if isRestoringRealLocation {
            var sentVoid = false
            for _ in 1...6 {
                if !isRestoringRealLocation { break }
                if sentVoid && Date() >= budget { break }
                sentVoid = true
                let ticket = session.enqueueRestoreVoid()
                await waitForRestoreTicket(session, ticket)
                try? await Task.sleep(nanoseconds: 150_000_000)
                if !isRestoringRealLocation { break }
            }
        }
        session.prepareRestoreHandoff(real)
        session.stop()
    }

    private func waitForRestoreTicket(_ session: AccessoryLocationSession, _ ticket: Int) async {
        let deadline = Date().addingTimeInterval(0.25)
        while session.restoreSendAppliedTicket() < ticket, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    /// The system is at the coordinate we are handing off. An accessory echo counts here
    /// only so the real-coordinate sends can stop. It is not restore success.
    private func systemSampleIsNear(_ real: TargetLocation, newerThan start: Date) -> Bool {
        guard let latest = coreLocation.latestRaw ?? coreLocation.latest else { return false }
        guard latest.timestamp >= start.addingTimeInterval(-0.3) else { return false }
        let meters = RouteGeometry.distanceMeters(
            lat1: latest.latitude,
            lon1: latest.longitude,
            lat2: real.latitude,
            lon2: real.longitude
        )
        return meters.isFinite && meters <= 250
    }

    /// Fresh sample whose accessory source is off, and which is not a spoof from this session.
    private func phoneOwnRestoreSample() -> LiveLocationTelemetry? {
        guard let latest = coreLocation.latestRaw ?? coreLocation.latest else { return nil }
        guard latest.isProducedByAccessory == false else { return nil }
        guard latest.latitude.isFinite, latest.longitude.isFinite else { return nil }
        guard abs(latest.timestamp.timeIntervalSinceNow) < 15 else { return nil }
        guard !restoreSampleIsLaggedSpoof(latest) else { return nil }
        guard !coordinateIsSessionSpoof(latest.latitude, latest.longitude) else { return nil }
        return latest
    }

    /// Shows restored only after the accessory is confirmed off. Later recovery must not clear this.
    private func markPhoneOwnRestore(_ telemetry: LiveLocationTelemetry) {
        guard !restoreConfirmedByPhoneFix else { return }
        restoreConfirmedByPhoneFix = true
        nearLockJumpTask?.cancel()
        nearLockJumpTask = nil
        dismissLocationServicesJump()
        restoreTask?.cancel()
        restoreTask = nil
        isRestoringRealLocation = false
        needsRestoreLocationRefresh = false
        realLocationRestoredNotice = true
        adoptRealPlace(telemetry, recenter: !userChosePlaceAfterRestore, replaceCard: !userChosePlaceAfterRestore)
        pendingExplicitMapLocationSample = false
        pendingExplicitMapRecenter = false
        coreLocation.stop()
        RelocTheme.hapticSuccess()
        appendEvent(ProtocolEvent(
            name: "real_location_restored",
            detail: String(format: "{\"event\":\"real_location_restored\",\"lat\":%.5f,\"lon\":%.5f,\"accuracy_m\":%.1f}", telemetry.latitude, telemetry.longitude, telemetry.horizontalAccuracy)
        ))
        if isRestoreRefreshGuideActive {
            isRestoreRefreshGuideActive = false
            refreshCountdownTask?.cancel()
            refreshCountdownTask = nil
            LocationRefreshPresenter.shared.finishLocationRefresh(
                succeeded: true,
                message: L10n.tr("pip.finish.restored.message"),
                headline: L10n.tr("pip.finish.restored.headline")
            )
        }
        restoreNoticeTask?.cancel()
        restoreNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.realLocationRestoredNotice = false
        }
    }

    /// A non-accessory flag on the spoof coordinate is the old accessory fix, not the phone.
    private func restoreSampleIsLaggedSpoof(_ sample: LiveLocationTelemetry) -> Bool {
        guard let real = restoreSentCoordinate else { return false }
        let toSpoof = RouteGeometry.distanceMeters(
            lat1: sample.latitude,
            lon1: sample.longitude,
            lat2: targetLocation.latitude,
            lon2: targetLocation.longitude
        )
        let toReal = RouteGeometry.distanceMeters(
            lat1: sample.latitude,
            lon1: sample.longitude,
            lat2: real.latitude,
            lon2: real.longitude
        )
        return toSpoof.isFinite && toReal.isFinite && toSpoof < 200 && toReal > 500
    }

    /// 关闭 never jumps. 自动 and 开启 jump only when the phone's own fix has not come back.
    private func beginRestoreLocationGuide() {
        switch locationServicesJump {
        case .off:
            return
        case .on, .auto:
            guard isRestoringRealLocation else { return }
            presentRestoreLocationGuideAndJump()
        }
    }

    // MARK: - Post-Stop Real GPS Recovery

    private func cancelRestoreRecovery() {
        restoreTask?.cancel()
        restoreTask = nil
        restoreNoticeTask?.cancel()
        restoreNoticeTask = nil
        isRestoringRealLocation = false
        needsRestoreLocationRefresh = false
        realLocationRestoredNotice = false
        if isRestoreRefreshGuideActive {
            isRestoreRefreshGuideActive = false
            LocationRefreshPresenter.shared.teardown()
        }
    }

    private func beginRealLocationRecovery() {
        if restoreConfirmedByPhoneFix { return }
        if let sample = phoneOwnRestoreSample() {
            markPhoneOwnRestore(sample)
            return
        }
        restoreTask?.cancel()
        restoreNoticeTask?.cancel()
        restoreNoticeTask = nil
        isViewingSelection = false
        isFollowingRealLocation = true
        isRestoringRealLocation = true
        needsRestoreLocationRefresh = false
        realLocationRestoredNotice = false
        lastRestoreAuthStatus = coreLocation.authorizationStatus
        publishKnownRealPlaceOnCard()

        restoreTask = Task { @MainActor [weak self] in
            // Wait briefly for the restore handoff and iAP2 RST to finish before the recovery pulses.
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled, let self, !self.snapshot.isRunning else { return }
            if self.restoreConfirmedByPhoneFix { return }
            if let sample = self.phoneOwnRestoreSample() {
                self.markPhoneOwnRestore(sample)
                return
            }

            // Actively request fresh internal GNSS/Wi-Fi/Cell fix so `locationd` flushes the cached accessory fix.
            self.coreLocation.requestAndStart()
            self.coreLocation.pulseForAccessoryLock(requestSingleFix: true)
            self.appendEvent(ProtocolEvent(
                name: "real_location_recovery_started",
                detail: "{\"event\":\"real_location_recovery_started\"}"
            ))

            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, self.isRestoringRealLocation, !self.snapshot.isRunning else { return }
            self.coreLocation.pulseForAccessoryLock(requestSingleFix: true)

            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, self.isRestoringRealLocation, !self.snapshot.isRunning else { return }
            // Indoors / weak GNSS: offer 1-tap PiP Location Services flush to guarantee instant restoration.
            self.needsRestoreLocationRefresh = true

            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, self.isRestoringRealLocation, !self.snapshot.isRunning else { return }
            if !self.isRestoreRefreshGuideActive {
                self.coreLocation.stop()
                self.isRestoringRealLocation = false
            }
        }
    }

    private func handleCoreLocationAuthChangeForRestore(_ status: CLAuthorizationStatus) {
        let prev = lastRestoreAuthStatus
        lastRestoreAuthStatus = status

        // Active injection refresh guide: react directly to real system Location Services OFF/ON transitions.
        if isLocationRefreshGuideActive && snapshot.isRunning {
            if status == .denied || status == .restricted {
                locationStopDebounceTask?.cancel()
                locationStopDebounceTask = nil
                if !locationRefreshSawDisabled {
                    locationRefreshSawDisabled = true
                    startLocationRefreshCountdown()
                }
            } else if locationRefreshSawDisabled,
                      (prev == .denied || prev == .restricted),
                      (status == .authorizedAlways || status == .authorizedWhenInUse) {
                refreshCountdownTask?.cancel()
                refreshCountdownTask = nil
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 3,
                    headline: L10n.tr("pip.step3.reopened.headline"),
                    subtitle: L10n.tr("pip.step3.reopened.subtitle")
                )
                session?.triggerFastBurst(seconds: 25.0)
                schedulePostRefreshRecoveryWatchdog()
            }
            return
        }

        guard isRestoreRefreshGuideActive else { return }

        Task { @MainActor [weak self] in
            guard let self, self.isRestoreRefreshGuideActive else { return }
            let servicesEnabled = await Self.locationServicesEnabledOffMain()
            guard self.isRestoreRefreshGuideActive else { return }
            self.applyRestoreLocationServicesState(status: status, previous: prev, servicesEnabled: servicesEnabled)
        }
    }

    private func applyRestoreLocationServicesState(
        status: CLAuthorizationStatus,
        previous prev: CLAuthorizationStatus,
        servicesEnabled: Bool
    ) {
        if status == .denied || status == .restricted || !servicesEnabled {
            // The system Location Services switch can turn off without changing this app's authorization.
            noteLocationServicesDisabledDuringRestoreGuide()
        } else if locationRefreshSawServicesOff, servicesEnabled {
            noteLocationServicesReenabledDuringRestoreGuide()
        } else if (prev == .denied || prev == .restricted)
            && (status == .authorizedAlways || status == .authorizedWhenInUse) {
            refreshCountdownTask?.cancel()
            refreshCountdownTask = nil
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 3,
                headline: L10n.tr("pip.step3.restoring.headline"),
                subtitle: L10n.tr("pip.step3.restoring.subtitle")
            )
            coreLocation.requestAndStart()
            coreLocation.pulseForAccessoryLock(requestSingleFix: true)
        }
    }

    /// Stop/restore guide. Always pairs with Shortcut 「定位服务」, never airplane mode.
    private func presentRestoreLocationGuideAndJump() {
        if !refreshCountdownPreset.showsCountdownWindow {
            isRestoringRealLocation = true
            beginLocationServicesShortcut(armOverlay: false, forceServicesOnly: true)
            return
        }
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        isRestoreRefreshGuideActive = true
        isRestoringRealLocation = true
        locationRefreshSawServicesOff = false
        lastRestoreAuthStatus = coreLocation.authorizationStatus
        LocationRefreshPresenter.shared.startLocationRefreshGuide(
            countdownSeconds: LongJumpPlanner.restoreCountdownSeconds,
            isDistant: false
        )
        LocationRefreshPresenter.shared.updateLocationRefresh(
            step: 1,
            headline: L10n.tr("pip.step1.headline"),
            subtitle: L10n.tr("pip.step1.restore.subtitle")
        )
        startLocationServicesPoll()
        scheduleSettingsJumpAfterGuide { $0.isRestoreRefreshGuideActive }
    }

    public func launchOneTapRestoreRefresh(skipAutoSettingsJump: Bool = false) {
        if !refreshCountdownPreset.showsCountdownWindow {
            isRestoringRealLocation = true
            if !skipAutoSettingsJump {
                beginLocationServicesShortcut(armOverlay: false, forceServicesOnly: true)
            }
            return
        }
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        isRestoreRefreshGuideActive = true
        isRestoringRealLocation = true
        locationRefreshSawServicesOff = false
        lastRestoreAuthStatus = coreLocation.authorizationStatus
        LocationRefreshPresenter.shared.startLocationRefreshGuide(
            countdownSeconds: LongJumpPlanner.restoreCountdownSeconds,
            isDistant: false
        )
        LocationRefreshPresenter.shared.updateLocationRefresh(
            step: 1,
            headline: L10n.tr("pip.step1.headline"),
            subtitle: L10n.tr("pip.step1.restore.subtitle")
        )
        startLocationServicesPoll()
        guard !skipAutoSettingsJump else { return }
        scheduleSettingsJumpAfterGuide(stillNeeded: { $0.isRestoreRefreshGuideActive })
    }

    private func startRestoreRefreshCountdown() {
        refreshCountdownTask?.cancel()
        let countdownTotal = LongJumpPlanner.restoreCountdownSeconds
        refreshCountdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: countdownTotal, through: 1, by: -1) {
                guard !Task.isCancelled, let self, self.isRestoreRefreshGuideActive else { return }
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 2,
                    headline: L10n.tr("pip.step2.restore.headline"),
                    subtitle: L10n.tr("pip.step2.subtitle"),
                    countdown: remaining
                )
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, let self, self.isRestoreRefreshGuideActive else { return }
            RelocTheme.hapticMedium()
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 3,
                headline: L10n.tr("pip.step3.enable.headline"),
                subtitle: L10n.tr("pip.step3.restore.subtitle"),
                countdown: 0
            )
        }
    }

    // MARK: - Fast-Lock Auto-Trigger & One-Tap PiP Location Refresh

    private func cancelTriggerTasks() {
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = nil
        lockWatchdogTask?.cancel()
        lockWatchdogTask = nil
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = nil
        unexpectedStopRecoveryTask?.cancel()
        unexpectedStopRecoveryTask = nil
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        locationStopDebounceTask?.cancel()
        locationStopDebounceTask = nil
        stableConfirmTask?.cancel()
        stableConfirmTask = nil
        locationRefreshSawDisabled = false
    }

    private func canTriggerAutoReconnect() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return lastAutoReconnectAt == 0 || (now - lastAutoReconnectAt) >= autoReconnectCooldownSeconds
    }

    private func handleSessionAuthenticated(forceRestartLocation: Bool = true) {
        guard snapshot.isRunning else { return }
        // Route LiveCoreLocationMonitor through BackgroundKeepAlive's single CLLocationManager
        // to avoid running two simultaneous navigation-grade CoreLocation consumers.
        coreLocation.setExternalFeedActive(true)
        // Activate navigation-grade CoreLocation right AFTER iAP2 auth succeeds so `locationd`
        // immediately pairs this fresh request with our authenticated external MFi GPS accessory.
        keepAlive.activateLocationSubscription(forceRestart: forceRestartLocation)
        updateInjectionPhase()

        // Escalating wake-up strategy if `locationd` doesn't dispatch 0xFFFA promptly:
        // 1–2: non-destructive accuracy-tier nudge (avoids dropping active consumers to 0)
        // 3: hard CoreLocation pulse
        // 4: cooldown-guarded iAP2 link reconnect to clear stale `iap2d` state, then surface 1-tap refresh.
        launchPendingLockGuideAfterAuth()
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = Task { @MainActor [weak self] in
            for attempt in 1...3 {
                let delayNs: UInt64 = attempt == 1 ? 350_000_000 : 600_000_000
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self, self.snapshot.isRunning else { return }
                if !self.snapshot.activeSentences.isEmpty || self.isAccessoryLocationConfirmed { return }
                self.appendEvent(ProtocolEvent(
                    name: "auto_subscription_pulse",
                    detail: "{\"event\":\"auto_subscription_pulse\",\"attempt\":\(attempt),\"mode\":\"\(attempt < 3 ? "nudge" : "pulse")\"}"
                ))
                if attempt < 3 {
                    self.keepAlive.nudgeLocationSubscription()
                } else {
                    self.keepAlive.pulseLocationSubscription()
                }
            }

            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self, self.snapshot.isRunning else { return }
            if !self.snapshot.activeSentences.isEmpty || self.isAccessoryLocationConfirmed { return }

            if self.canTriggerAutoReconnect() {
                self.lastAutoReconnectAt = ProcessInfo.processInfo.systemUptime
                self.appendEvent(ProtocolEvent(
                    name: "auto_subscription_reconnect",
                    detail: "{\"event\":\"auto_subscription_reconnect\"}"
                ))
                self.session?.requestLinkReconnect(reason: "waiting_subscription_timeout")
            } else {
                self.needsLocationServiceRefresh = true
            }
        }
    }

    /// After MFi auth, start the Location Services countdown immediately.
    /// In-app starts and Shortcuts do this at every distance until the fix locks.
    /// A Shortcut can still turn the guide or the jump off.
    private func launchPendingLockGuideAfterAuth() {
        guard snapshot.isRunning else { return }
        guard !isAccessoryLocationConfirmed else {
            pendingInAppLockGuide = false
            pendingDistantRefreshAfterAuth = false
            dismissLocationServicesJump()
            return
        }
        let inApp = pendingInAppLockGuide
        let shortcut = pendingDistantRefreshAfterAuth
        guard inApp || shortcut else { return }
        pendingInAppLockGuide = false
        pendingDistantRefreshAfterAuth = false
        let skipJump = pendingDistantRefreshSkipsSettingsJump
        let skipGuide = pendingDistantRefreshSkipsGuide
        pendingDistantRefreshSkipsSettingsJump = false
        pendingDistantRefreshSkipsGuide = false
        if skipJump { return }
        if skipGuide {
            beginLocationServicesShortcut(armOverlay: false)
            return
        }
        beginStartLocationGuide()
    }

    /// 定位服务开关. 更新到此位置 never reaches this. 关闭 skips the jump.
    /// 自动 waits 3 seconds inside 15 km and jumps only if the accessory lock did not land.
    private func beginStartLocationGuide() {
        refreshDomainShieldProbe(force: true)
        switch locationServicesJump {
        case .off:
            return
        case .on:
            guard !isAccessoryLocationConfirmed else { return }
            presentStartLocationGuide()
        case .auto:
            guard !isAccessoryLocationConfirmed else { return }
            if (distanceFromRealLocationMeters ?? 0) > LongJumpPlanner.screeningRadiusMeters {
                presentStartLocationGuide()
                return
            }
            nearLockJumpTask?.cancel()
            nearLockJumpTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, self.snapshot.isRunning, !self.isAccessoryLocationConfirmed else { return }
                self.session?.triggerFastBurst(seconds: 8)
                self.applySendCadence()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, self.snapshot.isRunning, !self.isAccessoryLocationConfirmed else { return }
                self.presentStartLocationGuide()
            }
        }
    }

    private func presentStartLocationGuide() {
        guard !isLocationRefreshGuideActive else { return }
        if refreshCountdownPreset.showsCountdownWindow {
            launchOneTapLocationRefresh()
        } else {
            beginLocationServicesShortcut(armOverlay: false)
        }
    }

    private func handleLocationSubscribed() {
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = nil
        unexpectedStopRecoveryTask?.cancel()
        unexpectedStopRecoveryTask = nil
        locationStopDebounceTask?.cancel()
        locationStopDebounceTask = nil
        updateInjectionPhase()

        if isLocationRefreshGuideActive {
            if locationRefreshSawDisabled {
                refreshCountdownTask?.cancel()
                refreshCountdownTask = nil
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 3,
                    headline: L10n.tr("pip.step3.subscribed.headline"),
                    subtitle: L10n.tr("pip.step3.subscribed.subtitle")
                )
                session?.triggerFastBurst(seconds: 25.0)
                schedulePostRefreshRecoveryWatchdog()
            }
            return
        }
        scheduleLockWatchdog()
    }

    private func handleLocationStoppedBySystem() {
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        resetDeadReckoningTracker()
        session?.markCoreLocationConfirmed(false)
        updateInjectionPhase()

        // Debounce 0xFFFC by 0.9s during PiP refresh so transient app-switch hiccups never falsely
        // start the countdown before the user actually toggles Location Services off.
        if isLocationRefreshGuideActive && !locationRefreshSawDisabled {
            // A global Location Services off does not change the app's authorization.
            // Start the countdown when the system service is actually off, even if the
            // accessory still lists sentences for a moment. A bare 0xFFFC with services
            // still on is retried instead of being dropped.
            locationStopDebounceTask?.cancel()
            locationStopDebounceTask = Task { @MainActor [weak self] in
                for _ in 0..<6 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard !Task.isCancelled,
                          let self,
                          self.isLocationRefreshGuideActive,
                          self.snapshot.isRunning,
                          !self.locationRefreshSawDisabled else { return }
                    let servicesOff = !(await Self.locationServicesEnabledOffMain())
                    if servicesOff || self.snapshot.activeSentences.isEmpty {
                        self.noteLocationServicesDisabledDuringGuide()
                        return
                    }
                }
            }
            return
        }

        // Unexpected 0xFFFC during a multi-hour background session: debounce briefly, then
        // wake 0xFFFA non-destructively (never dropping the background location assertion).
        if !isLocationRefreshGuideActive && snapshot.isRunning {
            unexpectedStopRecoveryTask?.cancel()
            unexpectedStopRecoveryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.snapshot.isRunning,
                      !self.isLocationRefreshGuideActive,
                      self.snapshot.activeSentences.isEmpty else { return }
                self.appendEvent(ProtocolEvent(
                    name: "auto_subscription_recovery_after_stop",
                    detail: "{\"event\":\"auto_subscription_recovery_after_stop\"}"
                ))
                self.handleSessionAuthenticated(forceRestartLocation: false)
            }
        }
    }

    private func scheduleLockWatchdog() {
        lockWatchdogTask?.cancel()
        lockWatchdogTask = Task { @MainActor [weak self] in
            // Stage 1 (2.0s): boost valid NMEA stream to 5 Hz + non-destructive CoreLocation nudge.
            // Never emit void NMEA (quality=0) or tear down an active 0xFFFA endpoint here, as doing so
            // drops external GPS authority and causes CLNMEAScreener to lock onto real Wi-Fi/Cell fixes.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.snapshot.isRunning else { return }
            if !self.isAccessoryLocationConfirmed {
                self.appendEvent(ProtocolEvent(
                    name: "auto_lock_nudge",
                    detail: "{\"event\":\"auto_lock_nudge\"}"
                ))
                self.session?.triggerFastBurst(seconds: 12.0)
                self.keepAlive.nudgeLocationSubscription()
            }

            // Stage 2 (5.0s): second non-destructive nudge while keeping the healthy 0xFFFA stream unbroken.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning else { return }
            if !self.isAccessoryLocationConfirmed {
                self.session?.triggerFastBurst(seconds: 10.0)
                self.keepAlive.nudgeLocationSubscription()
            }

            // Stage 3 (8.0s): if valid NMEA has been ACKed for 8s without confirmation, CLNMEAScreener
            // is blocking the jump — surface the 1-tap Location Services refresh banner cleanly.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning else { return }
            if !self.isAccessoryLocationConfirmed {
                self.needsLocationServiceRefresh = true
            }
        }
    }

    private func resetDeadReckoningTracker() {
        lastAccessoryVerticalAccuracy = nil
        consecutiveVertAccIncreases = 0
        lastAccessoryReportedCoordinate = nil
    }

    private func evaluateCoreLocationConfirmation(_ telemetry: LiveLocationTelemetry?) {
        if let telemetry {
            noteAccessoryEffect(telemetry)
        }
        if let telemetry, telemetry.isProducedByAccessory == false,
           telemetry.latitude.isFinite, telemetry.longitude.isFinite {
            // Device GPS keeps arriving beside the accessory fix. While a virtual session
            // is running, that sample must not move the blue dot off the spoofed location.
            if !snapshot.isRunning {
                displayedUserMapCoordinate = toMapCoordinate(
                    CLLocationCoordinate2D(latitude: telemetry.latitude, longitude: telemetry.longitude)
                )
            }
            if abs(telemetry.timestamp.timeIntervalSinceNow) < 30 {
                realStatusFix = TargetLocation(
                    latitude: telemetry.latitude,
                    longitude: telemetry.longitude,
                    altitude: telemetry.altitude
                )
            }
        }
        if let telemetry, telemetry.isProducedByAccessory == false {
            let anchor = session?.currentComparisonLocation() ?? targetLocation
            let adopt = LongJumpPlanner.shouldAdoptAsRealLocation(
                candidateLatitude: telemetry.latitude,
                candidateLongitude: telemetry.longitude,
                previousRealLatitude: lastKnownRealLocation?.latitude,
                previousRealLongitude: lastKnownRealLocation?.longitude,
                targetLatitude: anchor.latitude,
                targetLongitude: anchor.longitude,
                sessionRunning: snapshot.isRunning
            )
            if adopt && !coordinateIsSessionSpoof(telemetry.latitude, telemetry.longitude) {
                let real = TargetLocation(latitude: telemetry.latitude, longitude: telemetry.longitude, altitude: telemetry.altitude)
                lastKnownRealLocation = real
                realStatusFix = real
                let shouldPersist: Bool
                if let prev = lastPersistedRealLocation {
                    shouldPersist = RouteGeometry.distanceMeters(
                        lat1: prev.latitude,
                        lon1: prev.longitude,
                        lat2: real.latitude,
                        lon2: real.longitude
                    ) > 50.0
                } else {
                    shouldPersist = true
                }
                if shouldPersist {
                    lastPersistedRealLocation = real
                    store.saveCachedRealLocation(real)
                }
            }
        }
        // Post-stop recovery check: wait until `locationd` delivers a fresh internal (non-accessory) fix.
        if isRestoringRealLocation && !snapshot.isRunning {
            guard let telemetry else { return }
            let isFresh = abs(telemetry.timestamp.timeIntervalSinceNow) < 15.0
            if isFresh && telemetry.isProducedByAccessory == false && !restoreSampleIsLaggedSpoof(telemetry)
                && !coordinateIsSessionSpoof(telemetry.latitude, telemetry.longitude) {
                markPhoneOwnRestore(telemetry)
            }
            return
        }

        guard snapshot.isRunning, let telemetry else {
            if !snapshot.isRunning {
                isAccessoryLocationConfirmed = false
                lastSessionAccessoryTelemetry = nil
                resetDeadReckoningTracker()
            }
            return
        }
        if telemetry.isProducedByAccessory == true {
            lastSessionAccessoryTelemetry = telemetry
        } else if !isAccessoryLocationConfirmed {
            applySendCadence()
        }
        if coreLocation.isReducedAccuracy && !loggedReducedAccuracyForSession {
            loggedReducedAccuracyForSession = true
            appendEvent(ProtocolEvent(
                name: "reduced_accuracy_detected",
                detail: "{\"event\":\"reduced_accuracy_detected\"}",
                isError: true
            ))
        }
        let expectedLoc = session?.currentComparisonLocation() ?? targetLocation
        let targetCL = CLLocation(latitude: expectedLoc.latitude, longitude: expectedLoc.longitude)
        let reportedCL = CLLocation(latitude: telemetry.latitude, longitude: telemetry.longitude)
        let distance = targetCL.distance(from: reportedCL)
        let isFreshFix = abs(telemetry.timestamp.timeIntervalSinceNow) < 10.0
            && TargetUpdateConfirmation.sampleIsAfterUpdate(
                sampleTimestamp: telemetry.timestamp,
                updatedAt: lastTargetUpdatedAt
            )
        if let previous = targetBeforeLastUpdate, let updatedAt = lastTargetUpdatedAt,
           telemetry.timestamp <= updatedAt || (
            RouteGeometry.distanceMeters(
                lat1: previous.latitude,
                lon1: previous.longitude,
                lat2: telemetry.latitude,
                lon2: telemetry.longitude
            ) < 150
            && RouteGeometry.distanceMeters(
                lat1: expectedLoc.latitude,
                lon1: expectedLoc.longitude,
                lat2: previous.latitude,
                lon2: previous.longitude
            ) > 150
            && distance >= 150
           ) {
            return
        }

        // Detect iOS `locationd` @ClxADL dead-reckoning propagation when `CLNmeaScreener` rejects NMEA:
        // locationd keeps emitting `isProducedByAccessory == true` at the frozen prior coordinate while
        // `verticalAccuracy` inflates monotonically (~0.5 m/s) past 20 m.
        var isDeadReckoningFrozen = false
        if telemetry.isProducedByAccessory == true {
            let movedMeters: Double
            if let prevCoord = lastAccessoryReportedCoordinate {
                movedMeters = RouteGeometry.distanceMeters(
                    lat1: prevCoord.latitude,
                    lon1: prevCoord.longitude,
                    lat2: telemetry.latitude,
                    lon2: telemetry.longitude
                )
            } else {
                movedMeters = 0.0
            }
            let moveFloorMeters = (isRouteSessionActive || isJoystickSessionActive) ? 0.5 : 1.5
            if movedMeters >= moveFloorMeters {
                consecutiveVertAccIncreases = 0
            } else if telemetry.verticalAccuracy >= 0, let prevVert = lastAccessoryVerticalAccuracy {
                if telemetry.verticalAccuracy > prevVert + 0.05 {
                    consecutiveVertAccIncreases += 1
                } else if telemetry.verticalAccuracy < prevVert - 0.1 {
                    consecutiveVertAccIncreases = 0
                }
            }
            lastAccessoryVerticalAccuracy = telemetry.verticalAccuracy >= 0 ? telemetry.verticalAccuracy : nil
            lastAccessoryReportedCoordinate = CLLocationCoordinate2D(latitude: telemetry.latitude, longitude: telemetry.longitude)
            if consecutiveVertAccIncreases >= 6 && telemetry.verticalAccuracy >= 20.0 {
                isDeadReckoningFrozen = true
            }
        }

        // Tight distance thresholds prevent stale dead-reckoned pins from falsely confirming a route.
        // Use the live (unthrottled) progress while backgrounded so high-speed driving/cycling
        // doesn't fall back to a stale foreground speed and falsely trigger lock loss.
        let maxDistanceMeters: Double
        if isRouteSessionActive {
            let waitingForLock = session?.isTrajectoryWaitingForLock() ?? true
            let liveProg = pendingBackgroundTrajectoryProgress ?? trajectoryProgress
            if waitingForLock {
                maxDistanceMeters = 25.0
            } else if let prog = liveProg, !prog.isPaused && !prog.isCompleted {
                maxDistanceMeters = max(35.0, prog.currentSpeedMps * 3.5)
            } else {
                maxDistanceMeters = 50.0
            }
        } else if isJoystickSessionActive {
            let waitingForLock = session?.isTrajectoryWaitingForLock() ?? true
            let liveJoy = pendingBackgroundJoystickProgress ?? joystickProgress
            if waitingForLock {
                maxDistanceMeters = 25.0
            } else if let joy = liveJoy, joy.isMoving {
                maxDistanceMeters = max(40.0, joy.currentSpeedMps * 3.5)
            } else {
                maxDistanceMeters = 55.0
            }
        } else {
            let horizontal = telemetry.horizontalAccuracy
            let accuracyAllowance = (horizontal.isFinite && horizontal >= 0) ? min(500.0, horizontal * 3 + 80.0) : 150.0
            maxDistanceMeters = max(150.0, accuracyAllowance)
        }

        let farFromSavedReal: Bool = {
            guard let real = lastKnownRealLocation else { return false }
            return RouteGeometry.distanceMeters(
                lat1: real.latitude,
                lon1: real.longitude,
                lat2: telemetry.latitude,
                lon2: telemetry.longitude
            ) > LongJumpPlanner.screeningRadiusMeters
        }()
        let atTarget = isFreshFix
            && telemetry.isSimulatedBySoftware != true
            && distance < maxDistanceMeters
        // Device GPS in the phone's real city is not a failed lock and must not clear one in progress.
        // A report that has already moved to a distant target is the fix Apple Maps and other apps show.
        if telemetry.isProducedByAccessory != true && !atTarget {
            if isFreshFix, isAccessoryLocationConfirmed {
                let accessoryAge = lastSessionAccessoryTelemetry.map {
                    Date().timeIntervalSince($0.timestamp)
                } ?? 999
                if accessoryAge > 5 {
                    isAccessoryLocationConfirmed = false
                    session?.markCoreLocationConfirmed(false)
                    needsLocationServiceRefresh = true
                    updateInjectionPhase()
                }
            }
            return
        }
        // A fix that stays on the target is a lock. Dead reckoning only rejects a frozen point
        // that is still away from the target, which is the old real position.
        let deadReckoningOffTarget = isDeadReckoningFrozen && !atTarget

        let relation = LongJumpPlanner.classifyReportedFix(
            targetLatitude: expectedLoc.latitude,
            targetLongitude: expectedLoc.longitude,
            reportedLatitude: telemetry.latitude,
            reportedLongitude: telemetry.longitude,
            realLatitude: lastKnownRealLocation?.latitude,
            realLongitude: lastKnownRealLocation?.longitude,
            acceptanceMeters: maxDistanceMeters
        )

        let hasFreshSessionPackets = isAccessoryLocationConfirmed || snapshot.packetsAcknowledged >= 2
        let reportedByAccessory = telemetry.isProducedByAccessory == true
        let rawMatch = !snapshot.activeSentences.isEmpty
            && hasFreshSessionPackets
            && atTarget
            && !deadReckoningOffTarget
            && reportedByAccessory
        if rawMatch {
            let mapFix = toMapCoordinate(
                CLLocationCoordinate2D(latitude: telemetry.latitude, longitude: telemetry.longitude)
            )
            displayedUserMapCoordinate = mapFix
        }
        let confirmed = stabilizedAccessoryMatch(rawMatch, immediate: rawMatch && farFromSavedReal)

        if confirmed {
            if locationServicesJumpNeedsManual || settingsJumpArmed {
                dismissLocationServicesJump()
            }
            consecutiveLockLossCount = 0
            didReassertUnconfirmedScreening = false
            distantSnapbackCount = 0
        } else if isAccessoryLocationConfirmed {
            consecutiveLockLossCount += 1
            // Tolerate brief transient lag on tight turns (3 misses while still accessory-sourced;
            // 2 misses if internal GPS took over; immediate hold if screening snapped back
            // or @ClxADL dead-reckoning froze).
            let requiredMisses = (telemetry.isProducedByAccessory == true) ? 3 : 2
            if !isDeadReckoningFrozen && relation != .snappedToReal && consecutiveLockLossCount < requiredMisses {
                return
            }
        }

        if confirmed != isAccessoryLocationConfirmed {
            let wasConfirmed = isAccessoryLocationConfirmed
            isAccessoryLocationConfirmed = confirmed
            session?.markCoreLocationConfirmed(confirmed)
            applySendCadence()
            if confirmed {
                nearLockJumpTask?.cancel()
                nearLockJumpTask = nil
                needsLocationServiceRefresh = false
                dismissLocationServicesJump()
                pendingCameraFocus = displayedUserMapCoordinate ?? activeMapCoordinate
                lockWatchdogTask?.cancel()
                lockWatchdogTask = nil
                keepAlive.endTransientBackgroundBridge()
                RelocTheme.hapticSuccess()
                appendEvent(ProtocolEvent(
                    name: "accessory_location_confirmed",
                    detail: String(format: "{\"event\":\"accessory_location_confirmed\",\"distance_m\":%.1f,\"accuracy_m\":%.1f,\"vert_acc_m\":%.1f,\"alt_m\":%.1f}", distance, telemetry.horizontalAccuracy, telemetry.verticalAccuracy, telemetry.altitude)
                ))
                if isLocationRefreshGuideActive {
                    isLocationRefreshGuideActive = false
                    locationRefreshRetryCount = 0
                    openLocationRefreshPassID = 0
                    scoredLocationRefreshPassID = 0
                    postRefreshRecoveryTask?.cancel()
                    postRefreshRecoveryTask = nil
                    refreshCountdownTask?.cancel()
                    refreshCountdownTask = nil
                    LocationRefreshPresenter.shared.finishLocationRefresh(
                        succeeded: true,
                        message: L10n.format("pip.finish.succeeded.message", selectedPlaceName)
                    )
                }
            } else if wasConfirmed && !isLocationRefreshGuideActive && !snapshot.activeSentences.isEmpty {
                // Mid-session lock drift or `CLNmeaScreener` rejection. A snapback to the real
                // position re-sends a valid fix (no void sentence). The link is reset only on a
                // repeated snapback, so the first response does not open a gap for Wi-Fi fusion.
                let snapped = relation == .snappedToReal
                let distantFreeze = isDeadReckoningFrozen && (snapped || isDistantFromRealLocation)
                let reason = snapped ? "long_jump_snapback" : (isDeadReckoningFrozen ? "dead_reckoning_screening_block" : "coordinate_drift")
                appendEvent(ProtocolEvent(
                    name: "accessory_lock_lost",
                    detail: String(format: "{\"event\":\"accessory_lock_lost\",\"reason\":\"%@\",\"distance_m\":%.1f,\"vert_acc_m\":%.1f}", reason, distance, telemetry.verticalAccuracy),
                    isError: isDeadReckoningFrozen || snapped
                ))
                if snapped || distantFreeze {
                    didReassertUnconfirmedScreening = true
                    if snapped {
                        distantSnapbackCount += 1
                    }
                    let reestablish = snapped && distantSnapbackCount >= 2 && canTriggerAutoReconnect()
                    if reestablish {
                        lastAutoReconnectAt = ProcessInfo.processInfo.systemUptime
                    }
                    if snapped || isDistantFromRealLocation {
                        session?.armLongJumpAcquisition()
                    }
                    session?.reassertDistantTarget(reestablish: reestablish)
                    keepAlive.nudgeLocationSubscription()
                    needsLocationServiceRefresh = true
                } else {
                    session?.triggerFastBurst(seconds: 15.0)
                    keepAlive.nudgeLocationSubscription()
                    if isDeadReckoningFrozen {
                        needsLocationServiceRefresh = true
                    }
                }
                scheduleLockWatchdog()
            }
            updateInjectionPhase()
        } else if !confirmed
                    && relation == .snappedToReal
                    && !didReassertUnconfirmedScreening
                    && !isLocationRefreshGuideActive
                    && isFreshFix
                    && snapshot.packetsAcknowledged >= 5
                    && !snapshot.activeSentences.isEmpty {
            didReassertUnconfirmedScreening = true
            appendEvent(ProtocolEvent(
                name: "long_jump_screening",
                detail: String(format: "{\"event\":\"long_jump_screening\",\"distance_m\":%.1f}", distance),
                isError: true
            ))
            session?.armLongJumpAcquisition()
            session?.reassertDistantTarget(reestablish: false)
            keepAlive.nudgeLocationSubscription()
            needsLocationServiceRefresh = true
            updateInjectionPhase()
        } else if !confirmed && isDeadReckoningFrozen && !needsLocationServiceRefresh && !isLocationRefreshGuideActive {
            needsLocationServiceRefresh = true
            appendEvent(ProtocolEvent(
                name: "accessory_screening_blocked",
                detail: String(format: "{\"event\":\"accessory_screening_blocked\",\"distance_m\":%.1f,\"vert_acc_m\":%.1f}", distance, telemetry.verticalAccuracy),
                isError: true
            ))
            updateInjectionPhase()
        }
    }

    private func updateInjectionPhase() {
        guard snapshot.isRunning else {
            injectionPhase = .idle
            return
        }
        let accessoryNow = coreLocation.latest?.isProducedByAccessory == true
        if isAccessoryLocationConfirmed && accessoryNow {
            injectionPhase = .activeConfirmed
        } else if !snapshot.activeSentences.isEmpty || snapshot.packetsAcknowledged > 0 {
            injectionPhase = .injectingPendingLock
        } else if snapshot.authenticated {
            injectionPhase = .waitingSubscription
        } else {
            injectionPhase = .connecting
        }
    }

    /// Launches a floating PiP countdown guide and jumps straight to iOS Location Services Settings
    /// for a guaranteed 100% cache flush when `locationd` clings to a stale internal GNSS/Wi-Fi fix.
    public func launchOneTapLocationRefresh(skipAutoSettingsJump: Bool = false) {
        guard snapshot.isRunning else { return }
        guard refreshCountdownPreset.showsCountdownWindow else {
            if !skipAutoSettingsJump {
                beginLocationServicesShortcut(armOverlay: false)
            }
            return
        }
        // Cancel background pulse/watchdog tasks immediately so they never stop CLLocationManager
        // and falsely trigger a 0xFFFC countdown before the user touches Location Services.
        cancelTriggerTasks()
        locationRefreshRetryCount = 0
        openLocationRefreshPassID = 0
        scoredLocationRefreshPassID = 0
        let countdown = effectiveRefreshCountdownSeconds
        let distant = isDistantFromRealLocation || isInspectedLocationDistant
        // Acquire a temporary OS background task (~25–30s) paired with PiP to bridge the
        // Location Services OFF window without playing any silent audio.
        keepAlive.beginTransientBackgroundBridge(reason: "Reloc.LocationRefresh")
        isLocationRefreshGuideActive = true
        locationRefreshSawDisabled = false
        locationRefreshSawServicesOff = false
        startLocationServicesPoll()
        lastRestoreAuthStatus = coreLocation.authorizationStatus
        LocationRefreshPresenter.shared.startLocationRefreshGuide(countdownSeconds: countdown, isDistant: distant)
        session?.triggerFastBurst(seconds: max(60.0, Double(countdown) + 40.0))
        guard !skipAutoSettingsJump else { return }
        scheduleSettingsJumpAfterGuide { guide in
            guide.isLocationRefreshGuideActive && guide.snapshot.isRunning
        }
    }

    private func handleRefreshGuideClosed() {
        let wasInjectionGuide = isLocationRefreshGuideActive
        let wasRestoreGuide = isRestoreRefreshGuideActive
        isLocationRefreshGuideActive = false
        isRestoreRefreshGuideActive = false
        locationRefreshSawDisabled = false
        locationRefreshSawServicesOff = false
        locationServicesPollTask?.cancel()
        locationServicesPollTask = nil
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = nil
        if wasInjectionGuide && snapshot.isRunning {
            keepAlive.endTransientBackgroundBridge()
            if !isAccessoryLocationConfirmed {
                if snapshot.activeSentences.isEmpty {
                    handleSessionAuthenticated(forceRestartLocation: false)
                } else {
                    scheduleLockWatchdog()
                }
            }
        }
        if wasRestoreGuide && !snapshot.isRunning {
            restoreTask?.cancel()
            restoreTask = nil
            isRestoringRealLocation = false
            needsRestoreLocationRefresh = false
            coreLocation.stop()
        }
    }

    /// Actively monitors lock acquisition after the user re-enables Location Services inside the PiP guide.
    /// Wakes stalled 0xFFFA subscriptions after long 18–30s OFF windows, nudges CoreLocation, and allows
    /// an immediate in-place longer retry if distant cache still resisted the first toggle.
    private func schedulePostRefreshRecoveryWatchdog() {
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = Task { @MainActor [weak self] in
            // 2.5s: if 0xFFFA hasn't returned yet after a long Location Services OFF window, wake it.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            if self.snapshot.activeSentences.isEmpty {
                self.appendEvent(ProtocolEvent(
                    name: "post_refresh_wake_subscription",
                    detail: "{\"event\":\"post_refresh_wake_subscription\"}"
                ))
                self.keepAlive.refreshAfterLocationToggle()
                self.keepAlive.nudgeLocationSubscription()
            }

            // 4.5s: if subscribed but still unconfirmed, reinforce fast burst + non-destructive nudge.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            self.session?.triggerFastBurst(seconds: 20.0)
            self.keepAlive.nudgeLocationSubscription()

            // 7.0s: if 0xFFFA is STILL missing, soft-reconnect the virtual iAP2 link.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            if self.snapshot.activeSentences.isEmpty {
                self.appendEvent(ProtocolEvent(
                    name: "post_refresh_soft_reconnect",
                    detail: "{\"event\":\"post_refresh_soft_reconnect\"}"
                ))
                self.session?.requestLinkReconnect(reason: "post_refresh_sub_timeout")
                self.keepAlive.nudgeLocationSubscription()
            } else {
                self.session?.triggerFastBurst(seconds: 15.0)
                self.keepAlive.nudgeLocationSubscription()
            }

            // 12.0s: still unconfirmed, so this pass did not take effect. The next countdown
            // steps through 3, 6, 10, 15, then 18 seconds.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            self.scoreUnsuccessfulLocationRefreshPass()
            self.locationRefreshSawDisabled = false
            self.needsLocationServiceRefresh = true
            let nextSecs = self.effectiveRefreshCountdownSeconds
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 1,
                headline: L10n.tr("pip.step3.retry_longer.headline"),
                subtitle: L10n.format("pip.step3.retry_longer.subtitle", nextSecs)
            )
        }
    }

    /// Manually triggers a zero-click iAP2 soft-reconnect + fast NMEA burst without leaving Reloc.
    public func retryAutoLock() {
        guard snapshot.isRunning else { return }
        needsLocationServiceRefresh = false
        lastAutoReconnectAt = ProcessInfo.processInfo.systemUptime
        session?.triggerFastBurst(seconds: 15.0)
        if snapshot.activeSentences.isEmpty {
            keepAlive.pulseLocationSubscription()
            handleSessionAuthenticated()
        } else {
            session?.requestLinkReconnect(reason: "manual_retry_soft_reconnect")
            keepAlive.nudgeLocationSubscription()
            scheduleLockWatchdog()
        }
    }

    /// One countdown pass is scored once. The next auto duration then moves along
    /// 3, 6, 10, 15, 18 and stays at 18. A confirmed lock resets the ladder.
    private func scoreUnsuccessfulLocationRefreshPass() {
        guard isLocationRefreshGuideActive, !isAccessoryLocationConfirmed else { return }
        guard openLocationRefreshPassID > 0, scoredLocationRefreshPassID != openLocationRefreshPassID else { return }
        scoredLocationRefreshPassID = openLocationRefreshPassID
        locationRefreshRetryCount += 1
    }

    private func noteLocationServicesDisabledDuringGuide() {
        if isRestoreRefreshGuideActive {
            noteLocationServicesDisabledDuringRestoreGuide()
            return
        }
        guard isLocationRefreshGuideActive, snapshot.isRunning, !locationRefreshSawDisabled else { return }
        locationRefreshSawDisabled = true
        locationRefreshSawServicesOff = true
        startLocationRefreshCountdown()
    }

    private func noteLocationServicesDisabledDuringRestoreGuide() {
        guard isRestoreRefreshGuideActive, !locationRefreshSawServicesOff else { return }
        locationRefreshSawServicesOff = true
        startRestoreRefreshCountdown()
    }

    private func noteLocationServicesReenabledDuringRestoreGuide() {
        guard isRestoreRefreshGuideActive, locationRefreshSawServicesOff else { return }
        locationRefreshSawServicesOff = false
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        LocationRefreshPresenter.shared.updateLocationRefresh(
            step: 3,
            headline: L10n.tr("pip.step3.restoring.headline"),
            subtitle: L10n.tr("pip.step3.restoring.subtitle")
        )
        coreLocation.requestAndStart()
        coreLocation.pulseForAccessoryLock(requestSingleFix: true)
    }

    private func noteLocationServicesReenabledDuringGuide() {
        guard isLocationRefreshGuideActive, snapshot.isRunning, locationRefreshSawDisabled else { return }
        guard locationRefreshSawServicesOff else { return }
        locationRefreshSawServicesOff = false
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        LocationRefreshPresenter.shared.updateLocationRefresh(
            step: 3,
            headline: L10n.tr("pip.step3.reopened.headline"),
            subtitle: L10n.tr("pip.step3.reopened.subtitle")
        )
        keepAlive.refreshAfterLocationToggle()
        if isDistantFromRealLocation || isInspectedLocationDistant {
            session?.armLongJumpAcquisition()
        }
        session?.triggerFastBurst(seconds: 25.0)
        schedulePostRefreshRecoveryWatchdog()
    }

    /// Turning the system Location Services switch off does not change this app's authorization,
    /// and 0xFFFC can be missed while Reloc is in the background. Poll the system switch while
    /// the refresh guide is showing.
    private func startLocationServicesPoll() {
        locationServicesPollTask?.cancel()
        locationServicesPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isLocationRefreshGuideActive || self.isRestoreRefreshGuideActive else { return }
                let enabled = await Task.detached {
                    CLLocationManager.locationServicesEnabled()
                }.value
                guard !Task.isCancelled,
                      self.isLocationRefreshGuideActive || self.isRestoreRefreshGuideActive else { return }
                if !enabled {
                    self.noteLocationServicesDisabledDuringGuide()
                } else if self.locationRefreshSawServicesOff {
                    if self.isRestoreRefreshGuideActive {
                        self.noteLocationServicesReenabledDuringRestoreGuide()
                    } else {
                        self.noteLocationServicesReenabledDuringGuide()
                    }
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
    }

    private func startLocationRefreshCountdown() {
        refreshCountdownTask?.cancel()
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = nil
        // Turning Location Services off again means the previous pass ended without a lock.
        scoreUnsuccessfulLocationRefreshPass()
        openLocationRefreshPassID += 1
        keepAlive.beginTransientBackgroundBridge(reason: "Reloc.LocationRefreshCountdown")
        let baseCountdown = effectiveRefreshCountdownSeconds
        let countdownTotal = max(3, min(30, baseCountdown))
        refreshCountdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: countdownTotal, through: 1, by: -1) {
                guard !Task.isCancelled, let self, self.isLocationRefreshGuideActive else { return }
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 2,
                    headline: L10n.tr("pip.step2.headline"),
                    subtitle: L10n.tr("pip.step2.subtitle"),
                    countdown: remaining
                )
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, let self, self.isLocationRefreshGuideActive else { return }
            RelocTheme.hapticMedium()
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 3,
                headline: L10n.tr("pip.step3.enable.headline"),
                subtitle: L10n.tr("pip.step3.enable.subtitle"),
                countdown: 0
            )
            // The off-window ended and the fix has not taken effect. The next pass is longer.
            self.scoreUnsuccessfulLocationRefreshPass()
        }
    }

    /// Holds a matching accessory fix for about a second before the UI may say 100%.
    /// A fix that is already on a target more than 15 km from the saved real position confirms
    /// immediately: that coordinate cannot be the phone's own GPS.
    private func stabilizedAccessoryMatch(_ rawMatch: Bool, immediate: Bool = false) -> Bool {
        if rawMatch && immediate {
            accessoryMatchSince = nil
            stableConfirmTask?.cancel()
            stableConfirmTask = nil
            return true
        }
        if rawMatch {
            if isAccessoryLocationConfirmed {
                accessoryMatchSince = nil
                return true
            }
            if accessoryMatchSince == nil {
                accessoryMatchSince = Date()
                scheduleStableConfirmRecheck()
                return false
            }
            return Date().timeIntervalSince(accessoryMatchSince!) >= 1.0
        }
        accessoryMatchSince = nil
        stableConfirmTask?.cancel()
        stableConfirmTask = nil
        return false
    }

    private func scheduleStableConfirmRecheck() {
        stableConfirmTask?.cancel()
        stableConfirmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled, let self else { return }
            let latest = self.coreLocation.latest
            let sample = latest?.isProducedByAccessory == true
                ? latest
                : (self.lastSessionAccessoryTelemetry ?? latest)
            self.evaluateCoreLocationConfirmation(sample)
        }
    }

    private func dismissLocationServicesJump() {
        locationServicesJumpNeedsManual = false
        settingsJumpArmed = false
        settingsJumpToken += 1
    }

    /// HUD control. Opens the Location Services Shortcut and does not start the countdown.
    public func jumpToLocationServicesOnly() {
        beginLocationServicesShortcut(armOverlay: false)
    }

    /// Used after 「开始定位」 or 「强制刷新」 has already started the countdown guide.
    public func openLocationServicesSettings() {
        let restoring = isRestoringRealLocation || isRestoreRefreshGuideActive
        beginLocationServicesShortcut(armOverlay: true, forceServicesOnly: restoring)
    }

    private func beginLocationServicesShortcut(armOverlay: Bool, forceServicesOnly: Bool = false) {
        // App-Prefs: and the app's own settings URL are not used.
        // Restore always stays on 「定位服务」 so real GPS and the network remain available.
        settingsJumpToken += 1
        let token = settingsJumpToken
        locationServicesJumpNeedsManual = false
        Task { @MainActor [weak self] in
            guard let self, token == self.settingsJumpToken else { return }
            if !forceServicesOnly {
                await self.waitForDomainShieldIfNeeded()
            }
            guard token == self.settingsJumpToken else { return }
            self.pendingLocationShortcut = forceServicesOnly ? .services : self.currentLocationShortcut
            self.attemptLocationServicesShortcut(token: token, allowInstallFallback: true, armOverlay: armOverlay)
        }
    }

    /// The shortcut used to be chosen before this probe finished, so a shielded phone
    /// was still sent to 「飞行定位服务」. Wait briefly when the phone is on Wi-Fi.
    private func waitForDomainShieldIfNeeded() async {
        let onWifi = pathUsesWifi || networkPathMonitor.currentPath.usesInterfaceType(.wifi)
        guard onWifi else { return }
        if domainShieldResultIsStale {
            refreshDomainShieldProbe(force: true)
        } else if gsLocProbeTask == nil {
            refreshDomainShieldProbe()
        }
        let deadline = Date().addingTimeInterval(2.6)
        while (gsLocShieldActive == nil || domainShieldResultIsStale), Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private var domainShieldResultIsStale: Bool {
        guard gsLocShieldActive != nil, let checked = gsLocShieldCheckedAt else { return true }
        return Date().timeIntervalSince(checked) > 60
    }

    /// Shadowrocket cannot be seen by a sideloaded app. A domain block is visible only
    /// as gs-loc failing while www.apple.com still answers. That is not a cache clear:
    /// locationd can keep an older Wi-Fi or cell fix until Location Services is toggled
    /// or the phone restarts. This result only chooses the shortcut.
    private func refreshDomainShieldProbe(force: Bool = false) {
        if force {
            gsLocShieldActive = nil
            gsLocShieldCheckedAt = nil
            gsLocProbeTask?.cancel()
            gsLocProbeTask = nil
        }
        guard gsLocProbeTask == nil else { return }
        gsLocProbeTask = Task { @MainActor [weak self] in
            let shield = await Self.probeLocationDomainShield()
            guard let self, !Task.isCancelled else { return }
            if let shield {
                self.gsLocShieldActive = shield
                self.gsLocShieldCheckedAt = Date()
            }
            self.gsLocProbeTask = nil
        }
    }

    private static func probeLocationDomainShield() async -> Bool? {
        async let control = hostAnswered("https://www.apple.com")
        async let screening = hostAnswered("https://gs-loc.apple.com")
        async let screeningCN = hostAnswered("https://gs-loc-cn.apple.com")
        let controlOK = await control
        let screeningOK = await screening
        let screeningCNOK = await screeningCN
        if screeningOK || screeningCNOK { return false }
        if controlOK { return true }
        return nil
    }

    private static func hostAnswered(_ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var request = URLRequest(url: url, timeoutInterval: 2.0)
        request.httpMethod = "HEAD"
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }

    private func scheduleSettingsJumpAfterGuide(stillNeeded: @escaping (RelocViewModel) -> Bool) {
        settingsJumpArmed = true
        locationServicesJumpNeedsManual = false
        // Picture in Picture no longer starts, so this callback must not remain armed.
        // A late PiP event on return from Settings was a second Location Services jump.
        LocationRefreshPresenter.shared.onPictureInPictureDidStart = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.settingsJumpArmed else { return }
            guard stillNeeded(self) || self.snapshot.isRunning || self.isRestoringRealLocation else {
                self.settingsJumpArmed = false
                return
            }
            self.settingsJumpArmed = false
            self.openLocationServicesSettings()
        }
    }

    /// Near targets, and any jump before a real fix is known, use 「定位服务」.
    /// Targets more than 15 km away use 「飞行定位服务」, which turns Airplane Mode on
    /// and then opens Location Services. Reloc does not toggle those itself.
    private enum LocationShortcutKind {
        case services
        case airplane

        var name: String {
            switch self {
            case .services: return "定位服务"
            case .airplane: return "飞行定位服务"
            }
        }

        var installURL: URL {
            switch self {
            case .services:
                return URL(string: "https://www.icloud.com/shortcuts/3070484432f9400aaea9c8916dd09f73")!
            case .airplane:
                return URL(string: "https://www.icloud.com/shortcuts/393517f8cb044875bb6c5e1c4318802f")!
            }
        }

        var runURL: URL? {
            var components = URLComponents(string: "shortcuts://run-shortcut")
            components?.queryItems = [URLQueryItem(name: "name", value: name)]
            return components?.url
        }
    }

    private var awaitingShortcutInstallReturn = false
    private var didLeaveForLocationServicesPage = false
    /// Set when this shortcut open resigns the app. The guide clears
    /// `didLeaveForLocationServicesPage` on return, so the open callback must not use that flag.
    private var shortcutDidLeaveApp = false
    /// Token of a `shortcuts://run-shortcut` open that has not been judged yet.
    /// Resigning active while this matches means Settings (or Shortcuts) actually took over.
    private var shortcutOpenToken: Int?
    private var shortcutJumpWantsOverlay = false
    private var pendingLocationShortcut: LocationShortcutKind = .services

    /// Screen mirroring can keep `applicationState == .active` after Shortcuts has already
    /// opened Location Services. Remember the resign itself so the return path does not jump again.
    private func noteLocationShortcutResignActive() {
        guard let token = shortcutOpenToken, token == settingsJumpToken else { return }
        shortcutDidLeaveApp = true
        didLeaveForLocationServicesPage = true
    }

    private var currentLocationShortcut: LocationShortcutKind {
        let path = networkPathMonitor.currentPath
        let policy: LongJumpPlanner.DistantRadioPolicy
        switch wifiModeSetting {
        case .off:
            policy = .neverAirplane
        case .on:
            policy = .alwaysAirplane
        case .auto:
            policy = .auto
        }
        let wifi = path.usesInterfaceType(.wifi) || pathUsesWifi
        let airplane = LongJumpPlanner.prefersAirplaneShortcut(
            distanceFromRealMeters: distanceFromRealLocationMeters,
            policy: policy,
            wifiAssociated: wifi,
            domainShieldActive: gsLocShieldActive != false
        )
        return airplane ? .airplane : .services
    }

    /// Ask Shortcuts to run 「定位服务」 immediately. Reloc must leave the foreground.
    /// If it stays active, the Shortcut is not installed yet.
    /// `armOverlay` is only for 「开始定位」 and 「强制刷新」. The HUD button passes false.
    private func attemptLocationServicesShortcut(token: Int, allowInstallFallback: Bool, armOverlay: Bool) {
        guard token == settingsJumpToken else { return }
        shortcutJumpWantsOverlay = armOverlay
        shortcutOpenToken = token
        shortcutDidLeaveApp = false
        didLeaveForLocationServicesPage = false
        guard let url = pendingLocationShortcut.runURL else {
            if allowInstallFallback {
                presentLocationServicesShortcutInstaller(token: token)
            } else {
                markLocationServicesJumpFailed()
            }
            return
        }
        if armOverlay {
            LocationRefreshPresenter.shared.armSystemOverlay()
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard let self, token == self.settingsJumpToken else { return }
                let handedOff = self.shortcutDidLeaveApp
                    || UIApplication.shared.applicationState != .active
                self.shortcutOpenToken = nil
                if handedOff {
                    self.store.locationServicesShortcutReady = true
                    self.shortcutDidLeaveApp = true
                    self.didLeaveForLocationServicesPage = true
                    self.awaitingShortcutInstallReturn = false
                    return
                }
                // Still foregrounded and never resigned: the named Shortcut is not installed.
                // A screen-share bounce that did resign is handled above and does not land here.
                self.didLeaveForLocationServicesPage = false
                self.store.locationServicesShortcutReady = false
                if allowInstallFallback {
                    self.presentLocationServicesShortcutInstaller(token: token)
                } else {
                    self.markLocationServicesJumpFailed()
                }
            }
        }
    }

    private static func locationServicesEnabledOffMain() async -> Bool {
        await Task.detached {
            CLLocationManager.locationServicesEnabled()
        }.value
    }

    /// After returning from Location Services, match the guide to the switch the user actually left.
    private func reconcileLocationGuideAfterReturn() {
        guard isLocationRefreshGuideActive, snapshot.isRunning, !isAccessoryLocationConfirmed else { return }
        let status = coreLocation.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            let servicesEnabled = await Self.locationServicesEnabledOffMain()
            self.finishLocationGuideReconcile(status: status, servicesEnabled: servicesEnabled)
        }
    }

    private func finishLocationGuideReconcile(status: CLAuthorizationStatus, servicesEnabled: Bool) {
        guard isLocationRefreshGuideActive, snapshot.isRunning, !isAccessoryLocationConfirmed else { return }
        if status == .denied || status == .restricted || !servicesEnabled {
            noteLocationServicesDisabledDuringGuide()
            return
        }
        if locationRefreshSawServicesOff, servicesEnabled {
            noteLocationServicesReenabledDuringGuide()
            return
        }
        if locationRefreshSawDisabled {
            refreshCountdownTask?.cancel()
            refreshCountdownTask = nil
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 3,
                headline: L10n.tr("pip.step3.reopened.headline"),
                subtitle: L10n.tr("pip.step3.reopened.subtitle")
            )
            session?.triggerFastBurst(seconds: 25.0)
            schedulePostRefreshRecoveryWatchdog()
            didLeaveForLocationServicesPage = false
            return
        }
        guard didLeaveForLocationServicesPage else { return }
        didLeaveForLocationServicesPage = false
        LocationRefreshPresenter.shared.updateLocationRefresh(
            step: 1,
            headline: L10n.tr("pip.step1.headline"),
            subtitle: L10n.tr("pip.step1.returned")
        )
    }

    /// Opens the iCloud page that adds the Shortcut. Leaving Reloc for that page is not a Location Services success.
    private func presentLocationServicesShortcutInstaller(token: Int) {
        guard token == settingsJumpToken else { return }
        // The install page also resigns the app. That must not count as a Location Services visit,
        // or the return path would skip the one retry that runs the shortcut after install.
        shortcutOpenToken = nil
        shortcutDidLeaveApp = false
        didLeaveForLocationServicesPage = false
        awaitingShortcutInstallReturn = true
        locationServicesJumpNeedsManual = true
        let manual = L10n.tr("pip.jump.manual")
        if isLocationRefreshGuideActive || isRestoreRefreshGuideActive {
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 1,
                headline: L10n.tr("pip.step1.headline"),
                subtitle: manual
            )
        }
        UIApplication.shared.open(pendingLocationShortcut.installURL, options: [:]) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard let self, token == self.settingsJumpToken else { return }
                if UIApplication.shared.applicationState != .active { return }
                self.markLocationServicesJumpFailed()
            }
        }
    }

    public func openLocationServicesShortcutInstaller() {
        UIApplication.shared.open(LocationShortcutKind.services.installURL, options: [:], completionHandler: nil)
    }

    public func openAirplaneLocationShortcutInstaller() {
        UIApplication.shared.open(LocationShortcutKind.airplane.installURL, options: [:], completionHandler: nil)
    }

    private func markLocationServicesJumpFailed() {
        locationServicesJumpNeedsManual = true
        let manual = L10n.tr("pip.jump.manual")
        guard isLocationRefreshGuideActive || isRestoreRefreshGuideActive else { return }
        LocationRefreshPresenter.shared.updateLocationRefresh(
            step: 1,
            headline: L10n.tr("pip.step1.headline"),
            subtitle: manual
        )
    }

    /// Fresh location sample for the map. Does not start a spoof session or open Location Services.
    /// Idle requests take one sample and then stop, so later GPS callbacks do not move the map.
    public func refreshMapLocation(recenterWhenSampleArrives: Bool = false, neighborhood: MapNeighborhoodSpan? = nil) {
        if snapshot.isRunning {
            keepAlive.nudgeLocationSubscription()
            return
        }
        pendingExplicitMapLocationSample = true
        pendingExplicitMapRecenter = recenterWhenSampleArrives
        if let neighborhood {
            pendingCameraNeighborhood = neighborhood
        }
        coreLocation.requestOneShot()
    }

    public func beginFollowingRealLocation() {
        guard !snapshot.isRunning else { return }
        userChosePlaceAfterRestore = false
        isViewingSelection = false
        isFollowingRealLocation = true
        pendingExplicitMapLocationSample = true
        pendingExplicitMapRecenter = true
        if let fix = freshRealTelemetry() {
            adoptRealPlace(fix, recenter: true, replaceCard: true)
        }
        coreLocation.requestOneShot()
    }

    public func userPannedMap() {
        guard isFollowingRealLocation else { return }
        isFollowingRealLocation = false
        resumeMapFollowOnForeground = false
        pendingExplicitMapRecenter = false
        if !snapshot.isRunning, !isRestoringRealLocation {
            coreLocation.stopMapFollow()
        }
    }

    private func pauseMapFollowForBackground() {
        guard isFollowingRealLocation, !snapshot.isRunning, !isRestoringRealLocation else { return }
        coreLocation.stopMapFollow()
    }

    private func freshRealTelemetry(maxAge: TimeInterval = 45) -> LiveLocationTelemetry? {
        guard let latest = coreLocation.latest,
              latest.isProducedByAccessory != true,
              latest.latitude.isFinite,
              latest.longitude.isFinite,
              abs(latest.timestamp.timeIntervalSinceNow) < maxAge else { return nil }
        return latest
    }

    private func noteRealFix(_ telemetry: LiveLocationTelemetry) {
        guard !snapshot.isRunning, telemetry.isProducedByAccessory != true else { return }
        guard abs(telemetry.timestamp.timeIntervalSinceNow) < 20 else { return }
        if isRestoringRealLocation {
            // Restore keeps the card on the recovering fix. The camera moves once restore confirms.
            adoptRealPlace(telemetry, recenter: false, replaceCard: !userChosePlaceAfterRestore)
            return
        }
        guard pendingExplicitMapLocationSample else { return }
        pendingExplicitMapLocationSample = false
        let recenter = pendingExplicitMapRecenter && isFollowingRealLocation
        pendingExplicitMapRecenter = false
        guard isFollowingRealLocation else { return }
        adoptRealPlace(telemetry, recenter: recenter, replaceCard: true)
    }

    /// Puts the last known real fix on the card as soon as restore starts, before the next GPS callback.
    private func publishKnownRealPlaceOnCard() {
        guard !userChosePlaceAfterRestore else { return }
        if let latest = coreLocation.latest,
           latest.isProducedByAccessory == false,
           abs(latest.timestamp.timeIntervalSinceNow) < 30,
           !coordinateIsSessionSpoof(latest.latitude, latest.longitude) {
            adoptRealPlace(latest, recenter: true, replaceCard: true)
            return
        }
        guard let real = realLocationBeforeSession ?? lastKnownRealLocation else { return }
        if coordinateIsSessionSpoof(real.latitude, real.longitude) { return }
        displayedUserMapCoordinate = toMapCoordinate(CLLocationCoordinate2D(latitude: real.latitude, longitude: real.longitude))
        realStatusFix = real
        isApplyingRealPlace = true
        selectWGSLocation(real, resolveAltitude: false)
        isApplyingRealPlace = false
        pendingCameraFocus = displayedUserMapCoordinate
    }

    private func adoptRealPlace(_ telemetry: LiveLocationTelemetry, recenter: Bool, replaceCard: Bool) {
        let coordinate = CLLocationCoordinate2D(latitude: telemetry.latitude, longitude: telemetry.longitude)
        displayedUserMapCoordinate = toMapCoordinate(coordinate)
        let loc = TargetLocation(latitude: telemetry.latitude, longitude: telemetry.longitude, altitude: telemetry.altitude)
        realStatusFix = loc
        if replaceCard {
            let movedFromGeocode: Double
            if let lat = lastGeocodedRealLatitude, let lon = lastGeocodedRealLongitude {
                movedFromGeocode = RouteGeometry.distanceMeters(
                    lat1: lat, lon1: lon, lat2: loc.latitude, lon2: loc.longitude
                )
            } else {
                movedFromGeocode = .greatestFiniteMagnitude
            }
            let cardMatchesFix = RouteGeometry.distanceMeters(
                lat1: targetLocation.latitude,
                lon1: targetLocation.longitude,
                lat2: loc.latitude,
                lon2: loc.longitude
            ) < 30
            if movedFromGeocode > 40 || !cardMatchesFix {
                lastGeocodedRealLatitude = loc.latitude
                lastGeocodedRealLongitude = loc.longitude
                isApplyingRealPlace = true
                selectWGSLocation(loc, resolveAltitude: false)
                isApplyingRealPlace = false
            } else {
                isApplyingRealPlace = true
                targetLocation = loc
                isApplyingRealPlace = false
            }
        }
        if recenter {
            pendingCameraFocus = displayedUserMapCoordinate
        }
    }

    /// Opens Reloc's own page in Settings so the user can change this app's location
    /// permission. This is not the Privacy & Security → Location Services jump.
    public func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - Places Management

    public var favoriteGroups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for fav in favorites {
            if let grp = fav.group?.trimmingCharacters(in: .whitespacesAndNewlines), !grp.isEmpty, seen.insert(grp).inserted {
                result.append(grp)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public func toggleFavoriteForInspected() {
        let loc = inspectedLocation
        if let idx = favorites.firstIndex(where: { abs($0.latitude - loc.latitude) < 1e-4 && abs($0.longitude - loc.longitude) < 1e-4 }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(
                FavoriteLocation(
                    name: selectedPlaceName,
                    subtitle: selectedPlaceAddress,
                    latitude: loc.latitude,
                    longitude: loc.longitude,
                    altitude: loc.altitude
                ),
                at: 0
            )
        }
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func toggleFavorite(forRecent recent: RecentLocation) {
        if let idx = favorites.firstIndex(where: { abs($0.latitude - recent.latitude) < 1e-4 && abs($0.longitude - recent.longitude) < 1e-4 }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(
                FavoriteLocation(
                    name: recent.name,
                    subtitle: recent.subtitle,
                    latitude: recent.latitude,
                    longitude: recent.longitude,
                    altitude: recent.altitude
                ),
                at: 0
            )
        }
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func saveCurrentAsFavorite(name: String, group: String? = nil, note: String? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let loc = inspectedLocation
        favorites.insert(
            FavoriteLocation(
                name: trimmed,
                subtitle: selectedPlaceAddress,
                group: group,
                note: note,
                latitude: loc.latitude,
                longitude: loc.longitude,
                altitude: loc.altitude
            ),
            at: 0
        )
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func updateFavorite(
        id: UUID,
        name: String,
        subtitle: String?,
        group: String?,
        note: String?,
        latitude: Double,
        longitude: Double,
        altitude: Double
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              latitude.isFinite, longitude.isFinite, altitude.isFinite,
              (-90.0...90.0).contains(latitude),
              (-180.0...180.0).contains(longitude),
              let idx = favorites.firstIndex(where: { $0.id == id }) else { return }
        let cleanSubtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGroup = group?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites[idx] = FavoriteLocation(
            id: id,
            name: trimmed,
            subtitle: (cleanSubtitle?.isEmpty == false) ? cleanSubtitle : nil,
            group: (cleanGroup?.isEmpty == false) ? cleanGroup : nil,
            note: (cleanNote?.isEmpty == false) ? cleanNote : nil,
            latitude: latitude,
            longitude: longitude,
            altitude: min(50_000.0, max(-500.0, altitude))
        )
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func renameFavorite(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = favorites.firstIndex(where: { $0.id == id }) else { return }
        favorites[idx].name = trimmed
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func deleteFavorite(at offsets: IndexSet) {
        favorites.remove(atOffsets: offsets)
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func deleteFavorite(id: UUID) {
        favorites.removeAll { $0.id == id }
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func recordRecent(name: String, subtitle: String?, location: TargetLocation) {
        recents.removeAll {
            abs($0.latitude - location.latitude) < 1e-4 && abs($0.longitude - location.longitude) < 1e-4
        }
        recents.insert(
            RecentLocation(
                name: name.isEmpty ? String(format: "%.5f, %.5f", location.latitude, location.longitude) : name,
                subtitle: subtitle,
                latitude: location.latitude,
                longitude: location.longitude,
                altitude: location.altitude
            ),
            at: 0
        )
        if recents.count > 30 {
            recents = Array(recents.prefix(30))
        }
        store.saveRecents(recents)
    }

    public func deleteRecent(id: UUID) {
        recents.removeAll { $0.id == id }
        store.saveRecents(recents)
    }

    public func clearRecents() {
        recents.removeAll()
        store.saveRecents([])
    }

    public func clearLogs() {
        events.removeAll()
        Self.deletePersistedDiagnostics()
    }

    public func exportedLogsText() -> String {
        let formatter = ISO8601DateFormatter()
        return events.map { "[\(formatter.string(from: $0.timestamp))] \($0.detail)" }.joined(separator: "\n")
    }

    // MARK: - Shortcuts (App Intents) & URL Scheme Helpers

    public var isMFiSignerReady: Bool {
        mfiSigner != nil
    }

    public func refreshMFiCredentials() {
        mfiAvailability = store.activeMFiAvailability()
        if !snapshot.isRunning {
            mfiSigner = store.loadPreferredMFiSigner()
        }
    }

    public func importMFiFile(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
            let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
            if url.standardizedFileURL.path.hasPrefix(temporary) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let byteCount = (attributes?[.size] as? NSNumber)?.intValue
        if let byteCount, byteCount > MFiCredentialLogic.maxArchiveBytes {
            alertMessage = L10n.tr("mfi.error.too_large")
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            alertMessage = L10n.tr("mfi.error.unreadable")
            return
        }
        acceptMFiImport(data, filename: url.lastPathComponent)
    }

    public func importMFiPastedText(_ text: String) {
        acceptMFiImport(Data(text.utf8), filename: "pasted.pem")
    }

    public func clearPendingMFiImport() {
        pendingMFiCertificate = nil
        pendingMFiPrivateKey = nil
        mfiImportPendingCertificate = false
        mfiImportPendingPrivateKey = false
    }

    public func removeImportedMFiCredentials() {
        MFiImportedCredentialStore.delete()
        clearPendingMFiImport()
        refreshMFiCredentials()
    }

    private func acceptMFiImport(_ data: Data, filename: String) {
        do {
            let parts = try MFiCredentialLogic.extractParts(from: data, filename: filename)
            if let certificate = parts.certificateContainer {
                pendingMFiCertificate = certificate
                mfiImportPendingCertificate = true
            }
            if let privateKey = parts.privateKeyPKCS8 {
                pendingMFiPrivateKey = privateKey
                mfiImportPendingPrivateKey = true
            }
            guard let certificate = pendingMFiCertificate, let privateKey = pendingMFiPrivateKey else {
                alertMessage = L10n.tr(parts.privateKeyPKCS8 == nil ? "mfi.pending.certificate" : "mfi.pending.key")
                return
            }
            try commitImportedMFi(certificate: certificate, privateKey: privateKey)
        } catch let error as MFiCredentialValidationError {
            alertMessage = mfiValidationMessage(error)
        } catch {
            alertMessage = L10n.tr("mfi.error.unreadable")
        }
    }

    private func commitImportedMFi(certificate: Data, privateKey: Data) throws {
        let validated = try MFiCredentialLogic.validate(
            certificateContainer: certificate,
            privateKey: privateKey
        )
        guard (try? RLMFiSigner(
            certificateData: validated.certificateContainer,
            privateKeyData: validated.privateKeyPKCS8
        )) != nil else {
            alertMessage = L10n.tr("mfi.error.mismatch")
            return
        }
        do {
            try MFiImportedCredentialStore.save(
                certificate: validated.certificateContainer,
                privateKey: validated.privateKeyPKCS8
            )
        } catch {
            alertMessage = L10n.tr("mfi.error.keychain")
            return
        }
        clearPendingMFiImport()
        refreshMFiCredentials()
        RelocTheme.hapticSuccess()
        alertMessage = L10n.tr("mfi.import.success")
    }

    private func mfiValidationMessage(_ error: MFiCredentialValidationError) -> String {
        switch error {
        case .empty:
            return L10n.tr("mfi.error.empty")
        case .tooLarge:
            return L10n.tr("mfi.error.too_large")
        case .unreadable:
            return L10n.tr("mfi.error.unreadable")
        case .notCertificate:
            return L10n.tr("mfi.error.not_certificate")
        case .noLeaf:
            return L10n.tr("mfi.error.no_leaf")
        case .multipleMatchingLeaves:
            return L10n.tr("mfi.error.multiple")
        case .notP256PrivateKey:
            return L10n.tr("mfi.error.not_p256")
        case .encryptedPrivateKey:
            return L10n.tr("mfi.error.encrypted")
        case .keyMismatch:
            return L10n.tr("mfi.error.mismatch")
        case .incomplete:
            return L10n.tr("mfi.error.incomplete")
        case .ambiguous:
            return L10n.tr("mfi.error.ambiguous")
        }
    }

    /// Tears down an active session cleanly without launching real-GPS recovery so a Shortcut
    /// can immediately switch from a route/joystick session to a fixed favorite or another route.
    private func stopSessionForImmediateSwitch() async {
        guard snapshot.isRunning else { return }
        cancelTriggerTasks()
        if isLocationRefreshGuideActive || isRestoreRefreshGuideActive {
            isLocationRefreshGuideActive = false
            isRestoreRefreshGuideActive = false
            LocationRefreshPresenter.shared.teardown()
        }
        let activeSession = session
        session = nil
        pendingBackgroundSnapshot = nil
        pendingBackgroundTrajectoryProgress = nil
        pendingBackgroundJoystickProgress = nil
        isRouteSessionActive = false
        trajectoryProgress = nil
        isJoystickSessionActive = false
        joystickProgress = nil
        joystickCruiseLocked = false
        activeSession?.stop()
        keepAlive.stop()
        coreLocation.setExternalFeedActive(false)
        snapshot.isRunning = false
        snapshot.activeSentences = []
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        pendingInAppLockGuide = false
        accessoryMatchSince = nil
        stableConfirmTask?.cancel()
        stableConfirmTask = nil
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        injectionPhase = .idle
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    /// Starts fixed-pin location injection (or live-updates coordinates if fixed mode is already active).
    public func startFixedLocationFromShortcut(
        wgsLocation: TargetLocation,
        name: String?,
        subtitle: String? = nil,
        resolveAltitude: Bool = false,
        showDistantGuide: Bool = true,
        jumpWhenDistant: Bool = true
    ) async {
        if snapshot.isRunning && !isRouteSessionActive && !isJoystickSessionActive {
            applyPlaceLabels(name: name, address: subtitle, location: wgsLocation)
            if placeLabelsNeedGeocode(for: wgsLocation) {
                reverseGeocode(wgsLocation: wgsLocation)
            }
            pendingLocation = wgsLocation
            applyPendingLocationUpdate()
            if resolveAltitude {
                resolveElevation(for: wgsLocation)
            }
            return
        }

        if snapshot.isRunning {
            await stopSessionForImmediateSwitch()
        }

        controlMode = .fixed
        pendingLocation = nil
        targetLocation = wgsLocation
        applyPlaceLabels(name: name, address: subtitle, location: wgsLocation)
        if placeLabelsNeedGeocode(for: wgsLocation) {
            reverseGeocode(wgsLocation: wgsLocation)
        }
        if resolveAltitude {
            resolveElevation(for: wgsLocation)
        }
        let wantsLockGuide = showDistantGuide || jumpWhenDistant
        pendingInAppLockGuide = wantsLockGuide
        pendingDistantRefreshAfterAuth = false
        pendingDistantRefreshSkipsSettingsJump = !jumpWhenDistant
        pendingDistantRefreshSkipsGuide = !showDistantGuide
        isFollowingRealLocation = false
        coreLocation.stopMapFollow()
        pendingCameraFocus = activeMapCoordinate
        start(mode: .send)
    }

    /// Route simulation is no longer offered. Callers receive `false` instead of starting a track.
    @discardableResult
    public func startSavedRouteFromShortcut(
        routeID: String? = nil,
        routeName: String? = nil,
        speedOverrideMps: Double? = nil
    ) async -> Bool {
        _ = (routeID, routeName, speedOverrideMps)
        return false
    }

    /// Selects the pin from a shared map link or pasted coordinate.
    /// Does not start spoofing. The user still taps 开始定位, or 修改定位 while a session is running.
    @discardableResult
    public func selectFromSharedLocationText(_ text: String) async -> Bool {
        guard let place = await MapLinkParser.resolve(text) else { return false }
        selectWGSLocation(
            TargetLocation(latitude: place.latitude, longitude: place.longitude, altitude: inspectedLocation.altitude),
            name: place.name,
            address: place.address,
            resolveAltitude: true
        )
        reverseGeocode(wgsLocation: TargetLocation(
            latitude: place.latitude,
            longitude: place.longitude,
            altitude: inspectedLocation.altitude
        ))
        pendingCameraFocus = pendingMapCoordinate ?? activeMapCoordinate
        return true
    }

    /// Starts a fixed pin from a shared map link or pasted coordinate.
    /// Until the accessory fix locks, this opens the same Location Services guide as an in-app start.
    public func startFromSharedLocationText(_ text: String) async {
        guard let place = await MapLinkParser.resolve(text) else {
            alertMessage = L10n.tr("maplink.error.unparsed")
            return
        }
        await startFixedLocationFromShortcut(
            wgsLocation: TargetLocation(latitude: place.latitude, longitude: place.longitude, altitude: inspectedLocation.altitude),
            name: place.name,
            subtitle: place.address,
            resolveAltitude: true
        )
        reverseGeocode(wgsLocation: TargetLocation(
            latitude: place.latitude,
            longitude: place.longitude,
            altitude: inspectedLocation.altitude
        ))
    }

    /// Waits briefly until iAP2 MFi authentication finishes (or session errors/stops) before
    /// launching the Location Services cache-refresh transition.
    public func waitForShortcutAuthReady(timeoutSeconds: TimeInterval = 2.5) async {
        let deadline = Date().addingTimeInterval(max(0.2, timeoutSeconds))
        while Date() < deadline {
            if !snapshot.isRunning || snapshot.lastError != nil || snapshot.authenticated {
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Handles incoming `.gpx` / `.json` backup files (from Files / AirDrop / "Open in Reloc") as well as
    /// `reloc://` URL commands:
    /// - `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0|1&refresh=0|1`
    /// - `reloc://route?id=...&name=...&speed=...&refresh=0|1`
    /// - `reloc://favorite?id=...&name=...&refresh=0|1`
    /// - `reloc://stop?refresh=0|1`
    /// - `reloc://refresh`
    public func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            Task { @MainActor [weak self] in
                self?.importIncomingFile(from: url)
            }
            return
        }
        if MapLinkParser.parse(url.absoluteString) != nil || MapLinkParser.looksLikeMapLink(url.absoluteString) {
            incomingURLTask?.cancel()
            incomingURLTask = Task { @MainActor [weak self] in
                await self?.startFromSharedLocationText(url.absoluteString)
            }
            return
        }
        guard url.scheme?.lowercased() == "reloc" else { return }
        let action = (url.host ?? "").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        func param(_ key: String) -> String? {
            queryItems.first(where: { $0.name.lowercased() == key })?.value
        }
        let autoRefresh = (param("refresh")?.lowercased() ?? "1") != "0"

        incomingURLTask?.cancel()
        incomingURLTask = Task { @MainActor [weak self] in
            guard let self else { return }
            switch action {
            case "stop":
                if self.snapshot.isRunning {
                    self.stopAndRestore()
                }
                if param("refresh")?.lowercased() == "1" {
                    self.launchOneTapRestoreRefresh()
                }
            case "refresh":
                if self.snapshot.isRunning {
                    self.launchOneTapLocationRefresh()
                } else {
                    self.launchOneTapRestoreRefresh()
                }
            case "start":
                guard let latStr = param("lat"), let lonStr = param("lon"),
                      let rawLat = Double(latStr), let rawLon = Double(lonStr),
                      rawLat.isFinite, rawLon.isFinite,
                      (-90.0...90.0).contains(rawLat),
                      (-180.0...180.0).contains(rawLon) else {
                    self.alertMessage = L10n.tr("intent.error.invalid_coordinate")
                    return
                }
                let isGCJ02 = (param("gcj02")?.lowercased() == "1" || param("gcj02")?.lowercased() == "true")
                let wgs: CLLocationCoordinate2D = isGCJ02
                    ? CoordinateTransform.gcj02ToWGS84(lat: rawLat, lon: rawLon)
                    : CLLocationCoordinate2D(latitude: rawLat, longitude: rawLon)
                let parsedAlt = param("alt").flatMap(Double.init).flatMap { $0.isFinite ? min(50_000.0, max(-500.0, $0)) : nil }
                let loc = TargetLocation(
                    latitude: wgs.latitude,
                    longitude: wgs.longitude,
                    altitude: parsedAlt ?? self.inspectedLocation.altitude
                )
                await self.startFixedLocationFromShortcut(
                    wgsLocation: loc,
                    name: param("name"),
                    subtitle: nil,
                    resolveAltitude: parsedAlt == nil,
                    showDistantGuide: autoRefresh,
                    jumpWhenDistant: autoRefresh
                )
            case "route":
                let speedOverride = param("speed").flatMap(Double.init)
                let started = await self.startSavedRouteFromShortcut(
                    routeID: param("id"),
                    routeName: param("name"),
                    speedOverrideMps: speedOverride
                )
                guard !Task.isCancelled else { return }
                if !started {
                    self.alertMessage = L10n.tr("intent.error.route_not_found")
                    return
                }
                if autoRefresh {
                    await self.waitForShortcutAuthReady(timeoutSeconds: 2.5)
                    guard !Task.isCancelled else { return }
                    if self.snapshot.isRunning {
                        self.launchOneTapLocationRefresh()
                    }
                }
            case "favorite":
                let idParam = param("id")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let nameParam = param("name")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasExplicitFilter = (idParam?.isEmpty == false) || (nameParam?.isEmpty == false)
                let fav: FavoriteLocation? = {
                    if let idStr = idParam, !idStr.isEmpty {
                        if let uuid = UUID(uuidString: idStr) {
                            return self.favorites.first(where: { $0.id == uuid })
                        }
                        return nil
                    }
                    if let name = nameParam, !name.isEmpty {
                        if let exact = self.favorites.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                            return exact
                        }
                        return self.favorites.first(where: { $0.name.localizedCaseInsensitiveContains(name) })
                    }
                    return self.favorites.first
                }()
                if let fav {
                    await self.startFixedLocationFromShortcut(
                        wgsLocation: TargetLocation(latitude: fav.latitude, longitude: fav.longitude, altitude: fav.altitude),
                        name: fav.name,
                        subtitle: fav.subtitle
                    )
                    guard !Task.isCancelled else { return }
                    if autoRefresh {
                        await self.waitForShortcutAuthReady(timeoutSeconds: 2.5)
                        guard !Task.isCancelled else { return }
                        if self.snapshot.isRunning {
                            self.launchOneTapLocationRefresh()
                        }
                    }
                } else if hasExplicitFilter {
                    self.alertMessage = L10n.tr("places.search.empty")
                }
            default:
                break
            }
        }
    }
}
