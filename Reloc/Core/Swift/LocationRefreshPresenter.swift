import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// Floating live guidance while switching system Location Services off and on.
@MainActor
final class LocationRefreshPresenter: NSObject, ObservableObject {
    static let shared = LocationRefreshPresenter()

    @Published private(set) var isSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isActive = false
    @Published private(set) var isPossible = false

    /// Called when the PiP guide closes, fails to start, or tears down so view-model refresh flags never stick.
    var onGuideClosed: (() -> Void)?
    /// Called once when the system PiP window actually starts, so a Settings jump is not fired into a transition.
    var onPictureInPictureDidStart: (() -> Void)?

    private var hostView: SampleBufferHostView?
    private var pipController: AVPictureInPictureController?
    private var possibleObserver: NSKeyValueObservation?
    private var dismissTimer: Timer?
    private var heartbeatTimer: Timer?
    private var resignObserver: NSObjectProtocol?
    private var guideWasPositioned = false
    private var guideDragOrigin: CGPoint = .zero
    private var userDismissedGuide = false
    private var closeButton: UIButton?

    private struct RenderCacheKey: Equatable {
        let outcome: Outcome
        let stepIndex: Int
        let headline: String
        let subtitle: String
        let countdownSeconds: Int?
        let languageCode: String
    }

    private static let sharedColorSpace = CGColorSpaceCreateDeviceRGB()

    private var stepIndex: Int = 1
    private var headline: String = L10n.tr("pip.preparing.headline")
    private var subtitle: String = L10n.tr("pip.preparing.subtitle")
    private var countdownSeconds: Int?
    private var outcome: Outcome = .inProgress
    private var frameCounter: Int64 = 0
    private var wantsAutoStart = false
    private var pixelBufferPool: CVPixelBufferPool?
    private var cachedRenderKey: RenderCacheKey?
    private var cachedPixelBuffer: CVPixelBuffer?
    private var cachedFormatDescription: CMVideoFormatDescription?

    enum Outcome: Equatable {
        case inProgress
        case succeeded
        case failed
    }

    private override init() {
        super.init()
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Must run inside willResignActive itself. A later Task runs after iOS has
            // already refused Picture in Picture, so the countdown stays on the map.
            MainActor.assumeIsolated {
                self?.promoteInlineGuideToPictureInPicture(becauseAppIsLeaving: true)
            }
        }
    }

    func startLocationRefreshGuide(countdownSeconds: Int = 7, isDistant: Bool = false) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        stopHeartbeat()

        let clampedSecs = max(3, min(30, countdownSeconds))
        self.stepIndex = 1
        self.headline = L10n.tr("pip.step1.headline")
        self.subtitle = isDistant
            ? L10n.format("pip.step1.distant_subtitle_seconds", clampedSecs)
            : L10n.format("pip.step1.subtitle_seconds", clampedSecs)
        self.countdownSeconds = nil
        self.outcome = .inProgress
        self.wantsAutoStart = true

        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isSupported = false
            wantsAutoStart = false
            onGuideClosed?()
            return
        }
        isSupported = true

        guard ensureControllerAttached() else {
            wantsAutoStart = false
            onGuideClosed?()
            return
        }
        configureAudioSession()
        enqueueCurrentFrame()
        startHeartbeat()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.armSystemOverlay()
        }
    }

    /// Prepares the inline countdown. System Picture in Picture stays off while Reloc
    /// is still the foreground app, so the map does not also show the video placeholder.
    func armSystemOverlay() {
        guard wantsAutoStart, outcome == .inProgress else { return }
        guard ensureControllerAttached() else { return }
        if let hostView, let window = hostView.window ?? Self.activeKeyWindow() {
            placeGuide(hostView, in: window)
            guideWasPositioned = true
            positionCloseButton()
        }
        configureAudioSession()
        enqueueCurrentFrame()
        pipController?.invalidatePlaybackState()
        promoteInlineGuideToPictureInPicture(becauseAppIsLeaving: false)
    }

    private func startHeartbeat() {
        stopHeartbeat()
        // Periodic lightweight frame refresh keeps the PiP sample-buffer pipeline alive across
        // longer 18–30s distant cache flushes and Step 3 lock waits.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.outcome == .inProgress, self.hostView != nil else { return }
                self.enqueueCurrentFrame()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    func updateLocationRefresh(step: Int, headline: String, subtitle: String, countdown: Int? = nil) {
        if self.outcome == .inProgress,
           self.stepIndex == step,
           self.headline == headline,
           self.subtitle == subtitle,
           self.countdownSeconds == countdown {
            return
        }
        self.stepIndex = step
        self.headline = headline
        self.subtitle = subtitle
        self.countdownSeconds = countdown
        self.outcome = .inProgress
        enqueueCurrentFrame()
    }

    func finishLocationRefresh(succeeded: Bool, message: String, headline: String? = nil) {
        stopHeartbeat()
        self.outcome = succeeded ? .succeeded : .failed
        self.stepIndex = succeeded ? 3 : self.stepIndex
        self.headline = headline ?? (succeeded ? L10n.tr("pip.finish.succeeded.headline") : L10n.tr("pip.finish.cancelled.headline"))
        self.subtitle = message
        self.countdownSeconds = nil
        self.wantsAutoStart = false
        enqueueCurrentFrame()

        dismissTimer?.invalidate()
        let dTimer = Timer(timeInterval: succeeded ? 1.0 : 2.5, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.teardown()
            }
        }
        RunLoop.main.add(dTimer, forMode: .common)
        dismissTimer = dTimer
    }

    func togglePiP() {
        guard let pip = pipController else {
            guard ensureControllerAttached() else { return }
            configureAudioSession()
            enqueueCurrentFrame()
            wantsAutoStart = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.tryStartPiPIfDesired()
            }
            return
        }
        if pip.isPictureInPictureActive {
            wantsAutoStart = false
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            configureAudioSession()
            pip.startPictureInPicture()
        } else {
            configureAudioSession()
            wantsAutoStart = true
            enqueueCurrentFrame()
        }
    }

    func teardown() {
        cleanupControllerResources(stopActivePiP: true)
    }

    private func cleanupControllerResources(stopActivePiP: Bool) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        stopHeartbeat()
        wantsAutoStart = false
        guideWasPositioned = false
        userDismissedGuide = false
        closeButton?.removeFromSuperview()
        closeButton = nil

        if let pip = pipController {
            pip.delegate = nil
            if stopActivePiP && pip.isPictureInPictureActive {
                pip.stopPictureInPicture()
            }
        }
        possibleObserver?.invalidate()
        possibleObserver = nil
        pipController = nil
        hostView?.removeFromSuperview()
        hostView = nil
        pixelBufferPool = nil
        cachedRenderKey = nil
        cachedPixelBuffer = nil
        cachedFormatDescription = nil
        isActive = false
        isPossible = false
        deactivateAudioSession()
    }

    // MARK: - Setup & Frame Rendering

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // Mix so the countdown does not interrupt other apps. Picture in Picture still starts
        // from willResignActive with canStartPictureInPictureAutomaticallyFromInline.
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func deactivateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // PiP used .moviePlayback. Hand the shared session back without stopping keep-alive audio.
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        if BackgroundKeepAlive.silentKeepAliveWanted {
            try? session.setActive(true)
        } else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        NotificationCenter.default.post(name: BackgroundKeepAlive.audioSessionReleased, object: nil)
    }

    @discardableResult
    private func ensureControllerAttached() -> Bool {
        guard let window = Self.activeKeyWindow() else { return false }

        if hostView == nil {
            let view = SampleBufferHostView(frame: .zero)
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = true
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleGuidePan(_:)))
            view.addGestureRecognizer(pan)
            window.addSubview(view)
            hostView = view
            let close = UIButton(type: .system)
            close.tintColor = .white
            close.backgroundColor = UIColor(white: 0.12, alpha: 0.92)
            close.layer.cornerRadius = 12
            let symbol = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
            close.setImage(symbol, for: .normal)
            close.accessibilityLabel = L10n.tr("common.close")
            close.addTarget(self, action: #selector(closeGuideTapped), for: .touchUpInside)
            window.addSubview(close)
            closeButton = close
        } else if hostView?.superview == nil {
            window.addSubview(hostView!)
        }
        if let hostView, !guideWasPositioned {
            placeGuide(hostView, in: window)
            guideWasPositioned = true
        }

        guard let displayLayer = hostView?.displayLayer else { return false }
        displayLayer.videoGravity = .resizeAspect
        configurePlaybackTimebase(on: displayLayer)
        positionCloseButton()

        if pipController == nil {
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: displayLayer,
                playbackDelegate: self
            )
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            // iOS starts this when Reloc actually leaves, which is the Settings handoff.
            // A manual start that waits until the app is already inactive never becomes possible.
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            controller.requiresLinearPlayback = true
            possibleObserver = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
                let possible = ctrl.isPictureInPicturePossible
                Task { @MainActor in
                    guard let self, self.pipController === ctrl else { return }
                    self.isPossible = possible
                    if possible {
                        self.tryStartPiPIfDesired()
                    }
                }
            }
            pipController = controller
        }
        return true
    }

    /// Compact card in the lower area, above the tab bar and away from a page's top controls.
    /// System PiP uses this rect as its source, then stays on screen over Settings.
    private func placeGuide(_ view: SampleBufferHostView, in window: UIWindow) {
        let width: CGFloat = min(210, window.bounds.width * 0.52)
        let height: CGFloat = width * 9 / 16
        let bottomLimit = window.bounds.height - (96 + window.safeAreaInsets.bottom) - height
        view.frame = CGRect(
            x: (window.bounds.width - width) / 2,
            y: bottomLimit,
            width: width,
            height: height
        )
        view.layer.cornerRadius = 18
        view.clipsToBounds = true
        view.alpha = (pipController?.isPictureInPictureActive == true) ? 0.01 : 1
        view.isUserInteractionEnabled = true
    }

    /// Keeps the in-app card after Picture in Picture stops and the lock is still unconfirmed.
    func restoreInlineGuideIfNeeded() {
        guard wantsAutoStart, outcome == .inProgress else { return }
        guard let window = Self.activeKeyWindow() else { return }
        if hostView == nil {
            guideWasPositioned = false
        }
        _ = ensureControllerAttached()
        if let hostView {
            if hostView.superview == nil {
                window.addSubview(hostView)
            }
            if !guideWasPositioned {
                placeGuide(hostView, in: window)
                guideWasPositioned = true
            }
            let pipActive = isActive && pipController?.isPictureInPictureActive == true
            hostView.alpha = pipActive ? 0.01 : 1
            closeButton?.isHidden = pipActive
            if !pipActive {
                positionCloseButton()
            }
        }
        if heartbeatTimer == nil {
            startHeartbeat()
        }
        enqueueCurrentFrame()
    }

    @objc private func handleGuidePan(_ pan: UIPanGestureRecognizer) {
        guard let view = hostView, let window = view.window else { return }
        if pan.state == .began {
            guideDragOrigin = view.frame.origin
        }
        let translation = pan.translation(in: window)
        var frame = view.frame
        frame.origin.x = guideDragOrigin.x + translation.x
        frame.origin.y = guideDragOrigin.y + translation.y
        let top = window.safeAreaInsets.top + 4
        let bottomLimit = window.bounds.height - (96 + window.safeAreaInsets.bottom) - frame.height
        frame.origin.x = min(max(8, frame.origin.x), window.bounds.width - frame.width - 8)
        frame.origin.y = min(max(top, frame.origin.y), max(top, bottomLimit))
        view.frame = frame
        guideWasPositioned = true
        positionCloseButton()
    }

    /// Dismisses the countdown card only. The location session keeps running.
    @objc private func closeGuideTapped() {
        userDismissedGuide = true
        wantsAutoStart = false
        let notify = onGuideClosed
        teardown()
        notify?()
    }

    private func positionCloseButton() {
        guard let close = closeButton, let host = hostView else { return }
        let size: CGFloat = 24
        close.frame = CGRect(x: host.frame.maxX - size - 6, y: host.frame.minY + 6, width: size, height: size)
        close.isHidden = isActive && pipController?.isPictureInPictureActive == true
    }

    private func configurePlaybackTimebase(on layer: AVSampleBufferDisplayLayer) {
        guard layer.controlTimebase == nil else { return }
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        )
        guard let timebase else { return }
        layer.controlTimebase = timebase
        CMTimebaseSetTime(timebase, time: .zero)
        CMTimebaseSetRate(timebase, rate: 1)
    }

    private func tryStartPiPIfDesired() {
        // Becoming possible while Reloc is still the foreground app must not open a second window.
        // The leave notification and the automatic-from-inline handoff start the one countdown.
        guard wantsAutoStart, UIApplication.shared.applicationState != .active else { return }
        promoteInlineGuideToPictureInPicture(becauseAppIsLeaving: true)
    }

    /// One countdown window. While Reloc is on screen the inline card is that window.
    /// System Picture in Picture starts as the app leaves, then the inline card hides
    /// so the map never also shows 「此视频正在画中画播放」.
    private func promoteInlineGuideToPictureInPicture(becauseAppIsLeaving: Bool) {
        guard becauseAppIsLeaving else { return }
        guard wantsAutoStart, outcome == .inProgress, let pip = pipController else { return }
        guard !pip.isPictureInPictureActive else { return }
        enqueueCurrentFrame()
        pip.invalidatePlaybackState()
        guard pip.isPictureInPicturePossible else { return }
        pip.startPictureInPicture()
    }

    private func enqueueCurrentFrame() {
        guard let displayLayer = hostView?.displayLayer else { return }
        if #available(iOS 17.0, *) {
            let renderer = displayLayer.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
            }
            guard let buffer = renderSampleBuffer() else { return }
            renderer.enqueue(buffer)
        } else {
            if displayLayer.status == .failed || displayLayer.requiresFlushToResumeDecoding {
                displayLayer.flush()
            }
            guard let buffer = renderSampleBuffer() else { return }
            displayLayer.enqueue(buffer)
        }
    }

    private func ensurePixelBufferPool(width: Int, height: Int) -> CVPixelBufferPool? {
        if let pixelBufferPool {
            return pixelBufferPool
        }
        let poolAttrs: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 3,
        ]
        let bufferAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &pool)
        guard status == kCVReturnSuccess else { return nil }
        pixelBufferPool = pool
        return pool
    }

    private func renderSampleBuffer() -> CMSampleBuffer? {
        let width = 640
        let height = 360
        let key = RenderCacheKey(
            outcome: outcome,
            stepIndex: stepIndex,
            headline: headline,
            subtitle: subtitle,
            countdownSeconds: countdownSeconds,
            languageCode: L10n.currentLanguage.rawValue
        )

        let pb: CVPixelBuffer
        let format: CMVideoFormatDescription

        if key == cachedRenderKey, let cachedPixelBuffer, let cachedFormatDescription {
            pb = cachedPixelBuffer
            format = cachedFormatDescription
        } else {
        do {
            var pixelBuffer: CVPixelBuffer?
            let status: CVReturn
            if let pool = ensurePixelBufferPool(width: width, height: height) {
                status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            } else {
                let attrs: [CFString: Any] = [
                    kCVPixelBufferCGImageCompatibilityKey: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                    kCVPixelBufferIOSurfacePropertiesKey: [:],
                ]
                status = CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    attrs as CFDictionary,
                    &pixelBuffer
                )
            }
            guard status == kCVReturnSuccess, let newPB = pixelBuffer else { return nil }

            CVPixelBufferLockBaseAddress(newPB, [])
            let drewSuccessfully: Bool = {
                defer { CVPixelBufferUnlockBaseAddress(newPB, []) }
                guard let base = CVPixelBufferGetBaseAddress(newPB) else { return false }
                let bytesPerRow = CVPixelBufferGetBytesPerRow(newPB)
                let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

                guard let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: Self.sharedColorSpace,
                    bitmapInfo: bitmapInfo
                ) else { return false }

                // Flip coordinates so UIKit/NSString drawing is upright
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1.0, y: -1.0)

                UIGraphicsPushContext(ctx)
                drawCard(in: CGRect(x: 0, y: 0, width: width, height: height))
                UIGraphicsPopContext()
                return true
            }()
            guard drewSuccessfully else { return nil }

            var formatDesc: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: newPB,
                formatDescriptionOut: &formatDesc
            ) == noErr, let newFormat = formatDesc else { return nil }

            pb = newPB
            format = newFormat
            cachedRenderKey = key
            cachedPixelBuffer = newPB
            cachedFormatDescription = newFormat
        }
        }

        frameCounter += 1
        // Match the layer timebase. A private frame counter lags the host clock, so the
        // system PiP window stalls and draws the "video is playing" placeholder instead
        // of these countdown frames.
        let presentation = hostView?.displayLayer.controlTimebase.map { CMTimebaseGetTime($0) }
            ?? CMTime(value: frameCounter, timescale: 30)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 2),
            presentationTimeStamp: presentation,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sb = sampleBuffer else { return nil }
        return sb
    }

    private func drawCard(in rect: CGRect) {
        let sx = rect.width / 360
        let sy = rect.height / 200
        func px(_ x: CGFloat) -> CGFloat { x * sx }
        func py(_ y: CGFloat) -> CGFloat { y * sy }
        func font(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size * min(sx, sy), weight: .semibold) }
        // Dark sleek surface gradient
        let bgColors: [CGColor]
        switch outcome {
        case .inProgress:
            bgColors = [
                UIColor(red: 0.08, green: 0.10, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.05, green: 0.06, blue: 0.11, alpha: 1).cgColor,
            ]
        case .succeeded:
            bgColors = [
                UIColor(red: 0.05, green: 0.22, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.04, green: 0.13, blue: 0.10, alpha: 1).cgColor,
            ]
        case .failed:
            bgColors = [
                UIColor(red: 0.24, green: 0.08, blue: 0.09, alpha: 1).cgColor,
                UIColor(red: 0.14, green: 0.05, blue: 0.06, alpha: 1).cgColor,
            ]
        }

        if let ctx = UIGraphicsGetCurrentContext(),
           let grad = CGGradient(colorsSpace: Self.sharedColorSpace, colors: bgColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
        }

        // Top accent bar
        let accentColor: UIColor
        switch outcome {
        case .inProgress:
            accentColor = UIColor(red: 0.30, green: 0.56, blue: 1.0, alpha: 1)
        case .succeeded:
            accentColor = UIColor(red: 0.16, green: 0.82, blue: 0.54, alpha: 1)
        case .failed:
            accentColor = UIColor(red: 0.96, green: 0.34, blue: 0.34, alpha: 1)
        }
        accentColor.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: rect.width, height: py(5)))

        let isRTL = L10n.isRTL
        let writingDirection: NSWritingDirection = isRTL ? .rightToLeft : .leftToRight

        // Header badge
        let dotRect = CGRect(x: isRTL ? rect.width - px(28) : px(14), y: py(16), width: px(8), height: px(8))
        UIBezierPath(ovalIn: dotRect).fill()

        let headerPara = NSMutableParagraphStyle()
        headerPara.alignment = isRTL ? .right : .left
        headerPara.baseWritingDirection = writingDirection
        headerPara.lineBreakMode = .byTruncatingTail

        let headerText = L10n.tr("pip.header") as NSString
        headerText.draw(
            in: CGRect(x: isRTL ? px(12) : px(28), y: py(12), width: rect.width - px(40), height: py(22)),
            withAttributes: [
                .font: font(13),
                .foregroundColor: UIColor.white.withAlphaComponent(0.88),
                .paragraphStyle: headerPara,
            ]
        )

        // Trailing countdown or step pill
        if outcome == .inProgress {
            let statusBadge = L10n.format("pip.step_badge", stepIndex) as NSString
            let badgePara = NSMutableParagraphStyle()
            badgePara.alignment = isRTL ? .left : .right
            badgePara.baseWritingDirection = writingDirection
            statusBadge.draw(
                in: CGRect(x: px(12), y: py(12), width: rect.width - px(24), height: py(22)),
                withAttributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 12 * min(sx, sy), weight: .semibold),
                    .foregroundColor: accentColor,
                    .paragraphStyle: badgePara,
                ]
            )
        }

        // Subtle divider
        UIColor.white.withAlphaComponent(0.12).setFill()
        UIRectFill(CGRect(x: px(12), y: py(40), width: rect.width - px(24), height: max(1, py(1))))

        if let secs = countdownSeconds {
            let text = (secs > 0 ? L10n.format("pip.countdown.seconds", secs) : L10n.tr("pip.countdown.now")) as NSString
            let bigPara = NSMutableParagraphStyle()
            bigPara.alignment = .center
            bigPara.baseWritingDirection = writingDirection
            let bigAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: (secs > 0 ? 42 : 28) * min(sx, sy), weight: .bold),
                .foregroundColor: secs > 0
                    ? UIColor(red: 1.0, green: 0.80, blue: 0.28, alpha: 1)
                    : UIColor(red: 0.16, green: 0.86, blue: 0.56, alpha: 1),
                .paragraphStyle: bigPara,
            ]
            text.draw(
                in: CGRect(x: px(12), y: py(secs > 0 ? 48 : 58), width: rect.width - px(24), height: py(secs > 0 ? 70 : 52)),
                withAttributes: bigAttrs
            )

            let hint = subtitle as NSString
            let hintPara = NSMutableParagraphStyle()
            hintPara.alignment = .center
            hintPara.lineBreakMode = .byWordWrapping
            hintPara.baseWritingDirection = writingDirection
            let hintAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 12 * min(sx, sy), weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.82),
                .paragraphStyle: hintPara,
            ]
            hint.draw(
                in: CGRect(x: px(12), y: py(122), width: rect.width - px(24), height: py(64)),
                withAttributes: hintAttrs
            )
        } else {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = isRTL ? .right : .left
            paragraph.baseWritingDirection = writingDirection

            (headline as NSString).draw(
                in: CGRect(x: px(12), y: py(50), width: rect.width - px(24), height: py(40)),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 16 * min(sx, sy), weight: .bold),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: paragraph,
                ]
            )

            let subPara = NSMutableParagraphStyle()
            subPara.lineSpacing = 4
            subPara.alignment = isRTL ? .right : .left
            subPara.baseWritingDirection = writingDirection
            (subtitle as NSString).draw(
                in: CGRect(x: px(12), y: py(94), width: rect.width - px(24), height: py(90)),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 12 * min(sx, sy), weight: .medium),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.76),
                    .paragraphStyle: subPara,
                ]
            )
        }
    }

    private static func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first
    }
}

extension LocationRefreshPresenter: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            guard pictureInPictureController === self.pipController else { return }
            self.isActive = true
            // The system placeholder is drawn on the source view. Hide that view so only
            // the floating countdown remains. The view stays in the window so PiP can keep reading it.
            // Alpha 0 drops the layer out of the PiP source. A near-zero alpha hides the
            // system placeholder without detaching the countdown frames.
            self.hostView?.alpha = 0.01
            self.closeButton?.isHidden = true
            let callback = self.onPictureInPictureDidStart
            self.onPictureInPictureDidStart = nil
            callback?()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            guard pictureInPictureController === self.pipController else { return }
            self.isActive = false
            if !self.userDismissedGuide && self.outcome == .inProgress && self.wantsAutoStart {
                self.restoreInlineGuideIfNeeded()
                return
            }
            self.cleanupControllerResources(stopActivePiP: false)
            self.onGuideClosed?()
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            guard pictureInPictureController === self.pipController else { return }
            self.isActive = false
            if self.outcome == .inProgress && self.wantsAutoStart {
                self.restoreInlineGuideIfNeeded()
                return
            }
            self.cleanupControllerResources(stopActivePiP: false)
            self.onGuideClosed?()
        }
    }
}

extension LocationRefreshPresenter: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        Task { @MainActor in
            guard pictureInPictureController === self.pipController else { return }
            self.enqueueCurrentFrame()
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

private final class SampleBufferHostView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }
}
