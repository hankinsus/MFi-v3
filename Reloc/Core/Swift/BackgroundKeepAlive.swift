import AVFoundation
import CoreLocation
import Foundation
import UIKit

/// Keeps Reloc alive in the background via CoreLocation (`UIBackgroundModes: location` plus
/// `CLBackgroundActivitySession` on iOS 17+) and a volume-0 playback loop (`UIBackgroundModes: audio`).
/// The loop starts with the spoof session, mixes with other apps, and is not a Picture in Picture source.
/// It keeps playing across foreground and background until the session ends or location is restored.
@MainActor
public final class BackgroundKeepAlive: NSObject, CLLocationManagerDelegate {
    private final class TaskIDBox: @unchecked Sendable {
        var id: UIBackgroundTaskIdentifier = .invalid
    }

    private let locationManager = CLLocationManager()
    private var backgroundActivitySession: AnyObject?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private nonisolated(unsafe) var backgroundTaskBox: TaskIDBox?
    private nonisolated(unsafe) var watchdogTimer: DispatchSourceTimer?
    private var isActive = false
    private var locationSubscriptionActive = false
    private var isLocationUpdating = false
    private var keepTransientTaskActive = false
    private var observersInstalled = false
    private var hasRequestedAlwaysUpgrade = false
    private var lastAuthStatus: CLAuthorizationStatus?
    private var lastRefreshToggleAt: TimeInterval = 0
    private var lastLocationCallbackAt: TimeInterval = 0
    private var subscriptionActivatedAt: TimeInterval = 0
    public private(set) var showsBackgroundIndicator: Bool = true

    public var onDiagnostic: ((String, [String: Any]) -> Void)?
    /// When false, status snapshots are not built or delivered. Location keep-alive is unchanged.
    public var recordsDiagnostics = true {
        didSet { syncAudioLoopWatch() }
    }
    public var onLocationUpdate: ((CLLocation) -> Void)?
    public var onAuthorizationChange: ((CLAuthorizationStatus, CLAccuracyAuthorization) -> Void)?
    public var onForegroundResume: (() -> Void)?

    /// Posted after the countdown guide releases the shared audio session.
    public static let audioSessionReleased = Notification.Name("RelocSilentKeepAlive.audioSessionReleased")
    /// True while a spoof session wants the volume-0 keep-alive loop.
    public private(set) static var silentKeepAliveWanted = false
    private var silentPlayer: AVAudioPlayer?
    /// True for the whole spoof session. Foreground and background do not clear it.
    private var silentAudioWanted = false
    private var audioLoopWatch: Timer?
    private var lastAudioSampleTime: TimeInterval = 0
    private var preparingSilentAudio = false
    private var silentAudioToken = 0
    private var silentAudioRetryScheduled = false
    nonisolated private static let loopDuration: TimeInterval = 1_800
    nonisolated private static let loopSampleRate = 8_000
    nonisolated private static let loopFileLock = NSLock()

    public var authorizationStatus: CLAuthorizationStatus {
        locationManager.authorizationStatus
    }

    public var accuracyAuthorization: CLAccuracyAuthorization {
        locationManager.accuracyAuthorization
    }

    public override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.activityType = .otherNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        watchdogTimer?.cancel()
        if let box = backgroundTaskBox, box.id != .invalid {
            let oldID = box.id
            box.id = .invalid
            DispatchQueue.main.async {
                UIApplication.shared.endBackgroundTask(oldID)
            }
        }
    }

    private static var monotonicNow: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    /// Arms a short-lived OS background task before iAP2 auth completes so we don't wake internal GPS
    /// early and poison `locationd`'s fusion cache, while still surviving an immediate app switch.
    public func prepareForSession() {
        isActive = true
        locationSubscriptionActive = false
        keepTransientTaskActive = true
        lastAuthStatus = locationManager.authorizationStatus
        lastLocationCallbackAt = 0
        subscriptionActivatedAt = 0
        installObserversIfNeeded()
        silentAudioWanted = true
        Self.silentKeepAliveWanted = true
        if !LocationRefreshPresenter.shared.isActive {
            startSilentAudio()
        }

        renewBackgroundTask(name: "Reloc.SessionStartup")
        startWatchdog()
        emitStatus("keepalive_prepared")
    }

    /// Activates the navigation-grade CoreLocation subscription to trigger iAP2 `0xFFFA` immediately
    /// and sustain multi-hour background execution without any audio playback.
    public func activateLocationSubscription(forceRestart: Bool = true) {
        guard isActive else { return }
        locationSubscriptionActive = true
        keepTransientTaskActive = false
        if subscriptionActivatedAt == 0 {
            subscriptionActivatedAt = Self.monotonicNow
        }
        let inBackground = UIApplication.shared.applicationState == .background
        // Never tear down an active CoreLocation assertion while in the background;
        // dropping it surrenders our only background execution grant and causes OS suspension.
        let safeForceRestart = forceRestart && !inBackground
        if inBackground && isLocationUpdating {
            nudgeLocationSubscription()
        } else {
            startBackgroundLocation(forceRestart: safeForceRestart)
        }
        emitStatus("keepalive_location_activated")
    }

    /// Gently nudges `locationd` to re-evaluate the external MFi GPS provider without stopping
    /// updates or invalidating `CLBackgroundActivitySession` (prevents spurious `0xFFFC` drops).
    public func nudgeLocationSubscription() {
        guard isActive else { return }
        locationSubscriptionActive = true
        let status = locationManager.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else {
            startBackgroundLocation(forceRestart: false)
            return
        }
        startBackgroundActivitySessionIfAvailable()
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.showsBackgroundLocationIndicator = showsBackgroundIndicator
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.isActive, self.locationSubscriptionActive else { return }
            let currentStatus = self.locationManager.authorizationStatus
            guard currentStatus == .authorizedAlways || currentStatus == .authorizedWhenInUse else { return }
            self.locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.locationManager.startUpdatingLocation()
            self.isLocationUpdating = true
            self.emitStatus("keepalive_location_nudged")
        }
    }

    /// Forces a hard restart of CoreLocation subscription in the foreground only.
    /// While in the background, degrades to a non-destructive accuracy nudge so iOS never
    /// suspends the process for dropping its sole background location assertion.
    public func pulseLocationSubscription() {
        guard isActive else { return }
        locationSubscriptionActive = true
        if UIApplication.shared.applicationState == .background {
            nudgeLocationSubscription()
            return
        }
        renewBackgroundTask(name: "Reloc.LocationPulse")
        locationManager.stopUpdatingLocation()
        isLocationUpdating = false
        invalidateBackgroundActivitySession()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isActive, self.locationSubscriptionActive else { return }
            self.startBackgroundLocation(forceRestart: false)
            self.emitStatus("keepalive_location_pulsed")
        }
    }

    /// Acquires a bounded OS background task (~25–30s) before jumping to iOS Settings to toggle
    /// global Location Services OFF for 7 seconds (coupled with active PiP, this bridges the brief
    /// window where Location Services is disabled without ever playing silent audio).
    public func beginTransientBackgroundBridge(reason: String = "Reloc.LocationRefresh") {
        guard isActive else { return }
        keepTransientTaskActive = true
        renewBackgroundTask(name: reason)
        emitStatus("keepalive_bridge_armed")
    }

    /// Releases any temporary background task bridge once Location Services & accessory lock recover.
    public func endTransientBackgroundBridge() {
        keepTransientTaskActive = false
        if isLocationUpdating {
            endBackgroundTask()
        }
    }

    public func stop() {
        isActive = false
        locationSubscriptionActive = false
        isLocationUpdating = false
        keepTransientTaskActive = false
        lastLocationCallbackAt = 0
        subscriptionActivatedAt = 0
        stopWatchdog()

        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false

        invalidateBackgroundActivitySession()
        endBackgroundTask()
        silentAudioWanted = false
        Self.silentKeepAliveWanted = false
        silentAudioRetryScheduled = false
        stopSilentAudio(deactivateSession: true)
    }

    /// Call after global Location Services is toggled OFF -> ON (e.g. `0xFFFC` -> `0xFFFA`),
    /// because turning Location Services off invalidates the previous `CLBackgroundActivitySession`.
    public func refreshAfterLocationToggle() {
        guard isActive else { return }
        let status = locationManager.authorizationStatus
        // Ignore early 0xFFFA callbacks while CoreLocation still reports denied/restricted;
        // restarting CLBackgroundActivitySession before authorization recovers causes a 0xFFFC/0xFFFA bounce loop.
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return }
        let now = Self.monotonicNow
        guard now - lastRefreshToggleAt >= 1.5 else { return }
        lastRefreshToggleAt = now
        let inBackground = UIApplication.shared.applicationState == .background
        // Avoid tearing down an existing CLBackgroundActivitySession while in the background.
        // If Location Services was previously disabled, authorization recovery recreates it.
        if !inBackground {
            invalidateBackgroundActivitySession()
        }
        startBackgroundActivitySessionIfAvailable()
        startBackgroundLocation(forceRestart: false)
        if isLocationUpdating {
            locationManager.startUpdatingLocation()
        }
        emitStatus("keepalive_refreshed")
    }

    /// Enables or disables the system Dynamic Island / status bar background location indicator.
    /// When disabled, avoids holding `CLBackgroundActivitySession` (which forces the blue pill on iOS 17+)
    /// and sets `showsBackgroundLocationIndicator = false` (fully hidden when Always permission is granted).
    public func setBackgroundIndicatorEnabled(_ enabled: Bool) {
        guard showsBackgroundIndicator != enabled else { return }
        showsBackgroundIndicator = enabled
        guard isActive, locationSubscriptionActive else {
            if !enabled {
                locationManager.showsBackgroundLocationIndicator = false
                if locationManager.authorizationStatus == .authorizedAlways {
                    invalidateBackgroundActivitySession()
                }
            }
            return
        }
        locationManager.showsBackgroundLocationIndicator = enabled
        if enabled {
            startBackgroundActivitySessionIfAvailable()
        } else {
            let status = locationManager.authorizationStatus
            // When In Use, dropping CLBackgroundActivitySession suspends background location.
            // Only an Always grant may release that session when the indicator is turned off.
            if status == .authorizedAlways {
                invalidateBackgroundActivitySession()
            } else {
                startBackgroundActivitySessionIfAvailable()
            }
            if status == .authorizedAlways || status == .authorizedWhenInUse {
                locationManager.allowsBackgroundLocationUpdates = true
                locationManager.pausesLocationUpdatesAutomatically = false
                locationManager.showsBackgroundLocationIndicator = false
                locationManager.startUpdatingLocation()
                isLocationUpdating = true
            }
        }
        emitStatus("keepalive_indicator_updated")
    }

    // MARK: - Background Location Keep-Alive

    private func startBackgroundActivitySessionIfAvailable() {
        let status = locationManager.authorizationStatus
        if !showsBackgroundIndicator && status == .authorizedAlways {
            invalidateBackgroundActivitySession()
            return
        }
        if #available(iOS 17.0, *), backgroundActivitySession == nil {
            backgroundActivitySession = CLBackgroundActivitySession()
        }
    }

    private func invalidateBackgroundActivitySession() {
        if #available(iOS 17.0, *) {
            (backgroundActivitySession as? CLBackgroundActivitySession)?.invalidate()
        }
        backgroundActivitySession = nil
    }

    private func startBackgroundLocation(forceRestart: Bool = false) {
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestAlwaysAuthorization()
        } else if status == .authorizedWhenInUse, !hasRequestedAlwaysUpgrade {
            hasRequestedAlwaysUpgrade = true
            locationManager.requestAlwaysAuthorization()
        }

        if forceRestart {
            locationManager.stopUpdatingLocation()
            isLocationUpdating = false
            invalidateBackgroundActivitySession()
        }

        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            return
        }

        startBackgroundActivitySessionIfAvailable()
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.activityType = .otherNavigation
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.showsBackgroundLocationIndicator = showsBackgroundIndicator
        if !isLocationUpdating {
            locationManager.startUpdatingLocation()
            isLocationUpdating = true
            if subscriptionActivatedAt == 0 {
                subscriptionActivatedAt = Self.monotonicNow
            }
        }
    }

    private func emitStatus(_ event: String, appStateOverride: String? = nil) {
        guard recordsDiagnostics else { return }
        let statusName: String
        switch locationManager.authorizationStatus {
        case .authorizedAlways: statusName = "always"
        case .authorizedWhenInUse: statusName = "when_in_use"
        case .denied: statusName = "denied"
        case .restricted: statusName = "restricted"
        case .notDetermined: statusName = "not_determined"
        @unknown default: statusName = "unknown"
        }
        let appState = appStateOverride ?? (UIApplication.shared.applicationState == .background ? "background" : "foreground")
        onDiagnostic?(event, [
            "auth": statusName,
            "accuracy": locationManager.accuracyAuthorization == .fullAccuracy ? "full" : "reduced",
            "mode": "location_only",
            "indicator": showsBackgroundIndicator,
            "app_state": appState,
        ])
    }

    // MARK: - Transient Background Task & Low-Wakeup Health Watchdog

    private func renewBackgroundTask(name: String) {
        let previousBox = backgroundTaskBox
        let newBox = TaskIDBox()
        let newID = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // UIKit invokes the expiration handler synchronously on the main thread.
            MainActor.assumeIsolated {
                let expiredID = newBox.id
                guard expiredID != .invalid else { return }
                newBox.id = .invalid
                UIApplication.shared.endBackgroundTask(expiredID)
                if self?.backgroundTaskID == expiredID {
                    self?.backgroundTaskID = .invalid
                    self?.backgroundTaskBox = nil
                }
            }
        }
        if newID != .invalid {
            newBox.id = newID
            backgroundTaskID = newID
            backgroundTaskBox = newBox
            if let previousBox, previousBox.id != .invalid {
                let oldID = previousBox.id
                previousBox.id = .invalid
                if oldID != newID {
                    UIApplication.shared.endBackgroundTask(oldID)
                }
            }
        }
    }

    private func endBackgroundTask() {
        if let box = backgroundTaskBox, box.id != .invalid {
            let oldID = box.id
            box.id = .invalid
            UIApplication.shared.endBackgroundTask(oldID)
        } else if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
        }
        backgroundTaskBox = nil
        backgroundTaskID = .invalid
    }

    /// Low-wakeup 30s health check with generous 5s timer leeway so iOS coalesces CPU wakeups.
    /// Only touches `CLLocationManager` if updates genuinely stalled for > 25s or stopped.
    private func startWatchdog() {
        stopWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 30.0, repeating: 30.0, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.locationSubscriptionActive else { return }
                let status = self.locationManager.authorizationStatus
                guard status == .authorizedAlways || status == .authorizedWhenInUse else { return }

                let referenceTime = self.lastLocationCallbackAt > 0
                    ? self.lastLocationCallbackAt
                    : self.subscriptionActivatedAt
                let stalled = referenceTime > 0
                    && (Self.monotonicNow - referenceTime) >= 25.0
                if !self.isLocationUpdating {
                    self.startBackgroundLocation(forceRestart: false)
                    self.emitStatus("keepalive_location_restarted")
                } else if stalled {
                    self.nudgeLocationSubscription()
                    self.emitStatus("keepalive_location_stalled_nudged")
                }
            }
        }
        timer.resume()
        watchdogTimer = timer
    }

    private func stopWatchdog() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }

    private func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioSessionReleased),
            name: Self.audioSessionReleased,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    @objc private func handleDidEnterBackground() {
        guard isActive else { return }
        if locationSubscriptionActive {
            startBackgroundLocation(forceRestart: false)
        } else {
            renewBackgroundTask(name: "Reloc.BackgroundTransition")
        }
        emitStatus("app_background", appStateOverride: "background")
    }

    @objc private func handleWillEnterForeground() {
        guard isActive else { return }
        if locationSubscriptionActive {
            if backgroundActivitySession == nil {
                startBackgroundActivitySessionIfAvailable()
            }
            startBackgroundLocation(forceRestart: false)
            if !keepTransientTaskActive {
                endBackgroundTask()
            }
        }
        emitStatus("app_foreground", appStateOverride: "foreground")
        resumeSilentAudioIfNeeded()
        onForegroundResume?()
    }

    @objc private func handleAudioRouteChange() {
        resumeSilentAudioIfNeeded()
    }

    @objc private func handleMediaServicesReset() {
        silentPlayer = nil
        preparingSilentAudio = false
        resumeSilentAudioIfNeeded()
    }

    private func resumeSilentAudioIfNeeded() {
        guard isActive, silentAudioWanted else { return }
        guard silentPlayer?.isPlaying != true else { return }
        startSilentAudio()
    }

    @objc private func handleAudioSessionReleased() {
        guard isActive, silentAudioWanted else { return }
        startSilentAudio()
    }

    @objc private nonisolated func handleAudioInterruption(_ notification: Notification) {
        let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        Task { @MainActor in
            guard self.isActive else { return }
            guard let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let playing = self.silentPlayer?.isPlaying == true
            if type == .began {
                self.emitAudio("keepalive_audio_interrupted", reason: "began", playing: playing)
                return
            }
            guard type == .ended else { return }
            self.emitAudio("keepalive_audio_interrupted", reason: "ended", playing: playing)
            guard self.silentAudioWanted else { return }
            self.startSilentAudio()
        }
    }

    /// Volume 0, mixed with other apps, and not registered as Now Playing.
    /// The 30-minute file is written once, off the main thread, so 开始定位 does not build it inline.
    private func startSilentAudio() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            emitAudio("keepalive_audio_failed", reason: "session", playing: false)
            scheduleSilentAudioRetry()
            return
        }
        let wasPlaying = silentPlayer?.isPlaying == true
        if let silentPlayer {
            silentPlayer.volume = 0
            if !silentPlayer.isPlaying {
                silentPlayer.play()
                lastAudioSampleTime = silentPlayer.currentTime
                startAudioLoopWatch()
            }
            emitAudio(
                "keepalive_audio_started",
                reason: wasPlaying ? "already_playing" : "play",
                playing: silentPlayer.isPlaying
            )
            if !silentPlayer.isPlaying {
                scheduleSilentAudioRetry()
            }
            return
        }
        guard !preparingSilentAudio else { return }
        preparingSilentAudio = true
        let token = silentAudioToken
        Task.detached { [weak self] in
            let url = try? Self.ensureLoopFile()
            await MainActor.run {
                guard let self else { return }
                self.preparingSilentAudio = false
                guard self.silentAudioWanted, self.silentAudioToken == token else { return }
                guard let url else {
                    self.emitAudio("keepalive_audio_failed", reason: "file", playing: false)
                    return
                }
                self.playPreparedLoop(url)
            }
        }
    }

    private func playPreparedLoop(_ url: URL) {
        if silentPlayer == nil {
            silentPlayer = try? AVAudioPlayer(contentsOf: url)
            silentPlayer?.numberOfLoops = -1
            silentPlayer?.prepareToPlay()
        }
        silentPlayer?.volume = 0
        let wasPlaying = silentPlayer?.isPlaying == true
        if silentPlayer?.isPlaying != true {
            silentPlayer?.play()
            lastAudioSampleTime = silentPlayer?.currentTime ?? 0
            startAudioLoopWatch()
        }
        emitAudio(
            "keepalive_audio_started",
            reason: wasPlaying ? "already_playing" : "play",
            playing: silentPlayer?.isPlaying == true
        )
        if silentPlayer?.isPlaying != true {
            scheduleSilentAudioRetry()
        }
    }

    /// One delayed retry. A later route change or foreground return can try again.
    private func scheduleSilentAudioRetry() {
        guard silentAudioWanted, !silentAudioRetryScheduled else { return }
        silentAudioRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.silentAudioRetryScheduled = false
            guard self.silentAudioWanted, self.silentPlayer?.isPlaying != true else { return }
            self.startSilentAudio()
        }
    }

    private func stopSilentAudio(deactivateSession: Bool) {
        let wasPlaying = silentPlayer?.isPlaying == true
        silentAudioToken += 1
        preparingSilentAudio = false
        audioLoopWatch?.invalidate()
        audioLoopWatch = nil
        silentPlayer?.stop()
        silentPlayer = nil
        lastAudioSampleTime = 0
        emitAudio("keepalive_audio_stopped", reason: "session_end", playing: wasPlaying)
        guard deactivateSession else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func syncAudioLoopWatch() {
        guard recordsDiagnostics, silentPlayer?.isPlaying == true else {
            audioLoopWatch?.invalidate()
            audioLoopWatch = nil
            return
        }
        startAudioLoopWatch()
    }

    private func startAudioLoopWatch() {
        audioLoopWatch?.invalidate()
        audioLoopWatch = nil
        guard recordsDiagnostics else { return }
        // 12 seconds still lands inside the first 20 seconds after a 30-minute wrap.
        let timer = Timer(timeInterval: 12.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.noteAudioLoopBoundary()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        audioLoopWatch = timer
    }

    /// AVAudioPlayer does not post a per-loop callback. A backward jump in `currentTime`
    /// from the last minute of the 30-minute clip into the first 20 seconds is the wrap.
    /// A restart near the beginning does not match, so it is not logged as a loop.
    private func noteAudioLoopBoundary() {
        guard silentAudioWanted, let player = silentPlayer, player.isPlaying else { return }
        let now = player.currentTime
        if lastAudioSampleTime > Self.loopDuration - 60, now < 20 {
            emitAudio("keepalive_audio_looped", reason: "wrapped", playing: true)
        }
        lastAudioSampleTime = now
    }

    private func emitAudio(_ event: String, reason: String, playing: Bool) {
        guard recordsDiagnostics else { return }
        let appState = UIApplication.shared.applicationState == .background ? "background" : "foreground"
        onDiagnostic?(event, [
            "reason": reason,
            "playing": playing,
            "wanted": silentAudioWanted,
            "app_state": appState,
            "volume": 0,
            "mix_with_others": true,
        ])
    }

    /// Thirty minutes of 16-bit mono PCM at 8 kHz, written once into Caches.
    /// Frequency drifts 80–160 Hz and back, and amplitude rises from 0 to 48 and back to 0,
    /// so the loop join is a zero sample. Samples are written one second at a time.
    /// The player volume stays at 0.
    nonisolated private static func ensureLoopFile() throws -> URL {
        loopFileLock.lock()
        defer { loopFileLock.unlock() }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("reloc-keepalive-1800s.wav")
        let frameCount = Int(loopDuration) * loopSampleRate
        let dataSize = frameCount * 2
        let expected = 44 + dataSize
        if Self.byteCount(at: url) == expected {
            return url
        }
        try? FileManager.default.removeItem(at: url)
        FileManager.default.createFile(atPath: url.path, contents: wavHeader(dataSize: dataSize))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let centerFrequency = 120.0
        let frequencySwing = 40.0
        var bytes = [UInt8](repeating: 0, count: loopSampleRate * 2)
        for second in 0..<Int(loopDuration) {
            for index in 0..<loopSampleRate {
                let time = Double(second * loopSampleRate + index) / Double(loopSampleRate)
                let envelope = sin(Double.pi * time / loopDuration)
                let phase = 2 * Double.pi * (
                    centerFrequency * time
                        - frequencySwing * loopDuration / (2 * Double.pi) * cos(2 * Double.pi * time / loopDuration)
                        + frequencySwing * loopDuration / (2 * Double.pi)
                )
                let sample = UInt16(bitPattern: Int16((sin(phase) * 48.0 * envelope).rounded())).littleEndian
                bytes[index * 2] = UInt8(sample & 0xff)
                bytes[index * 2 + 1] = UInt8(sample >> 8)
            }
            try handle.write(contentsOf: Data(bytes))
        }
        guard Self.byteCount(at: url) == expected else {
            try? FileManager.default.removeItem(at: url)
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }

    nonisolated private static func byteCount(at url: URL) -> Int? {
        guard let raw = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] else { return nil }
        return (raw as? NSNumber).map { Int(truncating: $0) }
    }

    nonisolated private static func wavHeader(dataSize: Int) -> Data {
        var data = Data()
        func append32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func append16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append32(UInt32(36 + dataSize))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        append32(16)
        append16(1)
        append16(1)
        append32(UInt32(loopSampleRate))
        append32(UInt32(loopSampleRate * 2))
        append16(2)
        append16(16)
        data.append(contentsOf: "data".utf8)
        append32(UInt32(dataSize))
        return data
    }

    // MARK: - CLLocationManagerDelegate

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let newStatus = manager.authorizationStatus
        let newAccuracy = manager.accuracyAuthorization
        Task { @MainActor in
            self.onAuthorizationChange?(newStatus, newAccuracy)
            guard self.isActive else { return }
            let recovered = (self.lastAuthStatus == .denied || self.lastAuthStatus == .restricted)
                && (newStatus == .authorizedAlways || newStatus == .authorizedWhenInUse)
            self.lastAuthStatus = newStatus
            if newStatus == .denied || newStatus == .restricted {
                self.isLocationUpdating = false
                self.invalidateBackgroundActivitySession()
            } else if recovered {
                self.refreshAfterLocationToggle()
            } else if self.locationSubscriptionActive {
                self.startBackgroundLocation(forceRestart: false)
            }
        }
    }

    public nonisolated func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.isActive, self.locationSubscriptionActive else { return }
            self.isLocationUpdating = false
            self.startBackgroundLocation(forceRestart: false)
            self.emitStatus("keepalive_location_resumed_after_pause")
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.lastLocationCallbackAt = Self.monotonicNow
            if !self.keepTransientTaskActive && self.backgroundTaskID != .invalid {
                self.endBackgroundTask()
            }
            self.onLocationUpdate?(loc)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Ignore transient CoreLocation errors while background location keep-alive runs.
    }
}
