import CoreLocation
import Foundation

/// A place recovered from a map link or a pasted coordinate. Parsing never guesses
/// a coordinate when the text does not contain one.
public struct ParsedMapPlace: Equatable, Sendable {
    public var name: String?
    public var address: String?
    public var latitude: Double
    public var longitude: Double

    public init(name: String?, latitude: Double, longitude: Double, address: String? = nil) {
        self.name = name
        self.address = address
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
        let place: ParsedMapPlace?
        if let urlString = firstURLString(in: text), let url = URL(string: urlString) {
            place = parseURL(url) ?? parseEmbedded(in: fullyDecode(urlString))
        } else if let embedded = parseEmbedded(in: fullyDecode(text)) {
            place = embedded
        } else {
            place = parseLooseCoordinate(text)
        }
        return applyingSharedLabels(place, from: text)
    }

    /// Expands a short link when the pasted text has no coordinate of its own.
    /// Each redirect hop is parsed before it is followed. A hop that already contains
    /// coordinates stops the chain, so a later plaintext `http://` hop is never requested.
    public static func resolve(_ raw: String) async -> ParsedMapPlace? {
        if let place = parse(raw) { return place }
        guard let urlString = firstURLString(in: raw), let url = URL(string: urlString) else { return nil }
        if let place = parse(url.absoluteString) { return applyingSharedLabels(place, from: raw) }
        let probe = RedirectPlaceProbe()
        let session = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(mobileSafariUserAgent, forHTTPHeaderField: "User-Agent")
        let result = try? await session.data(for: request)
        if let place = probe.place { return applyingSharedLabels(place, from: raw) }
        if let final = result?.1.url?.absoluteString, let place = parse(final) {
            return applyingSharedLabels(place, from: raw)
        }
        if let data = result?.0, let body = String(data: data, encoding: .utf8), let place = parse(body) {
            return applyingSharedLabels(place, from: raw)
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
        let amapName = query("name") ?? query("poiname") ?? query("dname") ?? query("q")
        let amapAddress = query("address")
        if amap {
            if let place = amapP(query("p"), name: amapName, address: amapAddress) {
                return normalizeAmap(place)
            }
            if let position = query("position") ?? query("to"),
               let place = pair(position, order: .longitudeLatitude, name: amapName, address: amapAddress) {
                return normalizeAmap(place)
            }
            if let lat = double(query("lat")), let lon = double(query("lon") ?? query("lng")),
               let place = place(latitude: lat, longitude: lon, name: amapName, address: amapAddress) {
                return normalizeAmap(place)
            }
            if let nested = nestedPlace(in: items) {
                return normalizeAmap(nested)
            }
            return parseEmbedded(in: absolute).map(normalizeAmap)
        }

        if host.contains("apple.com") || host == "maps.apple" || host.hasSuffix(".apple") || scheme == "maps" {
            let appleName = query("q") ?? query("name")
            let appleAddress = query("address")
            if let coordinate = query("coordinate") ?? query("ll") ?? query("sll"),
               let place = pair(coordinate, order: .latitudeLongitude, name: appleName, address: appleAddress) {
                return place
            }
            if let q = query("q"), let place = pair(q, order: .latitudeLongitude, name: nil, address: appleAddress) {
                return place
            }
            return parseEmbedded(in: absolute)
        }

        if host.contains("google.") || host == "maps.app.goo.gl" || host == "goo.gl" || scheme == "comgooglemaps" {
            let googleName = googlePlaceName(in: absolute) ?? query("q") ?? query("query")
            let googleAddress = query("address")
            if var at = googleAtCoordinate(in: absolute) {
                at.name = at.name ?? cleanedLabel(googleName)
                at.address = at.address ?? cleanedLabel(googleAddress)
                return at
            }
            if var d = googleDCoordinate(in: absolute) {
                d.name = d.name ?? cleanedLabel(googleName)
                d.address = d.address ?? cleanedLabel(googleAddress)
                return d
            }
            if let q = query("q") ?? query("query") ?? query("destination"),
               let place = pair(q, order: .latitudeLongitude, name: googleName, address: googleAddress) {
                return place
            }
            if let ll = query("ll") ?? query("center"),
               let place = pair(ll, order: .latitudeLongitude, name: googleName, address: googleAddress) {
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
           let place = amapP(String(text[range]), name: nil, address: nil) {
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
    private static func amapP(_ raw: String?, name: String?, address: String?) -> ParsedMapPlace? {
        guard let raw else { return nil }
        let parts = fullyDecode(raw).split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count >= 3,
              let lat = double(parts[1]),
              let lon = double(parts[2]) else {
            return nil
        }
        let title = cleanedLabel(name) ?? (parts.count >= 4 ? cleanedLabel(parts[3]) : nil)
        let street = cleanedLabel(address) ?? (parts.count >= 5 ? cleanedLabel(parts[4]) : nil)
        return place(latitude: lat, longitude: lon, name: title, address: street)
    }

    private static func normalizeAmap(_ place: ParsedMapPlace) -> ParsedMapPlace {
        let converted = CoordinateTransform.gcj02ToWGS84(lat: place.latitude, lon: place.longitude)
        return ParsedMapPlace(
            name: place.name,
            latitude: converted.latitude,
            longitude: converted.longitude,
            address: place.address
        )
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

    private static func pair(_ raw: String, order: PairOrder, name: String?, address: String? = nil) -> ParsedMapPlace? {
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
        return place(latitude: lat, longitude: lon, name: cleanedName, address: cleanedLabel(address))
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

    private static func place(latitude: Double, longitude: Double, name: String?, address: String? = nil) -> ParsedMapPlace? {
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else { return nil }
        return ParsedMapPlace(name: cleanedLabel(name), latitude: latitude, longitude: longitude, address: cleanedLabel(address))
    }

    private static func cleanedLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = fullyDecode(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, double(trimmed) == nil else { return nil }
        if trimmed.contains("://") { return nil }
        let parts = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, double(parts[0]) != nil, double(parts[1]) != nil { return nil }
        return trimmed
    }

    /// Lines above a shared map link, such as `伦敦` / `威斯敏斯特`, are the place name and address.
    private static func sharedTextLabels(in text: String) -> (name: String?, address: String?) {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                if looksLikeMapLink(line) || firstURLString(in: line) != nil { return false }
                if parseLooseCoordinate(line)?.name == nil, parseLooseCoordinate(line) != nil { return false }
                return cleanedLabel(line) != nil
            }
        return (lines.first, lines.dropFirst().first)
    }

    private static func applyingSharedLabels(_ place: ParsedMapPlace?, from text: String) -> ParsedMapPlace? {
        guard var place else { return nil }
        let labels = sharedTextLabels(in: text)
        if place.name == nil { place.name = labels.name }
        if place.address == nil { place.address = labels.address }
        if place.address == place.name { place.address = labels.address == place.name ? nil : labels.address }
        return place
    }

    private static func googlePlaceName(in absolute: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"/place/([^/@?]+)"#) else { return nil }
        let range = NSRange(absolute.startIndex..., in: absolute)
        guard let match = regex.firstMatch(in: absolute, range: range),
              let nameRange = Range(match.range(at: 1), in: absolute) else {
            return nil
        }
        let raw = String(absolute[nameRange]).replacingOccurrences(of: "+", with: " ")
        return cleanedLabel(raw)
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
