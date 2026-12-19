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
    /// Amap `position` / `to` values are longitude, latitude. Every other pair is latitude, longitude.
    public static func parse(_ raw: String) -> ParsedMapPlace? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let urlString = firstURLString(in: text), let url = URL(string: urlString) {
            return parseURL(url)
        }
        return parseLooseCoordinate(text)
    }

    private static func parseURL(_ url: URL) -> ParsedMapPlace? {
        let host = (url.host ?? "").lowercased()
        let scheme = (url.scheme ?? "").lowercased()
        let absolute = url.absoluteString
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func query(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        if host.contains("amap.com") || scheme == "iosamap" || scheme == "amapuri" {
            if let position = query("position") ?? query("to"),
               let place = pair(position, order: .longitudeLatitude, name: query("name") ?? query("poiname")) {
                return place
            }
            if let lat = double(query("lat")), let lon = double(query("lon") ?? query("lng")),
               let place = place(latitude: lat, longitude: lon, name: query("name") ?? query("poiname")) {
                return place
            }
            return nil
        }

        if host.contains("apple.com") || scheme == "maps" {
            if let ll = query("ll") ?? query("sll"),
               let place = pair(ll, order: .latitudeLongitude, name: query("q")) {
                return place
            }
            if let q = query("q"), let place = pair(q, order: .latitudeLongitude, name: nil) {
                return place
            }
            return nil
        }

        if host.contains("google.") || host == "maps.app.goo.gl" || scheme == "comgooglemaps" {
            if let at = googleAtCoordinate(in: absolute) {
                return at
            }
            if let d = googleDCoordinate(in: absolute) {
                return d
            }
            if let q = query("q") ?? query("query"),
               let place = pair(q, order: .latitudeLongitude, name: query("query_place_id") == nil ? nil : query("q")) {
                return place
            }
            if let ll = query("ll"), let place = pair(ll, order: .latitudeLongitude, name: nil) {
                return place
            }
            return nil
        }

        return nil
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
        var prefix = ""
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .caseInsensitive) {
                if best == nil || range.lowerBound < best! {
                    best = range.lowerBound
                    prefix = pattern
                }
            }
        }
        guard let start = best else { return nil }
        let tail = text[start...]
        let end = tail.firstIndex { $0.isWhitespace || $0 == "）" || $0 == ")" || $0 == "」" || $0 == "\"" } ?? tail.endIndex
        var url = String(tail[..<end])
        if url.lowercased().hasPrefix("http") || url.contains("://") {
            return url
        }
        _ = prefix
        return url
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
