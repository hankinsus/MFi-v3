import CoreLocation
import Foundation

public struct TargetLocation: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double
    public var speedKnots: Double
    public var courseDegrees: Double

    public init(
        latitude: Double,
        longitude: Double,
        altitude: Double = 10.0,
        speedKnots: Double = 0.0,
        courseDegrees: Double = 0.0
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.speedKnots = speedKnots
        self.courseDegrees = courseDegrees
    }
}

public enum NMEAGeneratorError: LocalizedError {
    case coordinateOutOfRange(Double)
    case encodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .coordinateOutOfRange(let value):
            return "Coordinate out of range: \(value)"
        case .encodingFailed(let reason):
            return reason
        }
    }
}

/// Faithful Swift port of accessory-location's profile.py (iAP2 identity & NMEA GGA/RMC).
public enum NMEAGenerator {
    /// Formats a decimal coordinate into NMEA DDMM.MMMM / DDDMM.MMMM + hemisphere.
    /// Uses integer minute-ten-thousandths to avoid rounding to invalid 60.0000 minutes.
    public static func formatCoordinate(_ value: Double, isLatitude: Bool) throws -> (String, String) {
        do {
            return try NMEASentenceBuilder.formatCoordinate(value, isLatitude: isLatitude)
        } catch let error as NMEASentenceError {
            throw Self.mapped(error)
        } catch {
            throw NMEAGeneratorError.encodingFailed(String(describing: error))
        }
    }

    /// Computes XOR NMEA checksum and wraps body as `$<body>*<XX>\r\n`.
    public static func sentence(body: String) -> String {
        NMEASentenceBuilder.wrap(body)
    }

    private static func mapped(_ error: NMEASentenceError) -> NMEAGeneratorError {
        switch error {
        case .coordinateOutOfRange(let value):
            return .coordinateOutOfRange(value)
        }
    }

    private static func utcTimestampStrings(for date: Date) -> (clock: String, ddmmyy: String) {
        let interval = date.timeIntervalSince1970
        let wholeSeconds = floor(interval)
        var rawTime = time_t(wholeSeconds)
        var utcTime = tm()
        gmtime_r(&rawTime, &utcTime)
        let centiseconds = min(99, max(0, Int(((interval - wholeSeconds) * 100.0).rounded(.down))))
        let clock = String(
            format: "%02d%02d%02d.%02d",
            utcTime.tm_hour,
            utcTime.tm_min,
            utcTime.tm_sec,
            centiseconds
        )
        let ddmmyy = String(
            format: "%02d%02d%02d",
            utcTime.tm_mday,
            utcTime.tm_mon + 1,
            (Int(utcTime.tm_year) + 1900) % 100
        )
        return (clock, ddmmyy)
    }

    /// Compact 30°×30° EGM96 geoid undulation grid (meters: geoid height above WGS-84 ellipsoid).
    /// Rows: lat = +90, +60, +30, 0, -30, -60, -90; Cols: lon = -180, -150, ..., +150, +180.
    private static let egm96CoarseGrid: [[Double]] = [
        [ 13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6], // +90
        [  6.0,  15.0, -27.0, -46.0, -10.0,  61.0,  48.0,  17.0, -13.0, -35.0, -26.0,  15.0,   6.0], // +60
        [-10.0, -22.0, -36.0, -26.0, -44.0,  33.0,  36.0,  15.0, -21.0, -37.0,  10.0,  32.0, -10.0], // +30
        [ 22.0,  -6.0, -12.0,  12.0,  -8.0,  10.0,  17.0, -13.0, -45.0, -76.0,  55.0,  75.0,  22.0], //   0
        [ 34.0, -12.0, -10.0,   2.0,  18.0,  -4.0,  22.0,  30.0,  23.0, -28.0, -29.0,  27.0,  34.0], // -30
        [-51.0, -56.0, -37.0, -10.0,  19.0,  17.0,  21.0,  26.0,  36.0,   4.0, -23.0, -33.0, -51.0], // -60
        [-29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5], // -90
    ]

    /// Estimates the WGS-84 / EGM96 geoid separation (meters) smoothly via bilinear interpolation.
    public static func estimatedGeoidSeparation(latitude: Double, longitude: Double) -> Double {
        guard latitude.isFinite, longitude.isFinite else { return 0.0 }
        let clampedLat = min(90.0, max(-90.0, latitude))
        var wrappedLon = ((longitude + 180.0).truncatingRemainder(dividingBy: 360.0) + 360.0)
            .truncatingRemainder(dividingBy: 360.0) - 180.0
        if wrappedLon < -180.0 { wrappedLon = -180.0 }

        let rowPos = (90.0 - clampedLat) / 30.0
        let colPos = (wrappedLon + 180.0) / 30.0
        let r0 = min(5, max(0, Int(floor(rowPos))))
        let c0 = min(11, max(0, Int(floor(colPos))))
        let r1 = r0 + 1
        let c1 = c0 + 1
        let ty = rowPos - Double(r0)
        let tx = colPos - Double(c0)

        let top = egm96CoarseGrid[r0][c0] * (1.0 - tx) + egm96CoarseGrid[r0][c1] * tx
        let bot = egm96CoarseGrid[r1][c0] * (1.0 - tx) + egm96CoarseGrid[r1][c1] * tx
        return top * (1.0 - ty) + bot * ty
    }

    /// Generates NMEA sentences keyed by iAP2 location sentence ID: 1 = GPGGA, 2 = GPRMC.
    /// iAP2 location only subscribes to the sentences declared at identification (GGA + RMC).
    /// GSA/GSV/VTG are not advertised: an unknown component parameter makes identification fail.
    public static func locationSentences(
        for location: TargetLocation,
        at date: Date = Date(),
        hdop: Double = 0.5,
        fixQuality: Int = 2,
        satellites: Int = 12,
        geoidSeparation: Double = 0.0
    ) throws -> [UInt16: String] {
        do {
            let pair = try NMEASentenceBuilder.makeSentences(
                latitude: location.latitude,
                longitude: location.longitude,
                altitude: location.altitude,
                speedKnots: location.speedKnots,
                courseDegrees: location.courseDegrees,
                date: date,
                hdop: hdop,
                fixQuality: fixQuality,
                satellites: satellites,
                geoidSeparation: geoidSeparation
            )
            return [1: pair.gga, 2: pair.rmc]
        } catch let error as NMEASentenceError {
            throw Self.mapped(error)
        } catch {
            throw NMEAGeneratorError.encodingFailed(String(describing: error))
        }
    }

    /// Generates standard NMEA-0183 void/invalid-fix sentences (GGA quality=0, RMC status=V)
    /// sent right before tearing down the iAP2 link so `locationd` immediately drops the
    /// external accessory fix and falls back to internal GNSS/Wi-Fi/Cellular positioning.
    public static func voidLocationSentences(at date: Date = Date()) -> [UInt16: String] {
        let (clock, ddmmyy) = utcTimestampStrings(for: date)
        let gga = sentence(body: "GPGGA,\(clock),0000.0000,N,00000.0000,E,0,00,99.9,0.0,M,0.0,M,,")
        let rmc = sentence(body: "GPRMC,\(clock),V,,,,,0.0,0.0,\(ddmmyy),,,N")
        return [1: gga, 2: rmc]
    }

    /// Encodes `0xFFFB` LocationInformation with each NMEA sentence as parameter 0.
    public static func locationMessage(sentences: [String]) throws -> RLIAP2Message {
        var body = Data()
        for item in sentences {
            let param = try RLIAP2Parameter.encodeText(0, string: item)
            body.append(param)
        }
        return RLIAP2Message(identifier: 0xFFFB, body: body)
    }

    /// Builds `0x1D01` IdentificationInformation matching accessory-location's USB/CarKit profile.
    public static func identificationMessage(
        name: String = "Accessory Location Lab",
        model: String = "AL-1",
        manufacturer: String = "Local Research",
        serialNumber: String = "AL-LOCAL-001",
        firmwareVersion: String = "0.1",
        hardwareVersion: String = "1"
    ) throws -> RLIAP2Message {
        var body = Data()
        let strings: [(UInt16, String)] = [
            (0, name),
            (1, model),
            (2, manufacturer),
            (3, serialNumber),
            (4, firmwareVersion),
            (5, hardwareVersion),
        ]
        for (id, value) in strings {
            body.append(try RLIAP2Parameter.encodeText(id, string: value))
        }

        // MessagesSentByAccessory: 0xFFFB (LocationInformation)
        body.append(RLIAP2Parameter.encode(6, data: Data([0xFF, 0xFB])))
        // MessagesReceivedFromDevice: 0xFFFA (StartLocation), 0xFFFC (StopLocation)
        body.append(RLIAP2Parameter.encode(7, data: Data([0xFF, 0xFA, 0xFF, 0xFC])))
        // PowerProvidingCapability = None (0)
        body.append(RLIAP2Parameter.encode(8, data: Data([0x00])))
        // MaximumCurrentDrawnFromDevice = 0 mA
        body.append(RLIAP2Parameter.encode(9, data: Data([0x00, 0x00])))
        // CurrentLanguage & SupportedLanguage
        body.append(try RLIAP2Parameter.encodeText(12, string: "en"))
        body.append(try RLIAP2Parameter.encodeText(13, string: "en"))

        // USBHostTransportComponent (param 16)
        var transportComponent = Data()
        transportComponent.append(RLIAP2Parameter.encode(0, data: Data([0x00, 0x00])))
        transportComponent.append(try RLIAP2Parameter.encodeText(1, string: "Location Transport"))
        transportComponent.append(RLIAP2Parameter.encode(2, data: Data()))
        body.append(RLIAP2Parameter.encode(16, data: transportComponent))

        // LocationInformationComponent (param 22): ID 0, Name "GPS", GGA (17), RMC (18)
        var locationComponent = Data()
        locationComponent.append(RLIAP2Parameter.encode(0, data: Data([0x00, 0x00])))
        locationComponent.append(try RLIAP2Parameter.encodeText(1, string: "GPS"))
        locationComponent.append(RLIAP2Parameter.encode(17, data: Data()))
        locationComponent.append(RLIAP2Parameter.encode(18, data: Data()))
        body.append(RLIAP2Parameter.encode(22, data: locationComponent))

        return RLIAP2Message(identifier: 0x1D01, body: body)
    }
}

/// Maintains realistic slowly-varying NMEA-0183 telemetry (satellite count, HDOP,
/// location-dependent EGM96 geoid separation, and subtle stationary RMC speed/course noise)
/// so live external-GPS streams avoid static synthetic fingerprints while preserving
/// fast initial lock acquisition and exact trajectory/joystick kinematics.
public struct NMEATelemetrySynthesizer: Sendable {
    public struct Frame: Equatable, Sendable {
        public var location: TargetLocation
        public var hdop: Double
        public var satellites: Int
        public let geoidSeparation: Double
    }

    private var satellites: Int
    private var hdop: Double
    private var geoidJitterMeters: Double
    private var trackedCourseDegrees: Double
    private var ticksUntilSatelliteStep: Int
    private var ticksUntilHdopStep: Int
    private var ticksUntilGeoidStep: Int

    public init() {
        self.satellites = 12
        self.hdop = 0.45
        self.geoidJitterMeters = 0.0
        self.trackedCourseDegrees = Double.random(in: 1.0...359.0)
        self.ticksUntilSatelliteStep = Int.random(in: 10...22)
        self.ticksUntilHdopStep = Int.random(in: 5...12)
        self.ticksUntilGeoidStep = Int.random(in: 12...26)
    }

    private static func normalizeCourse(_ deg: Double) -> Double {
        guard deg.isFinite else { return 0.0 }
        let wrapped = ((deg.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        return wrapped >= 359.95 ? 0.0 : wrapped
    }

    public mutating func synthesize(
        for rawLocation: TargetLocation,
        confirmed: Bool,
        microJitterEnabled: Bool
    ) -> Frame {
        var loc = rawLocation

        // 1. Geoid separation: physically anchored to EGM96(lat, lon) with imperceptible ±0.1 m slow drift.
        let baseGeoid = NMEAGenerator.estimatedGeoidSeparation(
            latitude: loc.latitude,
            longitude: loc.longitude
        )
        if confirmed {
            ticksUntilGeoidStep -= 1
            if ticksUntilGeoidStep <= 0 {
                let step = Bool.random() ? 0.1 : -0.1
                let next = min(0.1, max(-0.1, geoidJitterMeters + step))
                geoidJitterMeters = (next * 10.0).rounded() / 10.0
                ticksUntilGeoidStep = Int.random(in: 12...26)
            }
        }
        let geoidSeparation = baseGeoid + (confirmed ? geoidJitterMeters : 0.0)

        // 2. Satellites & HDOP: keep high-confidence values during acquisition, then smooth random walk.
        let effectiveSatellites: Int
        let effectiveHdop: Double
        if confirmed {
            ticksUntilSatelliteStep -= 1
            if ticksUntilSatelliteStep <= 0 {
                let delta: Int
                if satellites <= 8 {
                    delta = 1
                } else if satellites >= 12 {
                    delta = -1
                } else {
                    delta = Bool.random() ? 1 : -1
                }
                satellites = min(12, max(11, satellites + delta))
                ticksUntilSatelliteStep = Int.random(in: 12...28)
            }

            ticksUntilHdopStep -= 1
            if ticksUntilHdopStep <= 0 {
                // Keep the locked fix inside the high-authority band, 0.4–0.5.
                let delta = hdop <= 0.4 ? 0.1 : (hdop >= 0.5 ? -0.1 : (Bool.random() ? 0.1 : -0.1))
                hdop = ((min(0.5, max(0.4, hdop + delta))) * 10.0).rounded() / 10.0
                ticksUntilHdopStep = Int.random(in: 6...14)
            }

            effectiveSatellites = satellites
            effectiveHdop = hdop
        } else {
            effectiveSatellites = 12
            effectiveHdop = 0.45
        }

        // 3. Speed & course: preserve real motion kinematics; add realistic stationary receiver noise when idle.
        if loc.speedKnots > 0.01 {
            trackedCourseDegrees = Self.normalizeCourse(loc.courseDegrees)
        } else if confirmed {
            let speedChoices: [Double] = microJitterEnabled
                ? [0.0, 0.1, 0.1, 0.2]
                : [0.0, 0.0, 0.1, 0.1, 0.2]
            let residualSpeed = speedChoices.randomElement() ?? 0.1
            if residualSpeed > 0.0 {
                trackedCourseDegrees = Self.normalizeCourse(
                    trackedCourseDegrees + Double.random(in: -3.5...3.5)
                )
            }
            loc.speedKnots = residualSpeed
            loc.courseDegrees = trackedCourseDegrees
        } else if loc.courseDegrees == 0.0 {
            loc.courseDegrees = trackedCourseDegrees
        }

        return Frame(
            location: loc,
            hdop: effectiveHdop,
            satellites: effectiveSatellites,
            geoidSeparation: geoidSeparation
        )
    }
}
