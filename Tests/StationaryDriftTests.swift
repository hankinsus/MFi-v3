import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

//   swiftc -o /tmp/drift-tests Tests/StationaryDriftTests.swift Reloc/Core/Swift/CoordinateTransform.swift
//   /tmp/drift-tests

private var failures = 0

private func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        fputs("FAIL \(message)\n", stderr)
    }
}

private func meters(_ a: TargetLocation, _ b: TargetLocation) -> Double {
    let dLat = (a.latitude - b.latitude) * 111_320.0
    let dLon = (a.longitude - b.longitude) * 111_320.0 * max(0.01, cos(a.latitude * .pi / 180.0))
    return hypot(dLat, dLon)
}

@main
struct StationaryDriftTestRunner {
    static func main() {
        let anchor = TargetLocation(latitude: 39.9042, longitude: 116.4074, altitude: 44)
        var model = StationaryDriftModel()

        let unconfirmed = model.sample(anchor: anchor, confirmed: false, jitterEnabled: true, now: 1)
        check(unconfirmed.latitude == anchor.latitude && unconfirmed.longitude == anchor.longitude, "unconfirmed sample stays on the exact target")

        var previous = model.sample(anchor: anchor, confirmed: true, jitterEnabled: true, now: 2)
        var maxStep = 0.0
        var maxRadius = meters(previous, anchor)
        for step in 1...240 {
            let next = model.sample(anchor: anchor, confirmed: true, jitterEnabled: true, now: 2 + Double(step) * 0.25)
            let stepMeters = meters(previous, next)
            maxStep = max(maxStep, stepMeters)
            maxRadius = max(maxRadius, meters(next, anchor))
            previous = next
        }
        check(maxRadius <= 5.0 + 0.001, "confirmed drift stays within 5 m, saw \(maxRadius)")
        check(maxStep <= 0.35 + 0.001, "consecutive drift steps stay within 0.35 m, saw \(maxStep)")

        let moved = TargetLocation(latitude: 31.2304, longitude: 121.4737, altitude: 8)
        let afterMove = model.sample(anchor: moved, confirmed: true, jitterEnabled: true, now: 80)
        check(meters(afterMove, moved) <= 5.0 + 0.001, "target change resets the drift around the new anchor")
        check(meters(afterMove, anchor) > 1000, "target change does not keep the previous city")

        let disabled = model.sample(anchor: moved, confirmed: true, jitterEnabled: false, now: 81)
        check(disabled.latitude == moved.latitude && disabled.longitude == moved.longitude, "jitter off returns the exact target")

        if failures == 0 {
            fputs("ok\n", stdout)
            exit(0)
        }
        fputs("\(failures) failed\n", stderr)
        exit(1)
    }
}
