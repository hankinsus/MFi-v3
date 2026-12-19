import Foundation

/// What to do when the user moves the simulated fix.
///
/// `locationd`'s NMEA screener (commonly `CLNmeaScreener`) drops an accessory fix that
/// disagrees with a fresh Wi-Fi observation by more than about 15 km, and cell/LAC
/// observations can reject it at a wider radius. A path that walks from the real
/// position to the target does not cross that boundary: samples past the radius are
/// still rejected while the scan exists, and a speed the screener will believe
/// (road, rail, even an airliner) needs hours for a cross-country jump.
///
/// The useful app-side move is therefore not a geographic ramp. It is:
/// keep every live sample a valid fix (a quality-0 "void" sentence makes fusion
/// fall back to Wi-Fi/cell), re-establish the accessory link for a jump outside
/// the radius so the previous accepted sample is not the anchor, and warm up
/// at the destination like a receiver that just obtained a 3D fix.
public enum LongJumpStrategy: String, Equatable, Sendable {
    /// The step stays inside the screening radius. Stream it on the open session.
    case continuous
    /// The step leaves the screening radius. Reset the iAP2 link, then acquire there.
    case reestablishSession
}

/// Cold-start shape for the first samples after a long jump.
/// Quality stays 1 (autonomous GPS). Quality 0 is a void fix and drops accessory authority.
public struct NMEAAcquisitionProfile: Equatable, Sendable {
    public var fixQuality: Int
    public var satellites: Int
    public var hdop: Double

    public static let sampleCount = 6

    public static let settled = NMEAAcquisitionProfile(fixQuality: 1, satellites: 11, hdop: 0.7)

    public static func frame(sampleIndex: Int) -> NMEAAcquisitionProfile {
        switch sampleIndex {
        case ..<1:
            return NMEAAcquisitionProfile(fixQuality: 1, satellites: 6, hdop: 2.2)
        case 1:
            return NMEAAcquisitionProfile(fixQuality: 1, satellites: 7, hdop: 1.6)
        case 2:
            return NMEAAcquisitionProfile(fixQuality: 1, satellites: 8, hdop: 1.2)
        case 3:
            return NMEAAcquisitionProfile(fixQuality: 1, satellites: 9, hdop: 1.0)
        case 4:
            return NMEAAcquisitionProfile(fixQuality: 1, satellites: 10, hdop: 0.8)
        default:
            return settled
        }
    }
}

/// A Core Location sample may confirm a moved target only when it arrived after the update.
public enum TargetUpdateConfirmation {
    public static func sampleIsAfterUpdate(sampleTimestamp: Date, updatedAt: Date?) -> Bool {
        guard let updatedAt else { return true }
        return sampleTimestamp > updatedAt
    }
}

public enum ReportedFixRelation: String, Equatable, Sendable {
    /// Reported coordinate is close enough to the simulated target to count as locked.
    case matchesTarget
    /// Reported coordinate sits on the phone's real position while the target is outside the screening radius.
    case snappedToReal
    case elsewhere
}

public enum NMEASentenceError: Error, Equatable {
    case coordinateOutOfRange(Double)
}

/// Pure helpers for long-jump decisions and for building one consistent GGA/RMC pair.
public enum LongJumpPlanner {
    /// Same radius the UI already treats as `CLNmeaScreener`'s Wi-Fi corroboration limit.
    public static let screeningRadiusMeters: Double = 15_000

    public static func distanceMeters(
        fromLatitude: Double,
        fromLongitude: Double,
        toLatitude: Double,
        toLongitude: Double
    ) -> Double {
        guard fromLatitude.isFinite, fromLongitude.isFinite, toLatitude.isFinite, toLongitude.isFinite else {
            return .nan
        }
        let earthRadius = 6_371_000.0
        let rLat1 = fromLatitude * .pi / 180.0
        let rLat2 = toLatitude * .pi / 180.0
        let dLat = (toLatitude - fromLatitude) * .pi / 180.0
        let dLon = (toLongitude - fromLongitude) * .pi / 180.0
        let sinHalfLat = sin(dLat * 0.5)
        let sinHalfLon = sin(dLon * 0.5)
        let h = sinHalfLat * sinHalfLat + cos(rLat1) * cos(rLat2) * sinHalfLon * sinHalfLon
        return 2.0 * earthRadius * asin(min(1.0, sqrt(max(0.0, h))))
    }

    /// Speed implied by publishing `distanceMeters` over one sentence interval.
    /// A China→Tokyo step at 1 Hz is on the order of 2×10^6 m/s, which no screener speed gate can accept.
    /// Bridging that gap inside the gate would take hours, so strategy does not try.
    public static func impliedSpeedMps(distanceMeters: Double, intervalSeconds: TimeInterval) -> Double {
        guard distanceMeters.isFinite, distanceMeters >= 0, intervalSeconds.isFinite, intervalSeconds > 0.05 else {
            return .infinity
        }
        return distanceMeters / intervalSeconds
    }

    public static func strategy(
        fromLatitude: Double,
        fromLongitude: Double,
        toLatitude: Double,
        toLongitude: Double
    ) -> LongJumpStrategy {
        let distance = distanceMeters(
            fromLatitude: fromLatitude,
            fromLongitude: fromLongitude,
            toLatitude: toLatitude,
            toLongitude: toLongitude
        )
        guard distance.isFinite, distance > screeningRadiusMeters else { return .continuous }
        return .reestablishSession
    }

    /// Shortcuts still jump only past the screening radius. In-app starts guide until
    /// the accessory fix is confirmed, including targets inside this radius.
    public static func inAppStartShouldRefreshAfterAuth(distanceFromRealMeters: Double?) -> Bool {
        guard let distanceFromRealMeters, distanceFromRealMeters.isFinite else { return false }
        return distanceFromRealMeters > screeningRadiusMeters
    }

    /// How a distant start chooses between 「定位服务」 and 「飞行定位服务」.
    /// The app never toggles Airplane Mode itself.
    public enum DistantRadioPolicy: String, Equatable {
        case auto
        case alwaysAirplane
        case neverAirplane
    }

    /// Airplane Mode is only for Wi-Fi past 15 km when the location domain is not blocked.
    /// A blocked gs-loc host is the Shadowrocket shield: start stays on 「定位服务」
    /// for both Wi-Fi and cellular. Cellular alone never selects Airplane Mode.
    /// Inside 15 km, only Location Services is used.
    public static func prefersAirplaneShortcut(
        distanceFromRealMeters: Double?,
        policy: DistantRadioPolicy,
        wifiAssociated: Bool,
        domainShieldActive: Bool
    ) -> Bool {
        guard let distanceFromRealMeters, distanceFromRealMeters.isFinite,
              distanceFromRealMeters > screeningRadiusMeters else {
            return false
        }
        switch policy {
        case .neverAirplane:
            return false
        case .alwaysAirplane:
            return true
        case .auto:
            return wifiAssociated && !domainShieldActive
        }
    }

    /// 5G and LTE are cellular. `usesInterfaceType(.cellular)` is the normal signal.
    /// Some paths only list the cellular interface, or show up as a satisfied expensive
    /// non-Wi-Fi route, and those still anchor `CLNmeaScreener`.
    public static func cellularRadioCanAnchor(
        usesCellularInterface: Bool,
        cellularInterfaceAvailable: Bool,
        pathSatisfied: Bool,
        pathExpensive: Bool,
        usesWifiInterface: Bool
    ) -> Bool {
        if usesCellularInterface { return true }
        if cellularInterfaceAvailable && pathSatisfied && !usesWifiInterface { return true }
        if pathSatisfied && pathExpensive && !usesWifiInterface { return true }
        return false
    }

    /// Auto countdown ladder. A jump of 15 km or less starts at 3s. A farther jump starts at 6s.
    /// Each pass that ends without the location change taking effect advances one step,
    /// then stays at 18s.
    public static let autoCountdownLadderSeconds: [Int] = [3, 6, 10, 15, 18]

    /// Restore-to-real always counts down for this long. Completion is still a fresh real fix.
    public static let restoreCountdownSeconds: Int = 3

    public static func locationServicesCountdownSeconds(isDistant: Bool, attempt: Int) -> Int {
        let ladder = autoCountdownLadderSeconds
        let startIndex = isDistant ? 1 : 0
        let index = min(ladder.count - 1, startIndex + max(0, attempt))
        return ladder[index]
    }

    /// An in-app pin update past 15 km from the real position uses the same refresh,
    /// except a small move of a fix that has already locked.
    public static func inAppUpdateShouldRefreshAfterAuth(
        distanceFromRealMeters: Double?,
        moveStrategy: LongJumpStrategy,
        locationAlreadyConfirmed: Bool
    ) -> Bool {
        guard inAppStartShouldRefreshAfterAuth(distanceFromRealMeters: distanceFromRealMeters) else {
            return false
        }
        if moveStrategy == .reestablishSession { return true }
        return !locationAlreadyConfirmed
    }

    public static func classifyReportedFix(
        targetLatitude: Double,
        targetLongitude: Double,
        reportedLatitude: Double,
        reportedLongitude: Double,
        realLatitude: Double?,
        realLongitude: Double?,
        acceptanceMeters: Double
    ) -> ReportedFixRelation {
        let toTarget = distanceMeters(
            fromLatitude: reportedLatitude,
            fromLongitude: reportedLongitude,
            toLatitude: targetLatitude,
            toLongitude: targetLongitude
        )
        let acceptance = acceptanceMeters.isFinite ? max(5, acceptanceMeters) : 80
        if toTarget.isFinite, toTarget <= acceptance {
            return .matchesTarget
        }
        guard let realLatitude, let realLongitude else { return .elsewhere }
        let targetToReal = distanceMeters(
            fromLatitude: targetLatitude,
            fromLongitude: targetLongitude,
            toLatitude: realLatitude,
            toLongitude: realLongitude
        )
        guard targetToReal.isFinite, targetToReal > screeningRadiusMeters else { return .elsewhere }
        let toReal = distanceMeters(
            fromLatitude: reportedLatitude,
            fromLongitude: reportedLongitude,
            toLatitude: realLatitude,
            toLongitude: realLongitude
        )
        // Cell fixes are coarse. Treat "still in the real neighborhood" as a snapback,
        // but not a point that has actually moved a meaningful fraction of the way.
        let neighborhood = min(5_000.0, max(1_000.0, targetToReal * 0.25))
        if toReal.isFinite, toTarget.isFinite, toReal <= neighborhood, toReal + 500 < toTarget {
            return .snappedToReal
        }
        return .elsewhere
    }

    /// A non-accessory callback that lands on the simulated target must not overwrite the
    /// saved real position. That flag often lags a successful teleport; adopting the
    /// target as "real" would hide later snapbacks.
    public static func shouldAdoptAsRealLocation(
        candidateLatitude: Double,
        candidateLongitude: Double,
        previousRealLatitude: Double?,
        previousRealLongitude: Double?,
        targetLatitude: Double,
        targetLongitude: Double,
        sessionRunning: Bool
    ) -> Bool {
        guard sessionRunning, let previousRealLatitude, let previousRealLongitude else { return true }
        let targetToPrevious = distanceMeters(
            fromLatitude: targetLatitude,
            fromLongitude: targetLongitude,
            toLatitude: previousRealLatitude,
            toLongitude: previousRealLongitude
        )
        guard targetToPrevious.isFinite, targetToPrevious > screeningRadiusMeters else { return true }
        let candidateToTarget = distanceMeters(
            fromLatitude: candidateLatitude,
            fromLongitude: candidateLongitude,
            toLatitude: targetLatitude,
            toLongitude: targetLongitude
        )
        let candidateToPrevious = distanceMeters(
            fromLatitude: candidateLatitude,
            fromLongitude: candidateLongitude,
            toLatitude: previousRealLatitude,
            toLongitude: previousRealLongitude
        )
        if candidateToTarget.isFinite,
           candidateToPrevious.isFinite,
           candidateToTarget < 1_500,
           candidateToPrevious > screeningRadiusMeters {
            return false
        }
        return true
    }
}

/// One GGA + RMC pair whose time, fix quality, mode, and DGPS fields agree.
public enum NMEASentenceBuilder {
    public static func checksum(of body: String) -> UInt8 {
        var value: UInt8 = 0
        for byte in body.utf8 {
            value ^= byte
        }
        return value
    }

    public static func wrap(_ body: String) -> String {
        String(format: "$%@*%02X\r\n", body, Int(checksum(of: body)))
    }

    public static func checksumMatches(_ sentence: String) -> Bool {
        guard sentence.first == "$", let star = sentence.firstIndex(of: "*") else { return false }
        let bodyStart = sentence.index(after: sentence.startIndex)
        guard bodyStart < star else { return false }
        let body = String(sentence[bodyStart..<star])
        let hexStart = sentence.index(after: star)
        guard let hexEnd = sentence.index(hexStart, offsetBy: 2, limitedBy: sentence.endIndex), hexEnd <= sentence.endIndex else {
            return false
        }
        let hex = sentence[hexStart..<hexEnd]
        guard let parsed = UInt8(hex, radix: 16) else { return false }
        return parsed == checksum(of: body)
    }

    public static func formatCoordinate(_ value: Double, isLatitude: Bool) throws -> (String, String) {
        let limit = isLatitude ? 90.0 : 180.0
        guard value.isFinite, value >= -limit, value <= limit else {
            throw NMEASentenceError.coordinateOutOfRange(value)
        }
        let units = Int((abs(value) * 60.0 * 10000.0).rounded())
        let degrees = units / 600_000
        let minuteUnits = units % 600_000
        let minutes = Double(minuteUnits) / 10000.0
        let hemisphere = isLatitude ? (value < 0 ? "S" : "N") : (value < 0 ? "W" : "E")
        let formatted = isLatitude
            ? String(format: "%02d%07.4f", degrees, minutes)
            : String(format: "%03d%07.4f", degrees, minutes)
        return (formatted, hemisphere)
    }

    public static func makeSentences(
        latitude: Double,
        longitude: Double,
        altitude: Double,
        speedKnots: Double,
        courseDegrees: Double,
        date: Date,
        hdop: Double,
        fixQuality: Int,
        satellites: Int,
        geoidSeparation: Double
    ) throws -> (gga: String, rmc: String) {
        let (lat, north) = try formatCoordinate(latitude, isLatitude: true)
        let (lon, east) = try formatCoordinate(longitude, isLatitude: false)
        let (clock, ddmmyy) = utcTimestampStrings(for: date)

        let safeQuality = max(0, min(8, fixQuality))
        var safeSatellites = max(0, min(12, satellites))
        if safeQuality > 0 {
            safeSatellites = max(4, safeSatellites)
        }
        let satStr = String(format: "%02d", safeSatellites)
        let safeHDOP = hdop.isFinite ? max(0.1, hdop) : 0.5
        let hdopStr = String(format: "%.1f", safeHDOP)
        let rawAltitude = altitude.isFinite ? min(50_000.0, max(-500.0, altitude)) : 10.0
        let safeAltitude = abs(rawAltitude) < 0.05 ? 0.0 : rawAltitude
        let altitudeStr = String(format: "%.1f", safeAltitude)
        let rawGeoid = geoidSeparation.isFinite ? min(150.0, max(-150.0, geoidSeparation)) : 0.0
        let cleanGeoid = abs(rawGeoid) < 0.05 ? 0.0 : rawGeoid
        let geoidStr = String(format: "%.1f", cleanGeoid)
        let speedStr = String(format: "%.1f", max(0.0, speedKnots.isFinite ? speedKnots : 0.0))
        var courseNorm = courseDegrees.isFinite
            ? ((courseDegrees.truncatingRemainder(dividingBy: 360.0)) + 360.0)
                .truncatingRemainder(dividingBy: 360.0)
            : 0.0
        if courseNorm >= 359.95 {
            courseNorm = 0.0
        }
        let courseStr = String(format: "%.1f", courseNorm)
        let rmcStatus = safeQuality == 0 ? "V" : "A"
        // RMC mode follows the quality flag. The DGPS age/station tail stays empty, including
        // for quality 2: that is the sentence shape already accepted for in-radius locks.
        // Inventing station "0000" would change every steady-state sample.
        let rmcMode = safeQuality == 0 ? "N" : (safeQuality == 2 ? "D" : "A")
        let dgpsTail = ","

        let gga = wrap(
            "GPGGA,\(clock),\(lat),\(north),\(lon),\(east),\(safeQuality),\(satStr),\(hdopStr),\(altitudeStr),M,\(geoidStr),M,\(dgpsTail)"
        )
        let rmc = wrap(
            "GPRMC,\(clock),\(rmcStatus),\(lat),\(north),\(lon),\(east),\(speedStr),\(courseStr),\(ddmmyy),,,\(rmcMode)"
        )
        return (gga, rmc)
    }

    /// UTC clock (`hhmmss.ss`) and date (`ddmmyy`) from a civil-from-days conversion.
    /// Kept off `gmtime_r` so the same sentences can be checked on a non-Darwin host.
    static func utcTimestampStrings(for date: Date) -> (clock: String, ddmmyy: String) {
        let interval = date.timeIntervalSince1970
        let wholeSeconds = Int64(floor(interval))
        let fraction = interval - floor(interval)
        let centiseconds = min(99, max(0, Int((fraction * 100.0).rounded(.down))))
        var days = wholeSeconds / 86_400
        var secondOfDay = wholeSeconds % 86_400
        if secondOfDay < 0 {
            secondOfDay += 86_400
            days -= 1
        }
        let hour = Int(secondOfDay / 3_600)
        let minute = Int((secondOfDay % 3_600) / 60)
        let second = Int(secondOfDay % 60)
        let civil = civilDate(unixDays: days)
        let clock = String(format: "%02d%02d%02d.%02d", hour, minute, second, centiseconds)
        let ddmmyy = String(format: "%02d%02d%02d", civil.day, civil.month, civil.year % 100)
        return (clock, ddmmyy)
    }

    /// Howard Hinnant's `civil_from_days`, shifted so day 0 is 1970-01-01.
    static func civilDate(unixDays: Int64) -> (year: Int, month: Int, day: Int) {
        let z = unixDays + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        var year = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp + (mp < 10 ? 3 : -9)
        year += (month <= 2 ? 1 : 0)
        return (Int(year), Int(month), Int(day))
    }
}
