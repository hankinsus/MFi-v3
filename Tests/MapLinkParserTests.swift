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
    check(google?.name == "NYC", "google place name")

    let labeledShare = MapLinkParser.parse("Make & Mellow\n1308 W 13th St\nhttps://maps.apple.com/?ll=39.74985,-75.54900")
    check(labeledShare?.name == "Make & Mellow", "shared text keeps the place name")
    check(labeledShare?.address == "1308 W 13th St", "shared text keeps the street address")

    let amapAddress = MapLinkParser.parse("https://wb.amap.com/?p=P0JARDKQB3,51.50721660708461,-0.12758597731590268,Westminster,London")
    check(amapAddress?.address == "London", "amap p keeps the address field")

    let amap = MapLinkParser.parse("https://uri.amap.com/marker?position=114.1694,22.3193&name=Hong%20Kong")
    check(amap?.latitude == 22.3193 && amap?.longitude == 114.1694, "amap lon,lat")

    let pasted = MapLinkParser.parse("Singapore 1.3521, 103.8198")
    check(pasted?.latitude == 1.3521 && pasted?.longitude == 103.8198, "pasted pair")
    check(pasted?.name == "Singapore", "pasted name")

    check(MapLinkParser.parse("https://maps.apple.com/?q=Somewhere%20without%20numbers") == nil, "apple name only fails")
    check(MapLinkParser.parse("not a place") == nil, "plain text fails")
    check(MapLinkParser.parse("https://example.com/?q=1,2") == nil, "unknown host fails")

    let amapP = MapLinkParser.parse("https://wb.amap.com/?p=P0JARDKQB3,51.50721660708461,-0.12758597731590268,Westminster,London")
    check(amapP?.latitude == 51.50721660708461 && amapP?.longitude == -0.12758597731590268, "amap p london stays wgs")
    check(amapP?.name == "Westminster", "amap p name")

    let callApp = "https://m.amap.com/callAPP?schema=https%253A%252F%252Fwb.amap.com%252F%253Fp%253DP0JARDKQB3%252C51.50721660708461%252C-0.12758597731590268%252CWestminster"
    let nested = MapLinkParser.parse(callApp)
    check(nested?.latitude == 51.50721660708461 && nested?.longitude == -0.12758597731590268, "amap callAPP nested p")

    let appleCoord = MapLinkParser.parse("https://maps.apple.com/?coordinate=48.8566,2.3522&name=Paris")
    check(appleCoord?.latitude == 48.8566 && appleCoord?.longitude == 2.3522, "apple coordinate")

    let beijingGCJLat = 39.9087
    let beijingGCJLon = 116.3975
    let beijing = MapLinkParser.parse("https://wb.amap.com/?p=B000A,39.9087,116.3975,Tiananmen")
    check(beijing != nil, "beijing amap parses")
    if let beijing {
        let shifted = abs(beijing.latitude - beijingGCJLat) + abs(beijing.longitude - beijingGCJLon)
        check(shifted > 0.001, "mainland amap coordinate is converted out of GCJ-02")
        check(CoordinateTransform.isInMainlandChina(lat: beijing.latitude, lon: beijing.longitude), "converted beijing stays in mainland")
    }

    let shared = "伦敦\n威斯敏斯特\nhttps://surl.amap.com/2CV4CRiCiew6"
    check(MapLinkParser.parse(shared) == nil, "short link has no coordinate until expanded")
    check(MapLinkParser.extractedURL(from: shared) == "https://surl.amap.com/2CV4CRiCiew6", "short link extracted from shared text")
    check(
        MapLinkParser.extractedURL(from: shared + "，") == "https://surl.amap.com/2CV4CRiCiew6",
        "trailing Chinese comma is trimmed from the short link"
    )
    check(MapLinkParser.looksLikeMapLink(shared), "short amap link is recognized")

    let hop1 = "https://wb.amap.com/?p=P0JARDKQB3%2C51.50721660708461%2C-0.12758597731590268%2CWestminster"
    let hop2 = "http://m.amap.com/callAPP?schema=https%3A%2F%2Fwb.amap.com"
    let stopped = MapLinkParser.firstPlace(inRedirectHops: [
        "https://surl.amap.com/2CV4CRiCiew6",
        hop1,
        hop2,
        "https://m.amap.com/callAPP?schema=https%3A%2F%2Fwb.amap.com",
    ])
    check(stopped?.latitude == 51.50721660708461 && stopped?.longitude == -0.12758597731590268, "redirect stops on the wb.amap hop before http")
    let upgraded = MapLinkParser.httpsUpgraded(URL(string: hop2)!)
    check(upgraded.scheme == "https" && upgraded.host == "m.amap.com", "plaintext redirect hop is upgraded to https")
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
