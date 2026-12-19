import CoreLocation
import Foundation

/// A place recovered from a map link or a pasted coordinate. Parsing never guesses
/// a coordinate when the text does not contain one.
public struct ParsedMapPlace: Equatable, Sendable {
    public var name: String?
    public var latitude: Double
    public var longitude: Double

    public init(name: String?, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }
}

public enum MapLinkParser {
    /// Parses a shared map link or a pasted `latitude, longitude` pair.
    /// Amap `position` / `to` values are longitude, latitude. Amap `p=` values are `POIID,lat,lon`.
    /// Mainland-China Amap coordinates are GCJ-02 and are converted to WGS-84. Overseas Amap
    /// coordinates, including London, stay WGS-84.
    public static func parse(_ raw: String) -> ParsedMapPlace? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let urlString = firstURLString(in: text), let url = URL(string: urlString) {
            if let place = parseURL(url) { return place }
            return parseEmbedded(in: fullyDecode(urlString))
        }
        if let place = parseEmbedded(in: fullyDecode(text)) { return place }
        return parseLooseCoordinate(text)
    }

    /// Expands a short link when the pasted text has no coordinate of its own.
    /// Each redirect hop is parsed before it is followed. A hop that already contains
    /// coordinates stops the chain, so a later plaintext `http://` hop is never requested.
    public static func resolve(_ raw: String) async -> ParsedMapPlace? {
        if let place = parse(raw) { return place }
        guard let urlString = firstURLString(in: raw), let url = URL(string: urlString) else { return nil }
        if let place = parse(url.absoluteString) { return place }
        let probe = RedirectPlaceProbe()
        let session = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(mobileSafariUserAgent, forHTTPHeaderField: "User-Agent")
        let result = try? await session.data(for: request)
        if let place = probe.place { return place }
        if let final = result?.1.url?.absoluteString, let place = parse(final) { return place }
        if let data = result?.0, let body = String(data: data, encoding: .utf8), let place = parse(body) {
            return place
        }
        return nil
    }

    /// Returns the first redirect hop that already contains a coordinate.
    public static func firstPlace(inRedirectHops hops: [String]) -> ParsedMapPlace? {
        for hop in hops {
            if let place = parse(hop) { return place }
        }
        return nil
    }

    public static func extractedURL(from text: String) -> String? {
        firstURLString(in: text)
    }

    /// App Transport Security rejects a plaintext hop. Parse the original hop first, then upgrade.
    public static func httpsUpgraded(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.scheme = "https"
        return components.url ?? url
    }

    private static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    public static func looksLikeMapLink(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("://")
            || lower.contains("amap.com")
            || lower.contains("maps.apple")
            || lower.contains("google.")
            || lower.contains("goo.gl")
    }

    private static func parseURL(_ url: URL) -> ParsedMapPlace? {
        let host = (url.host ?? "").lowercased()
        let scheme = (url.scheme ?? "").lowercased()
        let absolute = fullyDecode(url.absoluteString)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func query(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
                .map(fullyDecode)
        }

        let amap = host.contains("amap.com") || scheme == "iosamap" || scheme == "amapuri"
        if amap {
            if let place = amapP(query("p"), name: query("name") ?? query("poiname")) {
                return normalizeAmap(place)
            }
            if let position = query("position") ?? query("to"),
               let place = pair(position, order: .longitudeLatitude, name: query("name") ?? query("poiname")) {
                return normalizeAmap(place)
            }
            if let lat = double(query("lat")), let lon = double(query("lon") ?? query("lng")),
               let place = place(latitude: lat, longitude: lon, name: query("name") ?? query("poiname")) {
                return normalizeAmap(place)
            }
            if let nested = nestedPlace(in: items) {
                return normalizeAmap(nested)
            }
            return parseEmbedded(in: absolute).map(normalizeAmap)
        }

        if host.contains("apple.com") || host == "maps.apple" || host.hasSuffix(".apple") || scheme == "maps" {
            if let coordinate = query("coordinate") ?? query("ll") ?? query("sll"),
               let place = pair(coordinate, order: .latitudeLongitude, name: query("q") ?? query("name")) {
                return place
            }
            if let q = query("q"), let place = pair(q, order: .latitudeLongitude, name: nil) {
                return place
            }
            return parseEmbedded(in: absolute)
        }

        if host.contains("google.") || host == "maps.app.goo.gl" || host == "goo.gl" || scheme == "comgooglemaps" {
            if let at = googleAtCoordinate(in: absolute) {
                return at
            }
            if let d = googleDCoordinate(in: absolute) {
                return d
            }
            if let q = query("q") ?? query("query") ?? query("destination"),
               let place = pair(q, order: .latitudeLongitude, name: nil) {
                return place
            }
            if let ll = query("ll") ?? query("center"), let place = pair(ll, order: .latitudeLongitude, name: nil) {
                return place
            }
            if let nested = nestedPlace(in: items) {
                return nested
            }
            return parseEmbedded(in: absolute)
        }

        return nestedPlace(in: items) ?? parseEmbedded(in: absolute)
    }

    private static func nestedPlace(in items: [URLQueryItem]) -> ParsedMapPlace? {
        for item in items {
            guard let value = item.value else { continue }
            let decoded = fullyDecode(value)
            if decoded.contains("://"), let url = URL(string: decoded), let place = parseURL(url) {
                return place
            }
            if let place = parseEmbedded(in: decoded) {
                return place
            }
        }
        return nil
    }

    private static func parseEmbedded(in text: String) -> ParsedMapPlace? {
        if let regex = try? NSRegularExpression(pattern: #"[?&]p=([^&\s]+)"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text),
           let place = amapP(String(text[range]), name: nil) {
            return place
        }
        if let regex = try? NSRegularExpression(pattern: #"[?&](?:coordinate|ll|sll)=(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let latRange = Range(match.range(at: 1), in: text),
           let lonRange = Range(match.range(at: 2), in: text),
           let lat = Double(text[latRange]),
           let lon = Double(text[lonRange]) {
            return place(latitude: lat, longitude: lon, name: nil)
        }
        return nil
    }

    /// Amap share parameter: `POIID,latitude,longitude,name,address`.
    private static func amapP(_ raw: String?, name: String?) -> ParsedMapPlace? {
        guard let raw else { return nil }
        let parts = fullyDecode(raw).split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count >= 3,
              let lat = double(parts[1]),
              let lon = double(parts[2]) else {
            return nil
        }
        let title = name ?? (parts.count >= 4 ? parts[3] : nil)
        return place(latitude: lat, longitude: lon, name: title)
    }

    private static func normalizeAmap(_ place: ParsedMapPlace) -> ParsedMapPlace {
        let converted = CoordinateTransform.gcj02ToWGS84(lat: place.latitude, lon: place.longitude)
        return ParsedMapPlace(name: place.name, latitude: converted.latitude, longitude: converted.longitude)
    }

    private static func fullyDecode(_ raw: String) -> String {
        var current = raw
        for _ in 0..<3 {
            guard let decoded = current.removingPercentEncoding, decoded != current else { break }
            current = decoded
        }
        return current
    }

    private enum PairOrder {
        case latitudeLongitude
        case longitudeLatitude
    }

    private static func pair(_ raw: String, order: PairOrder, name: String?) -> ParsedMapPlace? {
        let parts = raw.split { $0 == "," || $0 == "，" || $0 == ";" }.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count >= 2,
              let first = double(parts[0]),
              let second = double(parts[1]) else {
            return nil
        }
        let lat = order == .latitudeLongitude ? first : second
        let lon = order == .latitudeLongitude ? second : first
        let cleanedName = name.flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || double(trimmed) != nil { return nil }
            return trimmed
        }
        return place(latitude: lat, longitude: lon, name: cleanedName)
    }

    private static func parseLooseCoordinate(_ text: String) -> ParsedMapPlace? {
        guard let regex = try? NSRegularExpression(pattern: #"(-?\d+(?:\.\d+)?)\s*[,，]\s*(-?\d+(?:\.\d+)?)"#) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let latRange = Range(match.range(at: 1), in: text),
              let lonRange = Range(match.range(at: 2), in: text),
              let lat = Double(text[latRange]),
              let lon = Double(text[lonRange]),
              let place = place(latitude: lat, longitude: lon, name: nil) else {
            return nil
        }
        var title = text
        title.removeSubrange(latRange.lowerBound..<lonRange.upperBound)
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " ,，;；\n\t"))
        if !title.isEmpty, title.count <= 80 {
            return ParsedMapPlace(name: title, latitude: place.latitude, longitude: place.longitude)
        }
        return place
    }

    private static func googleAtCoordinate(in absolute: String) -> ParsedMapPlace? {
        guard let regex = try? NSRegularExpression(pattern: #"@(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)"#) else { return nil }
        let range = NSRange(absolute.startIndex..., in: absolute)
        guard let match = regex.firstMatch(in: absolute, range: range),
              let latRange = Range(match.range(at: 1), in: absolute),
              let lonRange = Range(match.range(at: 2), in: absolute),
              let lat = Double(absolute[latRange]),
              let lon = Double(absolute[lonRange]) else {
            return nil
        }
        return place(latitude: lat, longitude: lon, name: nil)
    }

    private static func googleDCoordinate(in absolute: String) -> ParsedMapPlace? {
        guard let regex = try? NSRegularExpression(pattern: #"!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)"#) else { return nil }
        let range = NSRange(absolute.startIndex..., in: absolute)
        guard let match = regex.firstMatch(in: absolute, range: range),
              let latRange = Range(match.range(at: 1), in: absolute),
              let lonRange = Range(match.range(at: 2), in: absolute),
              let lat = Double(absolute[latRange]),
              let lon = Double(absolute[lonRange]) else {
            return nil
        }
        return place(latitude: lat, longitude: lon, name: nil)
    }

    private static func firstURLString(in text: String) -> String? {
        let patterns = ["https://", "http://", "maps://", "iosamap://", "comgooglemaps://", "amapuri://"]
        var best: String.Index?
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .caseInsensitive) {
                if best == nil || range.lowerBound < best! {
                    best = range.lowerBound
                }
            }
        }
        guard let start = best else { return nil }
        let tail = text[start...]
        let end = tail.firstIndex { $0.isWhitespace || $0 == "）" || $0 == ")" || $0 == "」" || $0 == "\"" } ?? tail.endIndex
        var url = String(tail[..<end])
        let trailing = CharacterSet(charactersIn: "，。、；：！？,.;:!?)]}>\"'")
        while let last = url.unicodeScalars.last, trailing.contains(last) {
            url.removeLast()
        }
        return url.isEmpty ? nil : url
    }

    private static func double(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    private static func place(latitude: Double, longitude: Double, name: String?) -> ParsedMapPlace? {
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else { return nil }
        return ParsedMapPlace(name: name, latitude: latitude, longitude: longitude)
    }
}

/// Stops a short-link redirect as soon as a hop URL contains coordinates.
private final class RedirectPlaceProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ParsedMapPlace?

    var place: ParsedMapPlace? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let location = response.value(forHTTPHeaderField: "Location")
        let hop = location.flatMap { URL(string: $0, relativeTo: response.url)?.absoluteURL } ?? request.url
        if let hop, let place = MapLinkParser.parse(hop.absoluteString) {
            lock.lock()
            stored = place
            lock.unlock()
            completionHandler(nil)
            return
        }
        var next = request
        if let url = next.url {
            next.url = MapLinkParser.httpsUpgraded(url)
        }
        completionHandler(next)
    }
}
