import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

//   swiftc -o /tmp/longjump-tests Tests/LongJumpLogicTests.swift Reloc/Core/Swift/LongJumpPlanner.swift
//   /tmp/longjump-tests

private var failures = 0

private func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        fputs("FAIL \(message)\n", stderr)
    }
}

private func body(of sentence: String) -> String {
    let start = sentence.index(after: sentence.startIndex)
    let star = sentence.firstIndex(of: "*")!
    return String(sentence[start..<star])
}

private func fields(_ sentence: String) -> [String] {
    body(of: sentence).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
}

private func testFiveGCountsAsCellularAnchor() {
    check(
        LongJumpPlanner.cellularRadioCanAnchor(
            usesCellularInterface: true,
            cellularInterfaceAvailable: true,
            pathSatisfied: true,
            pathExpensive: true,
            usesWifiInterface: false
        ),
        "usesInterfaceType cellular is a 5G anchor"
    )
    check(
        LongJumpPlanner.cellularRadioCanAnchor(
            usesCellularInterface: false,
            cellularInterfaceAvailable: true,
            pathSatisfied: true,
            pathExpensive: false,
            usesWifiInterface: false
        ),
        "a satisfied path that only lists the cellular interface still anchors"
    )
    check(
        LongJumpPlanner.cellularRadioCanAnchor(
            usesCellularInterface: false,
            cellularInterfaceAvailable: false,
            pathSatisfied: true,
            pathExpensive: true,
            usesWifiInterface: false
        ),
        "a satisfied expensive non-wifi path is treated as cellular"
    )
    check(
        !LongJumpPlanner.cellularRadioCanAnchor(
            usesCellularInterface: false,
            cellularInterfaceAvailable: false,
            pathSatisfied: false,
            pathExpensive: false,
            usesWifiInterface: false
        ),
        "airplane mode is not a cellular anchor"
    )
    check(
        !LongJumpPlanner.cellularRadioCanAnchor(
            usesCellularInterface: false,
            cellularInterfaceAvailable: true,
            pathSatisfied: true,
            pathExpensive: false,
            usesWifiInterface: true
        ),
        "wifi association is not rewritten into a cellular-only anchor"
    )
}

private func testCellularAlsoSelectsAirplaneShortcut() {
    let far = LongJumpPlanner.screeningRadiusMeters + 1
    let near = LongJumpPlanner.screeningRadiusMeters
    check(
        !LongJumpPlanner.prefersAirplaneShortcut(
            distanceFromRealMeters: far,
            policy: .auto,
            wifiAssociated: false,
            domainShieldActive: false
        ),
        "cellular alone past 15 km does not use the airplane shortcut"
    )
    check(
        LongJumpPlanner.prefersAirplaneShortcut(
            distanceFromRealMeters: far,
            policy: .auto,
            wifiAssociated: true,
            domainShieldActive: false
        ),
        "wifi past 15 km uses the airplane shortcut when the domain is reachable"
    )
    check(
        !LongJumpPlanner.prefersAirplaneShortcut(
            distanceFromRealMeters: far,
            policy: .auto,
            wifiAssociated: true,
            domainShieldActive: true
        ),
        "a blocked location domain skips the airplane shortcut on wifi"
    )
    check(
        !LongJumpPlanner.prefersAirplaneShortcut(
            distanceFromRealMeters: near,
            policy: .auto,
            wifiAssociated: true,
            domainShieldActive: false
        ),
        "exactly 15 km does not use the airplane shortcut"
    )
    check(
        !LongJumpPlanner.prefersAirplaneShortcut(
            distanceFromRealMeters: far,
            policy: .neverAirplane,
            wifiAssociated: true,
            domainShieldActive: false
        ),
        "off policy never uses the airplane shortcut"
    )
    check(
        LongJumpPlanner.prefersAirplaneShortcut(
            distanceFromRealMeters: far,
            policy: .alwaysAirplane,
            wifiAssociated: false,
            domainShieldActive: true
        ),
        "on policy uses the airplane shortcut even when the domain is blocked"
    )
}

private func testInAppStartDoesNotWaitOnChecklist() {
    check(
        !LongJumpPlanner.inAppStartShouldRefreshAfterAuth(distanceFromRealMeters: nil),
        "unknown real position starts without a refresh"
    )
    check(
        !LongJumpPlanner.inAppStartShouldRefreshAfterAuth(distanceFromRealMeters: 1_000),
        "1 km stays on the official near start"
    )
    check(
        !LongJumpPlanner.inAppStartShouldRefreshAfterAuth(distanceFromRealMeters: 15_000),
        "exactly 15 km is still inside the screening radius"
    )
    check(
        !LongJumpPlanner.inAppStartShouldRefreshAfterAuth(distanceFromRealMeters: .nan),
        "a non-finite distance does not force a refresh"
    )
    check(
        LongJumpPlanner.inAppStartShouldRefreshAfterAuth(distanceFromRealMeters: 15_001),
        "just past 15 km starts, then refreshes after auth"
    )
    check(
        LongJumpPlanner.inAppUpdateShouldRefreshAfterAuth(
            distanceFromRealMeters: 20_000,
            moveStrategy: .reestablishSession,
            locationAlreadyConfirmed: true
        ),
        "a jump past the radius refreshes even after a lock"
    )
    check(
        !LongJumpPlanner.inAppUpdateShouldRefreshAfterAuth(
            distanceFromRealMeters: 20_000,
            moveStrategy: .continuous,
            locationAlreadyConfirmed: true
        ),
        "a small move of an already locked far pin does not reopen Settings"
    )
    check(
        LongJumpPlanner.inAppUpdateShouldRefreshAfterAuth(
            distanceFromRealMeters: 20_000,
            moveStrategy: .continuous,
            locationAlreadyConfirmed: false
        ),
        "an unconfirmed far update still refreshes after auth"
    )
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: false, attempt: 0) == 3, "near countdown starts at 3s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: false, attempt: 1) == 6, "near second pass is 6s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: false, attempt: 2) == 10, "near third pass is 10s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: false, attempt: 3) == 15, "near fourth pass is 15s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: false, attempt: 4) == 18, "near fifth pass is 18s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: false, attempt: 8) == 18, "near stays at 18s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: true, attempt: 0) == 6, "far countdown starts at 6s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: true, attempt: 1) == 10, "far second pass is 10s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: true, attempt: 2) == 15, "far third pass is 15s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: true, attempt: 3) == 18, "far fourth pass is 18s")
    check(LongJumpPlanner.locationServicesCountdownSeconds(isDistant: true, attempt: 6) == 18, "far stays at 18s")
    check(LongJumpPlanner.restoreCountdownSeconds == 3, "restore countdown stays 3s")
    check(
        !LongJumpPlanner.inAppUpdateShouldRefreshAfterAuth(
            distanceFromRealMeters: 2_000,
            moveStrategy: .continuous,
            locationAlreadyConfirmed: false
        ),
        "a near update does not refresh"
    )
}

private func testDistanceAndStrategy() {
    let beijingLat = 39.9042
    let beijingLon = 116.4074
    let tokyoLat = 35.6762
    let tokyoLon = 139.6503
    let distance = LongJumpPlanner.distanceMeters(
        fromLatitude: beijingLat,
        fromLongitude: beijingLon,
        toLatitude: tokyoLat,
        toLongitude: tokyoLon
    )
    check(distance > 1_900_000 && distance < 2_300_000, "Beijing–Tokyo distance \(distance)")
    check(
        LongJumpPlanner.strategy(
            fromLatitude: beijingLat,
            fromLongitude: beijingLon,
            toLatitude: tokyoLat,
            toLongitude: tokyoLon
        ) == .reestablishSession,
        "cross-country jump re-establishes"
    )
    let implied = LongJumpPlanner.impliedSpeedMps(distanceMeters: distance, intervalSeconds: 1)
    check(implied > 1_000_000, "1 Hz teleport is not a vehicle speed (\(implied) m/s)")
    // A believable airliner still needs hours. This locks the "don't ramp" conclusion.
    check(distance / 250.0 > 2 * 3600, "250 m/s bridge exceeds two hours")

    check(
        LongJumpPlanner.strategy(
            fromLatitude: beijingLat,
            fromLongitude: beijingLon,
            toLatitude: beijingLat + 0.05,
            toLongitude: beijingLon
        ) == .continuous,
        "about 5 km stays on the open session"
    )
    check(
        LongJumpPlanner.strategy(
            fromLatitude: 0,
            fromLongitude: 0,
            toLatitude: .nan,
            toLongitude: 0
        ) == .continuous,
        "non-finite coordinates do not force a reconnect"
    )
    check(
        LongJumpPlanner.distanceMeters(fromLatitude: 10, fromLongitude: 20, toLatitude: 10, toLongitude: 20) < 0.01,
        "identical points are 0 m"
    )
}

private func testAcquisitionCurve() {
    var previousSats = 0
    var previousHdop = 99.0
    for index in 0..<8 {
        let frame = NMEAAcquisitionProfile.frame(sampleIndex: index)
        check(frame.fixQuality == 1, "sample \(index) stays quality 1, never a void fix")
        check(frame.satellites >= previousSats, "satellites do not drop at \(index)")
        check(frame.hdop <= previousHdop + 0.001, "HDOP does not worsen at \(index)")
        check(frame.satellites >= 6 && frame.satellites <= 12, "satellite count stays in the cold-start range")
        check(frame.hdop >= 0.7 && frame.hdop <= 2.2, "HDOP stays on the cold-start curve")
        previousSats = frame.satellites
        previousHdop = frame.hdop
    }
    check(NMEAAcquisitionProfile.frame(sampleIndex: 0).satellites == 6 && NMEAAcquisitionProfile.frame(sampleIndex: 0).hdop == 2.2, "cold start begins at 6 satellites and HDOP 2.2")
    check(NMEAAcquisitionProfile.settled.satellites == 11 && NMEAAcquisitionProfile.settled.hdop == 0.7, "settled fix ends the cold-start ramp")
    check(NMEAAcquisitionProfile.frame(sampleIndex: 0).hdop > NMEAAcquisitionProfile.settled.hdop, "warm-up starts looser than the settled fix")
}

private func testUpdateConfirmationBarrier() {
    let updated = Date(timeIntervalSince1970: 1_000)
    check(
        !TargetUpdateConfirmation.sampleIsAfterUpdate(sampleTimestamp: updated.addingTimeInterval(-1), updatedAt: updated),
        "a sample from before the update cannot confirm the new target"
    )
    check(
        !TargetUpdateConfirmation.sampleIsAfterUpdate(sampleTimestamp: updated, updatedAt: updated),
        "a sample stamped at the update cannot confirm the new target"
    )
    check(
        TargetUpdateConfirmation.sampleIsAfterUpdate(sampleTimestamp: updated.addingTimeInterval(0.2), updatedAt: updated),
        "a sample after the update may confirm"
    )
    check(
        TargetUpdateConfirmation.sampleIsAfterUpdate(sampleTimestamp: updated, updatedAt: nil),
        "with no update barrier any sample may be considered"
    )
}

private func testReportedFixRelation() {
    let tokyoLat = 35.6762
    let tokyoLon = 139.6503
    let homeLat = 39.9042
    let homeLon = 116.4074
    check(
        LongJumpPlanner.classifyReportedFix(
            targetLatitude: tokyoLat,
            targetLongitude: tokyoLon,
            reportedLatitude: tokyoLat + 0.0001,
            reportedLongitude: tokyoLon,
            realLatitude: homeLat,
            realLongitude: homeLon,
            acceptanceMeters: 80
        ) == .matchesTarget,
        "near-target report is a lock"
    )
    check(
        LongJumpPlanner.classifyReportedFix(
            targetLatitude: tokyoLat,
            targetLongitude: tokyoLon,
            reportedLatitude: homeLat + 0.01,
            reportedLongitude: homeLon,
            realLatitude: homeLat,
            realLongitude: homeLon,
            acceptanceMeters: 80
        ) == .snappedToReal,
        "report beside the real fix is a snapback"
    )
    check(
        LongJumpPlanner.classifyReportedFix(
            targetLatitude: homeLat + 0.05,
            targetLongitude: homeLon,
            reportedLatitude: homeLat,
            reportedLongitude: homeLon,
            realLatitude: homeLat,
            realLongitude: homeLon,
            acceptanceMeters: 80
        ) == .elsewhere,
        "a short offset is not a long-jump snapback"
    )
    check(
        LongJumpPlanner.classifyReportedFix(
            targetLatitude: tokyoLat,
            targetLongitude: tokyoLon,
            reportedLatitude: tokyoLat,
            reportedLongitude: tokyoLon,
            realLatitude: nil,
            realLongitude: nil,
            acceptanceMeters: 50
        ) == .matchesTarget,
        "missing real anchor still matches the target"
    )
}

private func testRealAnchorProtection() {
    check(
        LongJumpPlanner.shouldAdoptAsRealLocation(
            candidateLatitude: 35.68,
            candidateLongitude: 139.65,
            previousRealLatitude: 39.90,
            previousRealLongitude: 116.40,
            targetLatitude: 35.6762,
            targetLongitude: 139.6503,
            sessionRunning: true
        ) == false,
        "a fix sitting on the distant target is not a new real position"
    )
    check(
        LongJumpPlanner.shouldAdoptAsRealLocation(
            candidateLatitude: 39.91,
            candidateLongitude: 116.41,
            previousRealLatitude: 39.90,
            previousRealLongitude: 116.40,
            targetLatitude: 35.6762,
            targetLongitude: 139.6503,
            sessionRunning: true
        ) == true,
        "a fix beside the saved real position still updates it"
    )
    check(
        LongJumpPlanner.shouldAdoptAsRealLocation(
            candidateLatitude: 35.68,
            candidateLongitude: 139.65,
            previousRealLatitude: 39.90,
            previousRealLongitude: 116.40,
            targetLatitude: 35.6762,
            targetLongitude: 139.6503,
            sessionRunning: false
        ) == true,
        "after the session stops, a new fix may become the real position"
    )
}

private func testSentences() throws {
    let epoch = Date(timeIntervalSince1970: 0)
    let (gga, rmc) = try NMEASentenceBuilder.makeSentences(
        latitude: 35.0,
        longitude: 139.0,
        altitude: 12.0,
        speedKnots: 0,
        courseDegrees: 0,
        date: epoch,
        hdop: 0.7,
        fixQuality: 1,
        satellites: 11,
        geoidSeparation: 36.2
    )
    check(gga.hasPrefix("$GPGGA,") && gga.hasSuffix("\r\n"), "GGA framing")
    check(rmc.hasPrefix("$GPRMC,") && rmc.hasSuffix("\r\n"), "RMC framing")
    check(NMEASentenceBuilder.checksumMatches(gga) && NMEASentenceBuilder.checksumMatches(rmc), "checksums")
    let ggaFields = fields(gga)
    let rmcFields = fields(rmc)
    check(ggaFields.count == 15, "GGA field count \(ggaFields.count)")
    check(rmcFields.count == 13, "RMC field count \(rmcFields.count)")
    check(ggaFields[1] == rmcFields[1], "GGA and RMC share a timestamp")
    check(ggaFields[1] == "000000.00", "epoch clock \(ggaFields[1])")
    check(rmcFields[9] == "010170", "epoch date \(rmcFields[9])")
    check(ggaFields[2] == "3500.0000" && ggaFields[3] == "N", "35N formatting")
    check(ggaFields[4] == "13900.0000" && ggaFields[5] == "E", "139E formatting")
    check(ggaFields[6] == "1" && ggaFields[7] == "11" && ggaFields[8] == "0.7", "quality/sats/hdop")
    check(ggaFields[13].isEmpty && ggaFields[14].isEmpty, "autonomous fix leaves DGPS fields empty")
    check(rmcFields[2] == "A" && rmcFields[12] == "A", "RMC autonomous mode")
    check(rmcFields[7] == "0.0", "stationary speed")
    check(!gga.contains("60.0000") && !rmc.contains("60.0000"), "minutes do not round to 60")

    let known = Date(timeIntervalSince1970: 1_700_000_000)
    let stamp = NMEASentenceBuilder.utcTimestampStrings(for: known)
    check(stamp.clock == "221320.00" && stamp.ddmmyy == "141123", "2023-11-14 22:13:20Z → \(stamp)")

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let sample = Date(timeIntervalSince1970: 1_796_017_980)
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: sample)
    let civil = NMEASentenceBuilder.civilDate(unixDays: 1_796_017_980 / 86_400)
    check(civil.year == parts.year && civil.month == parts.month && civil.day == parts.day, "civil date matches Calendar")
    check(parts.hour == 5 && parts.minute == 53 && parts.second == 0, "sample time of day")

    let south = try NMEASentenceBuilder.formatCoordinate(-33.5, isLatitude: true)
    check(south.0 == "3330.0000" && south.1 == "S", "south formatting \(south)")
    let west = try NMEASentenceBuilder.formatCoordinate(-122.5, isLatitude: false)
    check(west.0 == "12230.0000" && west.1 == "W", "west formatting \(west)")

    let dgps = try NMEASentenceBuilder.makeSentences(
        latitude: 35.6762,
        longitude: 139.6503,
        altitude: 40,
        speedKnots: 0.4,
        courseDegrees: 359.97,
        date: epoch,
        hdop: 0.6,
        fixQuality: 2,
        satellites: 3,
        geoidSeparation: 36
    )
    let dgpsGGA = fields(dgps.gga)
    let dgpsRMC = fields(dgps.rmc)
    check(dgpsGGA[6] == "2" && dgpsGGA[7] == "04", "quality 2 raises a too-small satellite count")
    check(dgpsGGA[13].isEmpty && dgpsGGA[14].isEmpty, "steady quality 2 keeps the historical empty DGPS tail")
    check(dgpsRMC[2] == "A" && dgpsRMC[12] == "D", "RMC mode D matches GGA quality 2")
    check(dgpsRMC[8] == "0.0", "course near 360 normalizes to 0")
    check(NMEASentenceBuilder.checksumMatches(dgps.gga) && NMEASentenceBuilder.checksumMatches(dgps.rmc), "DGPS checksums")
    check(dgpsGGA[1] == dgpsRMC[1], "DGPS pair shares time")

    let voided = try NMEASentenceBuilder.makeSentences(
        latitude: 1,
        longitude: 2,
        altitude: 3,
        speedKnots: 4,
        courseDegrees: 5,
        date: epoch,
        hdop: 1,
        fixQuality: 0,
        satellites: 0,
        geoidSeparation: 0
    )
    check(fields(voided.rmc)[2] == "V" && fields(voided.rmc)[12] == "N", "quality 0 is an invalid RMC")
    check(fields(voided.gga)[6] == "0" && fields(voided.gga)[7] == "00", "quality 0 keeps zero satellites")

    var threw = false
    do {
        _ = try NMEASentenceBuilder.formatCoordinate(91, isLatitude: true)
    } catch NMEASentenceError.coordinateOutOfRange {
        threw = true
    } catch {
        threw = false
    }
    check(threw, "latitude 91 throws")
}

@main
struct LongJumpLogicTestRunner {
    static func main() {
        do {
            testFiveGCountsAsCellularAnchor()
            testCellularAlsoSelectsAirplaneShortcut()
            testInAppStartDoesNotWaitOnChecklist()
            testDistanceAndStrategy()
            testAcquisitionCurve()
            testUpdateConfirmationBarrier()
            testReportedFixRelation()
            testRealAnchorProtection()
            try testSentences()
        } catch {
            failures += 1
            fputs("FAIL unexpected error \(error)\n", stderr)
        }
        if failures == 0 {
            fputs("ok\n", stdout)
            exit(0)
        } else {
            fputs("\(failures) failed\n", stderr)
            exit(1)
        }
    }
}
