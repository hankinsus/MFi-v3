import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

//   swiftc -o /tmp/maplink-tests Tests/MapLinkParserTests.swift Reloc/Core/Swift/MapLinkParser.swift
//   /tmp/maplink-tests

private var failures = 0

private func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        fputs("FAIL \(message)\n", stderr)
    }
}

private func testLinks() {
    let apple = MapLinkParser.parse("https://maps.apple.com/?ll=35.6812,139.7671&q=Tokyo")
    check(apple?.latitude == 35.6812 && apple?.longitude == 139.7671, "apple ll")
    check(apple?.name == "Tokyo", "apple name")

    let google = MapLinkParser.parse("https://www.google.com/maps/place/NYC/@40.7128,-74.0060,12z")
    check(google?.latitude == 40.7128 && google?.longitude == -74.0060, "google @")

    let amap = MapLinkParser.parse("https://uri.amap.com/marker?position=114.1694,22.3193&name=Hong%20Kong")
    check(amap?.latitude == 22.3193 && amap?.longitude == 114.1694, "amap lon,lat")

    let pasted = MapLinkParser.parse("Singapore 1.3521, 103.8198")
    check(pasted?.latitude == 1.3521 && pasted?.longitude == 103.8198, "pasted pair")
    check(pasted?.name == "Singapore", "pasted name")

    check(MapLinkParser.parse("https://maps.apple.com/?q=Somewhere%20without%20numbers") == nil, "apple name only fails")
    check(MapLinkParser.parse("not a place") == nil, "plain text fails")
    check(MapLinkParser.parse("https://example.com/?q=1,2") == nil, "unknown host fails")
}

@main
struct MapLinkParserTestRunner {
    static func main() {
        testLinks()
        if failures == 0 {
            fputs("ok\n", stdout)
            exit(0)
        }
        fputs("\(failures) failed\n", stderr)
        exit(1)
    }
}
